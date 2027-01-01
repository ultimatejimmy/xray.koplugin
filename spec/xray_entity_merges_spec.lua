-- spec/xray_entity_merges_spec.lua
-- Merges the reader confirmed: they last through imports, rebuilds and graph feeds
require("spec.spec_helper")
local VolumeStore = require("xray_volume_store")

describe("permanent merges", function()
    local plugin, store, graph, series
    local info = { slug = "s", name = "S", index = 3 }

    local function find(list, name)
        for _, item in ipairs(list or {}) do
            if item.name == name then return item end
        end
    end
    local function import() plugin:mergeSeriesContext(series, info, nil, true) end
    local function merge(keep, removed, text)
        local scan = plugin:duplicateScanList(plugin.characters, "characters")
        return plugin:mergeForGood(plugin.characters, "characters", find(scan, keep), find(scan, removed), text)
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, name in ipairs({ "xray_data", "xray_fetch", "xray_temporal_gates", "xray_horizon", "xray_entity_edit",
            "xray_entity_names", "xray_duplicates", "xray_graph_ui" }) do
            for k, v in pairs(require(name)) do plugin[k] = v end
        end
        plugin.log = function() end
        plugin.isAnthologyMode = function() return false end
        plugin.ui.document.file = "books/three.epub"
        store = setmetatable({ save = function() return true end }, { __index = require("xray_series_graph"):new() })
        graph = store:emptyGraph("s", "S")
        graph.people = {
            I1 = { id = "I1", name = "Signor Boccace", aliases = {}, books = { 1 } },
            I2 = { id = "I2", name = "Boccace", aliases = {}, books = { 1 }, sex = "M" },
            I3 = { id = "I3", name = "Giannino", aliases = {}, books = { 1 } },
            I4 = { id = "I4", name = "Le banquier Boccace", aliases = {}, books = { 1 }, description = "Known from a link only." },
        }
        graph.families = { F1 = { id = "F1", husb = "I1", children = { "I3" } } }
        graph.deleted_relationships = { ["I2|I3|sibling"] = true }
        plugin._series_graph = graph
        plugin.getSeriesGraphStore = function() return store end
        plugin.getSeriesGraphContext = function() return { slug = "s", book_index = 3, chapter_index = 1 } end
        series = { series_slug = "s", book_paths = {}, books = {
            [1] = { title = "One", characters = {
                { name = "Boccace", description = "A merchant." }, { name = "Signor Boccace", description = "A traveller.", aliases = { "Carissimo" } },
                { name = "Alice", description = "Someone else." },
            } },
            [2] = { title = "Two", characters = {} },
        } }
        plugin.book_data = {}
        plugin.characters, plugin.locations, plugin.terms, plugin.timeline = {}, {}, {}, {}
        import()
        plugin.book_data.characters = plugin.characters
    end)

    it("does the merge again after every import, with the same text", function()
        assert.are.equal(3, #plugin.characters)
        assert.is_true(merge("Boccace", "Signor Boccace", "One man."))
        for _ = 1, 3 do
            assert.are.equal(2, #plugin.characters)
            local kept = find(plugin.characters, "Signor Boccace")
            assert.are.equal("One man.", kept.description)
            assert.is_nil(find(plugin.characters, "Boccace"))
            import()
        end
    end)

    it("shows one entry for somebody the library knows under another name", function()
        plugin.characters = { { name = "The banker", entity_id = "d:7", aliases = {}, description = "Of this volume." } }
        series.books[1].characters = { { name = "Boccace", entity_id = "d:7", aliases = { "Carissimo" }, description = "A merchant." } }
        import()
        assert.are.equal(1, #plugin.characters)
        local item = plugin.characters[1]
        assert.are.equal("Boccace,Carissimo", table.concat(item.aliases, ","))
        assert.truthy(item.description:find("A merchant.", 1, true))
        import()
        assert.are.equal(2, #plugin.characters[1].aliases)
    end)

    it("does not take a daughter for her mother because of the beginning of her name", function()
        local function names(list)
            local out = {}
            for i, item in ipairs(plugin:deduplicateByName(list, "name")) do out[i] = item.name end
            return table.concat(out, ",")
        end
        local function two(a, b)
            return { { name = "Eudora", aliases = { "Eudora" }, graph_id = a, entity_id = a }, { name = "Eudora the younger", aliases = {}, graph_id = b, entity_id = b } }
        end
        assert.are.equal("Eudora,Eudora the younger", names(two("I1", "I2")))
        assert.are.equal("Eudora the younger", names(two(nil, nil)))
        assert.are.equal("Eudora the younger", names(two("I1", "I1")))
    end)

    it("lasts through a rebuild from the permanent record", function()
        merge("Boccace", "Signor Boccace", "One man.")
        plugin.book_data = VolumeStore.extract(plugin.book_data)
        plugin.characters = plugin.book_data.characters
        assert.are.equal(0, #plugin.characters)
        import()
        assert.are.equal(2, #plugin.characters)
        assert.are.equal("One man.", find(plugin.characters, "Signor Boccace").description)
    end)

    it("joins the new texts when an earlier volume was analysed again", function()
        merge("Boccace", "Signor Boccace", "One man.")
        series.books[1].characters[1].description = "A merchant from Florence."
        import()
        assert.are.equal(2, #plugin.characters)
        assert.truthy(find(plugin.characters, "Signor Boccace").description:find("from Florence", 1, true))
    end)

    it("is known in later volumes", function()
        merge("Boccace", "Signor Boccace", "One man.")
        series.books[2].entity_merges = VolumeStore.mergesForSeries(plugin.book_data.entity_merges)
        plugin.book_data, plugin.characters = {}, {}
        import()
        assert.are.equal(2, #plugin.characters)
        assert.are.equal("One man.", find(plugin.characters, "Signor Boccace").description)
    end)

    it("keeps a removed entry of this book's own in the record, not in the series file", function()
        table.insert(plugin.characters, { name = "Alicia", description = "Own.", states = { { chapter_index = 1 } } })
        merge("Alice", "Alicia", "Both.")
        assert.are.equal("Own.", plugin.book_data.entity_merges[1].entity.description)
        assert.is_nil(VolumeStore.mergesForSeries(plugin.book_data.entity_merges)[1].entity)
    end)

    it("does not bring one half back when the merged entry was deleted", function()
        merge("Boccace", "Signor Boccace", "One man.")
        plugin.book_data.deleted_entities = { { category = "characters", name = "Signor Boccace", aliases = { "Boccace" } } }
        import()
        assert.is_nil(find(plugin.characters, "Boccace"))
        assert.is_nil(find(plugin.characters, "Signor Boccace"))
    end)

    it("makes them one person of the graph, with their links and removed links", function()
        merge("Boccace", "Signor Boccace", "One man.")
        assert.is_nil(graph.people.I1)
        assert.are.equal("Signor Boccace", graph.people.I2.name)
        assert.are.equal("I2", graph.families.F1.husb)
        assert.is_true(graph.deleted_relationships["I2|I3|sibling"])
        -- Volume 1 lists both names again
        store:feedFromBook(graph, series.books[1], { book_index = 1 })
        plugin:finishSeriesGraphRebuild(graph, { slug = "s" }, store)
        assert.are.equal(1, #store:findPeopleByPrimaryName(graph, "Signor Boccace"))
        assert.are.equal(0, #store:findPeopleByPrimaryName(graph, "Boccace"))
    end)

    it("scans people only the graph knows, and keeps the book's entry", function()
        local scan = plugin:duplicateScanList(plugin.characters, "characters")
        assert.is_not_nil(find(scan, "Le banquier Boccace"))
        assert.are.equal(3, #plugin.characters)
        assert.is_true(merge("Le banquier Boccace", "Boccace", "One banker."))
        assert.are.equal(3, #plugin.characters)
        assert.is_nil(graph.people.I4)
        import()
        assert.are.equal(3, #plugin.characters)
        local kept = find(plugin.characters, "Boccace") or find(plugin.characters, "Le banquier Boccace")
        assert.are.equal("One banker.", kept.description)
        assert.are.equal("series_prior", kept.source)
    end)

    it("does not list a merged name again from the graph", function()
        merge("Boccace", "Signor Boccace", "One man.")
        assert.is_true(plugin:isListedAsMerged("Boccace", plugin.characters))
        assert.is_false(plugin:isListedAsMerged("Alice", plugin.characters))
        assert.is_false(plugin:isListedAsMerged("Boccace", {}))
    end)

    it("says which shared name made the local scan pair two entries", function()
        plugin.characters = { { name = "Portefruit", aliases = { "Le prévôt d’ici" } }, { name = "Messire", aliases = { "le prévôt d'ici" } } }
        local pairs_found = plugin:findLocalDuplicates(plugin.characters, "locations")
        assert.are.equal(1, #pairs_found)
        assert.truthy(pairs_found[1].reason:find("prévôt", 1, true))
    end)
end)
