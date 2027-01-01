--[[
    xray_met_names.lua
    Other names a sheet may show: those the book has used, at the reader's page or before.

    The AI knows some names from history ("the Great", a number, a later title): they tell what
    becomes of somebody. The search that underlines names in the text knows where each one is, so a
    name it has not found yet waits. Only what is shown is concerned: a name that waits is still
    searched, underlined when its page comes, and then shown.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local function key_of(text) return utils:utf8Lower(utils.nameKey((tostring(text or ""):gsub("[\r\n\t]", " ")))) end

-- Words found in an earlier volume, from the file its own search left. Read once for each book opened.
local function wordsOf(path, into)
    local ok, DocSettings = pcall(require, "docsettings")
    local dir = ok and DocSettings and DocSettings.getSidecarDir and DocSettings:getSidecarDir(path)
    local file = dir and io.open(dir .. "/xray_entity_cache.cache", "r")
    if not file then return end
    local said = {}
    for line in file:lines() do
        local text = line:match("^[^\t]+\t[^\t]*\t([^\t]+)\t")
        if text then said[text] = true end
    end
    file:close()
    for text in pairs(said) do into[key_of(text)] = true end
end

function M:namesOfEarlierVolumes()
    local path = self.ui and self.ui.document and self.ui.document.file
    if not path then return {} end
    if not self._earlier_names or self._earlier_names.path ~= path then
        local words, started = {}, os.clock()
        local Reader = require(plugin_path .. "xray_reader")
        for _, book in ipairs(Reader.booksBefore(path) or {}) do pcall(wordsOf, book, words) end
        self._earlier_names = { path = path, words = words }
        if self.log then self:log(("XRayPlugin: names of the earlier volumes read in %.0f ms"):format((os.clock() - started) * 1000)) end
    end
    return self._earlier_names.words
end

-- Where each name is first found in this book: { [name] = match }. Nil when nothing was searched.
local function firstMatches(self)
    local matches = self.entity_xp_matches
    if type(matches) ~= "table" or #matches == 0 then return nil end
    local kept = self._first_matches
    if not kept or kept.of ~= matches or kept.count ~= #matches then
        local first, by_text = {}, {}
        for _, match in ipairs(matches) do
            local text, page = match.matched_text or "", tonumber(match.page)
            local key = by_text[text]
            if not key then key = key_of(text); by_text[text] = key end
            -- All the pages are of one layout: the order holds after a change of font
            if key ~= "" and (not first[key] or (page and page < (tonumber(first[key].page) or math.huge))) then first[key] = match end
        end
        kept = { of = matches, count = #matches, first = first }
        self._first_matches = kept
    end
    return kept.first
end

-- The search has been done for this book, even if its answer is not read yet
local function wasSearched(self)
    local ok, path = pcall(function() return self._getEntityCachePath and self:_getEntityCachePath() end)
    local file = ok and path and io.open(path, "r")
    if file then file:close() end
    return file ~= nil and file ~= false
end

--[[
    The names of `list` the reader may see for this person. own: names the reader wrote, always shown.
    Without a search of the text (underlines turned off, a format without one) nothing can be told: all of them.
]]
function M:namesMet(entity, list, own)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.spoiler_setting == "full_book" or settings.entity_cat_characters == false then return list end
    local first = firstMatches(self)
    if not first and not wasSearched(self) then return list end
    local here = tonumber(self.getSpoilerPage and self:getSpoilerPage())
    if not here then return list end
    local typed = {}
    for _, names in ipairs({ own or {}, type(entity.name_backup) == "table" and entity.name_backup.added or {} }) do
        for _, name in ipairs(names) do typed[key_of(name)] = true end
    end
    local pageOf = self.livePagesOfMatches and self:livePagesOfMatches() or function(match) return tonumber(match.page) end
    local earlier
    local function met(key)
        if typed[key] then return true end
        local match = first and first[key]
        local page = match and pageOf(match)
        if page and page <= here then return true end
        earlier = earlier or self:namesOfEarlierVolumes()
        if earlier[key] then return true end
        -- Found inside a longer name only: "Anna" in "Anna Reed"
        local inside = " " .. key .. " "
        for text in pairs(earlier) do if (" " .. text .. " "):find(inside, 1, true) then return true end end
        for text, one in pairs(first or {}) do
            if (" " .. text .. " "):find(inside, 1, true) then
                page = pageOf(one)
                if page and page <= here then return true end
            end
        end
        return false
    end
    local out = {}
    for _, name in ipairs(list) do if type(name) == "string" and met(key_of(name)) then out[#out + 1] = name end end
    return out
end

return M
