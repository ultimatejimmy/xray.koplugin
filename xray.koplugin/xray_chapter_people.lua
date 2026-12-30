-- Who is named in each chapter, for the website's "this chapter" view.
--
-- The AI lists the people of an event, and forgets some who are only mentioned or stand in the
-- scene. The search made for the underlines finds every name in the text, with its page.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

-- name -> id, for people of the snapshot: only those the reader has met. A name goes before an
-- alias, and an alias that two people share leads to nobody. The second function tells who a lone
-- word stands for, when only one person can be called so. `everybody`: all the entries of the
-- book, as somebody not met yet can share a first name too.
local function known_people(people, everybody)
    local names, aliases, lone = {}, {}, {}
    local function claim(word, id)
        if lone[word] == nil then lone[word] = id elseif lone[word] ~= id then lone[word] = false end
    end
    for id, person in pairs(people or {}) do
        for _, name in ipairs({ person.name, unpack(person.aliases or {}) }) do
            for word in utils.nameKey(name):gmatch("%S+") do
                if not utils:isGenericNameWord(word) then claim(word, id) end
            end
        end
        names[utils.nameKey(person.name)] = id
        for _, alias in ipairs(person.aliases or {}) do
            local key = utils.nameKey(alias)
            if aliases[key] == nil then aliases[key] = id elseif aliases[key] ~= id then aliases[key] = false end
        end
    end
    for _, entry in ipairs(everybody or {}) do
        local key = utils.nameKey(entry.name)
        local id = names[key] or aliases[key] or ("not met: " .. key)
        for word in key:gmatch("%S+") do
            if not utils:isGenericNameWord(word) then claim(word, id) end
        end
    end
    return function(name)
        local key = utils.nameKey(name)
        return names[key] or aliases[key] or nil
    end, function(word)
        local id = lone[utils.nameKey(word)]
        return id and people[id] and id or nil
    end
end

local ARTICLES = {}
for word in ("the a an le la les un une el los las il lo der die das ein eine"):gmatch("%S+") do ARTICLES[word] = true end

-- "the lame man" can be said of anybody, whoever has it as an alias.
local function is_description(text)
    local article, rest = text:match("^(%S+)%s+(.+)$")
    return article ~= nil and ARTICLES[article:lower()] == true and not rest:find("%u")
end

-- { [chapter_index] = { "@I1@", ... } } up to the reader's chapter, or nil when the text of the
-- book has not been searched yet.
function M:peopleNamedByChapter(people, ctx)
    local matches = self.entity_xp_matches
    local current = tonumber(ctx and ctx.chapter_index)
    if type(matches) ~= "table" or #matches == 0 or not current or not self.getCurrentChapterIndex then return nil end
    local id_of, id_of_word = known_people(people or {}, self.characters)
    local chapter_of, found = {}, {}
    for _, match in ipairs(matches) do
        local page = tonumber(match.page)
        if page and (match.category == "character" or match.category == "historical_figure") then
            if chapter_of[page] == nil then chapter_of[page] = tonumber(self:getCurrentChapterIndex(page)) or false end
            local chapter = chapter_of[page]
            if chapter and chapter <= current then
                local text, id = tostring(match.matched_text), nil
                if text:find("%s") then
                    id = not is_description(text) and id_of(match.entity_name)
                else
                    id = id_of_word(text) -- a first name several people share says nothing
                end
                if id then
                    found[chapter] = found[chapter] or {}
                    found[chapter][id] = true
                end
            end
        end
    end
    local out = {}
    for chapter, ids in pairs(found) do
        out[chapter] = {}
        for id in utils.sortedPairs(ids) do table.insert(out[chapter], "@" .. tostring(id):gsub("@", "") .. "@") end
    end
    return out
end

-- name -> first page of the reader's chapter that names this person, or nil when the text has not
-- been searched. Asked at each page turn, so it is kept until the search or the chapter changes.
function M:firstPagesInChapter(ctx)
    local matches, chapter = self.entity_xp_matches, tonumber(ctx and ctx.chapter_index)
    if type(matches) ~= "table" or #matches == 0 or not chapter or not self.getChapterPageBounds then return nil end
    local from, to = self:getChapterPageBounds(chapter)
    if not from or not to then return nil end
    local kept = self._first_pages
    if kept and kept.matches == matches and kept.from == from and kept.to == to then return kept.pages end
    local pages = {}
    local function note(name, page)
        local key = utils.nameKey(name)
        if key ~= "" and (not pages[key] or page < pages[key]) then pages[key] = page end
    end
    for _, match in ipairs(matches) do
        local page, text = tonumber(match.page), tostring(match.matched_text)
        if page and page >= from and page <= to and (match.category == "character" or match.category == "historical_figure")
            and text:find("%s") and not is_description(text) then
            note(text, page)
            note(match.entity_name, page)
        end
    end
    -- An event can call somebody by another of their names
    for _, person in ipairs(self.characters or {}) do
        local page = pages[utils.nameKey(person.name)]
        for _, alias in ipairs(page and person.aliases or {}) do note(alias, page) end
    end
    self._first_pages = { matches = matches, from = from, to = to, pages = pages }
    return pages
end

-- Put them on the chapters of the open book. Returns whether the text could be used.
function M:addNamedPeople(sidecar, people, ctx)
    local named = self:peopleNamedByChapter(people, ctx)
    if not named then return false end
    for _, book in ipairs(sidecar and sidecar.books or {}) do
        if tonumber(book.index) == tonumber(ctx.book_index) then
            for _, chapter in ipairs(book.chapters or {}) do chapter.named = named[tonumber(chapter.chapter_index)] end
        end
    end
    return true
end

return M
