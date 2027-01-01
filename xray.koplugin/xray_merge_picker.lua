--[[
    xray_merge_picker.lua
    Merging by hand: a searchable list where any number of entries are ticked, then the
    reader says which one to keep.
]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local TextDialog = require(plugin_path .. "xray_text_dialog")

local M = {}

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

-- Search and order ignore case and accents: "elodie" finds "Élodie".
local PLAIN = {
    ["à"] = "a", ["á"] = "a", ["â"] = "a", ["ä"] = "a", ["ã"] = "a", ["å"] = "a", ["ç"] = "c", ["è"] = "e", ["é"] = "e",
    ["ê"] = "e", ["ë"] = "e", ["ì"] = "i", ["í"] = "i", ["î"] = "i", ["ï"] = "i", ["ñ"] = "n", ["ò"] = "o", ["ó"] = "o",
    ["ô"] = "o", ["ö"] = "o", ["õ"] = "o", ["ø"] = "o", ["ù"] = "u", ["ú"] = "u", ["û"] = "u", ["ü"] = "u", ["ý"] = "y",
    ["ÿ"] = "y", ["œ"] = "oe", ["æ"] = "ae", ["ß"] = "ss",
}
local function plain(text)
    return (utils:utf8Lower(utils.foldApostrophes(tostring(text or ""))):gsub("[\195-\197][\128-\191]", PLAIN))
end

local function name_of(self, item)
    return (self.getDisplayName and self:getDisplayName(item)) or item.name or "?"
end

-- Entries whose name, other names or role hold every word of the search.
function M.filterMergeEntries(entries, query)
    local words = {}
    for word in plain(query):gmatch("%S+") do table.insert(words, word) end
    if #words == 0 then return entries end
    local out = {}
    for _, entry in ipairs(entries) do
        local all = true
        for _, word in ipairs(words) do all = all and entry.search:find(word, 1, true) ~= nil end
        if all then table.insert(out, entry) end
    end
    return out
end

function M:mergeEntriesList(list, list_name)
    local entries = {}
    for _, item in ipairs(self:duplicateScanList(list, list_name)) do
        local name = name_of(self, item)
        local parts = { name, item.name, item.role, item.occupation, item.category }
        for _, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do table.insert(parts, alias) end
        local words = {}
        for _, part in pairs(parts) do if type(part) == "string" then table.insert(words, plain(part)) end end
        local hint = item.role or item.category
        table.insert(entries, { item = item, name = name, hint = type(hint) == "string" and hint ~= "" and hint or nil,
            search = table.concat(words, " "), order = plain(name) })
    end
    table.sort(entries, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.name < b.name
    end)
    return entries
end

function M:showMergePicker(list, list_name)
    local entries = self:mergeEntriesList(list, list_name)
    local state = { ticked = {}, order = {}, query = "" }
    local menu

    local function tick(item)
        if state.ticked[item] then
            state.ticked[item] = nil
            for i = #state.order, 1, -1 do if state.order[i] == item then table.remove(state.order, i) end end
        else
            state.ticked[item] = true
            table.insert(state.order, item)
        end
    end

    local refresh
    local function rows()
        local out = {}
        table.insert(out, {
            text = "⌕  " .. (state.query ~= "" and t(self, "merge_search_for", "Search: %s"):format(state.query) or t(self, "merge_search", "Search a name…")),
            bold = true,
            callback = function()
                local dialog
                dialog = require("ui/widget/inputdialog"):new{ modal = true,
                    title = t(self, "merge_search", "Search a name…"),
                    input = state.query,
                    buttons = { {
                        { text = t(self, "merge_show_all", "Show all"), callback = function()
                            UIManager:close(dialog)
                            state.query = ""
                            refresh(1)
                        end },
                        { text = t(self, "search", "Search"), is_enter_default = true, callback = function()
                            state.query = (dialog:getInputText() or ""):match("^%s*(.-)%s*$")
                            UIManager:close(dialog)
                            refresh(1)
                        end },
                    } },
                }
                UIManager:show(dialog)
                dialog:onShowKeyboard()
            end,
        })
        table.insert(out, {
            text = "▶  " .. (#state.order < 2 and t(self, "merge_tick_two", "Tick the entries that are the same one")
                or t(self, "merge_ticked", "Merge the %d ticked entries…"):format(#state.order)),
            bold = #state.order >= 2,
            callback = function()
                if #state.order < 2 then return end
                self:showMergeKeep(list, list_name, state.order, function()
                    if menu then UIManager:close(menu) end
                    self.merge_picker_menu = nil
                end)
            end,
        })
        local function row(entry)
            table.insert(out, {
                text = (state.ticked[entry.item] and "☑  " or "☐  ") .. entry.name .. (entry.hint and (" — " .. entry.hint) or ""),
                callback = function()
                    tick(entry.item)
                    refresh()
                end,
            })
        end
        -- What is ticked stays in sight whatever is searched next.
        for _, item in ipairs(state.order) do
            for _, entry in ipairs(entries) do if entry.item == item then row(entry) end end
        end
        for _, entry in ipairs(M.filterMergeEntries(entries, state.query)) do
            if not state.ticked[entry.item] then row(entry) end
        end
        return out
    end
    refresh = function(to_row)
        if not menu then return end
        -- -1 keeps the page the reader is on.
        menu:switchItemTable(nil, rows(), to_row or -1)
    end

    menu = self:newMenu("merge_picker_menu", { modal = true,
        title = t(self, "merge_pick_title", "Merge by hand"),
        item_table = rows(),
    })
    self.merge_picker_menu = menu
    UIManager:show(menu)
end

local OBSTACLES = {
    number = { "merge_warn_number", "their numbers differ (like Edric III and Edric IV)" },
    gender = { "merge_warn_gender", "one is a man, the other a woman" },
    birth = { "merge_warn_birth", "their birth dates differ" },
    relatives = { "merge_warn_relatives", "they are recorded as relatives of each other" },
    verified = { "merge_warn_verified", "verified facts say they are two people" },
}

-- Which of the ticked entries to keep, with what tells them apart.
function M:showMergeKeep(list, list_name, chosen, on_merged)
    local dialog
    local buttons, lines = {}, {}
    for _, item in ipairs(chosen) do
        table.insert(lines, self:duplicateDetails(item))
        table.insert(buttons, { { text = name_of(self, item), align = "left", callback = function()
            UIManager:close(dialog)
            self:confirmHandMerge(list, list_name, item, chosen, on_merged)
        end } })
    end
    table.insert(buttons, { { text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(dialog) end } })
    dialog = TextDialog.show{
        title = t(self, "merge_keep_which", "Which one do you want to keep? The others become its other names."),
        text = table.concat(lines, "\n\n"), buttons = buttons,
    }
end

function M:confirmHandMerge(list, list_name, keep, chosen, on_merged)
    local others, warnings = {}, {}
    for _, item in ipairs(chosen) do
        if item ~= keep then
            table.insert(others, item)
            local against = self:duplicateObstacle(keep, item)
            if against then
                table.insert(warnings, "⚠ " .. name_of(self, item) .. ": " .. t(self, OBSTACLES[against][1], OBSTACLES[against][2]))
            end
        end
    end
    local function merge()
        self:mergeWithText(list, list_name, keep, others, function(count, kept)
            if count == 0 then
                UIManager:show(InfoMessage:new{ text = t(self, "merge_failed", "Merge failed."), timeout = 3 })
                return
            end
            self:saveMergedList(list, list_name)
            if on_merged then on_merged() end
            UIManager:show(InfoMessage:new{ text = t(self, "merge_done", "%d entries merged into %s."):format(count, name_of(self, kept)), timeout = 3 })
            if list_name == "characters" then self:showCharacters()
            elseif list_name == "locations" then self:showLocations()
            elseif list_name == "terms" then self:showTerms() end
        end, true)
    end
    if #warnings == 0 then return merge() end
    local dialog
    dialog = ButtonDialog:new{ modal = true,
        title = t(self, "merge_warn_title", "These may be different people:") .. "\n\n" .. table.concat(warnings, "\n")
            .. "\n\n" .. (require(plugin_path .. "xray_library").available()
                and t(self, "merge_warn_undo", "You can undo it later: Maintenance, Merged entries.")
                or t(self, "merge_warn_final", "A merge cannot be undone automatically.")),
        title_align = "left",
        buttons = { {
            { text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(dialog) end },
            { text = t(self, "merge_anyway", "Merge anyway"), callback = function()
                UIManager:close(dialog)
                merge()
            end },
        } },
    }
    UIManager:show(dialog)
end

return M
