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
end)
