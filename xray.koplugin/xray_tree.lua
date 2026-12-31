--[[
    xray_tree.lua
    The links between people: rows of the library, and the family tree made from them.

    A tree is a question asked to the rows: who is whose parent, who is married to whom, who is tied to
    whom. Families are not stored: they are the children of the same parents, put together here. Uncles,
    cousins and in-laws are worked out from them by xray_kin_terms.lua, as before.

    save(store, slug, graph)   writes what a graph says that the rows do not say yet
    fill(store, slug, graph)   puts the families, the ties and the reader's decisions into a graph
    The people of the graph come from the sheets of the volumes; see xray_series_graph.lua.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Import = require(plugin_path .. "xray_store_import")
local utils = require(plugin_path .. "xray_utils")

local M = {}

local function json()
    local ok, lib = pcall(require, "json")
    return ok and lib or require("rapidjson")
end
local function decoded(text)
    local ok, value = pcall(json().decode, text or "")
    return ok and value or nil
end
local function some(text)
    if type(text) ~= "string" or not text:find("%S") then return nil end
    return text
end

-- What the reader decided about the tree, and what only the graph knows
local NOTES = { "merged_names", "entity_merges", "imported_gedcom", "gedcom_coverage", "chapter_numbering",
    "chapter_gates_repaired", "pair_language", "series_name", "next_indi" }
-- A person as the reader corrected them there, beside the corrections of the sheets
local PERSON_NOTES = { "pins", "gedcom_id", "died_from" }
-- What a graph may know of a person and no sheet says: an old import, an analysis of the links
local DETAILS = { "sex", "gender", "occupation", "birth_date", "birth_place", "death_date", "death_place", "age", "first_mention",
    "physical_traits", "mental_traits", "opinions", "decisive_actions", "role", "status", "description" }

-- ---------------------------------------------------------------------------------------------
-- Who is who
-- ---------------------------------------------------------------------------------------------

local Context = {}
Context.__index = Context

local function context(store, slug)
    local self = setmetatable({ store = store, slug = slug, by_number = {}, number_of = {}, first = {}, last = {}, persons = {}, entities = {} }, Context)
    for _, book in ipairs(store:find("book", { series_id = slug })) do
        local number = tonumber(book.series_number)
        if number then
            local story = book.id .. "#1"
            self.by_number[number], self.number_of[story] = story, number
            for _, chapter in ipairs(store:find("chapter", { story_id = story })) do
                self.first[story] = math.min(self.first[story] or chapter.number, chapter.number)
            end
        end
    end
    self.withdrawn, self.taken = {}, {}
    for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do self.withdrawn[row.subject] = true end
    for _, row in ipairs(store:find("replaces")) do self.taken[row.old_id] = true end
    -- Entities that were joined answer with one voice
    self.above = {}
    for _, row in ipairs(store:find("link", { kind = "same" })) do
        if not self.withdrawn[row.id] and not self.taken[row.id] and row.nature ~= "not" then self.above[row.from_id] = row.to_id end
    end
    self.inside = {}
    for _, row in ipairs(store:find("entity", { scope_id = slug })) do self.inside[row.id] = true end
    -- The number of a person: noted for the entity, else the one its sheets carry
    local noted, carried = {}, {}
    for _, row in ipairs(store:query({ "owner", "key", "value" },
        "SELECT owner, key, value FROM housekeeping WHERE key='person' OR key LIKE 'aside % characters' ORDER BY rowid")) do
        if self.inside[row.owner] then
            if row.key == "person" then noted[row.owner] = row.value
            else carried[row.owner] = (decoded(row.value) or {}).graph_id or carried[row.owner] end
        end
    end
    for id in pairs(self.inside) do
        local number = noted[id] or carried[id]
        if number then
            local top = self:top(id)
            local best = self.entities[number]
            -- Of two entities with one number, the one the other was joined to; else the older
            if not best or top == id and best ~= top and self:top(best) == id or (self:top(best) ~= best and top == id) then self.entities[number] = id end
            if top == id or not self.persons[top] then self.persons[top] = number end
        end
    end
    for id, number in pairs(self.entities) do self.entities[id] = self:top(number) end
    self.noted = noted
    return self
end

function Context:top(id)
    local steps = 0
    while self.above[id] and steps < 50 do id, steps = self.above[id], steps + 1 end
    return id
end

-- The entity of a person of the graph. By its number, else by its name; made when there is none.
function Context:entity(graph, person_id)
    local known = self.entities[person_id]
    if known then return known end
    local person = graph.people and graph.people[person_id]
    if not person then return nil end
    if not self.by_name then
        self.by_name = {}
        local kinds = {}
        for _, row in ipairs(self.store:find("fact", { field = "kind" })) do kinds[row.entity_id] = row.value end
        for _, row in ipairs(self.store:find("name", { kind = "main" })) do
            if self.inside[row.entity_id] and kinds[row.entity_id] == "person" and not self.withdrawn[row.id] then
                self.by_name[row.key] = self.by_name[row.key] or self:top(row.entity_id)
            end
        end
    end
    local id = self.by_name[Import.fold(person.name)]
    if id and self.persons[id] and self.persons[id] ~= person_id then id = nil end
    if not id then
        id = self.store:add("entity", { scope_kind = "series", scope_id = self.slug })
        self.inside[id] = true
        local place = self:place(person.visible_from)
        place.exact = nil
        for column, value in pairs({ entity_id = id, text = person.name, key = Import.fold(person.name), kind = "main", source = "import" }) do place[column] = value end
        self.store:add("name", place)
        place = self:place(person.visible_from)
        place.exact = nil
        for column, value in pairs({ entity_id = id, field = "kind", value = "person", source = "import" }) do place[column] = value end
        self.store:add("fact", place)
    end
    self.entities[person_id], self.persons[id] = id, person_id
    self.store:put("housekeeping", { owner = id, key = "person", value = person_id })
    return id
end

-- Details and names that only the graph holds become facts of the person. Returns how many.
function Context:learn(graph)
    local has, called, marks = {}, {}, {}
    for i = 1, #DETAILS do marks[i] = "?" end
    for _, row in ipairs(self.store:query({ "entity", "field" },
        "SELECT DISTINCT entity_id, field FROM fact WHERE field IN (" .. table.concat(marks, ",") .. ")", unpack(DETAILS))) do
        if self.inside[row.entity] then has[self:top(row.entity) .. "\0" .. row.field] = true end
    end
    for _, row in ipairs(self.store:query({ "entity", "key" }, "SELECT entity_id, key FROM name")) do
        if self.inside[row.entity] then called[self:top(row.entity) .. "\0" .. row.key] = true end
    end
    local latest = 0
    for number in pairs(self.by_number) do latest = math.max(latest, number) end
    local count, ends = 0, {}
    for id, person in utils.sortedPairs(graph.people or {}) do
        local entity = self:entity(graph, id)
        local function place(field)
            local gate = type(person.rich_from) == "table" and person.rich_from[field] or person.visible_from
            local dated = type(person.rich_from) == "table" and person.rich_from[field]
            local fate = field:find("^death_") or field == "status"
            if fate and not dated and type(person.died_from) == "table" then gate, dated = person.died_from, true end
            local last = 0
            for _, book in ipairs(type(person.rich_from) == "table" and person.rich_from[field] and {} or person.books or {}) do last = math.max(last, tonumber(book) or 0) end
            -- Nobody knows when it was learnt: at the latest in the last finished volume the person is in
            -- A death without a date of its own is told at the very end, never when somebody arrives
            if fate and not dated and last >= latest then last = latest end
            if last > 0 and (last < latest or fate and not dated) and self.by_number[last] then
                local story = self.by_number[last]
                ends[story] = ends[story] or (self.store:query({ "last" }, "SELECT max(known_chapter) FROM fact WHERE known_story=?", story)[1] or {}).last or 0
                return { known_story = story, known_chapter = ends[story], known_at = 1 }
            end
            local at = self:place(gate)
            at.exact = nil
            return at
        end
        for _, field in ipairs(DETAILS) do
            local value = person[field]
            if type(value) == "number" then value = tostring(value) end
            if some(value) and value ~= "---" and not has[entity .. "\0" .. field] and not (field == "gender" and has[entity .. "\0sex"] and person.sex == nil) then
                local row = place(field)
                row.entity_id, row.field, row.value = entity, field, value
                row.source = field:find("^birth_") and person.birth_verified and "verified" or "import"
                self.store:add("fact", row)
                count = count + 1
            end
        end
        for _, name in ipairs({ person.name, unpack(type(person.aliases) == "table" and person.aliases or {}) }) do
            local key = some(name) and Import.fold(name)
            if key and not called[entity .. "\0" .. key] then
                called[entity .. "\0" .. key] = true
                local row = place("name")
                row.entity_id, row.text, row.key, row.kind, row.source = entity, name, key, "alias", "import"
                self.store:add("name", row)
                count = count + 1
            end
        end
    end
    return count
end

-- A gate of the graph as a place. Only a chapter is known: its end, late rather than early.
-- No chapter either: from the start.
function Context:place(gate)
    gate = type(gate) == "table" and gate or {}
    local story = self.by_number[tonumber(gate.book_index)]
    if not story then
        local lowest
        for number in pairs(self.by_number) do if not lowest or number < lowest then lowest = number end end
        story = self.by_number[lowest]
        gate = { chapter_index = tonumber(gate.book_index) == nil and gate.chapter_index or nil }
    end
    local chapter, at = tonumber(gate.chapter_index), tonumber(gate.chapter_pct)
    if not chapter or gate.whole then return { known_story = story, known_chapter = self.first[story] or 0, known_at = 0 } end
    local from, to, page = tonumber(gate.ch_start_page), tonumber(gate.ch_end_page), tonumber(gate.page_hint or gate.page)
    if at == 0 and not from then at = nil end
    if not at and page and from and to and to > from then at = (page - from) / (to - from) end
    if not at and page and self.share then at = self.share(story, chapter, page) end
    -- The first page of a chapter is what a link gets when nobody knows its page
    if at == 0 then at = nil end
    return { known_story = story, known_chapter = chapter, known_at = math.max(0, math.min(1, at or 1)), exact = at ~= nil }
end

function Context:gate(row)
    -- From the very start: no chapter was ever named
    if row.known_at == 0 and row.known_chapter == (self.first[row.known_story] or 0) then
        return { book_index = self.number_of[row.known_story], chapter_index = row.known_chapter, chapter_pct = 0, whole = true }
    end
    local function page(at) return math.floor(100 * (row.known_chapter + 1) + 99 * at + 0.5) end
    return { book_index = self.number_of[row.known_story], chapter_index = row.known_chapter, chapter_pct = row.known_at,
        page_hint = page(row.known_at), ch_start_page = page(0), ch_end_page = page(1) }
end

-- ---------------------------------------------------------------------------------------------
-- From a graph to links
-- ---------------------------------------------------------------------------------------------

local function child_of(entry) return type(entry) == "table" and entry or { id = entry } end

-- The later of two gates: a child is shown in a family once both are reached
local function later_gate(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a or b end
    for _, key in ipairs({ "book_index", "chapter_index", "chapter_pct", "page_hint" }) do
        local x, y = tonumber(a[key]), tonumber(b[key])
        if x and y and x ~= y then return x > y and a or b end
        if y and not x then return b elseif x and not y then return a end
    end
    return a
end

-- Everything a graph says about two people, one table for each. from, to: numbers of the graph.
function M.linksOf(graph)
    local out, born = {}, {}
    local function add(link) out[#out + 1] = link return link end
    for _, family in utils.sortedPairs(graph.families or {}) do
        local parents = {}
        for _, id in ipairs({ family.husb or false, family.wife or false }) do if id then parents[#parents + 1] = id end end
        if #parents == 2 then
            add({ kind = "union", from = parents[1], to = parents[2], passage = some(family.quote), note = some(family.note), gate = family.visible_from })
        end
        local first
        for _, entry in ipairs(family.children or {}) do
            local child = child_of(entry)
            for _, parent in ipairs(parents) do
                -- One parent may stand in two families of a graph, alone and with a spouse: one fact
                local key = tostring(child.id) .. "|" .. parent
                local seen = born[key]
                born[key] = seen or add({ kind = "parent", from = child.id, to = parent, nature = "birth", passage = some(child.quote) or #parents == 1 and some(family.quote) or nil,
                    note = some(child.note), gate = later_gate(child.visible_from, family.visible_from) })
                if seen and not seen.passage then seen.passage = some(child.quote) end
            end
            -- Brothers and sisters whose parents nobody names
            if #parents == 0 then
                if first then
                    add({ kind = "kin", degree = "sibling", from = first.id, to = child.id, passage = some(child.quote) or some(family.quote) or some(first.quote),
                        note = some(child.note) or some(first.note), gate = later_gate(later_gate(child.visible_from, first.visible_from), family.visible_from) })
                else
                    first = child
                end
            end
        end
    end
    for _, tie in ipairs(graph.associations or {}) do
        local link = add({ kind = "tie", from = tie.from, to = tie.to, word_from = tie.rela, word_to = some(tie.to_role), word_both = some(tie.between_label),
            said = some(tie.from_role), label = some(tie.label), note = some(tie.note), passage = some(tie.quote), gate = tie.visible_from })
        for _, aspect in ipairs(tie.aspects or {}) do
            link.parts = link.parts or {}
            table.insert(link.parts, { kind = "tie", from = tie.from, to = tie.to, word_from = aspect.text, gate = aspect.visible_from or tie.visible_from,
                nature = aspect.kept and "kept" or aspect.unknown and "undated" or nil })
        end
    end
    -- A word that unites two people. Those made from the families are worked out again each time.
    local family_word = require(plugin_path .. "xray_series_graph").isFamilyPhrase
    for key, entry in utils.sortedPairs(graph.pair_labels or {}) do
        local a, b = tostring(key):match("^([^|]+)|([^|]+)$")
        for _, aspect in ipairs(a and entry.aspects or {}) do
            if some(aspect.text) and not aspect.made and not family_word(aspect.text) then
                add({ kind = "word", from = a, to = b, word_both = aspect.text, gate = aspect.visible_from })
            end
        end
    end
    return out
end

local TEXTS = { "nature", "degree", "word_from", "word_to", "word_both", "said", "label", "note", "passage" }

local function pair_of(kind, a, b)
    if kind == "union" or kind == "word" then if b < a then a, b = b, a end end -- the same in both directions
    return kind .. "\0" .. a .. "\0" .. b
end

-- Rows of links between people of this series that still stand
function Context:standing()
    local rows, parts = {}, {}
    for _, row in ipairs(self.store:find("link")) do
        if row.kind ~= "same" and self.inside[row.from_id] and self.inside[row.to_id] and not self.withdrawn[row.id] and not self.taken[row.id] then
            if row.part_of then
                parts[row.part_of] = parts[row.part_of] or {}
                table.insert(parts[row.part_of], row)
            else
                rows[#rows + 1] = row
            end
        end
    end
    return rows, parts
end

local function decisions(self)
    local out = {}
    for _, row in ipairs(self.store:find("decision")) do
        if not self.withdrawn[row.id] and (row.kind == "link_settled" or row.kind:sub(1, 12) == "link_refused") and self.inside[row.subject] then out[#out + 1] = row end
    end
    return out
end

local function first_row(store, entity) return store:find("name", { entity_id = entity })[1] end

local function put_note(store, owner, key, value)
    local text = value ~= nil and json().encode(value) or nil
    local old = store:find("housekeeping", { owner = owner, key = key })[1]
    if text and (not old or old.value ~= text) then store:put("housekeeping", { owner = owner, key = key, value = text })
    elseif not text and old then store:remove("housekeeping", { owner = owner, key = key }) end
end

--[[
    Writes what this graph says and the rows do not, and withdraws what it no longer says. A graph that
    was only made from the rows changes nothing. share(story, chapter, page): how far into a chapter a
    page of the old layouts is; optional.
]]
function M.save(store, slug, graph, share)
    local report = { added = 0, replaced = 0, withdrawn = 0, same = 0 }
    store:write(function()
        local self = context(store, slug)
        if not next(self.by_number) then return end
        if M._joinMerged(self, graph) then self = context(store, slug) end
        self.share = share
        local rows, parts = self:standing()
        local held = {}
        for _, row in ipairs(rows) do
            local key = pair_of(row.kind, self:top(row.from_id), self:top(row.to_id))
            held[key] = held[key] or {}
            table.insert(held[key], row)
        end
        local function same(row, link, place)
            for _, column in ipairs(TEXTS) do if (row[column] or nil) ~= (link[column] or nil) then return false end end
            if row.known_story ~= place.known_story or row.known_chapter ~= place.known_chapter then return false end
            -- Put at the start of its chapter by an earlier version: late rather than early
            if row.known_at == 0 and place.known_at > 0 then return false end
            -- How far into the chapter is often worked out from a page: only a real place counts
            return not place.exact or math.abs(row.known_at - place.known_at) < 0.02
        end
        local function same_parts(row, link, places)
            local list = parts[row.id] or {}
            if #list ~= #(link.parts or {}) then return false end
            for i, part in ipairs(link.parts or {}) do if not same(list[i], part, places[i]) then return false end end
            return true
        end
        local waiting = {}
        for _, link in ipairs(M.linksOf(graph)) do
            local from, to = self:entity(graph, link.from), self:entity(graph, link.to)
            if from and to and from ~= to then
                local place, places = self:place(link.gate), {}
                for i, part in ipairs(link.parts or {}) do places[i] = self:place(part.gate) end
                local key, match = pair_of(link.kind, from, to), nil
                for _, row in ipairs(held[key] or {}) do
                    if not match and not row.found and same(row, link, place) and same_parts(row, link, places) then match = row end
                end
                if match then
                    match.found = true
                    report.same = report.same + 1
                else
                    waiting[#waiting + 1] = { link, from, to, place, places, key }
                end
            end
        end
        for _, one in ipairs(waiting) do
            local link, from, to, place, places, key = unpack(one)
            local source = graph.edited_pairs and (graph.edited_pairs[link.from .. "|" .. link.to] or graph.edited_pairs[link.to .. "|" .. link.from]) and "reader" or "import"
            local replaced = {}
            for _, row in ipairs(held[key] or {}) do
                if not row.found and #replaced == 0 and (row.word_from == link.word_from or link.kind ~= "tie")
                    and row.known_story == place.known_story and row.known_chapter == place.known_chapter then
                    row.found = true
                    replaced[1] = row.id
                    for _, part in ipairs(parts[row.id] or {}) do M._withdraw(store, part) end
                    report.replaced = report.replaced + 1
                end
            end
            local function write(what, at, more, old)
                local row = { kind = what.kind, from_id = from, to_id = to, source = source, known_story = at.known_story, known_chapter = at.known_chapter, known_at = at.known_at }
                for _, column in ipairs(TEXTS) do row[column] = what[column] end
                row.part_of = more
                report.added = report.added + 1
                return store:add("link", row, old)
            end
            local id = write(link, place, nil, replaced)
            for i, part in ipairs(link.parts or {}) do write(part, places[i], id) end
        end
        for _, list in pairs(held) do
            for _, row in ipairs(list) do
                if not row.found then
                    M._withdraw(store, row)
                    for _, part in ipairs(parts[row.id] or {}) do M._withdraw(store, part) end
                    report.withdrawn = report.withdrawn + 1
                end
            end
        end

        -- The reader's decisions on pairs
        local wanted = {}
        for key, value in pairs(graph.deleted_relationships or {}) do
            local a, b, rest = tostring(key):match("^([^|]+)|([^|]+)|?(.*)$")
            if value == true and a then wanted[#wanted + 1] = { "link_refused" .. (rest ~= "" and ":" .. rest or ""), a, b } end
        end
        for key, edit in pairs(graph.edited_pairs or {}) do
            local a, b = tostring(key):match("^([^|]+)|([^|]+)$")
            if a and type(edit) == "table" then wanted[#wanted + 1] = { "link_settled", a, b, edit } end
        end
        table.sort(wanted, function(x, y) return x[1] .. x[2] .. "|" .. x[3] < y[1] .. y[2] .. "|" .. y[3] end)
        local there = {}
        for _, row in ipairs(decisions(self)) do there[row.kind .. "\0" .. self:top(row.subject) .. "\0" .. self:top(row.other)] = row end
        for _, one in ipairs(wanted) do
            local a, b = self:entity(graph, one[2]), self:entity(graph, one[3])
            if a and b then
                local key = one[1] .. "\0" .. a .. "\0" .. b
                local place = self:place(one[4])
                place.exact = nil
                if there[key] and (not one[4] or there[key].known_chapter == place.known_chapter and there[key].known_story == place.known_story) then
                    there[key] = nil
                else
                    if there[key] then M._withdraw(store, there[key]) there[key] = nil end
                    place.kind, place.subject, place.other = one[1], a, b
                    store:add("decision", place)
                    report.added = report.added + 1
                end
            end
        end
        for _, row in pairs(there) do
            M._withdraw(store, row)
            report.withdrawn = report.withdrawn + 1
        end

        -- Notes. Words the reader gave to a pair; numbers of people become entities.
        local owner = "tree:" .. slug
        for _, key in ipairs(NOTES) do put_note(store, owner, key, graph[key]) end
        local words = {}
        for key, entry in pairs(graph.pair_labels or {}) do if some(entry.between) then words[key] = entry.between end end
        put_note(store, owner, "pair_words", next(words) and words or nil)
        for id, person in pairs(graph.people or {}) do
            local notes = {}
            for _, key in ipairs(PERSON_NOTES) do if type(person[key]) ~= "table" and person[key] ~= nil or type(person[key]) == "table" and next(person[key]) then notes[key] = person[key] end end
            local entity = self:entity(graph, id)
            notes.name = person.name -- the one the tree shows, whatever each volume calls them
            if next(notes) then
                notes.person = id
                put_note(store, entity, "tree " .. id, notes)
            end
            if self.noted[entity] ~= self.persons[entity] and self.persons[entity] == id then
                store:put("housekeeping", { owner = entity, key = "person", value = id })
            end
        end
        report.added = report.added + self:learn(graph)
        store:put("housekeeping", { owner = owner, key = "updated_at", value = tostring(graph.updated_at or os.time()) })
    end)
    return report
end

-- Two people made one in the graph: their entities are joined, and each keeps its own links. Without
-- this the links of the first would be withdrawn, and could not come back if the two are parted.
function M._joinMerged(self, graph)
    local fold, joined = require(plugin_path .. "xray_series_graph").foldName, false
    for entity, number in pairs(self.noted) do
        if self:top(entity) == entity and not graph.people[number] then
            for _, row in ipairs(self.store:find("name", { entity_id = entity, kind = "main" })) do
                local keep = not joined and (graph.merged_names or {})[fold(row.text)]
                local other = keep and keep ~= number and graph.people[keep] and self.entities[keep]
                if other and other ~= entity and not self.withdrawn[row.id] and not self.taken[row.id] and not self.above[entity] then
                    self.above[entity] = other
                    self.store:add("link", { kind = "same", nature = "mistake", from_id = entity, to_id = other, source = "reader",
                        known_story = row.known_story, known_chapter = row.known_chapter, known_at = row.known_at })
                    joined = true
                end
            end
            if joined then return M._joinMerged(context(self.store, self.slug), graph) or true end
        end
    end
    return joined
end

function M._withdraw(store, row)
    store:add("decision", { kind = "withdrawn", subject = row.id, known_story = row.known_story, known_chapter = row.known_chapter, known_at = row.known_at })
end

-- Notes on each person the names a merge gave them, for Import.isPerson
function M.mergedNames(graph)
    for name, number in pairs(graph.merged_names or {}) do
        local person = graph.people and graph.people[number]
        if person then
            person.merged = person.merged or {}
            person.merged[name] = true
        end
    end
end

--[[
    Once: a version of 31 December, 15:00, parted sheets whose name belongs to the person by a merge. They go
    back. Such an entity has no number, and its name leads to somebody who is not in those volumes.
]]
function M.rejoinParted(store, slug, graph)
    local owner, count = "tree:" .. slug, 0
    if store:find("housekeeping", { owner = owner, key = "rejoined" })[1] then return 0 end
    local fold = require(plugin_path .. "xray_series_graph").foldName
    store:write(function()
        local self = context(store, slug)
        for id in pairs(self.inside) do
            if self:top(id) == id and not self.persons[id] then
                local target, stories = nil, {}
                for _, row in ipairs(store:find("name", { entity_id = id, kind = "main" })) do
                    if not self.withdrawn[row.id] and not self.taken[row.id] then
                        stories[row.known_story] = true
                        local number = (graph.merged_names or {})[fold(row.text)]
                        target = target or number and self.entities[number]
                    end
                end
                for _, row in ipairs(target and target ~= id and store:find("name", { entity_id = target }) or {}) do
                    if stories[row.known_story] and not self.withdrawn[row.id] and not self.taken[row.id] then target = nil break end
                end
                if target and target ~= id and next(stories) then
                    M._move(self, id, target)
                    count = count + 1
                end
            end
        end
        store:put("housekeeping", { owner = owner, key = "rejoined", value = tostring(count) })
    end)
    return count
end

-- All that is known of one entity is written again for another
function M._move(self, from, to, story)
    local store = self.store
    for _, name in ipairs({ "name", "fact", "event_entity" }) do
        local kept = {}
        for _, old in ipairs(store:find(name, { entity_id = from, known_story = story })) do
            if not self.withdrawn[old.id] and not self.taken[old.id] then kept[#kept + 1] = old end
        end
        for _, old in ipairs(kept) do
            local new = {}
            for column, one in pairs(old) do new[column] = one end
            new.id, new.made_on, new.number, new.made_at, new.entity_id = nil, nil, nil, nil, to
            store:add(name, new)
            M._withdraw(store, old)
        end
    end
    for _, row in ipairs(store:find("housekeeping", { owner = from })) do
        if row.key:sub(1, 6) == "aside " and (not story or row.key:find(story, 1, true)) then
            store:remove("housekeeping", { owner = from, key = row.key })
            store:put("housekeeping", { owner = to, key = row.key, value = row.value })
        end
    end
end

--[[
    Once, on a library filled before 31 December, 15:00: sheets whose old number stood for somebody else were
    given to that person. The rows of that volume go to an entity of their own.
]]
function M.partMistaken(store, slug, graph)
    local parted = 0
    M.mergedNames(graph)
    store:write(function()
        local self = context(store, slug)
        for _, row in ipairs(store:query({ "owner", "key", "value" }, "SELECT owner, key, value FROM housekeeping WHERE key LIKE 'aside % characters'")) do
            local story = row.key:match("^aside (%S+)")
            local value = self.inside[row.owner] and decoded(row.value)
            local person = value and value.graph_id and graph.people[value.graph_id]
            if person and self.number_of[story] then
                local item = { aliases = {} }
                for _, name in ipairs(store:find("name", { entity_id = row.owner, known_story = story })) do
                    if not self.withdrawn[name.id] and not self.taken[name.id] then
                        if name.kind == "main" then item.name = item.name or name.text else table.insert(item.aliases, name.text) end
                    end
                end
                if item.name and not Import.isPerson(item, person) then
                    -- Joined by the import for that number alone
                    for _, link in ipairs(store:find("link", { kind = "same" })) do
                        if not self.withdrawn[link.id] and link.source == "import" and link.from_id == row.owner then M._withdraw(store, link) end
                    end
                    local elsewhere
                    for _, name in ipairs(store:find("name", { entity_id = row.owner })) do if name.known_story ~= story then elsewhere = true end end
                    if elsewhere then
                        local id = store:add("entity", { scope_kind = "series", scope_id = slug })
                        M._move(self, row.owner, id, story)
                        if #store:find("fact", { entity_id = id, field = "kind" }) == 0 then
                            local place = first_row(store, id)
                            store:add("fact", { entity_id = id, field = "kind", value = "person", source = "import", known_story = place.known_story,
                                known_chapter = place.known_chapter, known_at = place.known_at })
                        end
                        value.graph_id = nil
                        store:put("housekeeping", { owner = id, key = row.key, value = json().encode(value) })
                    else
                        value.graph_id = nil
                        store:put("housekeeping", { owner = row.owner, key = row.key, value = json().encode(value) })
                    end
                    parted = parted + 1
                end
            end
        end
    end)
    return parted
end

-- names = { keep, removed, name }: as in the record of the merge
function M.forgetMerge(store, slug, names)
    if not slug or not M.has(store, slug) then return end
    local owner, fold = "tree:" .. slug, require(plugin_path .. "xray_series_graph").foldName
    local notes = {}
    M.notes(store, slug, notes)
    local merges = {}
    for _, merge in ipairs(notes.entity_merges or {}) do
        if fold(merge.removed) ~= fold(names.removed) then merges[#merges + 1] = merge end
    end
    put_note(store, owner, "entity_merges", #merges > 0 and merges or nil)
    if notes.merged_names then
        notes.merged_names[fold(names.removed)] = nil
        put_note(store, owner, "merged_names", next(notes.merged_names) and notes.merged_names or nil)
    end
    -- The picture of the tree is older than this: it will be made again
    store:put("housekeeping", { owner = owner, key = "updated_at", value = tostring(os.time()) .. ".1" })
end

function M.has(store, slug)
    return store:find("housekeeping", { owner = "tree:" .. slug, key = "updated_at" })[1] ~= nil
end

-- ---------------------------------------------------------------------------------------------
-- From links to a graph
-- ---------------------------------------------------------------------------------------------

local function earlier(a, b)
    if not a then return b end
    if not b then return a end
    if a.book_index ~= b.book_index then return a.book_index < b.book_index and a or b end
    if a.chapter_index ~= b.chapter_index then return a.chapter_index < b.chapter_index and a or b end
    return a.chapter_pct <= b.chapter_pct and a or b
end

-- What the reader decided about who is who. Needed before the sheets are fed in.
function M.notes(store, slug, graph)
    for _, row in ipairs(store:find("housekeeping", { owner = "tree:" .. slug })) do
        if row.key ~= "pair_words" and row.key ~= "updated_at" and row.key ~= "rejoined" then graph[row.key] = decoded(row.value) end
    end
end

-- The people of a graph, before the sheets fill them: { number = { id, name } }
function M.people(store, slug)
    local self, out = context(store, slug), {}
    local best = {}
    for _, row in ipairs(store:find("name", { kind = "main" })) do
        local id = self.inside[row.entity_id] and self:top(row.entity_id)
        local number = id and self.persons[id]
        -- A number only a sheet carries, and that no graph knew, is left to be given again
        if number and next(self.noted) and not self.noted[id] then number = nil end
        if number and not self.withdrawn[row.id] and not self.taken[row.id] then
            local own = row.entity_id == id
            if not best[number] or (own and not best[number].own) then best[number] = { own = own, name = row.text } end
        end
    end
    for number, one in pairs(best) do out[number] = { id = number, name = one.name, aliases = {}, books = {} } end
    local seen = {}
    for _, row in ipairs(store:find("name")) do
        local person = self.inside[row.entity_id] and out[self.persons[self:top(row.entity_id)]]
        if person and row.kind ~= "refused" and not self.withdrawn[row.id] and not self.taken[row.id] and not seen[person.id .. "\0" .. row.key] then
            seen[person.id .. "\0" .. row.key] = true
            table.insert(person.aliases, row.text)
        end
    end
    -- Not in the sheets as such: the code of the sex decides on "his" and "her"
    for _, row in ipairs(store:find("fact", { field = "sex" })) do
        local person = self.inside[row.entity_id] and out[self.persons[self:top(row.entity_id)]]
        if person and not self.withdrawn[row.id] and not self.taken[row.id] and (not person.sex or row.source == "reader") then person.sex = row.value end
    end
    for _, row in ipairs(store:query({ "owner", "key", "value" }, "SELECT owner, key, value FROM housekeeping WHERE key LIKE 'tree %'")) do
        local notes = self.inside[row.owner] and decoded(row.value)
        local person = notes and out[self.persons[self:top(row.owner)]]
        if person and notes.person == person.id and some(notes.name) then person.name = notes.name end
        if person then for _, key in ipairs(PERSON_NOTES) do if person[key] == nil then person[key] = notes[key] end end end
    end
    return out
end

-- Families, ties and decisions, worked out from the rows. graph.people holds the people already.
function M.fill(store, slug, graph)
    local self = context(store, slug)
    local rows, parts = self:standing()
    local function person(id)
        local number = self.persons[self:top(id)]
        return number and graph.people[number] and number
    end
    local parents_of, unions, siblings, children, ties, shared, married = {}, {}, {}, {}, {}, {}, {}
    for _, row in ipairs(rows) do
        local from, to = person(row.from_id), person(row.to_id)
        if from and to and from ~= to then
            if row.kind == "parent" then
                if not parents_of[from] then parents_of[from] = {} children[#children + 1] = from end
                if not parents_of[from][to] then parents_of[from][to] = row end
            elseif row.kind == "union" then
                unions[#unions + 1] = { from, to, row }
                married[from .. "|" .. to], married[to .. "|" .. from] = true, true
            elseif row.kind == "kin" and row.degree == "sibling" then
                siblings[#siblings + 1] = { from, to, row }
            elseif row.kind == "tie" then
                ties[#ties + 1] = { from, to, row }
            elseif row.kind == "word" then
                shared[#shared + 1] = { from, to, row }
            end
        end
    end

    local families, by_key, count = {}, {}, 0
    local function family(a, b)
        if b and b < a then a, b = b, a end
        local key = a .. "|" .. (b or "")
        if by_key[key] then return by_key[key] end
        count = count + 1
        local one = { id = "F" .. count, children = {} }
        local first, second = graph.people[a], b and graph.people[b]
        if second then
            local swap = first.sex == "F" and second.sex ~= "F" or second.sex == "M" and first.sex ~= "M"
            one.husb, one.wife = swap and b or a, swap and a or b
        elseif first.sex == "F" then one.wife = a else one.husb = a end
        families[one.id], by_key[key] = one, one
        return one
    end
    for _, union in ipairs(unions) do
        local one = family(union[1], union[2])
        local gate = self:gate(union[3])
        one.visible_from = earlier(one.visible_from, gate)
        one.quote, one.note = one.quote or union[3].passage, one.note or union[3].note
    end
    for _, child in ipairs(children) do
        local list = {}
        for parent, row in pairs(parents_of[child]) do list[#list + 1] = { parent, row } end
        table.sort(list, function(a, b) return a[2].number < b[2].number end)
        -- Two parents who are married: their family. Else one family for each: having a child together
        -- does not make a couple, and nobody said so.
        local groups = {}
        if #list > 1 and married[list[1][1] .. "|" .. list[2][1]] then groups[1] = { list[1], list[2] }
        else for i, parent in ipairs(list) do groups[i] = { parent } end end
        for _, group in ipairs(groups) do
            local one = family(group[1][1], group[2] and group[2][1])
            local row, gate = group[1][2], nil
            for _, parent in ipairs(group) do gate = earlier(gate, self:gate(parent[2])) end
            table.insert(one.children, { id = child, visible_from = gate, quote = row.passage, note = row.note })
            one.visible_from = earlier(one.visible_from, gate)
            if not one.quote then one.quote = row.passage end
        end
    end
    -- Brothers and sisters without a known parent: the rows of one group begin with the same person
    local group_of = {}
    for _, pair in ipairs(siblings) do
        local a, b, row = pair[1], pair[2], pair[3]
        local gate, one = self:gate(row), group_of[a]
        if not one then
            count = count + 1
            one = { id = "F" .. count, children = { { id = a, visible_from = gate, quote = row.passage, note = row.note } }, quote = row.passage }
            families[one.id], group_of[a] = one, one
        end
        table.insert(one.children, { id = b, visible_from = gate, quote = row.passage, note = row.note })
        one.children[1].visible_from = earlier(one.children[1].visible_from, gate)
        one.visible_from = earlier(one.visible_from, gate)
    end
    graph.families, graph.next_fam = families, count + 1

    graph.associations = {}
    for _, tie in ipairs(ties) do
        local row = tie[3]
        local one = { from = tie[1], to = tie[2], rela = row.word_from, to_role = row.word_to, between_label = row.word_both, from_role = row.said,
            label = row.label, note = row.note, quote = row.passage, visible_from = self:gate(row) }
        for _, part in ipairs(parts[row.id] or {}) do
            one.aspects = one.aspects or {}
            table.insert(one.aspects, { text = part.word_from, visible_from = part.nature ~= "kept" and self:gate(part) or nil,
                kept = part.nature == "kept" or nil, unknown = part.nature == "undated" or nil })
        end
        table.insert(graph.associations, one)
    end

    graph.deleted_relationships, graph.edited_pairs = {}, {}
    for _, row in ipairs(decisions(self)) do
        local a, b = person(row.subject), person(row.other)
        if a and b and a ~= b then
            if row.kind == "link_settled" then
                graph.edited_pairs[a < b and a .. "|" .. b or b .. "|" .. a] = { book_index = self.number_of[row.known_story], chapter_index = row.known_chapter }
            else
                local rest = row.kind:match("^link_refused:(.*)$")
                graph.deleted_relationships[a .. "|" .. b .. (rest and "|" .. rest or "")] = true
            end
        end
    end
    local owner, words = "tree:" .. slug, nil
    for _, row in ipairs(store:find("housekeeping", { owner = owner })) do
        if row.key == "pair_words" then words = decoded(row.value)
        elseif row.key == "rejoined" then -- a mark for the library alone
        elseif row.key == "updated_at" then graph.updated_at = tonumber(row.value)
        else graph[row.key] = decoded(row.value) end
    end
    for _, person in pairs(graph.people) do
        local aliases = {}
        for _, name in ipairs(person.aliases or {}) do if Import.fold(name) ~= Import.fold(person.name) then aliases[#aliases + 1] = name end end
        person.aliases = aliases
    end
    graph.pair_labels = {}
    for key, between in pairs(words or {}) do
        local a, b = tostring(key):match("^([^|]+)|([^|]+)$")
        if a and graph.people[a] and graph.people[b] then graph.pair_labels[key] = { a = a, b = b, aspects = {}, between = between } end
    end
    for _, word in ipairs(shared) do
        local a, b = word[1], word[2]
        if b < a then a, b = b, a end
        local key = a .. "|" .. b
        graph.pair_labels[key] = graph.pair_labels[key] or { a = a, b = b, aspects = {} }
        table.insert(graph.pair_labels[key].aspects, { text = word[3].word_both, visible_from = self:gate(word[3]) })
    end
    return graph
end

return M
