--[[
    xray_reference_facts.lua
    Verified facts about the people of a series, in settings/xray/series/<slug>.facts.lua.

    Each volume's analysis guesses dates and family links on its own, and the family graph is
    fed from all of them again and again. A fact listed here wins every time: over any guess,
    in every volume and in the graph. Only the reader's own correction wins over it.

    return { people = { {
        names = { "Edric the Old", "Edric III" }, -- every name of this one person
        birth = "1215",                          -- or "1270-03-12", "ABT 1293"; false: unknown, show nothing
        aliases = { "Edric III" },               -- the only other names, when shared titles got mixed in
        parents = { "Edric II", ... },           -- the only parents this person may have
        married = { "..." },                     -- marriages to record
        spouses = { "..." },                     -- the only marriages this person may have
        single_before_book = 5,                  -- no marriage before that volume
        fields = { role = "...", ... },          -- sheet fields to state
        create_from = { book_index = 1, chapter_index = 24 },  -- add to the graph when missing
    }, ... },
    links = { { from = "A", to = "B", was = "oncle", rela = "cousin" }, ... } }  -- no rela: remove
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then lfs = nil end

local M = {}
local loaded = {}

function M.path(slug)
    return require("datastorage"):getSettingsDir() .. "/xray/series/" .. slug .. ".facts.lua"
end

-- { by_name = name key -> entry, links = ... }
function M.index(data)
    data = type(data) == "table" and data or {}
    local by_name = {}
    for _, entry in ipairs(data.people or {}) do
        for _, name in ipairs(entry.names or {}) do by_name[utils.nameKey(name)] = entry end
    end
    return { by_name = by_name, people = data.people or {}, links = data.links or {} }
end

function M.forSeries(slug)
    if type(slug) ~= "string" or slug == "" then return nil end
    local path = M.path(slug)
    local stamp = lfs and lfs.attributes and lfs.attributes(path, "modification")
    if lfs and not stamp then return nil end
    local known = loaded[path]
    if known and known.stamp == stamp then return known.index end
    local data = utils.loadLuaTableFile and utils.loadLuaTableFile(path)
    loaded[path] = { stamp = stamp, index = type(data) == "table" and M.index(data) or nil }
    return loaded[path].index
end

local function entry_of(index, person)
    return type(person) == "table" and type(person.name) == "string" and index.by_name[utils.nameKey(person.name)] or nil
end

local function edited_by_reader(person, field)
    if person.pins and person.pins[field] then return true end
    for _, edit in ipairs(person.user_edits or {}) do
        if edit.fields and edit.fields[field] ~= nil then return true end
    end
    return false
end

-- Whether verified facts settle this person's birth, be it as "not known": nothing to estimate then.
function M.settlesBirth(index, person)
    local entry = index and entry_of(index, person)
    return entry ~= nil and entry.birth ~= nil
end

-- Dates and sheet fields. Returns how many people changed. Only the main name counts:
-- aliases such as "le roi" can belong to several people.
function M.apply(index, people)
    if not index then return 0 end
    local count = 0
    for _, person in pairs(people or {}) do
        local entry = entry_of(index, person)
        if entry then
            local changed = false
            if entry.birth ~= nil and not edited_by_reader(person, "birth_date") then
                local birth = entry.birth or nil
                changed = person.birth_date ~= birth
                person.birth_date = birth
                person.birth_estimated = birth and birth:match("^ABT ") ~= nil or nil
                person.birth_verified = birth and true or nil
            end
            for field, value in pairs(entry.fields or {}) do
                if person[field] ~= value and not edited_by_reader(person, field) then
                    person[field] = value
                    changed = true
                end
                -- Volumes keep their own wording per chapter, and it would be shown instead.
                for _, state in ipairs(type(person.states) == "table" and not edited_by_reader(person, field) and person.states or {}) do
                    if state[field] ~= nil and state[field] ~= value then
                        state[field] = value
                        changed = true
                    end
                end
            end
            -- the next lines keep only the listed aliases
            if entry.aliases and not edited_by_reader(person, "aliases")
                and table.concat(person.aliases or {}, "|") ~= table.concat(entry.aliases, "|") then
                person.aliases = {}
                for i, alias in ipairs(entry.aliases) do person.aliases[i] = alias end
                changed = true
            end
            if changed then count = count + 1 end
        end
        -- Another listed person's name is nobody else's alias.
        if type(person) == "table" and person.aliases and not edited_by_reader(person, "aliases") then
            local kept = {}
            for _, alias in ipairs(person.aliases) do
                local owner = type(alias) == "string" and index.by_name[utils.nameKey(alias)]
                if not owner or owner == entry then table.insert(kept, alias) end
            end
            if #kept < #person.aliases then person.aliases = kept end
        end
    end
    return count
end

-- Remember every listed name of a person as theirs. A volume that uses another one (a prince's
-- title, before he became king) must not add them to the graph a second time.
function M.confirmNames(index, graph, key_of)
    if not index or type(graph) ~= "table" or type(graph.people) ~= "table" then return end
    local owners, taken = {}, {}
    for id, person in pairs(graph.people) do
        local entry = entry_of(index, person)
        if entry then
            owners[entry] = owners[entry] or {}
            table.insert(owners[entry], id)
        end
        taken[key_of(person.name)] = true
    end
    graph.merged_names = graph.merged_names or {}
    for entry, ids in pairs(owners) do
        for _, name in ipairs(#ids == 1 and entry.names or {}) do
            local key = key_of(name)
            if not taken[key] and not graph.people[graph.merged_names[key] or ""] then
                graph.merged_names[key] = ids[1]
            end
        end
    end
end

local function birth_year(person)
    return person and person.birth_verified and tonumber(tostring(person.birth_date):match("(%d%d%d+)")) or nil
end

-- False when verified dates rule out that `older` is a parent (or grandparent) of `younger`.
function M.generationPossible(older, younger, gap)
    local a, b = birth_year(older), birth_year(younger)
    return not a or not b or b - a >= (gap or 12)
end

local function pair_key(a, b)
    return a < b and (a .. "|" .. b) or (b .. "|" .. a)
end

local function later_gate(a, b)
    if type(a) ~= "table" then return b end
    if type(b) ~= "table" then return a end
    local book_a, book_b = tonumber(a.book_index) or 0, tonumber(b.book_index) or 0
    if book_a ~= book_b then return book_a > book_b and a or b end
    return (tonumber(a.chapter_index) or 0) >= (tonumber(b.chapter_index) or 0) and a or b
end

-- Family links. Returns how many were removed and added.
function M.applyFamily(index, graph, store)
    if not index or type(graph) ~= "table" or type(graph.people) ~= "table" then return 0, 0 end
    local people, removed, added = graph.people, 0, 0
    graph.families = graph.families or {}

    local ids = {}
    for id in pairs(people) do ids[#ids + 1] = id end
    table.sort(ids)
    local sheets = {} -- entry -> ids: one person can have several sheets
    for _, id in ipairs(ids) do
        local entry = entry_of(index, people[id])
        if entry then
            sheets[entry] = sheets[entry] or {}
            table.insert(sheets[entry], id)
        end
    end
    for _, entry in ipairs(index.people) do
        if entry.create_from and not sheets[entry] then
            local id = store:nextIndiId(graph)
            local gate = { book_index = entry.create_from.book_index, chapter_index = entry.create_from.chapter_index }
            people[id] = { id = id, name = entry.names[1], aliases = {}, books = { gate.book_index }, visible_from = gate }
            M.apply(index, { people[id] })
            sheets[entry] = { id }
            table.insert(ids, id)
        end
    end

    local function settled(a, b)
        if graph.edited_pairs and graph.edited_pairs[pair_key(a, b)] then return true end
        for _, key in ipairs({ a .. "|" .. b, b .. "|" .. a }) do
            for _, kind in ipairs({ "", "|parent", "|spouse" }) do
                if graph.deleted_relationships and graph.deleted_relationships[key .. kind] then return true end
            end
        end
        return false
    end
    local function listed(names, id)
        local entry, key = entry_of(index, people[id]), utils.nameKey(people[id] and people[id].name or "")
        for _, name in ipairs(names) do
            local name_key = utils.nameKey(name)
            if name_key == key or (entry and index.by_name[name_key] == entry) then return true end
        end
        return false
    end
    -- nil when nothing is known about these parents
    local function is_parent(parent, child)
        local entry = entry_of(index, people[child])
        if not entry or not entry.parents then return nil end
        return listed(entry.parents, parent)
    end
    local function forget_label(a, b)
        if graph.pair_labels then graph.pair_labels[pair_key(a, b)] = nil end
    end
    local child_id = function(child) return type(child) == "table" and child.id or child end

    for fam_id, fam in pairs(graph.families) do
        local kept = {}
        for _, child in ipairs(fam.children or {}) do
            local id, keep = child_id(child), true
            for _, role in ipairs({ "husb", "wife" }) do
                local parent = fam[role]
                if parent and people[parent] and people[id] and not settled(parent, id)
                    and (is_parent(parent, id) == false
                        or (is_parent(parent, id) == nil and not M.generationPossible(people[parent], people[id]))) then
                    keep = false
                    forget_label(parent, id)
                end
            end
            if keep then table.insert(kept, child) else removed = removed + 1 end
        end
        fam.children = kept

        if fam.husb and fam.wife and people[fam.husb] and people[fam.wife] and not settled(fam.husb, fam.wife) then
            for _, pair in ipairs({ { "husb", "wife" }, { "wife", "husb" } }) do
                local entry = fam[pair[1]] and entry_of(index, people[fam[pair[1]]])
                local other = fam[pair[2]]
                local book = type(fam.visible_from) == "table" and tonumber(fam.visible_from.book_index)
                if entry and other and ((entry.spouses and not listed(entry.spouses, other))
                    or (entry.single_before_book and book and book < entry.single_before_book)) then
                    forget_label(fam.husb, fam.wife)
                    fam.wife = nil
                    removed = removed + 1
                end
            end
        end

        -- Brothers and sisters without known parents here: they need a parent in common.
        if not fam.husb and not fam.wife then
            local together = {}
            for i, child in ipairs(fam.children) do
                local entry, fits, checked = entry_of(index, people[child_id(child)]), false, false
                for j, other in ipairs(fam.children) do
                    local other_entry = i ~= j and entry_of(index, people[child_id(other)])
                    if entry and entry.parents and other_entry and other_entry.parents then
                        checked = true
                        for _, name in ipairs(entry.parents) do
                            for _, other_name in ipairs(other_entry.parents) do
                                local a, b = utils.nameKey(name), utils.nameKey(other_name)
                                if a == b or (index.by_name[a] and index.by_name[a] == index.by_name[b]) then fits = true end
                            end
                        end
                    end
                end
                if fits or not checked then table.insert(together, child) else removed = removed + 1 end
            end
            fam.children = together
        end
        if #fam.children < (fam.husb and fam.wife and 0 or (fam.husb or fam.wife) and 1 or 2) then
            graph.families[fam_id] = nil
        end
    end

    local function first_sheet(name)
        local entry = index.by_name[utils.nameKey(name)]
        if entry then return sheets[entry] and sheets[entry][1], sheets[entry] end
        for _, id in ipairs(ids) do
            if utils.nameKey(people[id].name) == utils.nameKey(name) then return id, { id } end
        end
    end
    for _, entry in ipairs(index.people) do
        for _, name in ipairs(entry.married or {}) do
            local a, b, same = sheets[entry] and sheets[entry][1], first_sheet(name)
            local linked = not a or not b or settled(a, b)
            for _, fam in pairs(linked and {} or graph.families) do
                for _, x in ipairs(sheets[entry]) do
                    for _, y in ipairs(same) do
                        if (fam.husb == x and fam.wife == y) or (fam.husb == y and fam.wife == x) then linked = true end
                    end
                end
            end
            if not linked and store:addSpouse(graph, a, b,
                { visible_from = later_gate(people[a].visible_from, people[b].visible_from) }) then
                added = added + 1
            end
        end
    end
    for _, entry in ipairs(index.people) do
        for _, id in ipairs(sheets[entry] or {}) do
            for _, name in ipairs(entry.parents or {}) do
                local parent, same = first_sheet(name)
                local linked = parent == nil or parent == id or settled(parent, id)
                for _, fam in pairs(linked and {} or graph.families) do
                    for _, sheet in ipairs(same) do
                        if fam.husb == sheet or fam.wife == sheet then
                            for _, child in ipairs(fam.children or {}) do
                                if child_id(child) == id then linked = true end
                            end
                        end
                    end
                end
                if not linked and store:addParentChild(graph, parent, id,
                    { visible_from = later_gate(people[parent].visible_from, people[id].visible_from) }) then
                    added = added + 1
                end
            end
        end
    end

    local kept = {}
    for _, asso in ipairs(graph.associations or {}) do
        local from, to, keep = people[asso.from], people[asso.to], true
        local rela = tostring(asso.rela or ""):lower()
        if from and to and not settled(asso.from, asso.to) then
            if rela:find("grand", 1, true) and rela:find("[pm]%S*re") and not M.generationPossible(from, to, 25) then keep = false end
            if (rela:find("oncle", 1, true) or rela:find("tante", 1, true) or rela:find("uncle", 1, true) or rela:find("aunt", 1, true))
                and not M.generationPossible(from, to, -10) then keep = false end
            for _, link in ipairs(index.links) do
                if listed({ link.from }, asso.from) and listed({ link.to }, asso.to) and rela:find(link.was, 1, true) then
                    if link.rela then asso.rela, asso.from_role, asso.label = link.rela, nil, nil else keep = false end
                    forget_label(asso.from, asso.to)
                end
            end
        end
        if keep then
            table.insert(kept, asso)
        else
            forget_label(asso.from, asso.to)
            removed = removed + 1
        end
    end
    graph.associations = kept
    return removed, added
end

return M
