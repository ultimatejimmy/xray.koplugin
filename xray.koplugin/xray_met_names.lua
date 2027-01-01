--[[
    xray_met_names.lua
    Other names a sheet may show: those the story has used, at the reader's page or before.

    The AI knows some names from history ("the Great", a number, a later title): they tell what
    becomes of somebody. So a name waits until it is found
    - by the search that underlines names, at a page already read;
    - in the text read so far, whatever its capitals;
    - in the chapters of an earlier volume. Not in the lives of real people some books print after
      the story: the text kept of a volume (xray_fix_ai.lua) leaves these out.
    Only what is shown is concerned. The texts are read a moment after a sheet needed them, once a
    chapter at most; what the earlier volumes say is written down, and never looked up again.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local utils = require(plugin_path .. "xray_utils")

local M = {}

-- One form for a name and for a text: small letters, straight apostrophes, plain single spaces
local function plain(text)
    text = utils.foldApostrophes(tostring(text or "")):gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\194\173", "")
    return (utils:utf8Lower(text):gsub("%s+", " "))
end
local function key_of(name) return (plain(name):gsub("^ ", ""):gsub("[ %.,;:]+$", "")) end
M.nameAsSaid = key_of

-- Where `key` begins in `text`, or false. Whole words only. A byte of 128 and more is a part of a letter, or of a quotation mark (226, 194)
local function has(text, key)
    local from = 1
    while key ~= "" do
        local first, last = text:find(key, from, true)
        if not first then return false end
        local before, after = text:sub(first - 1, first - 1), text:sub(last + 1, last + 1)
        local opened = first == 1 or not before:find("[%w\128-\255]") or text:sub(math.max(1, first - 3), first - 1):find("\226\128.$") or text:sub(first - 2, first - 1) == "\194\171"
        local closed = after == "" or not after:find("[%w\128-\255]") or after == "\226" or after == "\194"
        -- Scripts written without spaces have no such edges
        local lead = key:byte(1)
        if opened and closed or lead == 0xE0 or lead >= 0xE3 and lead <= 0xED then return first end
        from = first + 1
    end
    return false
end
M.saysName = function(text, name) return has(plain(text), key_of(name)) ~= false end

-- Chapters as one text, and what tells the place of a letter in it: a number, the chapter and the share of it
-- that is read (4.25). cut: the share of the last chapter that was given.
local function joined(chapters, cut)
    local texts, starts, size = {}, {}, 0
    for i, one in ipairs(chapters) do
        texts[i] = plain(one.text) .. "\n"
        starts[i], size = size, size + #texts[i]
    end
    return table.concat(texts), function(position)
        for i = #starts, 1, -1 do
            if position > starts[i] then
                local share = (position - starts[i]) / #texts[i] * (i == #starts and cut or 1)
                return (tonumber(chapters[i].chapter_index) or 0) + math.min(0.999, math.floor(share * 1000) / 1000)
            end
        end
    end
end

-- ── What was found ──────────────────────────────────────────────────────────

local function names_file(slug) return require("datastorage"):getSettingsDir() .. "/xray/text/" .. slug .. "_names.lua" end

local function save(slug, volumes)
    local path = names_file(slug)
    pcall(function() require("util").makePath(path:match("^(.*)/")) end)
    local file = io.open(path .. ".tmp", "w")
    if not file then return end
    file:write("return {\n")
    for index, names in utils.sortedPairs(volumes) do
        file:write(("[%s] = {\n"):format(tostring(index)))
        for name, answer in utils.sortedPairs(names) do file:write(("[%q] = %s,\n"):format(name, tostring(answer))) end
        file:write("},\n")
    end
    file:write("}\n")
    file:close()
    os.remove(path)
    os.rename(path .. ".tmp", path)
end

-- { path, slug, index, volumes = { [number] = { [name] = its first place, or false } }, here = { [name] = true }, page, chapter }
local function known(self)
    local path = self.ui and self.ui.document and self.ui.document.file
    if not path then return nil end
    if not self._names_said or self._names_said.path ~= path then
        local ok, ctx = pcall(function() return self:getSeriesGraphContext() end)
        ctx = ok and ctx or {}
        local kept = ctx.slug and utils.loadLuaTableFile and utils.loadLuaTableFile(names_file(ctx.slug))
        self._names_said = { path = path, slug = ctx.slug, index = tonumber(ctx.book_index), volumes = type(kept) == "table" and kept or {}, here = {} }
    end
    return self._names_said
end

-- Where the search first found each name in this book: { [name] = match }. Nil when nothing was searched.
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

-- ── Reading ─────────────────────────────────────────────────────────────────

-- Looks the names up: one earlier volume, then the next, then the pages read in this one. done() in any case.
function M:learnNames(wanted, done)
    local all = known(self)
    if not all or self._learning_names then return done and done() end
    self._learning_names = true
    for _, person in ipairs(self.characters or {}) do
        for _, name in ipairs(type(person.aliases) == "table" and person.aliases or {}) do wanted[key_of(name)] = true end
    end
    all.asked = wanted
    local books, changed, started, spent = self.earlierVolumes and self:earlierVolumes() or {}, false, 0, 0
    local function timed(work)
        started = os.clock()
        local ok, why = pcall(work)
        spent = math.max(spent, os.clock() - started)
        if not ok and self.log then self:log("XRayPlugin: names not looked up: " .. tostring(why)) end
    end
    local function here()
        timed(function()
            local page = tonumber(self:getSpoilerPage())
            local chapter = tonumber(self:getCurrentChapterIndex(page))
            local place = self.libraryPlace and self:libraryPlace()
            local text, place_of = joined(self:currentBookChapters(), place and place.at)
            all.here = {}
            for name in pairs(wanted) do
                local found = has(text, name)
                if found then all.here[name] = place_of(found) end
            end
            all.page, all.chapter = page, chapter
            all.no_text = not text:find("%S") or nil -- pictures of pages: nothing can be told
            -- For the volumes that follow, if this one is never kept as a text
            if all.index then
                local mine = all.volumes[all.index] or {}
                all.volumes[all.index] = mine
                for name, at in pairs(all.here) do if mine[name] ~= at then mine[name], changed = at, true end end
            end
        end)
        if changed and all.slug then save(all.slug, all.volumes) end
        self._learning_names = nil
        if self.log then self:log(("XRayPlugin: names looked up in the text, at most %.0f ms at once"):format(spent * 1000)) end
        if done then done() end
    end
    local function step(i)
        if self.destroyed then return end
        local book = books[i]
        if not book then return here() end
        timed(function()
            local index = tonumber(book.index)
            local names, missing = all.volumes[index] or {}, {}
            -- true: found by an older version, which did not note the place
            for name in pairs(wanted) do if names[name] == nil or names[name] == true then missing[#missing + 1] = name end end
            local chapters = #missing > 0 and self:storedVolumeChapters(all.slug, book)
            if not chapters then return end
            local text, place_of = joined(chapters)
            for _, name in ipairs(missing) do
                local found = has(text, name)
                names[name] = found and place_of(found)
            end
            all.volumes[index], changed = names, true
        end)
        UIManager:scheduleIn(0.1, function() step(i + 1) end)
    end
    step(1)
end

-- For the website, which has no text: the first place of every name of the people of the library, written in it.
-- Read again at a new chapter only. done() in any case.
function M:keepNamesMet(done)
    local all = known(self)
    local Library = require(plugin_path .. "xray_library")
    local page = tonumber(self.getSpoilerPage and self:getSpoilerPage())
    local chapter = page and self.getCurrentChapterIndex and tonumber(self:getCurrentChapterIndex(page))
    if not all or not all.index or not chapter or not self.currentBookChapters or not self.storedVolumeChapters then return done() end
    local wanted, fresh = {}, all.chapter ~= chapter
    for _, row in ipairs(Library.personNames(all.path)) do
        local key = key_of(row.text)
        wanted[key] = true
        if not (all.asked and all.asked[key]) then fresh = true end
    end
    local function write()
        -- Without a text nothing was looked up: nothing to say
        if all.chapter and not all.no_text then
            local ok, why = pcall(Library.keepNamesMet, all.path, all.volumes, all.index, key_of)
            if not ok and self.log then self:log("XRayPlugin: names met not kept: " .. tostring(why)) end
        end
        done()
    end
    if fresh then self:learnNames(wanted, write) else write() end
end

-- ── Showing ─────────────────────────────────────────────────────────────────

--[[
    The names of `list` the reader may see for this person. own: names the reader wrote, always shown.
    A book whose text cannot be read shows them all.
]]
function M:namesMet(entity, list, own)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local here = tonumber(self.getSpoilerPage and self:getSpoilerPage())
    local all = known(self)
    if settings.spoiler_setting == "full_book" or not here or not all or all.no_text then return list end
    local first = firstMatches(self) or {}
    local typed = {}
    for _, names in ipairs({ own or {}, type(entity.name_backup) == "table" and entity.name_backup.added or {} }) do
        for _, name in ipairs(names) do typed[key_of(name)] = true end
    end
    local pageOf = self.livePagesOfMatches and self:livePagesOfMatches() or function(match) return tonumber(match.page) end
    local function met(key)
        if typed[key] then return true end
        local page = first[key] and pageOf(first[key])
        if page and page <= here then return true end
        if all.here[key] and here >= (all.page or 0) then return true end
        for index, names in pairs(all.volumes) do
            if names[key] and all.index and index < all.index then return true end
        end
        return false
    end
    local out, wanted = {}, {}
    for _, name in ipairs(list) do
        if type(name) == "string" then
            local key = key_of(name)
            if met(key) then out[#out + 1] = name else wanted[key] = true end
        end
    end
    if next(wanted) and self.currentBookChapters and self.storedVolumeChapters and not self._learning_names then
        local chapter = self.getCurrentChapterIndex and tonumber(self:getCurrentChapterIndex(here))
        local fresh = all.chapter == nil or chapter ~= all.chapter
        -- A name of a scan made since the texts were read
        for name in pairs(wanted) do if all.asked and not all.asked[name] then fresh = true end end
        if fresh then
            UIManager:scheduleIn(1, function() if not self.destroyed then self:learnNames(wanted) end end)
        end
    end
    return out
end

return M
