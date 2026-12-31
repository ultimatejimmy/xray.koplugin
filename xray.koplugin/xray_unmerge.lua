-- Undoing a merge: the list of the merges of this book, and what happens when one is undone.
-- The rows are parted in the library (xray_library.lua); here the open book follows.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local Library = require(plugin_path .. "xray_library")

local M = {}

local LISTS = { "characters", "historical_figures", "locations", "terms" }

local function t(self, key, fallback)
    local value = self.loc and self.loc.t and self.loc:t(key)
    return value and value ~= "" and value ~= key and value or fallback
end

local function message(text)
    UIManager:show(require("ui/widget/infomessage"):new{ modal = true, text = text, timeout = 5 })
end

local function current_file(self)
    return self.ui and self.ui.document and self.ui.document.file
end

-- Merges whose first entry is still there to come back, the latest first
function M:mergesToUndo()
    local out = {}
    if not Library.available() then return out end
    local joined
    for i, merge in ipairs(self.book_data and self.book_data.entity_merges or {}) do
        -- A merge from before the library: found by the name of the one that went
        local id = merge.entity_id or merge.entity and merge.entity.entity_id
        if not id then
            joined = joined or Library.joined()
            id = joined[require(plugin_path .. "xray_store_import").fold(merge.removed)]
        end
        -- One and the same in the library already: there was nothing to join, so nothing to part
        if id and id ~= merge.keep_id then
            -- Somebody met later in the book is not named here
            local met = not merge.entity or not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(merge.entity)
            if met then table.insert(out, 1, { index = i, merge = merge, id = id }) end
        end
    end
    return out
end

-- The open book: its own entries as the library has them now, with the copies of earlier volumes. Those are
-- made again at the next look at the series.
function M:readEntriesAgain(path)
    local fresh = Library.load(path)
    if not fresh then return false end
    for _, list in ipairs(LISTS) do
        local entries = fresh[list] or {}
        for _, item in ipairs(self[list] or self.book_data[list] or {}) do
            if type(item) == "table" and item.source == "series_prior" then entries[#entries + 1] = item end
        end
        self[list], self.book_data[list] = entries, entries
    end
    self.book_data.series_prior_stamps = nil
    if self.cache_manager and self.cache_manager.forgetLoadedCache then self.cache_manager:forgetLoadedCache(path) end
    self._sheet_mention_indexes = nil
    return true
end

function M:undoMerge(merge, id)
    local path = current_file(self)
    id = id or merge and (merge.entity_id or merge.entity and merge.entity.entity_id)
    if not path or not merge or not id then return false end
    if self.cache_manager and self.cache_manager.flushAsyncSaves then self.cache_manager:flushAsyncSaves() end
    local slug = self.book_data.series_slug ~= "" and self.book_data.series_slug or nil
    local parted = Library.unmerge(path, id, slug, merge)
    -- An entry of an earlier volume was only hidden here: forgetting the merge brings it back
    if not parted and merge.entity then return false end

    if not self:readEntriesAgain(path) then return false end
    local kept = {}
    for _, one in ipairs(self.book_data.entity_merges or {}) do if one ~= merge then kept[#kept + 1] = one end end
    self.book_data.entity_merges = #kept > 0 and kept or nil
    -- The tree is made again from the links, each with the person it was written for
    self._series_graph = nil
    if merge.category == "characters" and slug and self.getSeriesGraphStore then
        pcall(function() self._series_graph = self:getSeriesGraphStore():load(slug) end)
    end
    if self.afterEntriesChanged then self:afterEntriesChanged(merge.category)
    elseif self.cache_manager then self.cache_manager:asyncSaveCache(path, self.book_data) end
    if not merge.entity and self.checkSeriesContext then pcall(function() self:checkSeriesContext() end) end
    if self.log then self:log("XRayPlugin: a merge was undone") end
    return true
end

function M:showMergedEntries()
    local merges = self:mergesToUndo()
    if #merges == 0 then
        message(t(self, "merged_entries_empty", "No merge can be undone in this book."))
        return
    end
    local buttons, dialog = {}, nil
    local ButtonDialog = require("ui/widget/buttondialog")
    for i, one in ipairs(merges) do
        if i > 12 then break end
        local merge = one.merge
        buttons[i] = { {
            text = string.format("%s → %s", merge.removed, merge.name or merge.keep),
            callback = function()
                UIManager:close(dialog)
                UIManager:show(require("ui/widget/confirmbox"):new{
                    modal = true,
                    text = t(self, "unmerge_confirm", "Make “%s” and “%s” two entries again? Each keeps what it knew, and its own links."):format(
                        merge.removed, merge.name or merge.keep),
                    ok_text = t(self, "unmerge_button", "Separate"),
                    cancel_text = t(self, "cancel", "Cancel"),
                    ok_callback = function()
                        message(self:undoMerge(merge, one.id) and t(self, "unmerge_done", "They are two entries again.")
                            or t(self, "unmerge_failed", "Nothing was changed: this merge could not be undone."))
                    end,
                })
            end,
        } }
    end
    dialog = ButtonDialog:new{ modal = true, title = t(self, "menu_merged_entries", "Merged entries"), buttons = buttons }
    UIManager:show(dialog)
end

return M
