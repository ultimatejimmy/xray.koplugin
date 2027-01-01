--[[
    xray_shown.lua
    The entry a sheet shows, asked from the library through xray_reader.lua at the reader's place.
    The full sheet and the small window both show what this gives. See docs/plan-screens.md, step 3.

    Nil means "the old way": a book without a library, or an entry that could not be saved yet.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Library = require(plugin_path .. "xray_library")
local Reader = require(plugin_path .. "xray_reader")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")

local M = {}

-- What an entry holds to work out what may be shown here: done already in what the library answers
local WORKED_OUT = { "states", "history", "user_edits", "rich_from", "rich_visible_from", "pending_rich", "alias_visible_from",
    "alias_hidden_from", "name_history", "biography", "definition", "birth", "death", "political_opinions", "opinions_politiques", "sex", "gender" }
local DETAILS = { "occupation", "gender", "sex", "physical_traits", "mental_traits", "opinions", "decisive_actions", "age", "first_mention",
    "birth_date", "birth_place", "death_date", "death_place" }

-- Where the reader is, as the library counts it: { chapter, at, whole }
function M:libraryPlace()
    local page = tonumber(self:getSpoilerPage())
    local chapter = page and tonumber(self:getCurrentChapterIndex(page))
    local first, last
    if chapter then first, last = self:getChapterPageBounds(chapter) end
    if not first or not last then return nil end
    -- The end of the page: what begins on it may be shown, as isPositionGateUnlocked() does
    local at = last > first and (page + 0.49 - first) / (last - first) or 1
    local settings = self.ai_helper and self.ai_helper.settings
    return { chapter = chapter, at = math.max(0, math.min(1, at)), whole = settings and settings.spoiler_setting == "full_book" or nil }
end

local LISTS = { "characters", "locations", "terms", "historical_figures" }
local function list_of(self, entity)
    for _, name in ipairs(LISTS) do
        for _, one in ipairs(self[name] or {}) do if one == entity then return name end end
    end
end

-- The sections of the volumes before, as they are kept in a description
local function described(sheet, own)
    local parts, seen = { own }, {}
    for _, one in ipairs(sheet.earlier) do
        if one.same_series and one.number and not seen[one.number] then
            seen[one.number] = true
            parts[#parts + 1] = SeriesManager.labelPriorText(one.text, one.number)
        end
    end
    return #parts > 0 and SeriesManager.reorderSeriesDescription(table.concat(parts, "\n\n")) or nil
end

-- What a scan knows from the end of this chapter, when the pages read already say it: see xray_told.lua
local function toldAlready(self, sheet)
    local page = tonumber(self:getSpoilerPage())
    local first = page and self:getChapterPageBounds(tonumber(self:getCurrentChapterIndex(page)))
    if not first then return end
    local kept = self._read_of_chapter
    if not kept or kept.page ~= page or kept.first ~= first then
        local analyzer = require(plugin_path .. "xray_chapteranalyzer")
        local text = analyzer:getTextFromPageRange(self.ui, first, page + 1, 400000)
        kept = { page = page, first = first, index = require(plugin_path .. "xray_evidence").index(text or "") }
        self._read_of_chapter = kept
    end
    local person = { name = sheet.name, aliases = sheet.aliases }
    for _, field in ipairs({ "birth_date", "birth_place", "first_mention" }) do person[field] = sheet.soon[field] or sheet.details[field] end
    for field in pairs(require(plugin_path .. "xray_told").where(kept.index, person)) do
        sheet.details[field] = sheet.details[field] or sheet.soon[field]
    end
end

--[[
    A copy of `entity` with what the library says of it here, false when the reader has not met them,
    nil when the library cannot say. What only the program uses (ids, links) stays as it is.
]]
function M:shownFromLibrary(entity)
    local path = self.ui and self.ui.document and self.ui.document.file
    if type(entity) ~= "table" or not path or Library.open_path ~= path then return nil end
    local list = entity.source == "series_graph" and "characters" or entity.entity_id and list_of(self, entity)
    if not list then return nil end
    local started = os.clock()
    -- A change is written a moment later: now, if it is about this entry
    if not Library.isWritten(path, entity) then
        if self.cache_manager and self.cache_manager.flushAsyncSaves then self.cache_manager:flushAsyncSaves() end
        if not Library.isWritten(path, entity) then return nil end
    end
    local place = self:libraryPlace()
    if not place then return nil end
    local sheet, why = Reader.sheet(path, place, entity.entity_id or { person = entity.graph_id or entity.id })
    if not sheet then
        if why == "not met" then return false end
        return nil
    end
    if list == "characters" and sheet.kind and sheet.kind ~= "person" then return nil end

    if sheet.soon then
        local ok, problem = pcall(toldAlready, self, sheet)
        if not ok and self.log then self:log("XRayPlugin: the pages read were not searched: " .. tostring(problem)) end
    end

    local shown = {}
    for key, value in pairs(entity) do shown[key] = value end
    for _, field in ipairs(WORKED_OUT) do shown[field] = nil end
    for _, field in ipairs(DETAILS) do shown[field] = sheet.details[field] end
    -- A figure of history opened from their own list: the world's words before those of the story
    local own = list == "historical_figures" and sheet.public or {}
    shown.name, shown.role, shown.status = sheet.name, own.role or sheet.role, own.status or sheet.status or "alive"
    shown.description, shown.quotes, shown.events = described(sheet, own.text or sheet.text), sheet.quotes, sheet.events
    if list == "locations" or list == "terms" then shown.role, shown.status = nil, nil end
    shown.category = sheet.details.category or shown.category
    if list == "terms" then shown.definition = shown.description end
    if list == "historical_figures" then shown.biography = shown.description end
    shown.birth_estimated, shown.birth_verified = sheet.birth_estimated, sheet.birth_verified
    shown.aliases = {}
    for _, names in ipairs({ sheet.aliases, sheet.hidden }) do for _, name in ipairs(names) do table.insert(shown.aliases, name) end end
    shown.entity_id, shown.own_names = sheet.id, sheet.own_names
    shown.from_library = true
    if self.log then self:log(("XRayPlugin: the library answered for a sheet in %.0f ms"):format((os.clock() - started) * 1000)) end
    return shown
end

return M
