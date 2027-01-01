--[[
    xray_passages.lua
    The passages of the books that name one person, so that the AI can be asked about this
    person without reading everything.

    chapters = { { book_index, chapter_index, title, text }, ... } in reading order
    names    = { { text, alias = bool, weak = bool }, ... }   weak: only part of the name
    passage  = { chapter = n, book_index, chapter_index, title, text, names = { ... }, from, to }

    A passage is made of whole paragraphs: "his mother" is often one sentence away from the
    name. Passages that touch are joined.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {
    BUDGET = 60000,      -- characters sent when a person appears everywhere
    FIRST = 4,           -- the earliest passages are always sent
}

local BEFORE, AFTER = 350, 450   -- text wanted around a name
local REACH = 1200               -- a paragraph longer than this is cut at a sentence
local JOIN = 150                 -- a smaller gap between two passages is filled
local LONGEST = 3000             -- somebody named in every line would make one passage of a chapter

local key_of = utils.nameKey

-- ASCII and accented letters. Punctuation of the U+2000 block and Latin-1 signs is not one;
-- neither is a character of a script that puts no space between words.
local function letter_before(text, at)
    if at < 1 then return false end
    local byte = text:byte(at)
    if byte < 0x80 then return string.char(byte):find("%w") ~= nil end
    local start = at
    while start > 1 and text:byte(start) >= 0x80 and text:byte(start) < 0xC0 do start = start - 1 end
    local lead = text:byte(start)
    return lead >= 0xC3 and lead <= 0xDF
end

local function letter_after(text, at)
    local byte = text:byte(at)
    if not byte then return false end
    if byte < 0x80 then return string.char(byte):find("%w") ~= nil end
    return byte >= 0xC3 and byte <= 0xDF
end

-- Where `names` stand in `text`: { from, to, name }, in order.
local function find_all(text, names)
    local low = utils:utf8Lower(text)
    if #low ~= #text then low = text:lower() end -- positions must fit the original
    local hits = {}
    for _, name in ipairs(names) do
        for _, written in ipairs(utils.apostropheVariants(name.text)) do
            local wanted = utils:utf8Lower(written)
            if #text ~= #low or #wanted ~= #written then wanted = written:lower() end
            local from = 1
            while #wanted > 0 do
                local a, b = low:find(wanted, from, true)
                if not a then break end
                if not letter_before(low, a - 1) and not letter_after(low, b + 1) then
                    table.insert(hits, { from = a, to = b, name = name })
                end
                from = b + 1
            end
        end
    end
    table.sort(hits, function(x, y)
        if x.from ~= y.from then return x.from < y.from end
        return x.to > y.to
    end)
    -- "Anna Reed" is one mention, not one of "Anna Reed" and one of "Anna".
    local kept, last = {}, 0
    for _, hit in ipairs(hits) do
        if hit.from > last then
            table.insert(kept, hit)
            last = hit.to
        end
    end
    return kept
end

local function at_char(text, at)
    while at > 1 and at <= #text and text:byte(at) >= 0x80 and text:byte(at) < 0xC0 do at = at - 1 end
    return at
end

local function start_of(text, at)
    local wanted, floor = at - BEFORE, math.max(1, at - REACH)
    if wanted <= 1 then return 1 end
    for i = wanted, floor, -1 do
        if text:byte(i) == 10 then return i + 1 end
    end
    for i = wanted, floor, -1 do
        if text:find("^[%.!%?]%s", i) then return i + 2 end
    end
    return at_char(text, wanted)
end

local function end_of(text, at)
    local wanted, ceiling = at + AFTER, math.min(#text, at + REACH)
    if wanted >= #text then return #text end
    local line = text:find("\n", wanted, true)
    if line and line <= ceiling then return line - 1 end
    local stop = text:find("[%.!%?]%s", wanted)
    if stop and stop <= ceiling then return stop end
    return at_char(text, wanted) - 1
end

function M.find(chapters, names)
    local passages = {}
    for n, chapter in ipairs(chapters or {}) do
        local text, open = chapter.text or "", nil
        for _, hit in ipairs(find_all(text, names)) do
            local from, to = start_of(text, hit.from), end_of(text, hit.to)
            local touches = open ~= nil and from <= open.to + JOIN
            if touches and (to <= open.to or to - open.from <= LONGEST) then
                open.to = math.max(open.to, to)
            else
                if touches then from = open.to + 1 end
                open = { chapter = n, book_index = chapter.book_index, chapter_index = chapter.chapter_index,
                    title = chapter.title, from = from, to = to, names = {}, full = false, mentions = 0, first = hit.from }
                table.insert(passages, open)
            end
            open.mentions = open.mentions + 1
            open.full = open.full or not (hit.name.alias or hit.name.weak)
            open.names[hit.name.text] = true
        end
    end
    for _, passage in ipairs(passages) do
        passage.text = (chapters[passage.chapter].text or ""):sub(passage.from, passage.to):gsub("^%s+", ""):gsub("%s+$", "")
        local list = {}
        for name in utils.sortedPairs(passage.names) do table.insert(list, name) end
        passage.names = list
    end
    return passages
end

-- What to look for. Names that also belong to somebody else would bring that person's
-- passages in: they are left out, unless nothing else leads to this one.
function M.namesOf(person, others)
    local taken, part_of_name = {}, {}
    for _, other in ipairs(others or {}) do
        if other ~= person and key_of(other.name) ~= key_of(person.name) then
            taken[key_of(other.name)] = true
            for word in key_of(other.name):gmatch("[^%s%p]+") do part_of_name[word] = true end
            for _, alias in ipairs(other.aliases or {}) do taken[key_of(alias)] = true end
        end
    end
    local names, shared, seen = {}, {}, {}
    local function add(text, alias)
        local key = key_of(text)
        if key == "" or seen[key] or (#key < 3 and key:byte(1) < 0x80) then return end
        seen[key] = true
        table.insert(taken[key] and alias and shared or names, { text = text, alias = alias or nil })
    end
    add(person.name, false)
    for _, alias in ipairs(person.aliases or {}) do add(alias, true) end
    -- Used when none of the names above is found.
    local weak = shared
    for word in tostring(person.name):gmatch("[^%s%p]+") do
        local key = key_of(word)
        if #key >= 4 and not seen[key] and not taken[key] and not part_of_name[key] and not key:match("^[ivx]+$") then
            seen[key] = true
            table.insert(weak, { text = word, alias = true, weak = true })
        end
    end
    return names, weak
end

function M.collect(chapters, person, others)
    local names, weak = M.namesOf(person, others)
    local passages = M.find(chapters, names)
    if #passages == 0 and #weak > 0 then passages = M.find(chapters, weak) end
    return passages
end

local function mentions_any(low, names)
    for _, name in ipairs(names) do
        if low:find(name, 1, true) then return true end
    end
    return false
end

-- Only the passages that also name `other`.
function M.naming(passages, other, others)
    local names, wanted = M.namesOf(other, others), {}
    for _, name in ipairs(names) do table.insert(wanted, key_of(name.text)) end
    local kept = {}
    for _, passage in ipairs(passages) do
        if mentions_any(key_of(passage.text), wanted) then table.insert(kept, passage) end
    end
    return kept
end

function M.size(passages)
    local total = 0
    for _, passage in ipairs(passages or {}) do total = total + #passage.text end
    return total
end

-- The most telling passages when there are too many: the first ones, those about what the
-- reader wrote, and those that name people not met in a passage already chosen.
function M.choose(passages, opts)
    opts = opts or {}
    local budget = opts.budget or M.BUDGET
    if M.size(passages) <= budget then return passages, false end
    local words = {}
    for word in key_of(opts.note):gmatch("[^%s%p]+") do
        if #word >= 4 then table.insert(words, word) end
    end
    local people = {}
    for _, other in ipairs(opts.others or {}) do
        if key_of(other.name) ~= key_of(opts.person and opts.person.name) and #key_of(other.name) >= 4 then
            table.insert(people, key_of(other.name))
        end
    end
    local pool = {}
    for i, passage in ipairs(passages) do
        local low, found = key_of(passage.text), {}
        for _, name in ipairs(people) do
            if low:find(name, 1, true) then table.insert(found, name) end
        end
        local about = 0
        for _, word in ipairs(words) do
            if low:find(word, 1, true) then about = about + 1 end
        end
        table.insert(pool, { i = i, passage = passage, people = found, about = about })
    end
    local chosen, met, used = {}, {}, 0
    local function take(item)
        item.taken = true
        used = used + #item.passage.text
        chosen[#chosen + 1] = item
        for _, name in ipairs(item.people) do met[name] = true end
    end
    for i = 1, math.min(M.FIRST, #pool) do take(pool[i]) end
    while true do
        local best, best_score
        for _, item in ipairs(pool) do
            if not item.taken and used + #item.passage.text <= budget then
                local new = 0
                for _, name in ipairs(item.people) do if not met[name] then new = new + 1 end end
                local score = item.about * 6 + new * 3 + math.min(#item.people, 4) + (item.passage.full and 2 or 0)
                    + math.min(item.passage.mentions, 5) * 0.5
                if not best or score > best_score then best, best_score = item, score end
            end
        end
        if not best then break end
        take(best)
    end
    table.sort(chosen, function(a, b) return a.i < b.i end)
    local out = {}
    for _, item in ipairs(chosen) do table.insert(out, item.passage) end
    return out, true
end

return M
