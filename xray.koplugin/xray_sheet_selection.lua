-- Selecting text on a sheet with a long press, and what can be done with it: open or correct a
-- link, add somebody who is missing, or look a word up.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local utils = require(plugin_path .. "xray_utils")

local M = {}

local LISTS = { { "characters", "character" }, { "historical_figures", "historical" }, { "locations", "location" } }

local function t(self, key, fallback)
    local value = self.loc and self.loc.t and self.loc:t(key)
    return value and value ~= "" and value ~= key and value or fallback
end

local function shown_name(self, item)
    return (self.getDisplayName and self:getDisplayName(item)) or item.name
end

-- The selected words without the punctuation and quotes around them
function M.cleanSheetSelection(text)
    text = tostring(text or ""):gsub("\194\160", " "):gsub("%s+", " ")
    local before
    repeat
        before = text
        text = text:gsub("^[%s%p]+", ""):gsub("[%s%p]+$", "")
        for _, mark in ipairs({ "«", "»", "“", "”", "„", "‘", "’", "…", "–", "—" }) do
            if text:sub(1, #mark) == mark then text = text:sub(#mark + 1) end
            if #text >= #mark and text:sub(-#mark) == mark then text = text:sub(1, -#mark - 1) end
        end
    until text == before
    return text
end

-- ── links the reader has corrected ───────────────────────────────────────────

local function has_name(item, key)
    if utils.nameKey(item.name) == key then return true end
    for _, entry in ipairs(type(item.name_history) == "table" and item.name_history or {}) do
        if utils.nameKey(entry.name) == key then return true end
    end
    for _, name in ipairs(type(item.match_names) == "table" and item.match_names or {}) do
        if utils.nameKey(name) == key then return true end
    end
    return false
end

-- The entry that bears this name, or had it before the reader renamed it. Only entries already met.
function M:findSheetTarget(name, kind, with_aliases)
    local key = utils.nameKey(name)
    if key == "" then return nil end
    local by_alias, alias_kind, shared
    for _, list in ipairs(LISTS) do
        for _, item in ipairs((not kind or kind == list[2]) and self[list[1]] or {}) do
            if not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(item) then
                if has_name(item, key) or utils.nameKey(shown_name(self, item)) == key then return item, list[2] end
                local aliases = with_aliases and ((self.getUnlockedAliases and self:getUnlockedAliases(item)) or item.aliases)
                for _, alias in ipairs(type(aliases) == "table" and aliases or {}) do
                    if utils.nameKey(alias) == key and by_alias ~= item then
                        shared = by_alias ~= nil
                        by_alias, alias_kind = item, list[2]
                    end
                end
            end
        end
    end
    if by_alias and not shared then return by_alias, alias_kind end
end

-- What the reader decided for this sheet: { text, name, kind }, without a name when the words
-- must not be a link. That is also the answer while the chosen person is not met or is deleted.
function M:sheetLinkFixesFor(entity)
    local out = {}
    local saved = self.book_data and self.book_data.sheet_link_fixes
    if type(saved) ~= "table" or type(entity) ~= "table" then return out end
    for _, fix in ipairs(saved) do
        if type(fix) == "table" and has_name(entity, utils.nameKey(fix.sheet)) then
            local item, kind
            if fix.name then item, kind = self:findSheetTarget(fix.name, fix.kind) end
            table.insert(out, { text = fix.text, name = item and shown_name(self, item), kind = kind })
        end
    end
    return out
end

-- `target`: { name, kind }, or nil for "no link here"
function M:saveSheetLinkFix(entity, text, target)
    if type(entity) ~= "table" or utils.nameKey(text) == "" then return false end
    self.book_data = self.book_data or {}
    local kept, key = {}, utils.nameKey(text)
    for _, fix in ipairs(self.book_data.sheet_link_fixes or {}) do
        if not (has_name(entity, utils.nameKey(fix.sheet)) and utils.nameKey(fix.text) == key) then table.insert(kept, fix) end
    end
    table.insert(kept, { sheet = entity.name, text = text, name = target and target.name, kind = target and target.kind })
    self.book_data.sheet_link_fixes = kept
    local file = self.ui and self.ui.document and self.ui.document.file
    if file then
        if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
        self.cache_manager:asyncSaveCache(file, self.book_data)
    end
    return true
end

-- ── the gesture ──────────────────────────────────────────────────────────────

local function text_widgets(node, out, scroll, scrolled)
    if type(node) ~= "table" then return out end
    if type(node.onHoldReleaseText) == "function" then
        node._xray_scrolled = scrolled
        table.insert(out, node)
        return out
    end
    for _, child in ipairs(node) do text_widgets(child, out, scroll, scrolled or node == scroll) end
    return out
end

local function inside(pos, area)
    return area and area.x and pos.x >= area.x and pos.x < area.x + area.w and pos.y >= area.y and pos.y < area.y + area.h
end

-- A page of links is drawn from below its blank top: KOReader counts it at the start of a
-- selection only.
local function moved(widget, ges)
    local top = widget._xray_top or 0
    if top == 0 then return ges end
    return { ges = ges.ges, time = ges.time, pos = { x = ges.pos.x, y = ges.pos.y + top } }
end

local function link_at(widget, pos)
    if not widget._xray_targets or not widget.getLinkByPosition then return nil end
    local ok, link = pcall(function()
        local at = widget:getPosFromAbsPos(pos)
        return at and widget:getLinkByPosition(at)
    end)
    local index = ok and type(link) == "table" and tostring(link.uri or link.url or ""):match("xray://%a+/(%d+)")
    return index and widget._xray_targets[tonumber(index)] or nil
end

-- Adds the long press to `popup`. Call it each time the content of the popup is built.
function M:makeSheetSelectable(popup, root, entity)
    local plugin = self
    local GestureRange = require("ui/gesturerange")
    local Screen = require("device").screen
    local widgets = text_widgets(root, {}, popup.cropping_widget, false)
    for _, widget in ipairs(widgets) do
        widget.highlight_text_selection = true
        widget.dialog = popup
    end
    local range = popup.dimen
    popup.ges_events = popup.ges_events or {}
    popup.ges_events.SheetHold = { GestureRange:new{ ges = "hold", range = range } }
    popup.ges_events.SheetHoldPan = { GestureRange:new{ ges = "hold_pan", range = range, rate = Screen.low_pan_rate and 5.0 or 30.0 } }
    popup.ges_events.SheetHoldRelease = { GestureRange:new{ ges = "hold_release", range = range } }
    local active, link

    popup.onSheetHold = function(this, _, ges)
        active, link = nil, nil
        -- A long sheet scrolls: what is scrolled out of sight cannot be touched
        local view = this.cropping_widget and this.cropping_widget.dimen
        for _, widget in ipairs(widgets) do
            if inside(ges.pos, widget.dimen) and (not widget._xray_scrolled or inside(ges.pos, view)) then
                active = widget
                break
            end
        end
        if active then
            link = link_at(active, ges.pos)
            active:onHoldStartText(nil, ges)
        end
        return true
    end
    popup.onSheetHoldPan = function(_, _, ges)
        if active then active:onHoldPanText(nil, moved(active, ges)) end
        return true
    end
    popup.onSheetHoldRelease = function(this, _, ges)
        local widget, target = active, link
        active, link = nil, nil
        if not widget then return true end
        local selected
        widget:onHoldReleaseText(function(text) selected = text end, moved(widget, ges))
        local function done()
            if not widget._xray_gone and widget.clearHighlight and widget:clearHighlight() then widget:redrawHighlight() end
        end
        selected = M.cleanSheetSelection(selected)
        if selected == "" then
            done()
        else
            plugin:showSheetSelectionMenu(this, entity, selected, target, widget, done)
        end
        return true
    end
    -- After a change the widgets of before are gone
    popup.forgetSheetWidgets = function()
        for _, widget in ipairs(widgets) do widget._xray_gone = true end
    end
end

-- Draw the sheet again at the same place
function M:refreshSheetPopup(popup)
    local scroll = popup.cropping_widget
    local offset = scroll and scroll.getScrolledOffset and scroll:getScrolledOffset()
    if popup.forgetSheetWidgets then popup.forgetSheetWidgets() end
    if popup[1] and popup[1].handleEvent then popup[1]:handleEvent(Event:new("CloseWidget")) end -- frees the drawn text
    popup.cropping_widget = nil
    popup:_rebuild()
    scroll = popup.cropping_widget
    if offset and scroll and scroll.setScrolledOffset then scroll:setScrolledOffset(offset) end
    UIManager:setDirty(popup, "ui")
end

-- ── the menu ─────────────────────────────────────────────────────────────────

local function plain_find(text, words)
    return text ~= nil and tostring(text):gsub("%s", " "):lower():find(tostring(words):lower(), 1, true) ~= nil
end

function M:showSheetSelectionMenu(popup, entity, selected, target, widget, on_done)
    local dialog
    local rows = {}
    local function row(label, callback)
        return { text = label, callback = function()
            UIManager:close(dialog)
            on_done()
            callback()
        end }
    end
    -- One word of a link stands for the whole link, unless more than the link is selected
    if target and not plain_find(target.text, selected) then target = nil end
    local words = target and target.text or selected
    local known, known_kind
    if target then known, known_kind = self:findSheetTarget(target.name, target.kind)
    else known, known_kind = self:findSheetTarget(selected, nil, true) end
    if known then
        local name = shown_name(self, known)
        if utils.nameKey(name) ~= utils.nameKey(entity.name) then
            table.insert(rows, { row(t(self, "sheet_open_entry", "Open: %s"):format(name), function()
                self:openLinkedSheetTarget({ name = name, kind = known_kind }, popup.list_opts)
            end) })
        end
    end
    if widget._xray_linkable then
        table.insert(rows, { row(target and t(self, "sheet_wrong_link", "Wrong link: choose another…")
            or t(self, "sheet_make_link", "Link to a person or place…"), function()
            self:showSheetLinkPicker(popup, entity, words, target)
        end) })
    end
    if (not known or target) and self.fetchSingleWord then
        table.insert(rows, { row(t(self, "sheet_add_entry", "Add to X-Ray (AI)"), function()
            self:fetchSingleWord(selected, nil, nil, { passage = widget._xray_text or widget.text, sheet = entity.name })
        end) })
    end
    local function look_up(module, event)
        if not (self.ui and self.ui[module]) then return nil end
        return function()
            popup.modal = false -- else the answer would open behind the sheet
            self.ui:handleEvent(Event:new(event, selected, false))
        end
    end
    local lookups = {}
    local dictionary, wikipedia = look_up("dictionary", "LookupWord"), look_up("wikipedia", "LookupWikipedia")
    if dictionary then table.insert(lookups, row(t(self, "sheet_dictionary", "Dictionary"), dictionary)) end
    if wikipedia then table.insert(lookups, row("Wikipedia", wikipedia)) end
    if #lookups > 0 then table.insert(rows, lookups) end
    table.insert(rows, { row(t(self, "close", "Close"), function() end) })
    local title = "« " .. words .. " »"
    if target then title = title .. "\n→ " .. target.name end
    dialog = require("ui/widget/buttondialog"):new{ modal = true, title = title, buttons = rows, tap_close_callback = on_done }
    UIManager:show(dialog)
end

-- Whom do these words stand for on this sheet?
function M:showSheetLinkPicker(popup, entity, words, target)
    local entries, menu = {}, nil
    for _, list in ipairs(LISTS) do
        for _, entry in ipairs(self:mergeEntriesList(self[list[1]] or {}, "")) do
            if utils.nameKey(entry.name) ~= utils.nameKey(entity.name)
                and (not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(entry.item)) then
                entry.kind = list[2]
                table.insert(entries, entry)
            end
        end
    end
    table.sort(entries, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.kind < b.kind
    end)
    local query = words
    if #self.filterMergeEntries(entries, query) == 0 then query = "" end

    local function choose(chosen)
        if menu then UIManager:close(menu) end
        self.sheet_link_menu = nil
        if not self:saveSheetLinkFix(entity, words, chosen) then return end
        self:refreshSheetPopup(popup)
    end
    local refresh
    local function rows()
        local out = { {
            text = "⌕  " .. (query ~= "" and t(self, "merge_search_for", "Search: %s"):format(query) or t(self, "merge_search", "Search a name…")),
            bold = true,
            callback = function()
                local dialog
                local function search(value)
                    UIManager:close(dialog)
                    query = value
                    refresh()
                end
                dialog = require("ui/widget/inputdialog"):new{ modal = true,
                    title = t(self, "merge_search", "Search a name…"),
                    input = query,
                    buttons = { {
                        { text = t(self, "merge_show_all", "Show all"), callback = function() search("") end },
                        { text = t(self, "search", "Search"), is_enter_default = true, callback = function()
                            search((dialog:getInputText() or ""):match("^%s*(.-)%s*$"))
                        end },
                    } },
                }
                UIManager:show(dialog)
                dialog:onShowKeyboard()
            end,
        } }
        if target then
            table.insert(out, { text = t(self, "sheet_no_link", "No link here"), callback = function() choose(nil) end })
        end
        for _, entry in ipairs(self.filterMergeEntries(entries, query)) do
            local current = target and target.name == entry.name and target.kind == entry.kind
            table.insert(out, {
                text = (current and "✓  " or "") .. entry.name .. (entry.hint and (" — " .. entry.hint) or ""),
                callback = function() choose({ name = entry.item.name, kind = entry.kind }) end,
            })
        end
        return out
    end
    refresh = function() if menu then menu:switchItemTable(nil, rows(), 1) end end
    menu = self:newMenu("sheet_link_menu", { modal = true,
        title = t(self, "sheet_link_title", "Who or what is “%s”?"):format(words),
        item_table = rows(),
    })
    self.sheet_link_menu = menu
    UIManager:show(menu)
end

return M
