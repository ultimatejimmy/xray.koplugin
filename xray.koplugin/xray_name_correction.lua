-- "This name means something else": the answer of the AI is shown first, and nothing is written
-- until the reader accepts it. The name can stand for a person, a place or a term.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local utils = require(plugin_path .. "xray_utils")
local PersonLookup = require(plugin_path .. "xray_person_lookup")

local M = {}

local LISTS = { location = "locations", term = "terms" }
local KINDS = { location = "location", place = "location", term = "term", concept = "term", object = "term", event = "term" }

local function t(self, key, fallback)
    local value = self.loc and self.loc.t and self.loc:t(key)
    return value and value ~= "" and value ~= key and value or fallback
end

local function text_of(value)
    if type(value) ~= "string" then return nil end
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    return value ~= "" and value or nil
end

local function tell(text)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = 6 })
end

local function has_alias(item, key)
    for _, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do
        if type(alias) == "string" and utils.nameKey(alias) == key then return true end
    end
    return false
end

function M:findNamedThing(kind, name)
    local key, by_alias = utils.nameKey(name), nil
    for _, item in ipairs(self[LISTS[kind]] or {}) do
        if utils.nameKey(item.name) == key then return item end
        if not by_alias and has_alias(item, key) then by_alias = item end
    end
    return by_alias
end

-- Places and terms the passage names, so that the answer reuses their names
function M:knownThingsForLookup(passage)
    local folded, lines = utils:utf8Lower(utils.foldApostrophes(tostring(passage or ""))), {}
    for _, kind in ipairs({ "location", "term" }) do
        for _, item in ipairs(self[LISTS[kind]] or {}) do
            local name = type(item.name) == "string" and utils:utf8Lower(utils.foldApostrophes(item.name)) or ""
            if #lines < 30 and #name >= 4 and folded:find(name, 1, true)
                and (not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(item)) then
                table.insert(lines, "- " .. item.name .. " (" .. kind .. ")")
            end
        end
    end
    return table.concat(lines, "\n")
end

-- Reads the answer. Returns the kind and the entry that already holds it, or nil and a message.
function M:readNameCorrection(result, selected, rejected_names)
    local failed = t(self, "mention_correction_failed", "The passage could not be reassigned.")
    local item = type(result) == "table" and result.item
    if type(item) ~= "table" or not text_of(item.name) then return nil, failed end
    item.name = text_of(item.name)
    local same = result.same_person == true or result.same_person == "true"
    for _, name in ipairs(rejected_names or {}) do
        if utils.nameKey(name) == utils.nameKey(item.name) then same = true end
    end
    local kind = KINDS[tostring(result.type or item.type or ""):lower()] or "character"
    if same then return nil, t(self, "mention_correction_same", "This passage still points to the same entry.") end
    if kind ~= "character" then return kind, self:findNamedThing(kind, item.name) end
    local known = self:findLookedUpPerson(item, selected, rejected_names)
    self._same_person_entries = nil
    return kind, known
end

function M:reviewNameCorrection(result, selected, rejected_names, page, opts)
    local kind, known = self:readNameCorrection(result, selected, rejected_names)
    if not kind then
        tell(known)
        return
    end
    local item = result.item
    local kinds = {
        character = t(self, "correction_person", "person"),
        location = t(self, "correction_place", "place"),
        term = t(self, "correction_term", "term"),
    }
    local lines = {
        "« " .. tostring(selected) .. " »",
        "→ " .. (known and known.name or item.name),
        kinds[kind] .. ", " .. (known and t(self, "correction_known", "already in X-Ray") or t(self, "correction_new", "new entry")),
    }
    local text = not known and text_of(item.description or item.definition)
    if text then
        text = PersonLookup.takeLifeDates(text, PersonLookup.storyYear(self))
        table.insert(lines, "\n" .. text)
    end
    local dialog
    dialog = require("ui/widget/buttondialog"):new{
        modal = true,
        title = table.concat(lines, "\n"),
        buttons = {{
            { text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(dialog) end },
            {
                text = t(self, "correction_accept", "Accept"),
                is_enter_default = true,
                callback = function()
                    UIManager:close(dialog)
                    self:acceptNameCorrection(result, kind, selected, rejected_names, page, opts)
                end,
            },
        }},
    }
    UIManager:show(dialog)
end

function M:acceptNameCorrection(result, kind, selected, rejected_names, page, opts)
    if self.destroyed or not self.ui or not self.ui.document then return end
    opts.page = page
    opts.accepted = true
    self:breakWrongMentionLink(selected, rejected_names, opts)
    if kind == "character" then
        self:_applyMentionCorrection(result, selected, rejected_names, page, opts)
    else
        self:applyThingCorrection(result.item, kind, selected, rejected_names, page, opts)
    end
end

-- The name stands for a place or a term
function M:applyThingCorrection(item, kind, selected, rejected_names, page, opts)
    local list_name = LISTS[kind]
    self[list_name] = self[list_name] or {}
    local text = text_of(item.definition) or text_of(item.description)
    local field = kind == "term" and "definition" or "description"
    local here = self._buildGateForPage and self:_buildGateForPage(page) or { chapter_index = 1, page_hint = page, chapter_pct = 0 }
    here.book_index = tonumber(self.book_data and (self.book_data.series_index or self.book_data.book_index))

    local entry = self:findNamedThing(kind, item.name)
    if not entry then
        entry = { name = item.name, aliases = {}, visible_from = here }
        if kind == "term" then entry.category = text_of(item.category) end
        table.insert(self[list_name], entry)
    elseif entry.visible_from and self.isPositionGateUnlocked and not self:isPositionGateUnlocked(entry.visible_from) then
        entry.visible_from = here
    end
    if not text_of(entry[field]) then entry[field] = text end
    entry.aliases = type(entry.aliases) == "table" and entry.aliases or {}
    local key = utils.nameKey(selected)
    if key ~= "" and key ~= utils.nameKey(entry.name) and not has_alias(entry, key) then
        table.insert(entry.aliases, selected)
    end
    entry._norm_name, entry._norm_aliases = nil, nil
    self._visibility_cache = nil

    self.book_data = self.book_data or {}
    self.book_data[list_name] = self[list_name]
    self.book_data.mention_bindings = self.book_data.mention_bindings or {}
    table.insert(self.book_data.mention_bindings, {
        text = selected, page = page, start_xp = opts.start_xp, end_xp = opts.end_xp,
        chosen = entry.name, category = kind, rejected = rejected_names,
    })
    if self._retargetEntityMentionOnPage then
        pcall(function() self:_retargetEntityMentionOnPage(selected, entry.name, page, opts, kind) end)
    end
    if self.addEntityToUnderlines then pcall(function() self:addEntityToUnderlines(entry, kind) end) end
    local doc_file = self.ui.document.file
    if doc_file then
        if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
        self.cache_manager:asyncSaveCache(doc_file, self.book_data)
    end
    if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
    if self.lookup_manager then self.lookup_manager:showResult(entry, kind, opts) end
end

return M
