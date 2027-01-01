require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Library, Tree = require("xray_library"), require("xray_tree")
local SeriesGraph, Duplicates = require("xray_series_graph"), require("xray_duplicates")
local VolumeStore = require("xray_volume_store")

if not SQ3.available then
    describe("xray_tree", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

local SLUG = "saga_tree"
local function gate(chapter, share, book)
    return { book_index = book or 1, chapter_index = chapter, chapter_pct = share or 0.25, page_hint = 100 * (chapter + 1), ch_start_page = 100 * (chapter + 1), ch_end_page = 100 * (chapter + 1) + 99 }
end
local function person(name, number, chapter, more)
    local place = gate(chapter)
    place.book_index = nil
    local out = { name = name, graph_id = number, aliases = {}, visible_from = place,
        states = { { chapter_index = chapter, chapter_pct = 0, ch_start_page = place.ch_start_page, ch_end_page = place.ch_end_page, description = name .. " is here.", role = "somebody", status = "alive" } } }
    for k, v in pairs(more or {}) do out[k] = v end
    return out
end
local PEOPLE = { { "Hugo", "I1", 1 }, { "Clara", "I2", 1 }, { "Tom", "I3", 2 }, { "Mark", "I4", 3 }, { "Ruth", "I5", 3 }, { "Karl", "I6", 1 }, { "Iris", "I7", 2 }, { "Old Karl", "I8", 4 } }
local function volume()
    local list = {}
    for i, one in ipairs(PEOPLE) do list[i] = person(one[1], one[2], one[3]) end
    return { title = "One", author = "Nobody", series = "Saga", series_slug = SLUG, series_index = 1, characters = list, locations = {}, terms = {}, timeline = {}, chapters_fetched = {} }
end
local function first_graph()
    local graph = SeriesGraph:new():emptyGraph(SLUG)
    for _, one in ipairs(PEOPLE) do
        graph.people[one[2]] = { id = one[2], name = one[1], aliases = {}, books = { 1 }, visible_from = gate(one[3]), sex = ({ Clara = "F", Ruth = "F", Iris = "F" })[one[1]] or "M" }
    end
    graph.people.I3.occupation = "miller" -- known to the graph alone
    graph.next_indi, graph.next_fam = 9, 5
    graph.families = {
        F1 = { id = "F1", husb = "I1", wife = "I2", visible_from = gate(1), quote = "Hugo married Clara.", children = { { id = "I3", visible_from = gate(2, 0.5), quote = "Tom, their son." } } },
        F2 = { id = "F2", husb = "I1", visible_from = gate(3), children = { { id = "I4", visible_from = gate(3), quote = "Mark, a son of Hugo." } } },
        F3 = { id = "F3", visible_from = gate(3), children = { { id = "I5", visible_from = gate(3) }, { id = "I7", visible_from = gate(3) } }, quote = "The sisters." },
    }
    graph.associations = {
        { from = "I6", to = "I1", rela = "vassal", from_role = "vassal", to_role = "lord", between_label = "lord and vassal", note = "since the war", quote = "Karl kneels.", visible_from = gate(2) },
        { from = "I8", to = "I7", rela = "friend / rival", quote = "Friends once.", visible_from = gate(4), aspects = { { text = "friend", visible_from = gate(4) }, { text = "rival", visible_from = gate(6, 0.5) } } },
    }
    graph.pair_labels = { ["I6|I7"] = { a = "I6", b = "I7", aspects = { { text = "companions", visible_from = gate(5) } }, between = "companions" } }
    graph.deleted_relationships = { ["I1|I6|sibling"] = true }
    graph.edited_pairs = { ["I1|I6"] = { book_index = 1, chapter_index = 2 } }
    return graph
end

describe("xray_tree", function()
    local file, graphs, path, original = nil, nil, nil, {}
    before_each(function()
        file = os.tmpname():gsub("\\", "/") .. ".sqlite3"
        Library.options = { SQ3 = SQ3, path = file, wal = false }
        for one in pairs(Library.sessions) do Library.sessions[one] = nil end
        original.loadFile = VolumeStore.loadFile
        VolumeStore.loadFile = function() return nil end
        original.oldFile = require("xray_cachemanager").oldFile
        require("xray_cachemanager").oldFile = function() return nil end
        graphs = SeriesGraph:new()
        os.execute("mkdir -p /tmp/koreader/settings/xray/series")
        path = graphs:getGraphPath(SLUG)
        SeriesGraph._load_mem = {}
        assert.is_true(Library.save("/books/one.epub", volume()))
    end)
    after_each(function()
        Library.options = {}
        VolumeStore.loadFile = original.loadFile
        require("xray_cachemanager").oldFile = original.oldFile
        for _, suffix in ipairs({ "", "-journal", ".day", ".day2" }) do os.remove(file .. suffix) end
        for _, suffix in ipairs({ "", ".stamp", ".prev", ".mine" }) do os.remove(path .. suffix) end
    end)
    local function again()
        os.remove(path)
        SeriesGraph._load_mem = {}
        return graphs:load(SLUG)
    end
    local function links(graph)
        local out = {}
        for _, link in ipairs(Tree.linksOf(graph)) do
            out[#out + 1] = table.concat({ link.kind, link.from, link.to, tostring(link.word_from), tostring(link.word_to), tostring(link.word_both), tostring(link.passage), tostring(link.note),
                tostring(link.gate and link.gate.chapter_index), tostring(link.gate and link.gate.chapter_pct), link.parts and #link.parts or 0 }, " ")
        end
        table.sort(out)
        return table.concat(out, "\n")
    end

    it("keeps every link as rows, and makes the same tree again without the file", function()
        assert.is_true(graphs:save(SLUG, first_graph()))
        assert.is_true(Library.last_tree_report.added > 10)
        local graph = again()
        assert.are.equal(links(first_graph()), links(graph))
        assert.is_true(graph.deleted_relationships["I1|I6|sibling"])
        assert.are.equal(2, graph.edited_pairs["I1|I6"].chapter_index)
        assert.are.equal("companions", graph.pair_labels["I6|I7"].between)
        assert.are.equal("Hugo", graph.people.I1.name)
        assert.are.equal("F", graph.people.I2.sex)
        assert.are.equal("Tom is here.", graph.people.I3.states[1].description)
        assert.are.equal("rival", graph.associations[2].aspects[2].text)
        assert.are.equal(6, graph.associations[2].aspects[2].visible_from.chapter_index)
    end)

    it("keeps where a word of a link ends and begins again", function()
        local graph = first_graph()
        graph.associations[2].aspects[1].changes = { { gate = gate(6, 0.5), ended = true }, { gate = gate(8), ended = false } }
        graph.associations[1].aspects = { { text = "vassal", visible_from = gate(2), changes = { { gate = gate(5), ended = true } } } }
        assert.is_true(graphs:save(SLUG, graph))
        local back = again()
        assert.are.equal(links(graph), links(back))
        local changes = back.associations[2].aspects[1].changes
        assert.are.equal(2, #back.associations[2].aspects)
        assert.are.equal(2, #changes)
        assert.is_true(changes[1].ended)
        assert.are.equal(6, changes[1].gate.chapter_index)
        assert.is_false(changes[2].ended)
        assert.are.equal(5, back.associations[1].aspects[1].changes[1].gate.chapter_index)
        assert.is_true(graphs:save(SLUG, back))
        assert.are.equal(0, Library.last_tree_report.added) -- nothing is written twice
    end)

    it("reads a link changed from a place on, as the website writes it, and does not write it again", function()
        assert.is_true(graphs:save(SLUG, first_graph()))
        Library.with(function(store)
            store:write(function()
                local tie
                for _, row in ipairs(store:find("link", { kind = "tie", word_from = "friend / rival" })) do tie = row end
                local function part(word, nature, note)
                    store:add("link", { kind = "tie", from_id = tie.from_id, to_id = tie.to_id, part_of = tie.id, word_from = word, nature = nature, note = note,
                        known_story = tie.known_story, known_chapter = 8, known_at = 1, source = "reader" })
                end
                part("friend", "ended") -- after all the others: rows can only be added
                part("rival", "ended")
                part("almost a father to this lost child", nil, "He saved him.")
            end)
        end)
        local graph = again()
        local tie = graph.associations[2]
        assert.are.equal(3, #tie.aspects)
        assert.is_true(tie.aspects[1].changes[1].ended)
        assert.is_true(tie.aspects[2].changes[1].reader)
        local function seen(chapter) return (graphs:linkText(graph, tie, { book_index = 1, chapter_index = chapter })) end
        assert.are.equal("friend / rival", seen(7))
        assert.are.equal("almost a father to this lost child", seen(8))
        assert.are.equal("He saved him.", graphs:noteAt(tie, { book_index = 1, chapter_index = 8 }))
        assert.is_nil(graphs:noteAt(tie, { book_index = 1, chapter_index = 7 }))
        assert.is_true(graphs:save(SLUG, graph))
        assert.are.equal(0, Library.last_tree_report.added)
        assert.are.equal(0, Library.last_tree_report.withdrawn)
    end)

    it("writes the same rows when the tablet changes a link from here on", function()
        graphs:save(SLUG, first_graph())
        local graph = again()
        local ctx = { book_index = 1, chapter_index = 8, chapter_pct = 0.5, page = 950 }
        assert.is_true(graphs:changeWordFrom(graph, graph.associations[2], "rela", "enemy", ctx))
        assert.is_true(graphs:save(SLUG, graph))
        local rows = Library.with(function(store)
            local out = {}
            for _, row in ipairs(store:query({ "word", "nature", "chapter", "source", "part" },
                "SELECT word_from, nature, known_chapter, source, part_of FROM link WHERE kind = 'tie' AND id NOT IN (SELECT old_id FROM replaces) AND id NOT IN (SELECT subject FROM decision WHERE kind = 'withdrawn') AND from_id IN (SELECT from_id FROM link WHERE word_from = 'friend / rival') ORDER BY number")) do
                out[#out + 1] = table.concat({ row.word, tostring(row.nature), row.chapter, row.source, row.part and "part" or "tie" }, " ")
            end
            return out
        end)
        assert.are.equal("friend / rival nil 4 reader tie\nfriend nil 4 import part\nfriend ended 8 reader part\nrival nil 6 import part\nrival ended 8 reader part\nenemy nil 8 reader part", table.concat(rows, "\n"))
        local back = again()
        assert.are.equal("enemy", (graphs:linkText(back, back.associations[2], ctx)))
        assert.is_true(graphs:save(SLUG, back))
        assert.are.equal(0, Library.last_tree_report.added)
    end)

    it("keeps what the reader corrected in the tree as rows of the reader, once", function()
        local Pins = require("xray_person_pins")
        local graph = first_graph()
        Pins.set(graph.people.I3, "occupation", "notary", { book_index = 1, chapter_index = 3 })
        Pins.set(graph.people.I3, "birth_place", "Lyon", { book_index = 1, chapter_index = 3 })
        Library.open_path, Library.place_of = "/books/one.epub", function() return { place = { chapter = 3, at = 0.25 } } end
        graphs:save(SLUG, graph)
        graphs:save(SLUG, again())
        Library.open_path, Library.place_of = nil, nil
        local rows = Library.with(function(store) return store:find("fact", { source = "reader" }) end)
        assert.are.equal(2, #rows)
        local by = {}
        for _, row in ipairs(rows) do by[row.field] = row end
        assert.are.equal("notary", by.occupation.value)
        assert.are.equal(3, by.occupation.known_chapter)
        assert.are.equal(0.25, by.occupation.known_at)
        assert.are.equal(2, by.birth_place.known_chapter) -- true of Tom since he is known
        assert.are.equal("notary", again().people.I3.occupation)
    end)

    it("keeps a verified date as a row, once, from when somebody is first met", function()
        graphs:save(SLUG, first_graph())
        local graph = again()
        graph.people.I3.birth_date, graph.people.I3.birth_verified = "1291", true
        assert.are.equal(1, Library.keepVerified(SLUG, graph))
        assert.are.equal(0, Library.keepVerified(SLUG, graph))
        graph.people.I3.birth_date = "1292"
        assert.are.equal(1, Library.keepVerified(SLUG, graph))
        Library.with(function(store)
            local view = require("xray_view").new(store, { story = store:find("story")[1].id, chapter = 9 })
            local value, row = view:fact(store:find("name", { text = "Tom" })[1].entity_id, "birth_date")
            assert.are.equal("1292", value)
            assert.are.equal("verified", row.source)
            assert.are.equal(2, row.known_chapter)
        end)
    end)

    it("hides a name taken out of the tree there only: in the book it still opens the sheet", function()
        local Pins = require("xray_person_pins")
        local data = Library.load("/books/one.epub")
        for _, item in ipairs(data.characters) do if item.name == "Hugo" then item.aliases = { "the Bear", "my lord" } end end
        Library.save("/books/one.epub", data)
        local graph = first_graph()
        graph.people.I1.aliases = { "the Bear", "my lord" }
        Pins.setAliases(graph.people.I1, { "the Bear", "Hugh" }, { "the Bear", "my lord" })
        graphs:save(SLUG, graph)
        local function decisions() return Library.with(function(store) return #store:find("decision", { kind = "name_hidden" }) end) end
        assert.are.equal(1, decisions())
        graphs:save(SLUG, again())
        assert.are.equal(1, decisions())
        for one in pairs(Library.sessions) do Library.sessions[one] = nil end
        for _, item in ipairs(Library.load("/books/one.epub").characters) do
            if item.name == "Hugo" then assert.is_not_nil(table.concat(item.aliases, "|"):find("my lord", 1, true)) end
        end
        for _, name in ipairs(again().people.I1.aliases) do assert.are_not.equal("my lord", name) end
        Library.with(function(store)
            local view = require("xray_view").new(store, { story = store:find("story")[1].id, chapter = 9 })
            local id = store:find("name", { text = "Hugo" })[1].entity_id
            local names = table.concat(view:names(id), "|")
            assert.is_nil(names:find("my lord", 1, true))
            assert.is_not_nil(names:find("Hugh", 1, true))
        end)
    end)

    it("lets go of a correction taken back on the website, whatever was saved in between", function()
        graphs:save(SLUG, first_graph())
        local tom, story
        Library.with(function(store) tom, story = store:find("name", { text = "Tom" })[1].entity_id, store:find("story")[1].id end)
        local function site(number, value, old)
            local rows = { fact = { { id = "site-a:" .. number, made_on = "site-a", number = number, made_at = number, entity_id = tom, field = "occupation", value = value, source = "reader", known_story = story, known_chapter = 3, known_at = 1 } } }
            if old then rows.replaces = { { id = "site-a:" .. (number + 1), made_on = "site-a", number = number + 1, made_at = number, new_id = "site-a:" .. number, old_id = "site-a:" .. old } } end
            Library.take(rows)
            SeriesGraph._load_mem = {}
            return graphs:load(SLUG)
        end
        local graph = site(1, "miller (test)")
        assert.are.equal("miller (test)", graph.people.I3.occupation)
        graphs:save(SLUG, graph)
        graph = site(2, "miller", 1)
        assert.are.equal("miller", graph.people.I3.occupation)
        graphs:save(SLUG, graph)
        assert.are.equal("miller", again().people.I3.occupation)
        assert.are.equal(2, Library.with(function(store) return #store:find("fact", { source = "reader" }) end)) -- nothing said again here
        -- and one said again by an earlier version is taken away, once
        Library.with(function(store)
            store:add("fact", { entity_id = tom, field = "occupation", value = "miller (test)", source = "reader", known_story = story, known_chapter = 3, known_at = 1 })
            store:remove("housekeeping", { owner = "", key = "no_echoes" })
        end)
        Library._keys_of = nil
        assert.are.equal("miller", again().people.I3.occupation)
        -- also when it had pushed the right one aside
        Library.with(function(store)
            store:add("fact", { entity_id = tom, field = "occupation", value = "miller (test)", source = "reader", known_story = story, known_chapter = 3, known_at = 1 }, { "site-a:2" })
            store:remove("housekeeping", { owner = "", key = "no_echoes" })
        end)
        Library._keys_of = nil
        graph = again()
        assert.are.equal("miller", graph.people.I3.occupation)
        -- A picture made by an earlier version still holds the old value: it is not said again
        graph.people.I3.pins = { occupation = { value = "miller (test)", book_index = 1, chapter_index = 3, from_site = true } }
        graphs:save(SLUG, graph)
        assert.are.equal("miller", again().people.I3.occupation)
        -- typed again by the reader, it is
        graph = again()
        require("xray_person_pins").set(graph.people.I3, "occupation", "miller (test)", { book_index = 1, chapter_index = 3, here = true })
        graph.people.I3.pins.occupation.on_device = os.time() + 60
        graphs:save(SLUG, graph)
        assert.are.equal("miller (test)", again().people.I3.occupation)
    end)

    it("shows what was changed on the website, in the tree as well", function()
        graphs:save(SLUG, first_graph())
        local ids, number, story, rows = {}, 0, nil, nil
        Library.with(function(store)
            for _, row in ipairs(store:find("housekeeping", { key = "person" })) do ids[row.value] = row.owner end
            story = store:find("story")[1].id
            rows = { withdrawn = {} }
            for _, link in ipairs(store:find("link", { kind = "tie" })) do if link.from_id == ids.I6 then rows.withdrawn[1] = link end end
        end)
        local sent = {}
        local function add(name, row, chapter)
            number = number + 1
            row.id, row.made_on, row.number, row.made_at = "site-a:" .. number, "site-a", number, 5
            if chapter then row.known_story, row.known_chapter, row.known_at = story, chapter, 0 end
            if name == "fact" or name == "name" or name == "link" then row.source = "reader" end
            sent[name] = sent[name] or {}
            table.insert(sent[name], row)
            return row.id
        end
        add("fact", { entity_id = ids.I3, field = "occupation", value = "notary" }, 3)
        add("fact", { entity_id = ids.I1, field = "status", value = "dead" }, 5)
        add("name", { entity_id = ids.I4, text = "Marcus", kind = "main" }, 3)
        add("name", { entity_id = ids.I4, text = "Mark", kind = "refused" }, 3)
        add("decision", { kind = "deleted", subject = ids.I8 }, 4)
        add("decision", { kind = "withdrawn", subject = rows.withdrawn[1].id }, 2)
        local new = add("entity", { scope_kind = "series", scope_id = SLUG })
        add("name", { entity_id = new, text = "Zoe", kind = "main" }, 3)
        add("fact", { entity_id = new, field = "kind", value = "person" }, 3)
        add("link", { kind = "parent", from_id = new, to_id = ids.I1, nature = "birth" }, 3)
        add("link", { kind = "union", from_id = ids.I4, to_id = ids.I5, nature = "engagement" }, 3)
        add("link", { kind = "tie", from_id = ids.I5, to_id = ids.I2, word_from = "pupil", word_to = "teacher" }, 3)
        assert.are.equal(number, (Library.take(sent)))
        assert.are.equal(0, (Library.take(sent)))

        SeriesGraph._load_mem = {}
        local function check(graph)
            assert.are.equal("notary", graph.people.I3.occupation)
            assert.are.equal("dead", graph.people.I1.status)
            assert.are.equal("Marcus", graph.people.I4.name)
            for _, alias in ipairs(graph.people.I4.aliases) do assert.are_not.equal("Mark", alias) end
            assert.is_nil(graph.people.I8)
            local zoe
            for _, one in pairs(graph.people) do if one.name == "Zoe" then zoe = one end end
            assert.are.equal("I0009", zoe.id)
            local text = links(graph)
            assert.is_nil(text:find("vassal", 1, true))
            assert.is_nil(text:find("rival", 1, true)) -- the tie of somebody deleted
            assert.is_not_nil(text:find("parent I0009 I1", 1, true))
            assert.is_not_nil(text:find("tie I5 I2 pupil teacher", 1, true))
        end
        check(graphs:load(SLUG)) -- the picture is older than the library: it is made again
        local before = Library.with(function(store) return store:find("device", { id = store.device })[1].received end)
        graphs:save(SLUG, graphs:load(SLUG))
        SeriesGraph._load_mem = {}
        check(again())
        local after = Library.with(function(store) return store:find("device", { id = store.device })[1].received end)
        assert.are.equal(before, after) -- and saving it says nothing twice, and takes nothing back
    end)

    it("writes nothing when the tree says nothing new", function()
        graphs:save(SLUG, first_graph())
        local graph = again()
        graphs:save(SLUG, graph)
        local report = Library.last_tree_report
        assert.are.equal(0, report.added + report.replaced + report.withdrawn)
    end)

    it("gives the sheets what only the graph knew", function()
        graphs:save(SLUG, first_graph())
        for _, item in ipairs(Library.peek("/books/one.epub").characters) do
            if item.name == "Tom" then assert.are.equal("miller", item.occupation) end
        end
    end)

    it("never tells a death when somebody arrives", function()
        local graph = first_graph()
        graph.people.I6.death_date = "1322"
        graph.people.I4.death_date, graph.people.I4.died_from = "1330", gate(3, 0.75)
        local data = volume()
        data.characters[1].states[2] = { chapter_index = 9, chapter_pct = 0.5, ch_start_page = 1000, ch_end_page = 1099, description = "Hugo, much later.", role = "somebody", status = "alive" }
        Library.save("/books/one.epub", data)
        graphs:save(SLUG, graph)
        local places = {}
        Library.with(function(store)
            for _, row in ipairs(store:find("fact", { field = "death_date" })) do places[row.value] = row.known_chapter .. "/" .. row.known_at end
        end)
        assert.are.equal("9/1", places["1322"])
        assert.are.equal("3/0.75", places["1330"])
    end)

    it("shows a link whose page nobody knows at the end of its chapter", function()
        local graph = first_graph()
        graph.associations = { { from = "I6", to = "I1", rela = "vassal", visible_from = { book_index = 1, chapter_index = 2, page_hint = 300, ch_start_page = 300, ch_end_page = 399 } },
            { from = "I1", to = "I2", rela = "friend" } }
        graph.pair_labels = {}
        graphs:save(SLUG, graph)
        local function places()
            local out = {}
            Library.with(function(store) for _, row in ipairs(store:find("link", { kind = "tie" })) do out[#out + 1] = row.word_from .. row.known_chapter .. "/" .. row.known_at end end)
            table.sort(out)
            return table.concat(out, " ")
        end
        assert.are.equal("friend0/0 vassal2/1", places())
        graphs:save(SLUG, again())
        assert.are.equal("friend0/0 vassal2/1", places())
    end)

    it("follows a link that is added, changed or removed", function()
        graphs:save(SLUG, first_graph())
        local graph = again()
        graphs:addParentChild(graph, "I2", "I4", { book_index = 1, visible_from = gate(5), quote = "Clara too." })
        graph.associations[1].note = "since the peace"
        table.remove(graph.associations, 2)
        graphs:save(SLUG, graph)
        assert.are.equal(1, Library.last_tree_report.replaced)
        local after = again()
        assert.are.equal(links(graph), links(after))
        assert.are.equal(1, #after.associations)
    end)

    it("does not marry two people for having a child together", function()
        local graph = first_graph()
        graph.families.F4 = { id = "F4", wife = "I7", visible_from = gate(4), children = { { id = "I4", visible_from = gate(4) } } }
        graphs:save(SLUG, graph)
        for _, family in pairs(again().families) do
            assert.is_false(family.husb == "I1" and family.wife == "I7")
        end
    end)

    it("makes the tree again when its file is damaged or older", function()
        graphs:save(SLUG, first_graph())
        local out = io.open(path, "w")
        out:write("return { people = {")
        out:close()
        SeriesGraph._load_mem = {}
        assert.are.equal(links(first_graph()), links(graphs:load(SLUG)))
        out = io.open(path .. ".stamp", "w")
        out:write("1")
        out:close()
        SeriesGraph._load_mem = {}
        assert.are.equal(links(first_graph()), links(graphs:load(SLUG)))
    end)

    it("parts two people again, each with the links it had", function()
        graphs:save(SLUG, first_graph())
        local data = Library.load("/books/one.epub")
        local graph = again()
        local before = links(graph)
        -- As the merge window does: the tree at once, the sheets a moment later
        local merge = { category = "characters", keep = "Karl", removed = "Old Karl", name = "Karl", aliases = {} }
        local at
        for i, item in ipairs(data.characters) do if item.name == "Old Karl" then at = i end end
        merge.entity = table.remove(data.characters, at)
        for _, item in ipairs(data.characters) do if item.name == "Karl" then table.insert(item.aliases, "Old Karl") end end
        data.entity_merges = { merge }
        graph.entity_merges = { { category = "characters", keep = "Karl", removed = "Old Karl", name = "Karl" } }
        assert.is_not_nil(Duplicates.mergeGraphPeople(graph, graphs, merge))
        graphs:save(SLUG, graph)
        assert.is_true(Library.save("/books/one.epub", data))
        graph = again()
        assert.is_nil(graph.people.I8)
        assert.are.equal("I6", graph.associations[2].from)
        assert.are.equal(7, #Library.peek("/books/one.epub").characters)

        assert.is_true(Library.unmerge("/books/one.epub", merge.entity.entity_id, SLUG, merge))
        graph = graphs:load(SLUG)
        assert.are.equal("Old Karl", graph.people.I8.name)
        assert.are.equal(before, links(graph))
        local names = {}
        for _, item in ipairs(Library.peek("/books/one.epub").characters) do names[item.name] = #item.aliases end
        assert.are.equal(0, names["Karl"])
        assert.are.equal(0, names["Old Karl"])
        -- and it stays so when the tree is saved
        graphs:save(SLUG, graph)
        assert.are.equal(before, links(again()))
    end)

    it("leaves a series alone whose books are not in the library", function()
        local other = first_graph()
        other.series_slug = "elsewhere"
        assert.is_true(graphs:save("elsewhere", other))
        SeriesGraph._load_mem = {}
        assert.are.equal(links(first_graph()), links(graphs:load("elsewhere")))
        for _, suffix in ipairs({ "", ".stamp", ".prev", ".mine" }) do os.remove(graphs:getGraphPath("elsewhere") .. suffix) end
    end)
end)

describe("xray_tree, sheets of another name", function()
    local Import, Store = require("xray_store_import"), require("xray_store")
    it("trusts a number when a merge said that the name is that person", function()
        local graph = { people = { I1 = { id = "I1", name = "King Hugo", aliases = {} } }, merged_names = { ["hugo of nowhere"] = "I1" } }
        assert.is_false(Import.isPerson({ name = "Hugo of Nowhere", aliases = {} }, graph.people.I1))
        Tree.mergedNames(graph)
        assert.is_true(Import.isPerson({ name = "Hugo of Nowhere", aliases = {} }, graph.people.I1))
        assert.is_false(Import.isPerson({ name = "Somebody", aliases = {} }, graph.people.I1))
    end)
    it("puts back a sheet that was parted by mistake, once", function()
        local store = Store.open(":memory:", { SQ3 = SQ3 })
        local volumes = {}
        for i, one in ipairs({ { "Hugo of Nowhere" }, { "King Hugo", "I1" } }) do
            volumes[i] = { data = { title = "V" .. i, author = "N", series_index = i, characters = { person(one[1], one[2], 1) } } }
        end
        Import.run(store, volumes, { series = "s2" })
        local graph = { people = { I1 = { id = "I1", name = "King Hugo", aliases = {}, books = { 2 } } }, merged_names = { ["hugo of nowhere"] = "I1" }, updated_at = 1 }
        assert.are.equal(1, Tree.rejoinParted(store, "s2", graph))
        assert.are.equal(0, Tree.rejoinParted(store, "s2", graph))
        local Export = require("xray_store_export")
        local seen = Export.volumes(store, { series_id = "s2" })
        assert.are.equal("Hugo of Nowhere", seen[1].characters[1].name)
        assert.are.equal("King Hugo", seen[2].characters[1].name)
        assert.are.equal(seen[2].characters[1].entity_id, seen[1].characters[1].entity_id)
        store:close()
    end)
    describe("sheets the graph shows as one person", function()
        local store, target, sheet
        local function import(second)
            store = Store.open(":memory:", { SQ3 = SQ3 })
            local volumes = {}
            for i, list in ipairs({ { person("Hugo", nil, 1), person("Nora", nil, 1) }, second }) do
                volumes[i] = { data = { title = "V" .. i, author = "N", series_index = i, characters = list } }
            end
            Import.run(store, volumes, { series = "s3" })
            local function id(name, volume)
                for _, row in ipairs(store:find("name", { text = name })) do
                    if row.known_story == store:find("book", { series_number = volume })[1].id .. "#1" then return row.entity_id end
                end
            end
            sheet, target = id("Hugo", 1), id("King Hugo", 2)
            store:put("housekeeping", { owner = target, key = "person", value = "I1" })
            store:add("link", { kind = "tie", from_id = sheet, to_id = id("Nora", 1), word_both = "friends", source = "import",
                known_story = store:find("book", { series_number = 1 })[1].id .. "#1", known_chapter = 1, known_at = 0 })
        end
        local function join(keep_out) return Tree.joinSheets(store, "s3", { { entity = sheet, person = "I1" } }, keep_out) end
        local function seen() return require("xray_store_export").volumes(store, { series_id = "s3" }) end
        after_each(function() store:close() end)

        it("go to that person, with their links, once", function()
            import({ person("King Hugo", nil, 1) })
            local before = #seen()[1].characters
            assert.are.equal(1, join())
            assert.are.equal(0, join())
            assert.are.equal(before, #seen()[1].characters)
            assert.are.equal(target, seen()[1].characters[1].entity_id)
            assert.are.equal("Hugo", seen()[1].characters[1].name)
            local View = require("xray_view")
            local view = View.new(store, { story = store:find("book", { series_number = 1 })[1].id .. "#1", chapter = 1, at = 1 })
            assert.are.equal("Hugo", view:nameOf(target)) -- under the name of that volume: the other one comes later
            assert.are.equal(1, #view:links("tie", target))
            assert.is_false(view:isKnown(sheet))
        end)
        it("take the place of what the tree had copied from them in their own volume", function()
            import({ person("King Hugo", nil, 1) })
            local story = store:find("book", { series_number = 1 })[1].id .. "#1"
            local function copied(name, row)
                row.entity_id, row.source, row.known_story, row.known_chapter, row.known_at = target, "import", story, 1, 0
                store:add(name, row)
            end
            copied("name", { text = "Hugo", key = "hugo", kind = "main" })
            copied("fact", { field = "description", value = "a copy" })
            copied("fact", { field = "occupation", value = "smith" })
            assert.are.equal(0, join()) -- nothing says that the first one is the sheet
            store:put("housekeeping", { owner = sheet, key = "aside " .. story .. " characters", value = "{}" })
            assert.are.equal(1, join())
            local list = seen()[1].characters
            assert.are.equal(2, #list)
            assert.are.equal("Hugo", list[1].name)
            assert.are.equal(target, list[1].entity_id)
            assert.are.equal("Hugo is here.", list[1].states[1].description)
            assert.are.equal(1, #list[1].states)
            assert.are.equal("smith", list[1].occupation) -- what the sheet did not say is kept
        end)
        it("stay apart when that person has a sheet in the same volume, when they were parted, or while in use", function()
            import({ person("King Hugo", nil, 1) })
            local story = store:find("book", { series_number = 1 })[1].id .. "#1"
            assert.are.equal(0, join(story))
            store:add("link", { kind = "same", nature = "not", from_id = target, to_id = sheet, source = "reader", known_story = story, known_chapter = 1, known_at = 0 })
            assert.are.equal(0, join())
            store:close()
            import({ person("King Hugo", nil, 1) })
            store:add("name", { entity_id = target, text = "The King", key = "the king", kind = "alias", source = "import", known_story = store:find("book", { series_number = 1 })[1].id .. "#1", known_chapter = 1, known_at = 0 })
            assert.are.equal(0, join())
        end)
    end)
end)
