--[[
    Writes docs/store-schema.json, the tables as data, and docs/model-cases.json: small invented libraries, questions, and the answers of this plugin
    (xray_view.lua, xray_tree.lua, xray_model_rules.lua). The website runs the same questions on its own code:
    two programs that agree on every case follow the same rules. See docs/model-cases.md.

    luajit tools/make_model_cases.lua            writes the file
    spec/xray_model_cases_spec.lua               checks that the file still says what the plugin does

    An answer written by hand (the last argument of ask) is compared at once: the file never holds a mistake
    of the plugin that somebody had thought of.
]]
package.path = "xray.koplugin/?.lua;?.lua;" .. package.path
if not package.loaded["spec.spec_helper"] and not package.loaded["spec/spec_helper"] then require("spec/spec_helper") end
local SQ3 = dofile("spec/support/sqlite.lua")
local Store, Schema = require("xray_store"), require("xray_store_schema")
local View, Tree, Rules, Import = require("xray_view"), require("xray_tree"), require("xray_model_rules"), require("xray_store_import")

local M = {}

-- Same text for the same content, so that a change of the file is a change of the rules
local function encode(value, indent)
    local kind = type(value)
    if kind == "table" then
        local parts, inner = {}, indent .. " "
        if #value > 0 or value.__list then
            for i, item in ipairs(value) do parts[i] = encode(item, inner) end
            if #parts == 0 then return "[]" end
            local flat = "[" .. table.concat(parts, ", ") .. "]"
            if #flat < 150 and not flat:find("\n", 1, true) then return flat end
            return "[\n" .. inner .. table.concat(parts, ",\n" .. inner) .. "\n" .. indent .. "]"
        end
        local keys = {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys)
        for i, key in ipairs(keys) do parts[i] = encode(key, inner) .. ": " .. encode(value[key], inner) end
        local flat = "{" .. table.concat(parts, ", ") .. "}"
        if #flat < 200 and not flat:find("\n", 1, true) then return flat end
        return "{\n" .. inner .. table.concat(parts, ",\n" .. inner) .. "\n" .. indent .. "}"
    elseif kind == "string" then
        return '"' .. value:gsub('[%c"\\]', function(c)
            return ({ ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n" })[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    elseif kind == "number" then
        return value == math.floor(value) and string.format("%d", value) or (string.format("%.6f", value):gsub("0+$", ""))
    elseif value == nil then return "null" end
    return tostring(value)
end
local function list(items) items.__list = true return items end
local function sorted(items) table.sort(items) return list(items) end

local cases

local Case = {}
Case.__index = Case

function Case:book(id, more)
    more = more or {}
    self.store:put("book", { id = "book-" .. id, title = id, series_id = more.series, series_number = more.number })
    self.store:put("story", { id = id, book_id = "book-" .. id, number = 1 })
end
function Case:add(name, at, row, replaced)
    row.known_story, row.known_chapter, row.known_at = at[1], at[2], at[3] or 0
    if Schema.by_name[name].said then row.source = row.source or "ai" end
    return self.store:add(name, row, replaced)
end
-- An entity with a main name and a kind. label: how the questions call it.
function Case:entity(label, at, more)
    more = more or {}
    local id = self.store:add("entity", { scope_kind = more.scope or "story", scope_id = more.scope_id or at[1] })
    self.labels[label] = id
    self:add("name", at, { entity_id = id, text = more.name or label, key = Import.fold(more.name or label), kind = "main" })
    self:add("fact", at, { entity_id = id, field = "kind", value = more.kind or "person" })
    if more.sex then self:add("fact", at, { entity_id = id, field = "sex", value = more.sex }) end
    return id
end
function Case:name(label, at, text, more)
    local row = { entity_id = self.labels[label], text = text, key = Import.fold(text), kind = "alias" }
    for k, v in pairs(more or {}) do row[k] = v end
    return self:add("name", at, row)
end
function Case:fact(label, at, field, value, more, replaced)
    local row = { entity_id = self.labels[label], field = field, value = value }
    for k, v in pairs(more or {}) do row[k] = v end
    return self:add("fact", at, row, replaced)
end
function Case:link(kind, a, b, at, more, replaced)
    local row = { kind = kind, from_id = self.labels[a], to_id = self.labels[b] }
    for k, v in pairs(more or {}) do row[k] = v end
    return self:add("link", at, row, replaced)
end
function Case:withdraw(id, at) return self:add("decision", at, { kind = "withdrawn", subject = id }) end
function Case:read(story, chapter, at) self.store:put("reading", { story_id = story, chapter = chapter, at = at }) end
-- What follows is written on another device
function Case:on(device)
    if #self.store:find("device", { id = device }) == 0 then self.store:put("device", { id = device, received = 0, version = Schema.VERSION, mine = 0 }) end
    self.store.device = device
end

local function link_out(link)
    local out = {}
    for _, key in ipairs({ "id", "kind", "from_id", "to_id", "nature", "degree", "word_from", "word_to", "word_both", "since", "until", "part_of" }) do out[key] = link[key] end
    return out
end
local function by_id(rows)
    table.sort(rows, function(a, b) return a.id < b.id end)
    return list(rows)
end

-- Every question a program must be able to answer. view: at the place asked. q: its arguments.
local ANSWERS = {
    known = function(view, q) return view:isKnown(q.entity) end,
    entities = function(view, q)
        local out, seen = {}, {}
        for _, id in ipairs(view:entities(q.kind)) do
            if not seen[id] then seen[id] = true out[#out + 1] = view:nameOf(id) end
        end
        return sorted(out)
    end,
    main_name = function(view, q) return view:nameOf(q.entity) end,
    names = function(view, q) return list(view:names(q.entity)) end,
    stands_for = function(view, q) return view:one(q.entity) end,
    one = function(view, q) return view:one(q.entity) == view:one(q.other) end,
    fact = function(view, q) return (view:fact(q.entity, q.field, q.story)) end,
    facts = function(view, q)
        local out = {}
        for i, row in ipairs(view:facts(q.entity, q.field)) do out[i] = row.value end
        return sorted(out)
    end,
    by_story = function(view, q)
        local out = {}
        for i, one in ipairs(view:factByStory(q.entity, q.field)) do out[i] = { story = one.story, value = one.value } end
        return list(out)
    end,
    links = function(view, q)
        local out = {}
        for i, link in ipairs(view:links(q.kind, q.entity)) do
            out[i] = link_out(link)
            out[i].from_id, out[i].to_id = nil, nil
            out[i].from, out[i].to = view:nameOf(link.from_id), view:nameOf(link.to_id)
        end
        return by_id(out)
    end,
    events = function(view, q)
        local out = {}
        for i, event in ipairs(view:events(q.story)) do out[i] = { id = event.id, summary = event.summary } end
        return list(out)
    end,
    parts = function(view, q)
        local out = {}
        for i, part in ipairs(view:partsOf(q.event)) do out[i] = part.summary end
        return list(out)
    end,
    took_part = function(view, q)
        local out = {}
        for i, id in ipairs(view:tookPart(q.event, q.role)) do out[i] = view:nameOf(id) end
        return sorted(out)
    end,
    said_in = function(view, q) return sorted(view:saidIn(q.event, q.role)) end,
    tree = function(view)
        local tree, families, ties, words = Tree.at(view), {}, {}, {}
        local function named(ids)
            local out = {}
            for i, id in ipairs(ids) do out[i] = view:nameOf(id) end
            table.sort(out)
            return out
        end
        for i, one in ipairs(tree.families) do families[i] = table.concat(named(one.parents), " + ") .. " > " .. table.concat(named(one.children), ", ") end
        for i, one in ipairs(tree.ties) do
            local tie, said = one.link, {}
            for n, part in ipairs(one.parts) do said[n] = part.word_from end
            ties[i] = view:nameOf(tie.from_id) .. " > " .. view:nameOf(tie.to_id) .. ": " .. (tie.word_from or tie.word_both)
                .. (#said > 0 and " (" .. table.concat(said, ", ") .. ")" or "")
        end
        for i, word in ipairs(tree.words) do words[i] = table.concat(named({ word.from_id, word.to_id }), " + ") .. ": " .. word.word_both end
        return { families = sorted(families), ties = sorted(ties), words = sorted(words) }
    end,
    conflicts = function(view)
        local out = {}
        for i, one in ipairs(view:conflicts()) do
            out[i] = { entity = view:nameOf(one.entity) or one.entity, other = one.other and view:nameOf(one.other), field = one.field, link = one.link, deleted = one.deleted, emptied = one.emptied, rows = sorted(one.rows) }
        end
        table.sort(out, function(a, b) return encode(a, "") < encode(b, "") end)
        return list(out)
    end,
    may_link = function(view, q)
        local ok, why = Rules.check({ kind = q.kind, from_id = q.from, to_id = q.to, nature = q.nature, degree = q.degree }, view)
        return ok and "yes" or why
    end,
}

-- Where the order of the answer is part of it
local ORDERED = { names = true, events = true, by_story = true, parts = true }

local function same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    return encode(a, "") == encode(b, "")
end

-- at = { story, chapter, how far, whole }. what: a question. args: entities by their label.
function Case:ask(at, what, args, expected)
    local q = {}
    for key, value in pairs(args or {}) do q[key] = value end
    for _, key in ipairs({ "entity", "other", "from", "to" }) do q[key] = q[key] and assert(self.labels[q[key]], q[key]) end
    local place = { story = at[1], chapter = at[2], at = at[3] or 0, whole = at[4] or nil }
    local view = View.new(self.store, place)
    local answer = ANSWERS[what](view, q)
    local by_hand = expected ~= nil
    if by_hand then
        if what == "tree" then for _, key in ipairs({ "families", "ties", "words" }) do expected[key] = list(expected[key] or {}) end
        elseif type(expected) == "table" then list(expected) end
        if expected == "nothing" then expected = nil end
        if not same(answer, expected) then
            error(("%s: %s at %s %s/%s: expected %s, the plugin says %s"):format(self.title, what, at[1], at[2], at[3] or 0,
                encode(expected, ""), encode(answer, "")), 0)
        end
    end
    q.at, q.ask, q.answer = place, what, answer
    if answer == nil then q.answer_is_nothing = true
    elseif type(answer) == "table" and answer.__list then q.ordered = ORDERED[what] or false
    elseif what == "fact" then q.row = select(2, view:fact(q.entity, q.field, q.story)).id end
    q.by_hand = by_hand or nil
    self.questions[#self.questions + 1] = q
end

local function case(name, why, work)
    local clock = 1798700000
    local store = Store.open(":memory:", { SQ3 = SQ3, now = function() clock = clock + 1 return clock end })
    store:put("device", { id = store.device, received = 0, version = Schema.VERSION, mine = 0 })
    local self = setmetatable({ store = store, title = name, labels = {}, questions = {} }, Case)
    self:on("tablet")
    work(self)
    -- The file holds the rows as they are at the end: every answer must be true of them
    for _, q in ipairs(self.questions) do
        if q.at and not same(ANSWERS[q.ask](View.new(store, q.at), q), q.answer) then error(name .. ": an answer changed as rows were added: " .. q.ask, 0) end
    end
    local rows = {}
    for _, tbl in ipairs(Schema.tables) do
        if tbl.name ~= "device" and tbl.name ~= "kin_word" and tbl.name ~= "chapter" then
            local found = store:find(tbl.name)
            if #found > 0 then rows[tbl.name] = list(found) end
        end
    end
    store:close()
    cases[#cases + 1] = { name = name, why = why, entities = self.labels, rows = rows, questions = list(self.questions) }
end

function M.make()
    cases = {}

    case("which book is open", "Earlier volumes count as read, later ones do not exist, and stories of a collection stay apart.", function(c)
        for i, id in ipairs({ "v1", "v2", "v3", "v4" }) do c:book(id, { series = "saga", number = i }) end
        c.store:put("book", { id = "tales", title = "Tales" })
        c.store:put("story", { id = "tale1", book_id = "tales", number = 1 })
        c.store:put("story", { id = "tale8", book_id = "tales", number = 8 })
        c:read("v2", 3, 0) c:read("v4", 16, 0.4) c:read("tale1", 2, 0.5) c:read("tale8", 99, 1)
        for _, one in ipairs({ { "Ada", "v1", 8 }, { "Ben", "v2", 9 }, { "Cleo", "v4", 2 }, { "Dan", "v4", 16, 0.2 }, { "Eva", "v4", 16, 0.4 }, { "Finn", "v4", 16, 0.9 }, { "Gus", "v4", 20, 0.1 } }) do
            c:entity(one[1], { one[2], one[3], one[4] }, { scope = "series", scope_id = "saga" })
        end
        c:entity("Hana", { "tale8", 1 }) c:entity("Ivo", { "tale1", 3 }, { scope = "book", scope_id = "tales" })
        c:entity("Jan", { "tale8", 1 }, { scope = "book", scope_id = "tales" }) c:entity("Kim", { "tale1", 1 }, { scope = "book", scope_id = "tales" })
        c:ask({ "v4", 16, 0.4 }, "entities", {}, { "Ada", "Ben", "Cleo", "Dan", "Eva" })
        c:ask({ "v1", 5 }, "entities", {}, {})
        c:ask({ "v1", 8 }, "entities", {}, { "Ada" })
        c:ask({ "v1", 5, 0, true }, "entities", {}, { "Ada" })
        c:ask({ "v3", 1 }, "entities", {}, { "Ada", "Ben" })
        c:ask({ "v4", 1, 0, true }, "entities", {}, { "Ada", "Ben", "Cleo", "Dan", "Eva", "Finn", "Gus" })
        c:ask({ "tale1", 2, 0.5 }, "entities", {}, { "Jan", "Kim" })
        c:ask({ "tale8", 1 }, "entities", {}, { "Hana", "Jan", "Kim" })
    end)

    case("one person in two series", "Shared by the reader. Each series shows the other one only up to the place reached there.", function(c)
        c:book("saga-1", { series = "saga", number = 1 }) c:book("other-1", { series = "other", number = 1 })
        c:entity("Queen", { "saga-1", 1 }, { scope = "library", scope_id = "library", sex = "F" })
        c:entity("Page", { "saga-1", 1 }, { scope = "series", scope_id = "saga" })
        c:fact("Queen", { "saga-1", 3 }, "role", "regent")
        c:name("Queen", { "other-1", 2 }, "Queen", { kind = "main" })
        c:fact("Queen", { "other-1", 8 }, "role", "exile")
        c:read("saga-1", 9, 1)
        c:ask({ "other-1", 2 }, "fact", { entity = "Queen", field = "role" }, "regent")
        c:ask({ "other-1", 8 }, "fact", { entity = "Queen", field = "role" }, "exile")
        c:ask({ "other-1", 8 }, "known", { entity = "Page" }, false)
    end)

    case("one person in two series, one not opened", "Nothing is known of a series that was never read here.", function(c)
        c:book("saga-1", { series = "saga", number = 1 }) c:book("other-1", { series = "other", number = 1 })
        c:entity("Queen", { "saga-1", 1 }, { scope = "library", scope_id = "library" })
        c:fact("Queen", { "saga-1", 3 }, "role", "regent")
        c:name("Queen", { "other-1", 2 }, "The Queen", { kind = "main" })
        c:ask({ "other-1", 1 }, "known", { entity = "Queen" }, false)
        c:ask({ "other-1", 2 }, "names", { entity = "Queen" }, { "The Queen" })
        c:ask({ "other-1", 2 }, "fact", { entity = "Queen", field = "role" }, "nothing")
    end)

    case("names", "The main name first. The reader's choice wins. A refused name goes, in any script.", function(c)
        c:book("n")
        c:entity("Hugo", { "n", 1 })
        c:name("Hugo", { "n", 1 }, "the Bear") c:name("Hugo", { "n", 5, 0.5 }, "Lord Hugo") c:name("Hugo", { "n", 2 }, "THE BEAR")
        c:name("Hugo", { "n", 6 }, "The bear", { kind = "refused", source = "reader" })
        c:entity("Élodie", { "n", 1 }) c:name("Élodie", { "n", 1 }, "ÉLODIE")
        c:entity("Иван", { "n", 1 }) c:name("Иван", { "n", 1 }, "ИВАН") c:name("Иван", { "n", 1 }, "Ваня")
        c:entity("山田", { "n", 1 }) c:name("山田", { "n", 1 }, "やまだ")
        c:entity("Old name", { "n", 1 }) c:name("Old name", { "n", 1 }, "My name", { kind = "main", source = "reader" }) c:name("Old name", { "n", 9 }, "Later name", { kind = "main" })
        c:entity("Œdipe", { "n", 1 }) c:name("Œdipe", { "n", 1 }, "œDIPE") c:name("Œdipe", { "n", 1 }, " \tŒDIPE ") c:name("Œdipe", { "n", 1 }, "Œdipe\194\160")
        c:ask({ "n", 1 }, "names", { entity = "Œdipe" }, { "Œdipe", "Œdipe\194\160" })
        -- Taken out of the lists by the reader, for the tree and the website. The book may still say it. Never the main name
        c:entity("Rosa", { "n", 1 }) c:name("Rosa", { "n", 2 }, "Madam") c:name("Rosa", { "n", 3 }, "Rosie") c:name("Rosa", { "n", 3 }, "Rose")
        c:add("decision", { "n", 1 }, { kind = "name_hidden", subject = c.labels.Rosa, other = "madam" })
        c:add("decision", { "n", 1 }, { kind = "name_hidden", subject = c.labels.Rosa, other = "Rosa" })
        c:withdraw(c:add("decision", { "n", 1 }, { kind = "name_hidden", subject = c.labels.Rosa, other = "Rose" }), { "n", 1 })
        c:ask({ "n", 9 }, "names", { entity = "Rosa" }, { "Rosa", "Rosie", "Rose" })
        c:ask({ "n", 0 }, "known", { entity = "Hugo" }, false)
        c:ask({ "n", 1 }, "names", { entity = "Hugo" }, { "Hugo", "the Bear" })
        c:ask({ "n", 5, 0.4 }, "names", { entity = "Hugo" }, { "Hugo", "the Bear" })
        c:ask({ "n", 5, 0.5 }, "names", { entity = "Hugo" }, { "Hugo", "the Bear", "Lord Hugo" })
        c:ask({ "n", 6 }, "names", { entity = "Hugo" }, { "Hugo", "Lord Hugo" })
        c:ask({ "n", 1 }, "names", { entity = "Élodie" }, { "Élodie" })
        c:ask({ "n", 1 }, "names", { entity = "Иван" }, { "Иван", "Ваня" })
        c:ask({ "n", 1 }, "names", { entity = "山田" }, { "山田", "やまだ" })
        c:ask({ "n", 9 }, "main_name", { entity = "Old name" }, "My name")
    end)

    case("which value holds", "For what never changes, the best source. For what does, the latest place, and the reader first at the same place.", function(c)
        c:book("f")
        c:entity("Hugo", { "f", 1 })
        local banker = c:fact("Hugo", { "f", 2 }, "role", "banker")
        c:fact("Hugo", { "f", 2 }, "role", "notary", { source = "reader" }, { banker })
        c:fact("Hugo", { "f", 9 }, "role", "prisoner")
        c:fact("Hugo", { "f", 2 }, "birth_date", "1280", { source = "reader" }) c:fact("Hugo", { "f", 9 }, "birth_date", "1290")
        c:fact("Hugo", { "f", 3 }, "birth_place", "Dover") c:fact("Hugo", { "f", 1 }, "birth_place", "York", { source = "verified" })
        c:fact("Hugo", { "f", 4, 0.5 }, "status", "ill") c:fact("Hugo", { "f", 4, 0.5 }, "status", "well", { source = "reader" })
        c:fact("Hugo", { "f", 6 }, "occupation", "first said") c:fact("Hugo", { "f", 6 }, "occupation", "then said")
        c:fact("Hugo", { "f", 2 }, "quote", "Yes.") c:fact("Hugo", { "f", 7 }, "quote", "No.")
        c:ask({ "f", 1 }, "fact", { entity = "Hugo", field = "role" }, "nothing")
        c:ask({ "f", 5 }, "fact", { entity = "Hugo", field = "role" }, "notary")
        c:ask({ "f", 9 }, "fact", { entity = "Hugo", field = "role" }, "prisoner")
        c:ask({ "f", 9 }, "fact", { entity = "Hugo", field = "birth_date" }, "1280")
        c:ask({ "f", 9 }, "fact", { entity = "Hugo", field = "birth_place" }, "York")
        c:ask({ "f", 9 }, "fact", { entity = "Hugo", field = "status" }, "well")
        c:ask({ "f", 9 }, "fact", { entity = "Hugo", field = "occupation" }, "then said")
        c:ask({ "f", 3 }, "facts", { entity = "Hugo", field = "quote" }, { "Yes." })
        c:ask({ "f", 7 }, "facts", { entity = "Hugo", field = "quote" }, { "No.", "Yes." })
    end)

    case("two devices at the same place", "The same source and place on two devices: both choose the same one, without looking at a clock.", function(c)
        c:book("d")
        c:entity("Hugo", { "d", 1 })
        c:on("site") c:fact("Hugo", { "d", 3 }, "role", "written on the site")
        c:on("tablet") c:fact("Hugo", { "d", 3 }, "role", "written on the tablet")
        c:on("site") c:fact("Hugo", { "d", 3 }, "role", "written last, on the site")
        c:ask({ "d", 3 }, "fact", { entity = "Hugo", field = "role" }, "written on the tablet")
    end)

    case("numbers are numbers, ids are text", "Row 10 was made after row 9. But the smallest id, which stands for a group, is the first as text: tablet:10 comes before tablet:9.", function(c)
        c:book("i")
        c:entity("Hugo", { "i", 1 })
        for number = 4, 8 do c:fact("Hugo", { "i", 2 }, "role", "row " .. number) end
        for _, label in ipairs({ "Nine", "Ten" }) do c.labels[label] = c.store:add("entity", { scope_kind = "story", scope_id = "i" }) end
        for _, label in ipairs({ "Nine", "Ten" }) do
            c:name(label, { "i", 1 }, label, { kind = "main" }) c:fact(label, { "i", 1 }, "kind", "person")
        end
        c:link("same", "Ten", "Nine", { "i", 5 }, { nature = "mistake" })
        c:ask({ "i", 2 }, "fact", { entity = "Hugo", field = "role" }, "row 8")
        c:ask({ "i", 4 }, "stands_for", { entity = "Nine" }, "tablet:9")
        c:ask({ "i", 5 }, "stands_for", { entity = "Nine" }, "tablet:10")
        c:ask({ "i", 5 }, "main_name", { entity = "Ten" }, "Nine")
        c:entity("Rosa", { "i", 1 })
        while c.store:find("device", { id = "tablet" })[1].received < 98 do c:fact("Hugo", { "i", 3 }, "quote", "Filler.") end
        c:fact("Rosa", { "i", 2 }, "role", "row 99") c:fact("Rosa", { "i", 2 }, "role", "row 100")
        c:ask({ "i", 2 }, "fact", { entity = "Rosa", field = "role" }, "row 100")
    end)

    case("one text for each volume", "The open volume first, then backwards.", function(c)
        for i, id in ipairs({ "v1", "v2", "v3" }) do c:book(id, { series = "saga", number = i }) end
        c:entity("Hugo", { "v1", 1 }, { scope = "series", scope_id = "saga" })
        c:fact("Hugo", { "v1", 1 }, "description", "one, early") c:fact("Hugo", { "v1", 30 }, "description", "one, late")
        c:fact("Hugo", { "v2", 2 }, "description", "two") c:fact("Hugo", { "v3", 4 }, "description", "three") c:fact("Hugo", { "v3", 12 }, "description", "three, later")
        c:ask({ "v3", 5 }, "by_story", { entity = "Hugo", field = "description" }, { { story = "v3", value = "three" }, { story = "v2", value = "two" }, { story = "v1", value = "one, late" } })
        c:ask({ "v3", 5 }, "fact", { entity = "Hugo", field = "description" }, "three")
        c:ask({ "v3", 1 }, "fact", { entity = "Hugo", field = "description" }, "two")
        c:ask({ "v1", 5 }, "fact", { entity = "Hugo", field = "description" }, "one, early")
        c:ask({ "v3", 5 }, "fact", { entity = "Hugo", field = "description", story = "v1" }, "one, late")
    end)

    case("rows that take the place of others", "A replaced row still holds before the place of the new one. A row taken back does not bring the older one back.", function(c)
        c:book("r")
        c:entity("Tom", { "r", 1 }, { sex = "M" }) c:entity("Clara", { "r", 1 }, { sex = "F" }) c:entity("Karl", { "r", 1 })
        local wed = c:link("union", "Tom", "Clara", { "r", 2 }, { nature = "marriage", since = "1310" })
        c:link("union", "Tom", "Clara", { "r", 9 }, { nature = "marriage", since = "1310", ["until"] = "1322" }, { wed })
        local ally = c:link("tie", "Tom", "Karl", { "r", 2 }, { nature = "alliance", word_both = "allies" })
        c:link("tie", "Tom", "Karl", { "r", 11 }, { nature = "conflict", word_both = "enemies" }, { ally })
        local one = c:fact("Karl", { "r", 3 }, "role", "smith")
        local two = c:fact("Karl", { "r", 3 }, "role", "baker", nil, { one })
        c:withdraw(two, { "r", 3 })
        local gone = c:fact("Karl", { "r", 4 }, "quote", "Never said.")
        c:withdraw(gone, { "r", 4 })
        c:ask({ "r", 1 }, "links", { kind = "union" }, {})
        c:ask({ "r", 5 }, "links", { kind = "union" })
        c:ask({ "r", 9 }, "links", { kind = "union" })
        c:ask({ "r", 5 }, "links", { kind = "tie", entity = "Karl" })
        c:ask({ "r", 11 }, "links", { kind = "tie", entity = "Karl" })
        c:ask({ "r", 5 }, "fact", { entity = "Karl", field = "role" }, "nothing")
        c:ask({ "r", 5 }, "facts", { entity = "Karl", field = "quote" }, {})
    end)

    case("a wrong merge undone", "What was learnt while they were joined goes to the one the text named. No row is changed.", function(c)
        c:book("m")
        c:entity("Count", { "m", 1 }) c:entity("Baron", { "m", 1 })
        c:fact("Count", { "m", 1 }, "role", "lord of the north")
        local merge = c:link("same", "Baron", "Count", { "m", 1 }, { nature = "mistake" })
        c:fact("Count", { "m", 6 }, "role", "ruined", { named_as = "baron" })
        c:link("same", "Baron", "Count", { "m", 1 }, { nature = "not", source = "reader" }, { merge })
        c:ask({ "m", 6 }, "entities", {}, { "Baron", "Count" })
        c:ask({ "m", 6 }, "fact", { entity = "Count", field = "role" }, "lord of the north")
        c:ask({ "m", 6 }, "fact", { entity = "Baron", field = "role" }, "ruined")
        c:ask({ "m", 6 }, "one", { entity = "Count", other = "Baron" }, false)
    end)

    case("joined entities", "By mistake from the start, or revealed later. Whatever the direction, all are one, and the name is the one the links lead to.", function(c)
        c:book("j")
        c:entity("King", { "j", 1 }) c:entity("Stranger", { "j", 2 })
        c:fact("Stranger", { "j", 2 }, "role", "guest at the inn")
        c:link("same", "Stranger", "King", { "j", 20 }, { nature = "revealed" })
        c:entity("A", { "j", 1 }) c:entity("B", { "j", 1 }) c:entity("C", { "j", 1 })
        c:link("same", "A", "B", { "j", 1 }, { nature = "mistake" }) c:link("same", "C", "B", { "j", 1 }, { nature = "mistake" })
        c:ask({ "j", 10 }, "one", { entity = "King", other = "Stranger" }, false)
        c:ask({ "j", 10 }, "names", { entity = "King" }, { "King" })
        c:ask({ "j", 20 }, "one", { entity = "King", other = "Stranger" }, true)
        c:ask({ "j", 20 }, "main_name", { entity = "Stranger" }, "King")
        c:ask({ "j", 20 }, "names", { entity = "Stranger" }, { "King", "Stranger" })
        c:ask({ "j", 20 }, "fact", { entity = "King", field = "role" }, "guest at the inn")
        c:ask({ "j", 1 }, "one", { entity = "A", other = "C" }, true)
        c:ask({ "j", 1 }, "main_name", { entity = "C" }, "B")
        c:ask({ "j", 20 }, "entities", {}, { "B", "King" })
    end)

    case("links and groups", "A link needs both ends known. A spy is of the other camp only once unmasked.", function(c)
        c:book("g")
        c:entity("Iris", { "g", 1 }) c:entity("Late", { "g", 8 }) c:entity("North", { "g", 1 }, { kind = "group" }) c:entity("South", { "g", 1 }, { kind = "group" }) c:entity("Tower", { "g", 1 }, { kind = "place" })
        c:link("tie", "North", "South", { "g", 1 }, { nature = "conflict", word_both = "at war" })
        c:link("member", "Iris", "North", { "g", 3 }, { nature = "believed" }) c:link("member", "Iris", "South", { "g", 15 }, { nature = "real" })
        c:link("tie", "Iris", "Late", { "g", 2 }, { word_from = "cousin's friend" })
        c:link("parent", "Late", "Iris", { "g", 9 }, { nature = "birth" })
        c:ask({ "g", 5 }, "links", { entity = "Iris" }) c:ask({ "g", 8 }, "links", { entity = "Iris" }) c:ask({ "g", 15 }, "links", { kind = "member" })
        c:ask({ "g", 1 }, "entities", { kind = "group" }, { "North", "South" })
        for _, q in ipairs({ { "member", "North", "Iris", "real", "wrong_kind" }, { "tie", "Iris", "Tower", nil, "wrong_kind" }, { "kin", "Iris", "Late", nil, "missing_degree" }, { "tie", "Iris", "North", "conflict", "yes" },
            { "tie", "Iris", "North", "imaginary", "unknown_nature" }, { "parent", "Iris", "Late", "birth", "circle" }, { "parent", "Late", "Iris", "birth", "already_there" }, { "parent", "Iris", "Iris", "birth", "to_itself" },
            { "same", "Iris", "Tower", "mistake", "different_kinds" }, { "cousin", "Iris", "Late", nil, "unknown_link" }, { "word", "Iris", "Late", nil, "missing_word_both" } }) do
            c:ask({ "g", 15 }, "may_link", { kind = q[1], from = q[2], to = q[3], nature = q[4] }, q[5])
        end
        c:ask({ "g", 5 }, "may_link", { kind = "tie", from = "Iris", to = "Late" }, "unknown_entity")
    end)

    case("events", "Told in their chapter. Who was behind the mask is named later.", function(c)
        c:book("e") c:book("e2")
        c:entity("Victim", { "e", 1 }) c:entity("Karl", { "e", 1 }) c:entity("Port", { "e", 1 }, { kind = "place" })
        local event = c:add("event", { "e", 4 }, { summary = "A masked man kills.", date = "1310" })
        c:add("event", { "e", 4 }, { part_of = event, position = 2, summary = "He flees." }) c:add("event", { "e", 4 }, { part_of = event, position = 1, summary = "A cry." })
        c:add("event_entity", { "e", 4 }, { event_id = event, entity_id = c.labels.Victim, role = "who" })
        c:add("event_entity", { "e", 4 }, { event_id = event, named_as = "a masked man", role = "who" })
        c:add("event_entity", { "e", 14 }, { event_id = event, entity_id = c.labels.Karl, role = "who" })
        c:add("event_entity", { "e", 4 }, { event_id = event, entity_id = c.labels.Port, named_as = "the harbour", role = "where" })
        c:add("event", { "e", 9 }, { summary = "Later." })
        local first = c:add("event", { "e", 2 }, { summary = "Written last, told first." })
        c:ask({ "e", 1 }, "events", {}, {}) c:ask({ "e", 4 }, "events", {}, { { id = first, summary = "Written last, told first." }, { id = event, summary = "A masked man kills." } }) c:ask({ "e", 9 }, "events", {})
        c:ask({ "e", 4 }, "parts", { event = event }, { "A cry.", "He flees." })
        c:ask({ "e", 4 }, "took_part", { event = event, role = "who" }, { "Victim" }) c:ask({ "e", 14 }, "took_part", { event = event, role = "who" }, { "Karl", "Victim" })
        c:ask({ "e", 4 }, "said_in", { event = event, role = "who" }, { "Victim", "a masked man" }) c:ask({ "e", 4 }, "said_in", { event = event, role = "where" }, { "the harbour" })
    end)

    case("a deleted entry", "Gone from everywhere, with its links. Taking the deletion back brings it all back.", function(c)
        c:book("x")
        c:entity("Hugo", { "x", 1 }) c:entity("Nora", { "x", 1 }) c:entity("Otto", { "x", 1 })
        c:link("tie", "Hugo", "Nora", { "x", 1 }, { word_both = "friends" }) c:link("tie", "Hugo", "Otto", { "x", 1 }, { word_both = "rivals" })
        c:add("decision", { "x", 1 }, { kind = "deleted", subject = c.labels.Nora })
        local back = c:add("decision", { "x", 1 }, { kind = "deleted", subject = c.labels.Otto })
        c:withdraw(back, { "x", 1 })
        c:ask({ "x", 3 }, "entities", {}, { "Hugo", "Otto" }) c:ask({ "x", 3 }, "links", { kind = "tie" }) c:ask({ "x", 3 }, "fact", { entity = "Nora", field = "kind" }, "nothing")
    end)

    case("the family tree", "Families are the children of the same parents. Two parents make a couple only when a union says so.", function(c)
        c:book("t", { series = "saga", number = 1 })
        for _, one in ipairs({ { "Hugo", "M" }, { "Clara", "F" }, { "Ruth", "F" }, { "Tom", "M" }, { "Mark", "M" }, { "Eve", "F" }, { "Ann", "F" }, { "Bea", "F" }, { "Old Hugo", "M" } }) do
            c:entity(one[1], { "t", 1 }, { scope = "series", scope_id = "saga", sex = one[2] })
        end
        local at = { "t", 2 }
        c:link("union", "Hugo", "Clara", at, { nature = "marriage" })
        c:link("parent", "Tom", "Hugo", at, { nature = "birth" }) c:link("parent", "Tom", "Clara", at, { nature = "birth" })
        c:link("parent", "Mark", "Hugo", at, { nature = "birth" }) c:link("parent", "Mark", "Ruth", at, { nature = "birth" })
        c:link("parent", "Eve", "Ruth", at, { nature = "birth" })
        c:link("kin", "Ann", "Bea", at, { degree = "sibling" })
        local rival = c:link("tie", "Mark", "Tom", at, { word_from = "rival" }) c:link("word", "Ann", "Eve", at, { word_both = "companions" })
        c:link("tie", "Mark", "Tom", at, { word_from = "envious", part_of = rival }) c:link("tie", "Mark", "Tom", { "t", 5 }, { word_from = "spy", part_of = rival })
        local wrong = c:link("tie", "Eve", "Tom", at, { word_from = "sister" }) c:withdraw(wrong, at)
        -- Joined to Hugo: his links are Hugo's
        c:link("tie", "Old Hugo", "Ruth", at, { word_from = "protector" }) c:link("same", "Old Hugo", "Hugo", at, { nature = "mistake" })
        -- At chapter 9 a wedding, a quarrel made up, a mask that falls
        c:link("union", "Hugo", "Ruth", { "t", 9 }, { nature = "marriage" })
        c:entity("Ghost", { "t", 3 }, { scope = "series", scope_id = "saga", sex = "F" })
        c:link("parent", "Ghost", "Ruth", { "t", 3 }, { nature = "birth" })
        c:link("same", "Ghost", "Eve", { "t", 9 }, { nature = "revealed" })
        c:link("tie", "Mark", "Tom", { "t", 9 }, { word_from = "friend" }, { rival })
        c:link("union", "Tom", "Bea", { "t", 4 }, { nature = "engagement" })
        c:link("union", "Tom", "Bea", { "t", 9 }, { nature = "marriage" }, { c.store:find("link", { kind = "union", nature = "engagement" })[1].id })
        -- By birth and by adoption: each couple has its family
        c:entity("Zoe", { "t", 12 }, { scope = "series", scope_id = "saga", sex = "F" })
        for _, parent in ipairs({ "Hugo", "Clara" }) do c:link("parent", "Zoe", parent, { "t", 12 }, { nature = "birth" }) end
        for _, parent in ipairs({ "Tom", "Bea" }) do c:link("parent", "Zoe", parent, { "t", 12 }, { nature = "adopted" }) end
        c:link("kin", "Mark", "Bea", { "t", 12 }, { degree = "sibling" }) -- joins the group of Ann and Bea
        local ties, words = { "Hugo > Ruth: protector", "Mark > Tom: rival (envious)" }, { "Ann + Eve: companions" }
        c:ask({ "t", 1 }, "tree", {}, {})
        c:ask({ "t", 2 }, "tree", {}, { families = { " > Ann, Bea", "Clara + Hugo > Tom", "Hugo > Mark", "Ruth > Eve, Mark" }, ties = ties, words = words })
        ties = { "Hugo > Ruth: protector", "Mark > Tom: rival (envious, spy)" }
        c:ask({ "t", 5 }, "tree", {}, { families = { " > Ann, Bea", "Bea + Tom > ", "Clara + Hugo > Tom", "Hugo > Mark", "Ruth > Eve, Ghost, Mark" }, ties = ties, words = words })
        ties = { "Hugo > Ruth: protector", "Mark > Tom: friend" }
        c:ask({ "t", 9 }, "tree", {}, { families = { " > Ann, Bea", "Bea + Tom > ", "Clara + Hugo > Tom", "Hugo + Ruth > Mark", "Ruth > Eve" }, ties = ties, words = words })
        c:ask({ "t", 12 }, "tree", {}, { families = { " > Ann, Bea, Mark", "Bea + Tom > Zoe", "Clara + Hugo > Tom, Zoe", "Hugo + Ruth > Mark", "Ruth > Eve" }, ties = ties, words = words })
    end)

    case("which row is the later one", "The order of the volumes and of the stories, not of their ids. Then the name of the device, before the number of the row.", function(c)
        c:book("z", { series = "saga", number = 1 }) c:book("a", { series = "saga", number = 2 }) c:book("m", { series = "saga", number = 3 })
        c:entity("Hugo", { "z", 1 }, { scope = "series", scope_id = "saga" })
        c:fact("Hugo", { "a", 1 }, "role", "second volume") c:fact("Hugo", { "z", 30 }, "role", "first volume")
        c.store:put("book", { id = "tales", title = "Tales" })
        for number, id in ipairs({ "zz", "aa", "mm" }) do c.store:put("story", { id = id, book_id = "tales", number = number }) c:read(id, 50, 1) end
        c:entity("Nora", { "zz", 1 }, { scope = "book", scope_id = "tales" })
        c:fact("Nora", { "aa", 1 }, "role", "second story") c:fact("Nora", { "zz", 30 }, "role", "first story")
        c:fact("Hugo", { "z", 2 }, "status", "from the tablet")
        c:on("phone")
        for _ = 1, 40 do c:fact("Hugo", { "z", 2 }, "quote", "Filler.") end
        c:fact("Hugo", { "z", 2 }, "status", "from the phone")
        c:ask({ "m", 1 }, "fact", { entity = "Hugo", field = "role" }, "second volume")
        c:ask({ "m", 1 }, "by_story", { entity = "Hugo", field = "role" }, { { story = "a", value = "second volume" }, { story = "z", value = "first volume" } })
        c:ask({ "mm", 1 }, "fact", { entity = "Nora", field = "role" }, "second story")
        c:ask({ "z", 2 }, "fact", { entity = "Hugo", field = "status" }, "from the tablet")
    end)

    case("who is meant", "Links and names when two entities become one, or are parted. Nobody is named before he is known.", function(c)
        c:book("w")
        for _, label in ipairs({ "First", "Second", "Third", "Fourth", "Count", "Baron", "Earl", "Duke", "Page" }) do c:entity(label, { "w", 1 }) end
        c:entity("Unknown", { "w", 9 })
        c:link("tie", "First", "Second", { "w", 2 }, { word_both = "rivals" })
        c:link("same", "First", "Second", { "w", 5 }, { nature = "revealed" }) c:link("same", "Third", "Fourth", { "w", 5 }, { nature = "revealed" })
        c:ask({ "w", 4 }, "links", { entity = "First" })
        c:ask({ "w", 5 }, "links", { entity = "First" }, {})
        for _, one in ipairs({ { "First", "First" }, { "Second", "First" }, { "Third", "Fourth" }, { "Fourth", "Fourth" } }) do
            c:ask({ "w", 5 }, "stands_for", { entity = one[1] }, c.labels[one[2]])
        end
        -- Count and Baron were joined by mistake, and parted. Both are called "the Fox"
        c:name("Count", { "w", 1 }, "the Fox") c:name("Baron", { "w", 1 }, "the Fox")
        c:fact("Count", { "w", 6 }, "role", "seen as the fox", { named_as = "The Fox" })
        c:fact("Count", { "w", 6 }, "status", "seen as the baron", { named_as = "Baron" })
        c:link("tie", "Count", "Page", { "w", 6 }, { word_from = "master", named_as = "baron" })
        c:link("same", "Baron", "Count", { "w", 1 }, { nature = "not", source = "reader" })
        c:ask({ "w", 6 }, "fact", { entity = "Count", field = "role" }, "seen as the fox")
        c:ask({ "w", 6 }, "fact", { entity = "Baron", field = "role" }, "nothing")
        c:ask({ "w", 6 }, "fact", { entity = "Baron", field = "status" }, "seen as the baron")
        c:ask({ "w", 6 }, "links", { entity = "Count" }, {}) c:ask({ "w", 6 }, "links", { entity = "Baron" })
        -- Earl was refused the name "Wolf", before and after it was written for him: Duke is meant
        c:name("Earl", { "w", 1 }, "Wolf", { kind = "refused", source = "reader" }) c:name("Earl", { "w", 2 }, "Wolf")
        c:name("Earl", { "w", 2 }, "Bear") c:name("Earl", { "w", 3 }, "Bear", { kind = "refused", source = "reader" })
        c:name("Duke", { "w", 1 }, "Wolf") c:name("Duke", { "w", 1 }, "Bear")
        c:link("same", "Duke", "Earl", { "w", 1 }, { nature = "not", source = "reader" })
        c:fact("Earl", { "w", 6 }, "role", "seen as the wolf", { named_as = "Wolf" }) c:fact("Earl", { "w", 6 }, "status", "seen as the bear", { named_as = "bear" })
        c:ask({ "w", 6 }, "fact", { entity = "Duke", field = "role" }, "seen as the wolf") c:ask({ "w", 6 }, "fact", { entity = "Earl", field = "role" }, "nothing")
        c:ask({ "w", 6 }, "fact", { entity = "Duke", field = "status" }, "seen as the bear") c:ask({ "w", 6 }, "fact", { entity = "Earl", field = "status" }, "nothing")
        local event = c:add("event", { "w", 3 }, { summary = "A meeting." })
        for _, label in ipairs({ "Page", "Unknown" }) do c:add("event_entity", { "w", 3 }, { event_id = event, entity_id = c.labels[label], role = "who" }) end
        c:ask({ "w", 3 }, "took_part", { event = event, role = "who" }, { "Page" })
        c:ask({ "w", 9 }, "took_part", { event = event, role = "who" }, { "Page", "Unknown" })
        -- Cousins are no group of brothers and sisters. Two parents by birth, no more
        c:link("kin", "Count", "Duke", { "w", 7 }, { degree = "cousin" })
        c:ask({ "w", 7 }, "tree", {}, { ties = { "Baron > Page: master" } })
        for _, parent in ipairs({ "Count", "Baron" }) do c:link("parent", "Page", parent, { "w", 8 }, { nature = "birth" }) end
        c:ask({ "w", 8 }, "may_link", { kind = "parent", from = "Page", to = "Duke", nature = "birth" }, "too_many")
        c:ask({ "w", 8 }, "may_link", { kind = "parent", from = "Page", to = "Duke", nature = "adopted" }, "yes")
        -- Letters one by one: the same at the end of a word, and no dot left over
        c:entity("İnci", { "w", 1 }) c:name("İnci", { "w", 1 }, "inci") c:entity("ΑΡΗΣ", { "w", 1 }) c:name("ΑΡΗΣ", { "w", 1 }, "αρησ")
        c:ask({ "w", 1 }, "names", { entity = "İnci" }, { "İnci" }) c:ask({ "w", 1 }, "names", { entity = "ΑΡΗΣ" }, { "ΑΡΗΣ" })
    end)

    case("changed on both sides", "Two devices, neither knowing of the other. No clock says who is right: the reader is asked, and both show the same meanwhile.", function(c)
        c:book("k")
        for _, label in ipairs({ "Hugo", "Clara", "Tom", "Nora", "Otto", "Page" }) do c:entity(label, { "k", 1 }) end
        local born, job = c:fact("Hugo", { "k", 1 }, "birth_date", "1280"), c:fact("Hugo", { "k", 3 }, "role", "banker")
        local text = c:fact("Clara", { "k", 2 }, "description", "wrong")
        local tie = c:link("tie", "Hugo", "Clara", { "k", 2 }, { word_both = "allies" })
        local function by(device, work) c:on(device) work({ source = "reader" }) end
        local first, held
        by("tablet", function(who)
            c:fact("Hugo", { "k", 1 }, "birth_date", "1281", who, { born })
            first = c:fact("Hugo", { "k", 3 }, "role", "notary", who, { job })
            c:fact("Hugo", { "k", 3 }, "role", "judge", who, { first }) -- corrected twice here: still the same first row
            c:fact("Clara", { "k", 2 }, "description", "right", who, { text })
            c:fact("Tom", { "k", 3 }, "role", "young", who)
            c:fact("Tom", { "k", 2 }, "occupation", "smith", who)
            c:fact("Tom", { "k", 1 }, "quote", "Yes.", who)
            c:link("tie", "Hugo", "Clara", { "k", 2 }, { word_both = "friends", source = "reader" }, { tie })
            c:link("tie", "Tom", "Clara", { "k", 2 }, { word_both = "neighbours", source = "reader" })
            c:link("union", "Tom", "Nora", { "k", 2 }, { nature = "marriage", source = "reader" })
            c:name("Page", { "k", 1 }, "Paul", { kind = "main", source = "reader" })
        end)
        by("site", function(who)
            c:fact("Hugo", { "k", 1 }, "birth_date", "1282", who, { born })
            c:fact("Hugo", { "k", 3 }, "role", "bishop", who, { job })
            c:fact("Clara", { "k", 2 }, "description", "right", who, { text }) -- the same words: no question
            c:fact("Tom", { "k", 9 }, "role", "old", who) -- later in the book: both are true
            c:fact("Tom", { "k", 2 }, "occupation", "baker", who)
            c:fact("Tom", { "k", 1 }, "quote", "No.", who)
            c:link("tie", "Hugo", "Clara", { "k", 2 }, { word_both = "rivals", source = "reader" }, { tie })
            c:link("tie", "Tom", "Clara", { "k", 2 }, { word_both = "cousins", source = "reader" }) -- a second tie, not a change of the first
            c:link("union", "Nora", "Tom", { "k", 2 }, { nature = "engagement", source = "reader" })
            c:name("Page", { "k", 1 }, "Peter", { kind = "main", source = "reader" })
            c:fact("Otto", { "k", 2 }, "role", "seen before he was deleted", who)
            c:fact("Nora", { "k", 2 }, "role", "seen as well", who)
            held = c.store:find("device", { id = "site" })[1].received
        end)
        by("tablet", function()
            c:add("decision", { "k", 1 }, { kind = "deleted", subject = c.labels.Otto, other = "site:" .. held })
            c:add("decision", { "k", 1 }, { kind = "deleted", subject = c.labels.Page, other = "site:" .. held })
        end)
        by("site", function(who) c:fact("Otto", { "k", 4 }, "role", "not seen", who) end)
        c:ask({ "k", 1 }, "conflicts", {}) c:ask({ "k", 2 }, "conflicts", {}) c:ask({ "k", 9 }, "conflicts", {})
        c:ask({ "k", 9 }, "fact", { entity = "Hugo", field = "role" }, "judge")
        c:ask({ "k", 9 }, "fact", { entity = "Hugo", field = "birth_date" }, "1281")
        c:ask({ "k", 9 }, "main_name", { entity = "Page" }, "nothing")
    end)

    case("after an edit", "What the rows of an edit look like, and what they show at each chapter: see docs/sync-both-ways.md, section 4.", function(c)
        c:book("u")
        local reader = { source = "reader" }
        -- A mistake said twice: one correction, from where it was first said
        c:entity("Hugo", { "u", 1 })
        c:fact("Hugo", { "u", 2 }, "role", "squire")
        local six, nine = c:fact("Hugo", { "u", 6 }, "role", "kinght"), c:fact("Hugo", { "u", 9 }, "role", "kinght")
        c:fact("Hugo", { "u", 6 }, "role", "knight", reader, { six, nine })
        for _, one in ipairs({ { 5, "squire" }, { 6, "knight" }, { 9, "knight" }, { 16, "knight" } }) do c:ask({ "u", one[1] }, "fact", { entity = "Hugo", field = "role" }, one[2]) end
        -- Dying is news, not a correction
        c:entity("Clara", { "u", 1 })
        c:fact("Clara", { "u", 3 }, "status", "alive") c:fact("Clara", { "u", 12, 0.5 }, "status", "dead", reader)
        c:ask({ "u", 12 }, "fact", { entity = "Clara", field = "status" }, "alive")
        c:ask({ "u", 12, 0.5 }, "fact", { entity = "Clara", field = "status" }, "dead")
        -- First met earlier: only the first name moves
        local tom = c:entity("Tom", { "u", 5 })
        c:name("Tom", { "u", 12 }, "the Heir")
        local first = c.store:find("name", { entity_id = tom, kind = "main" })[1].id
        c:withdraw(first, { "u", 16 })
        c:name("Tom", { "u", 3, 1 }, "Tom", { kind = "main" })
        c:ask({ "u", 3 }, "known", { entity = "Tom" }, false)
        c:ask({ "u", 4 }, "names", { entity = "Tom" }, { "Tom" })
        c:ask({ "u", 12 }, "names", { entity = "Tom" }, { "Tom", "the Heir" })
        -- First met later: the names before that place move to it
        local nora = c:entity("Nora", { "u", 2 })
        local alias = c:name("Nora", { "u", 4 }, "the Nurse")
        c:withdraw(c.store:find("name", { entity_id = nora, kind = "main" })[1].id, { "u", 16 }) c:withdraw(alias, { "u", 16 })
        c:name("Nora", { "u", 8, 1 }, "Nora", { kind = "main" }) c:name("Nora", { "u", 8, 1 }, "the Nurse")
        c:ask({ "u", 8 }, "known", { entity = "Nora" }, false)
        c:ask({ "u", 8, 1 }, "names", { entity = "Nora" }, { "Nora", "the Nurse" })
        -- Emptied: every value goes, or the one before would come back
        local one, two = c:fact("Hugo", { "u", 3 }, "occupation", "weaver"), c:fact("Hugo", { "u", 7 }, "occupation", "smith")
        c:withdraw(one, { "u", 16 }) c:withdraw(two, { "u", 16 })
        c:ask({ "u", 16 }, "fact", { entity = "Hugo", field = "occupation" }, "nothing")
    end)

    case("emptied on one side", "A value taken away by the reader, changed on another device that did not know. Said by \"reader\" in the column other of the decision.", function(c)
        c:book("y")
        for _, label in ipairs({ "Hugo", "Clara", "Tom" }) do c:entity(label, { "y", 1 }) end
        local job, hers, his = c:fact("Hugo", { "y", 2 }, "occupation", "weaver"), c:fact("Clara", { "y", 2 }, "occupation", "nurse"), c:fact("Tom", { "y", 2 }, "occupation", "smith")
        c:on("site")
        c:fact("Hugo", { "y", 2 }, "occupation", "dyer", { source = "reader" }, { job })
        c:fact("Clara", { "y", 2 }, "occupation", "surgeon", { source = "reader" }, { hers })
        c:fact("Tom", { "y", 9 }, "occupation", "baker", { source = "reader" }) -- something new, not a change of that value
        c:on("tablet")
        c:add("decision", { "y", 2 }, { kind = "withdrawn", subject = job, other = "reader" })
        c:withdraw(hers, { "y", 2 }) -- by the program: a scan no longer says it
        c:add("decision", { "y", 2 }, { kind = "withdrawn", subject = his, other = "reader" })
        c:ask({ "y", 9 }, "conflicts", {})
        c:ask({ "y", 9 }, "fact", { entity = "Hugo", field = "occupation" }, "dyer")
        c:ask({ "y", 5 }, "fact", { entity = "Tom", field = "occupation" }, "nothing")
    end)

    case("a conflict settled", "The choice replaces both rows, and travels like any other. Two merges in opposite directions are no conflict: one group.", function(c)
        c:book("q")
        c:entity("Hugo", { "q", 1 }) c:entity("Duke", { "q", 1 })
        local old = c:fact("Hugo", { "q", 1 }, "sex", "F")
        local one = c:fact("Hugo", { "q", 1 }, "sex", "M", { source = "reader" }, { old })
        c:link("same", "Hugo", "Duke", { "q", 1 }, { nature = "mistake", source = "reader" })
        c:on("site")
        local two = c:fact("Hugo", { "q", 1 }, "sex", "X", { source = "reader" }, { old })
        c:link("same", "Duke", "Hugo", { "q", 1 }, { nature = "mistake", source = "reader" })
        c:fact("Hugo", { "q", 1 }, "sex", "M", { source = "reader" }, { one, two })
        c:ask({ "q", 1 }, "conflicts", {}, {})
        c:ask({ "q", 1 }, "fact", { entity = "Duke", field = "sex" }, "M")
        c:ask({ "q", 1 }, "one", { entity = "Hugo", other = "Duke" }, true)
        c:ask({ "q", 1 }, "stands_for", { entity = "Duke" }, c.labels.Hugo)
    end)

    case("everything at once", "Invented rows at random places of three volumes. Nothing of a later place may show.", function(c)
        for i, id in ipairs({ "v1", "v2", "v3" }) do c:book(id, { series = "saga", number = i }) end
        local seed = 7
        local function random(n) seed = (seed * 16807) % 2147483647 return seed % n + 1 end
        local function place() return { "v" .. random(3), random(9), (random(9) - 1) / 8 } end
        local function mark(at) return ("%s/%d/%g"):format(at[1], at[2], at[3]) end
        local people = {}
        for i = 1, 24 do
            local at = place()
            people[i] = "P" .. i
            c:entity(people[i], at, { scope = "series", scope_id = "saga", name = "P" .. i .. " " .. mark(at) })
        end
        for i = 1, 90 do
            local at, a, b = place(), people[random(#people)], people[random(#people)]
            local row = c:fact(a, at, i % 3 == 0 and "birth_place" or "role", mark(at) .. " #" .. i, { source = ({ "ai", "reader", "import", "verified" })[random(4)] })
            if i % 9 == 0 then c:withdraw(row, at) end
            if i % 5 == 0 then c:name(a, at, "Alias " .. i .. " " .. mark(at)) end
            if i % 2 == 0 and a ~= b then c:link("tie", a, b, at, { word_both = mark(at) .. " #" .. i }) end
            if i % 6 == 0 then c:add("event", at, { summary = mark(at) .. " #" .. i }) end
        end
        for i = 1, 4 do c:link("same", people[i], people[i + 12], { "v2", i * 2, 0.5 }, { nature = "revealed" }) end
        for _, at in ipairs({ { "v1", 1, 1 }, { "v1", 6, 0.5 }, { "v2", 3, 0.25 }, { "v2", 6, 0.5 }, { "v3", 1, 0 }, { "v3", 9, 1 } }) do
            c:ask(at, "entities", {}) c:ask(at, "links", {}) c:ask(at, "events", {}) c:ask(at, "tree", {})
            for i = 1, 24, 3 do
                c:ask(at, "names", { entity = people[i] }) c:ask(at, "fact", { entity = people[i], field = "role" }) c:ask(at, "fact", { entity = people[i], field = "birth_place" })
            end
        end
    end)

    local count, by_hand = 0, 0
    for _, one in ipairs(cases) do for _, q in ipairs(one.questions) do count = count + 1 if q.by_hand then by_hand = by_hand + 1 end end end
    return { format = "xray-model-cases", version = 7, model_version = Schema.VERSION, rules = Rules.data, cases = list(cases), questions = count, answers_written_by_hand = by_hand }
end

-- "list" marks are for the encoder only
local function clean(value) value = encode(value, "") return (value:gsub('"__list": true,? ?', "")) end
function M.text() return clean(M.make()) .. "\n" end
M.FILE = "docs/model-cases.json"

-- The tables, for a program that does not read Lua
function M.schema()
    local tables = {}
    for i, tbl in ipairs(Schema.tables) do
        local columns = {}
        for n, column in ipairs(tbl.all) do columns[n] = { name = column[1], sql = column[2] } end
        local indexes = {}
        for n, index in ipairs(tbl.indexes or {}) do indexes[n] = list(index) end
        tables[i] = { name = tbl.name, rows = tbl.rows, key = tbl.key and list(tbl.key) or list({ "id" }), columns = list(columns), indexes = list(indexes) }
    end
    return clean({ format = "xray-store-schema", version = Schema.VERSION, tables = list(tables) }) .. "\n"
end
M.SCHEMA_FILE = "docs/store-schema.json"

if arg and arg[0] and arg[0]:find("make_model_cases") then
    for file, text in pairs({ [M.FILE] = M.text(), [M.SCHEMA_FILE] = M.schema() }) do
        local out = assert(io.open(file, "wb"))
        out:write(text)
        out:close()
        print(file .. ": " .. math.ceil(#text / 1024) .. " KB")
    end
end
return M
