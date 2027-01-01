--[[
    xray_duplicate_finder.lua
    Finds entries that may be the same one under two names, from the names alone, and says
    what speaks against it. Costs no AI request and assumes no language.

    find(list) returns { { a, b, kind, match }, ... }, the surest first. `kind` says why:
      "name"      the main name of one is a name of the other
      "alias"     they share another name
      "page"      two places have the same encyclopedia page
      "part"      one name holds every word of the other
      "spelling"  the names differ by one letter in a long word
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local RANK = { name = 1, alias = 2, page = 3, part = 4, spelling = 5 }
local key_of = utils.nameKey
local MAX_SHARED = 3   -- an alias more entries than this have is a title, not a name

local function words_of(name)
    local out = {}
    for word in key_of(name):gsub("[%p]+", " "):gmatch("%S+") do table.insert(out, word) end
    return out
end

-- Short words link names together ("de", "of", "von") and numbers tell rulers apart.
local function is_link(word)
    return #word <= 3 and not word:match("^[ivx]+$") and not word:match("%d")
end

-- Whether two long words differ by one letter: added, missing, or another one.
local function one_letter_apart(a, b)
    if a == b or math.min(#a, #b) < 6 or math.abs(#a - #b) > 2 then return false end
    local start = 0
    while start < math.min(#a, #b) and a:byte(start + 1) == b:byte(start + 1) do start = start + 1 end
    local stop = 0
    while stop < math.min(#a, #b) - start and a:byte(#a - stop) == b:byte(#b - stop) do stop = stop + 1 end
    -- What is left in the middle, at most one (possibly accented) letter on each side.
    local left, right = a:sub(start + 1, #a - stop), b:sub(start + 1, #b - stop)
    local function letters(text) return select(2, text:gsub("[^\128-\191]", "")) end
    -- Two vowels in another order or doubled count as one slip: "ea" and "au".
    return letters(left) <= 1 and letters(right) <= 1 or (letters(left) == 2 and letters(right) == 2 and #a >= 8)
end

local function compare_words(a, b)
    if #a == 0 or #b == 0 then return nil end
    local small, large = a, b
    if #a > #b then small, large = b, a end
    local has, solid = {}, 0
    for _, word in ipairs(large) do has[word] = true end
    local all = true
    for _, word in ipairs(small) do
        if has[word] then
            if not is_link(word) then solid = solid + 1 end
        elseif not is_link(word) then
            all = false
        end
    end
    if all and solid >= 2 then return "part" end
    -- "The Tower" and "Tower": only linking words differ.
    if all and solid == 1 then
        local extra = 0
        for _, list in ipairs({ a, b }) do for _, word in ipairs(list) do if not is_link(word) then extra = extra + 1 end end end
        if extra == 2 then return "part" end
    end
    if #a == #b then
        local differ, close = 0, false
        for i = 1, #a do
            if a[i] ~= b[i] then
                differ = differ + 1
                close = one_letter_apart(a[i], b[i])
            end
        end
        if differ == 1 and close then return "spelling" end
    end
    return nil
end

function M.find(list)
    local names, found, seen = {}, {}, {}
    local function add(a, b, kind, match)
        if a == b then return end
        local i, j = names[a], names[b]
        if i.index > j.index then a, b, i, j = b, a, j, i end
        local id = i.index .. "|" .. j.index
        local known = seen[id]
        if known then
            if RANK[kind] < RANK[known.kind] then known.kind, known.match = kind, match end
            return
        end
        known = { a = a, b = b, kind = kind, match = match }
        seen[id] = known
        table.insert(found, known)
    end

    local owners, pages, by_word = {}, {}, {}
    for index, item in ipairs(list or {}) do
        local entry = { index = index, main = key_of(item.name), words = words_of(item.name) }
        names[item] = entry
        local own = {}
        local function own_name(text, main)
            local key = key_of(text)
            if key == "" or own[key] then return end
            own[key] = true
            owners[key] = owners[key] or {}
            table.insert(owners[key], { item = item, main = main, text = text })
        end
        own_name(item.name, true)
        for _, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do
            if type(alias) == "string" then own_name(alias, false) end
        end
        if type(item.wikipedia_url) == "string" and item.wikipedia_url ~= "" then
            pages[item.wikipedia_url] = pages[item.wikipedia_url] or {}
            table.insert(pages[item.wikipedia_url], item)
        end
        for _, word in ipairs(entry.words) do
            if not is_link(word) then
                by_word[word] = by_word[word] or {}
                table.insert(by_word[word], item)
            end
        end
    end

    for _, group in utils.sortedPairs(owners) do
        for i = 1, #group do
            for j = i + 1, #group do
                local x, y = group[i], group[j]
                if x.main or y.main then
                    add(x.item, y.item, "name", x.main and x.text or y.text)
                elseif #group <= MAX_SHARED then
                    add(x.item, y.item, "alias", x.text)
                end
            end
        end
    end
    for _, group in utils.sortedPairs(pages) do
        for i = 1, #group <= MAX_SHARED and #group or 0 do
            for j = i + 1, #group do add(group[i], group[j], "page", nil) end
        end
    end
    -- Names are only compared when they have a word in common, or start alike.
    local function against(item, others)
        for _, other in ipairs(others) do
            if names[other].index > names[item].index then
                local kind = compare_words(names[item].words, names[other].words)
                if kind then add(item, other, kind, nil) end
            end
        end
    end
    local alike = {}
    for _, item in ipairs(list or {}) do
        for _, word in ipairs(names[item].words) do
            if not is_link(word) then against(item, by_word[word]) end
        end
        if #names[item].words == 1 then
            local start = names[item].main:sub(1, 3)
            alike[start] = alike[start] or {}
            table.insert(alike[start], item)
        end
    end
    for _, group in pairs(alike) do
        for _, item in ipairs(group) do against(item, group) end
    end

    table.sort(found, function(x, y)
        if RANK[x.kind] ~= RANK[y.kind] then return RANK[x.kind] < RANK[y.kind] end
        if names[x.a].index ~= names[y.a].index then return names[x.a].index < names[y.a].index end
        return names[x.b].index < names[y.b].index
    end)
    return found
end

local function year_of(item)
    if item.birth_estimated then return nil end
    return tostring(item.birth_date or ""):match("^(%d%d%d%d?)")
end

-- What makes it impossible, or nearly, that two characters are one person: "number",
-- "gender", "birth", "relatives" or "verified". nil when nothing speaks against it.
-- `context` = { graph, store, facts }, each optional.
function M.obstacle(a, b, context)
    context = context or {}
    if utils.isOtherNumber(a.name, b.name) then return "number" end
    local g1, g2 = utils.genderKey(a.gender), utils.genderKey(b.gender)
    if g1 and g2 and g1 ~= g2 then return "gender" end
    local y1, y2 = year_of(a), year_of(b)
    if y1 and y2 and y1 ~= y2 then return "birth" end
    local facts = context.facts and context.facts.by_name
    if facts then
        local f1, f2 = facts[key_of(a.name)], facts[key_of(b.name)]
        if f1 and f2 and f1 ~= f2 then return "verified" end
    end
    local graph, store = context.graph, context.store
    if graph and store then
        local p1 = store:findPersonByPrimaryName(graph, a.name)
        local p2 = store:findPersonByPrimaryName(graph, b.name)
        if p1 and p2 and p1 ~= p2 then
            for _, link in ipairs(store:linksBetween(graph, p1.id, p2.id)) do
                if link.link ~= "other" then return "relatives" end
            end
        end
    end
    return nil
end

return M
