-- Tells the reader when a book lost part of its analysis, and brings earlier versions back.
-- The copies themselves are made by xray_volume_store.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local VolumeStore = require(plugin_path .. "xray_volume_store")
local Loss = require(plugin_path .. "xray_volume_loss")
local TextDialog = require(plugin_path .. "xray_text_dialog")

local M = {}

local LISTS = { "characters", "locations", "terms", "historical_figures", "timeline" }
local KIND = {
    characters = { "menu_characters", "Characters" }, locations = { "menu_locations", "Places" }, terms = { "menu_terms", "Terms" },
    historical_figures = { "menu_historical_figures", "Historical figures" }, timeline = { "kind_timeline", "Timeline" },
}
local NAMES_SHOWN = 12

local function t(self, key, fallback)
    local value = self.loc and self.loc.t and self.loc:t(key)
    return value and value ~= "" and value ~= key and value or fallback
end

local function message(text, timeout)
    UIManager:show(require("ui/widget/infomessage"):new{ modal = true, text = text, timeout = timeout or 5 })
end

local function current_file(self)
    return self.ui and self.ui.document and self.ui.document.file
end

-- Whether the reader may see that this entry exists
local function is_met(self, category, item)
    if category == "timeline" then
        local chapter, page = tonumber(item.chapter_index), tonumber(item.page)
        local now = self.getReadingProgressPage and tonumber(self:getReadingProgressPage())
        local reached = self.getCurrentChapterIndex and now and tonumber(self:getCurrentChapterIndex(now))
        if chapter and reached then return chapter <= reached end
        return page ~= nil and now ~= nil and page <= now
    end
    if not self.isEntityVisibleAtCurrentPosition then return false end
    local ok, visible = pcall(self.isEntityVisibleAtCurrentPosition, self, item)
    return ok and visible == true
end

-- The names the reader may see, and how many others there are, from entries by category
local function names_met(self, entries)
    local names, hidden = {}, 0
    for _, category in ipairs(LISTS) do
        names[category] = {}
        for _, item in ipairs(entries[category] or {}) do
            if is_met(self, category, item) then
                table.insert(names[category], (self.getDisplayName and category ~= "timeline" and self:getDisplayName(item)) or item.name or item.chapter)
            else
                hidden = hidden + 1
            end
        end
    end
    return names, hidden
end

-- "Characters (3): Anna Reed, Tom Hale, Mark Cole", and how many come later in the book
local function name_lines(self, names, hidden)
    local lines = {}
    for _, category in ipairs(LISTS) do
        local list = names[category] or {}
        if #list > 0 then
            local shown = {}
            for i = 1, math.min(#list, NAMES_SHOWN) do shown[i] = list[i] end
            local text = string.format("%s (%d) : %s", t(self, KIND[category][1], KIND[category][2]), #list, table.concat(shown, ", "))
            if #list > NAMES_SHOWN then text = text .. " " .. t(self, "and_more", "and %d more"):format(#list - NAMES_SHOWN) end
            table.insert(lines, text)
        end
    end
    if (hidden or 0) > 0 then
        table.insert(lines, t(self, "versions_hidden", "%d from chapters you have not read yet, not named here"):format(hidden))
    end
    return table.concat(lines, "\n\n")
end

local function reason_text(self, reason)
    local texts = {
        daily = { "version_daily", "daily copy" }, lost = { "version_lost", "before entries disappeared" }, replaced = { "version_lost", "before entries disappeared" },
        cleared = { "version_cleared", "before clearing" }, ["before-restore"] = { "version_before_restore", "before a restore" },
    }
    local text = texts[reason] or { "version_other", "kept copy" }
    return t(self, text[1], text[2])
end

-- The book as it is in memory, with the lists the screens use
local function live_data(self)
    self.book_data = self.book_data or {}
    for _, category in ipairs(LISTS) do self.book_data[category] = self[category] or self.book_data[category] or {} end
    self.book_data.chapters_fetched = self.chapters_fetched or self.book_data.chapters_fetched
    return self.book_data
end

-- —— A loss ————————————————————————————————————————————————

function M:watchBookLosses()
    VolumeStore.on_loss = function(book_path, title, loss)
        UIManager:scheduleIn(1, function()
            if not self.destroyed then self:showBookLoss(book_path, title, loss) end
        end)
    end
end

function M:showBookLoss(book_path, title, loss)
    if self._loss_dialog then UIManager:close(self._loss_dialog) end
    title = tostring(title or tostring(book_path):match("([^/\\]+)$"))
    local gone_total, faded_total = loss.total, loss.faded_total or 0
    local text = gone_total > 0
        and t(self, "loss_text", "%d entries of “%s” are gone, and you did not delete them. A copy from before was kept."):format(loss.total, title)
        or faded_total > 0 and t(self, "loss_faded", "%d entries of “%s” are still listed, but lost what this book said of them. A copy from before was kept."):format(faded_total, title)
        or t(self, "loss_details", "Many details of “%s” are gone. A copy from before was kept."):format(title)
    local own_book = book_path == current_file(self)
    if own_book and gone_total + faded_total > 0 then
        -- The names alone do not say where in the book they come from: the copy does
        local version = VolumeStore.versions(book_path)[1]
        local record = version and VolumeStore.loadVersion(version)
        local gone, entries, found = {}, {}, 0
        for _, category in ipairs(LISTS) do
            entries[category] = {}
            local names = gone_total > 0 and loss.names or loss.faded
            for _, name in ipairs(names[category] or {}) do gone[category .. "|" .. name] = true end
            for _, item in ipairs(record and record.data[category] or {}) do
                if gone[category .. "|" .. tostring(item.name or item.chapter)] then
                    table.insert(entries[category], item)
                    found = found + 1
                end
            end
        end
        local names, hidden = names_met(self, entries)
        text = text .. "\n\n" .. name_lines(self, names, hidden + math.max(0, (gone_total > 0 and gone_total or faded_total) - found))
        if gone_total > 0 and faded_total > 0 then
            text = text .. "\n\n" .. t(self, "loss_faded_too", "%d others are still listed, but lost what this book said of them."):format(faded_total)
        end
    end
    local function close()
        UIManager:close(self._loss_dialog)
        self._loss_dialog = nil
    end
    local buttons = {{ { text = t(self, "loss_later", "Later"), callback = close } }}
    if own_book then
        table.insert(buttons[1], { text = t(self, "loss_see_copy", "See the copy"), callback = function()
            close()
            local version = VolumeStore.versions(book_path)[1]
            if version then self:showBookVersion(version) else self:showBookVersions() end
        end })
    else
        text = text .. "\n\n" .. t(self, "loss_other_book", "To put them back, open that book, then X-Ray → Maintenance → Restore an earlier version.")
    end
    self._loss_dialog = TextDialog.show{ title = t(self, "loss_title", "Entries have disappeared"), text = text, buttons = buttons,
        on_close = function() self._loss_dialog = nil end }
end

-- —— Versions ——————————————————————————————————————————————

function M:showBookVersions()
    local book_path = current_file(self)
    local versions = book_path and VolumeStore.versions(book_path) or {}
    if #versions == 0 then
        message(t(self, "versions_none", "No earlier version of this book has been kept yet."))
        return false
    end
    local dialog
    local rows = {}
    for _, version in ipairs(versions) do
        if #rows < 12 then
            table.insert(rows, {{
                text = t(self, "versions_line", "%s · %d characters, %d places, %d terms"):format(os.date("%d/%m/%Y %H:%M", version.saved_at),
                    version.characters, version.locations, version.terms) .. "\n" .. reason_text(self, version.reason),
                callback = function()
                    UIManager:close(dialog)
                    self:showBookVersion(version)
                end,
            }})
        end
    end
    table.insert(rows, {{ text = t(self, "close", "Close"), callback = function() UIManager:close(dialog) end }})
    dialog = TextDialog.show{ title = t(self, "menu_book_versions", "Restore an earlier version of this book"), text = "", buttons = rows, plain = true }
    return true
end

function M:showBookVersion(version)
    local record = VolumeStore.loadVersion(version)
    if not record then
        message(t(self, "version_unreadable", "This version cannot be read."))
        return
    end
    local missing = Loss.missing(record.data, live_data(self))
    local names, hidden = names_met(self, missing)
    local faded, faded_hidden = names_met(self, missing.faded)
    local text = missing.total > 0
        and t(self, "version_missing", "This version has %d entries that are no longer in the book:"):format(missing.total) .. "\n\n" .. name_lines(self, names, hidden)
        or t(self, "version_nothing", "Nothing from this version is missing from the book.")
    if missing.faded_total > 0 then
        text = text .. "\n\n" .. t(self, "version_faded", "%d entries are still in the book, with what earlier books say of them, but without this book's own notes. This version has those notes:"):format(missing.faded_total)
            .. "\n\n" .. name_lines(self, faded, faded_hidden)
    end
    local dialog
    local function close() UIManager:close(dialog) end
    local buttons = {}
    if missing.total > 0 then
        table.insert(buttons, {{ text = t(self, "version_put_back", "Put back what is missing"), callback = function()
            close()
            self:putBackFromVersion(version)
        end }})
    end
    if missing.faded_total > 0 then
        table.insert(buttons, {{ text = t(self, "version_put_back_notes", "Put back this book's notes too"), callback = function()
            close()
            self:putBackFromVersion(version, true)
        end }})
    end
    table.insert(buttons, {
        { text = t(self, "version_replace", "Replace everything"), callback = function()
            close()
            self:confirmReplaceWithVersion(version)
        end },
        { text = t(self, "close", "Close"), callback = close },
    })
    dialog = TextDialog.show{
        title = os.date("%d/%m/%Y %H:%M", version.saved_at) .. " · " .. reason_text(self, version.reason),
        text = text, buttons = buttons, on_close = function() end,
    }
end

-- Copy the book as it is now, change it with `change(data, earlier)`, then save and show it.
local function restore(self, version, change)
    local book_path = current_file(self)
    local record = VolumeStore.loadVersion(version)
    if not book_path or not record then
        message(t(self, "version_unreadable", "This version cannot be read."))
        return nil
    end
    if self.cache_manager and self.cache_manager.flushAsyncSaves then self.cache_manager:flushAsyncSaves() end
    if VolumeStore.meta(book_path) and not VolumeStore.archive(book_path, "before-restore") then
        message(t(self, "version_failed", "Nothing was changed: the current analysis could not be copied first."))
        return nil
    end
    local data = live_data(self)
    local result = change(data, record.data)
    for _, category in ipairs(LISTS) do self[category] = data[category] end
    self.chapters_fetched = data.chapters_fetched or {}
    self.chapters_enriched = data.chapters_enriched or {}
    self.terms_fetched = #data.terms > 0 or nil
    self._sheet_mention_indexes = nil
    if self.sortTimelineByTOC and #self.timeline > 1 then pcall(function() self:sortTimelineByTOC(self.timeline) end) end
    VolumeStore.expectChange(book_path)
    for i, category in ipairs({ "locations", "terms", "historical_figures", "characters" }) do
        if self.afterEntriesChanged then self:afterEntriesChanged(category, i < 4) end
    end
    if self.cache_manager and self.cache_manager.flushAsyncSaves then self.cache_manager:flushAsyncSaves() end
    if self.scheduleRebuildSeriesGraphFromCaches then self:scheduleRebuildSeriesGraphFromCaches() end
    return result
end

function M:putBackFromVersion(version, with_faded)
    local count = restore(self, version, function(data, earlier)
        local missing = Loss.missing(earlier, data)
        Loss.putBack(missing, data, with_faded)
        return missing.total + (with_faded and missing.faded_total or 0)
    end)
    if count then message(t(self, "version_put_back_done", "%d entries put back."):format(count)) end
    return count
end

function M:replaceWithVersion(version)
    local done = restore(self, version, function(data, earlier)
        Loss.replaceWith(earlier, data)
        return true
    end)
    if done then message(t(self, "version_replace_done", "The earlier version is back.")) end
    return done
end

function M:confirmReplaceWithVersion(version)
    UIManager:show(require("ui/widget/confirmbox"):new{
        modal = true,
        text = t(self, "version_replace_confirm", "Replace this book's whole analysis with this version? What was added since will go."),
        ok_text = t(self, "version_replace", "Replace everything"),
        cancel_text = t(self, "cancel", "Cancel"),
        ok_callback = function() self:replaceWithVersion(version) end,
    })
end

return M
