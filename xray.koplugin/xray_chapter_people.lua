-- Who is named in each chapter, for the website's "this chapter" view.
--
-- The AI lists the people of an event, and forgets some who are only mentioned or stand in the
-- scene. The search made for the underlines finds every name in the text, with its page.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

-- A word the reader does not want underlined names nobody
local function wanted(self, matches)
    return require(plugin_path .. "xray_reader_words").filter(self, matches)
end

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

-- match -> its page in the layout of now, see xray_entityscanner.lua
local function live_pages(self)
    if self.livePagesOfMatches then return self:livePagesOfMatches() end
    return function(match) return tonumber(match.page) end
end

-- { [chapter_index] = { "@I1@", ... } } up to the reader's chapter, or nil when the text of the
-- book has not been searched yet.
function M:peopleNamedByChapter(people, ctx)
    local matches = self.entity_xp_matches
    local current = tonumber(ctx and ctx.chapter_index)
    if type(matches) ~= "table" or #matches == 0 or not current or not self.getCurrentChapterIndex then return nil end
    local id_of, id_of_word = known_people(people or {}, self.characters)
    local chapter_of, found, page_of = {}, {}, live_pages(self)
    for _, match in ipairs(wanted(self, matches)) do
        local page = (match.category == "character" or match.category == "historical_figure") and page_of(match)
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
    local pages, page_of = {}, live_pages(self)
    local function note(name, page)
        local key = utils.nameKey(name)
        if key ~= "" and (not pages[key] or page < pages[key]) then pages[key] = page end
    end
    for _, match in ipairs(wanted(self, matches)) do
        local page, text = tonumber(match.page), tostring(match.matched_text)
        if page and (match.category == "character" or match.category == "historical_figure")
            and text:find("%s") and not is_description(text) then page = page_of(match) else page = nil end
        if page and page >= from and page <= to then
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

-- 1 when the second place of the text comes after the first, -1 before, 0 when unknown or the same
local function xp_order(self)
    local doc = self.ui and self.ui.document
    return function(a, b)
        if not a or not b or not doc or not doc.compareXPointers then return 0 end
        local fine, value = pcall(doc.compareXPointers, doc, a, b)
        return fine and tonumber(value) or 0
    end
end

local LULL = 2 -- pages without the name before it can mean somebody else
local DOMINANT = 3 -- times more often named in full than anybody else with this first name

-- The places of the text where a full name holds `word`, and those where it stands alone. Only the
-- words that were asked about are kept, and few of them: this must not grow with the book.
local WORDS_KEPT = 30
local function full_names(self, word)
    local matches, kept = self.entity_xp_matches, self._full_names
    if not kept or kept.matches ~= matches or kept.count ~= #matches or kept.asked >= WORDS_KEPT then
        kept = { matches = matches, count = #matches, asked = 0, words = {} }
        self._full_names = kept
    end
    local known = kept.words[word]
    if known then return known.full, known.alone end
    known = { full = {}, alone = {} }
    kept.words[word] = known
    kept.asked = kept.asked + 1
    -- The book has thousands of names but few different ones: each is looked at once
    local role = {}
    for _, match in ipairs(matches) do
        if match.category == "character" or match.category == "historical_figure" then
            local text = tostring(match.matched_text)
            local list = role[text]
            if list == nil then
                list = false
                local key = utils.nameKey(text)
                if key == word then
                    list = known.alone
                elseif (" " .. key .. " "):find(" " .. word .. " ", 1, true) and not utils:isGenericNameWord(word)
                    and not is_description(text) then
                    list = known.full
                end
                role[text] = list
            end
            if list then list[#list + 1] = match end
        end
    end
    return known.full, known.alone
end

-- Whom a first name alone stands for when several people bear it, read as a reader does: the last
-- of them who was named in full in this chapter, else the one it nearly always means in the book
-- so far, else nobody. Somebody named once, and not again for pages, was only mentioned in
-- passing. A name that goes on being used from page to page still means the same person.
-- `bearers`: the entries that can be called so here. Returns one of them or nil, whether it was named
-- in this chapter, and how many times each was named in full so far (nil: the text was not searched).
function M:personBehindName(text, page, start_xp, bearers)
    page = tonumber(page)
    if type(self.entity_xp_matches) ~= "table" or not page then return nil end
    local by_name = {}
    for _, entry in ipairs(bearers) do by_name[utils.nameKey(entry.name)] = entry end
    for _, entry in ipairs(bearers) do
        for _, alias in ipairs(type(entry.aliases) == "table" and entry.aliases or {}) do
            local key = utils.nameKey(alias)
            if by_name[key] == nil then by_name[key] = entry elseif by_name[key] ~= entry then by_name[key] = false end
        end
    end
    local order = xp_order(self)
    local chapter, from = self.getCurrentChapterIndex and self:getCurrentChapterIndex(page), 1
    if chapter and self.getChapterPageBounds then from = self:getChapterPageBounds(chapter) or page end
    local nearest, counts, here = nil, {}, {}
    local word = utils.nameKey(text)
    local full_list, alone = full_names(self, word)
    local page_of = live_pages(self)
    for _, match in ipairs(full_list) do
        local full = { page = page_of(match) or math.huge, xp = match.start_xp, name = match.entity_name }
        if full.page < page or (full.page == page and order(full.xp, start_xp) > 0) then
            local entry = by_name[utils.nameKey(full.name)]
            if entry then
                counts[entry] = (counts[entry] or 0) + 1
                if full.page >= from then here[entry] = (here[entry] or 0) + 1 end
                if full.page >= from and (not nearest or full.page > nearest.page
                    or (full.page == nearest.page and order(nearest.xp, full.xp) > 0)) then
                    nearest = { page = full.page, xp = full.xp, entry = entry }
                end
            end
        end
    end
    if nearest then
        local used, last_use = { [page] = true }, nearest.page
        for _, match in ipairs(alone) do used[page_of(match) or 0] = true end
        for at = nearest.page, page do
            if at - last_use > LULL then break end
            if used[at] then last_use = at end
        end
        if here[nearest.entry] > 1 or last_use == page then return nearest.entry, true, counts end
    end
    local best, second = nil, 0
    for _, entry in ipairs(bearers) do
        local count = counts[entry]
        if count and entry ~= best then
            if not best or count > counts[best] then
                second, best = best and counts[best] or 0, entry
            elseif count > second then
                second = count
            end
        end
    end
    return best and counts[best] >= DOMINANT * math.max(1, second) and best or nil, false, counts
end

-- Who is named on the page being read: { "@I1@", ... } in reading order, empty when nobody is, or
-- nil when that is not known: the text was not searched yet, or the reader looks at another page.
-- Names count whether their underline is drawn or not.
function M:peopleOnPage(people, ctx)
    local matches, page = self.entity_xp_matches, tonumber(self.getCurrentDocPage and self:getCurrentDocPage())
    if type(matches) ~= "table" or #matches == 0 or not page or page ~= tonumber(ctx and ctx.page) then return nil end
    -- After a change of layout the pages of this chapter are counted again first
    if self._refreshVisibleChapterEntityPages then pcall(function() self:_refreshVisibleChapterEntityPages(page) end) end
    local doc = self.ui and self.ui.document
    local ok, count = pcall(function() return tonumber(doc:getVisiblePageCount()) end)
    local last = page + math.max(1, ok and count or 1) - 1
    local buckets, here, page_of = self.entity_matches_by_page, {}, live_pages(self)
    local function look(list)
        for _, match in ipairs(list) do
            local stored = tonumber(match.page)
            if stored and stored >= page and stored <= last then
                local at = page_of(match)
                if at and at >= page and at <= last then table.insert(here, match) end
            end
        end
    end
    if type(buckets) == "table" and next(buckets) then
        for number = page, last do look(buckets[number] or {}) end
    else
        look(self.entity_xp_matches)
    end
    here = wanted(self, here)
    local order = xp_order(self)
    local place = {}
    for i, match in ipairs(here) do place[match] = i end
    table.sort(here, function(a, b)
        if (tonumber(a.page) or 0) ~= (tonumber(b.page) or 0) then return (tonumber(a.page) or 0) < (tonumber(b.page) or 0) end
        local after = order(a.start_xp, b.start_xp)
        if after ~= 0 then return after > 0 end
        local long_a, long_b = #tostring(a.matched_text), #tostring(b.matched_text)
        if long_a ~= long_b then return long_a > long_b end
        return place[a] < place[b]
    end)

    -- Asked at each page: made again only when somebody was met or something was edited
    local met = 0
    for _ in pairs(people or {}) do met = met + 1 end
    local graph = self._series_graph
    local key = table.concat({ met, #(self.characters or {}), tostring(type(graph) == "table" and graph.updated_at), tostring(self.characters) }, "|")
    local known = self._known_on_page
    if not known or known.key ~= key then
        known = { key = key }
        known.id_of, known.id_of_word = known_people(people or {}, self.characters)
        self._known_on_page = known
    end
    local id_of, id_of_word = known.id_of, known.id_of_word
    local out, seen, covered = {}, {}, nil
    for _, match in ipairs(here) do
        local text, id = tostring(match.matched_text), nil
        -- "Anna" inside "Anna Reed" is not another person
        local inside = covered and match.start_xp and order(match.start_xp, covered) > 0
        if not inside then covered = match.end_xp end
        if not inside and (match.category == "character" or match.category == "historical_figure") then
            local bound = self.mentionBindingFor and self:mentionBindingFor(text, { page = match.page, start_xp = match.start_xp })
            if bound and bound.item then
                id = id_of(bound.item.name) -- the reader said who this is
            elseif text:find("%s") then
                id = not is_description(text) and id_of(match.entity_name)
            elseif self.resolveBarePersonMatch then -- the same answer as the underline
                local owner, ambiguous = self:resolveBarePersonMatch(text, match.page, match.start_xp)
                id = owner and not ambiguous and id_of(owner.name)
            else
                id = id_of_word(text)
            end
        end
        if id and not seen[id] then
            seen[id] = true
            table.insert(out, "@" .. tostring(id):gsub("@", "") .. "@")
        end
    end
    return out
end

-- The same for places: { [chapter_index] = { "Name", ... } }, only those the companion knows, so
-- those the reader has reached. `places`: the list sent to it.
function M:placesNamedByChapter(places, ctx)
    local matches, current = self.entity_xp_matches, tonumber(ctx and ctx.chapter_index)
    if type(matches) ~= "table" or #matches == 0 or not current or not self.getCurrentChapterIndex then return nil end
    local names, aliases = {}, {}
    for _, place in ipairs(places or {}) do
        names[utils.nameKey(place.name)] = place.name
        for _, alias in ipairs(type(place.aliases) == "table" and place.aliases or {}) do
            local key = utils.nameKey(alias)
            if aliases[key] == nil then aliases[key] = place.name elseif aliases[key] ~= place.name then aliases[key] = false end
        end
    end
    local chapter_of, found, page_of = {}, {}, live_pages(self)
    for _, match in ipairs(wanted(self, matches)) do
        if match.category == "location" then
            local key = utils.nameKey(match.entity_name)
            local name, page = names[key] or aliases[key], nil
            if name then page = page_of(match) end
            if page then
                if chapter_of[page] == nil then chapter_of[page] = tonumber(self:getCurrentChapterIndex(page)) or false end
                local chapter = chapter_of[page]
                if chapter and chapter <= current then
                    found[chapter] = found[chapter] or {}
                    found[chapter][name] = true
                end
            end
        end
    end
    local out = {}
    for chapter, list in pairs(found) do
        out[chapter] = {}
        for name in utils.sortedPairs(list) do table.insert(out[chapter], name) end
    end
    return out
end

-- Put them on the chapters of the open book. Returns whether the text could be used.
function M:addNamedPeople(sidecar, people, ctx)
    local named = self:peopleNamedByChapter(people, ctx)
    if not named then return false end
    local places = self:placesNamedByChapter(sidecar and sidecar.places, ctx) or {}
    for _, book in ipairs(sidecar and sidecar.books or {}) do
        if tonumber(book.index) == tonumber(ctx.book_index) then
            for _, chapter in ipairs(book.chapters or {}) do
                chapter.named = named[tonumber(chapter.chapter_index)]
                chapter.named_places = places[tonumber(chapter.chapter_index)]
            end
        end
    end
    -- The same for the library, which goes to the website by rows
    local path = self.ui and self.ui.document and self.ui.document.file
    local Library = require(plugin_path .. "xray_library")
    if path and Library.available() then
        local kept = {}
        for chapter, list in pairs(named) do kept[chapter] = { people = list, places = places[chapter] } end
        for chapter, list in pairs(places) do kept[chapter] = kept[chapter] or { places = list } end
        pcall(Library.keepNamed, path, kept)
    end
    return true
end

return M
