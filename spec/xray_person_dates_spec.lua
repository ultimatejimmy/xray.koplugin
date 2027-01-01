require("spec/spec_helper")

describe("First appearance of the people of the tree", function()
    local Dates = require("xray_person_dates")
    local SeriesGraph = require("xray_series_graph")
    local UI = require("xray_graph_ui")
    local store, graph

    local function person(id, name, book, chapter, books)
        graph.people[id] = { id = id, name = name, aliases = {}, visible_from = { book_index = book, chapter_index = chapter }, books = books }
    end

    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("saga", "Saga")
    end)

    it("comes from the first volume that knows them", function()
        person("I1", "Anna Reed", 1, nil, { 2, 3, 1 })
        person("I2", "Tom Hale", 1, 4, { 1, 2 })
        person("I3", "Mark Cole", 1, nil, { 1, 4 })
        person("I4", "Facts Only", 1, 0, { 1 })
        local tom = { name = "Tom Hale", graph_id = "I2", visible_from = { chapter_index = 4 } }
        Dates.note(graph, 1, { tom, { name = "Anna Reed", graph_id = "I1", source = "series_prior" } })
        Dates.note(graph, 2, { { name = "Anna Reed", graph_id = "I1", visible_from = { chapter_index = 7, page_hint = 90 } }, { name = "Tom Hale", graph_id = "I2" } })
        Dates.note(graph, 3, { { name = "Anna Reed", graph_id = "I1", visible_from = { chapter_index = 1 } } })
        assert.are.equal(2, Dates.apply(graph, store))
        assert.are.same({ book_index = 2, chapter_index = 7, page_hint = 90 }, graph.people.I1.visible_from)
        assert.are.same({ 2, 3 }, graph.people.I1.books)
        assert.are.same({ book_index = 1, chapter_index = 4 }, graph.people.I2.visible_from)
        assert.are.same({ book_index = 4 }, graph.people.I3.visible_from) -- volume 4 was not fed
        assert.are.same({ book_index = 1, chapter_index = 0 }, graph.people.I4.visible_from)
        assert.are.equal(0, Dates.apply(graph, store))
        assert.is_nil(tom.visible_from.book_index)
    end)

    it("keeps a later volume, and somebody not met yet in this one", function()
        person("I1", "Later Man", 3, 2, { 3 })
        person("I2", "Not Yet", 1, 9, { 1, 3 })
        person("I3", "Known Before", 1, 2, { 1, 2 })
        Dates.note(graph, 1, {}, { { name = "Not Yet" } })
        assert.are.equal(1, Dates.apply(graph, store))
        assert.are.equal(3, graph.people.I1.visible_from.book_index)
        assert.are.equal(9, graph.people.I2.visible_from.chapter_index)
        assert.are.equal(2, graph.people.I3.visible_from.book_index)
        -- a volume that was not fed keeps its earlier date
        person("I4", "Old Friend", 1, 5, { 1, 2 })
        Dates.note(graph, 2, { { name = "Old Friend", graph_id = "I4", visible_from = { chapter_index = 3 } } })
        assert.are.equal(0, Dates.apply(graph, store))
        assert.are.equal(1, graph.people.I4.visible_from.book_index)
    end)

    it("hides somebody of an unread chapter who was dated from an earlier volume", function()
        person("I1", "Not Yet", 1, nil, { 1, 2 })
        Dates.note(graph, 1, { { name = "Tom Hale" } })
        Dates.note(graph, 2, {}, { { name = "Not Yet", visible_from = { chapter_index = 12 } } })
        assert.are.equal(1, Dates.apply(graph, store))
        assert.are.same({ book_index = 2, chapter_index = 12 }, graph.people.I1.visible_from)
        assert.are.same({ 2 }, graph.people.I1.books)
    end)

    it("does not put people of a later volume into the first volume's list", function()
        person("I1", "Anna Reed", 1, nil, { 2, 1 })
        store.save = function() return true end
        local cache = { series_index = 1, characters = { { name = "Tom Hale", visible_from = { chapter_index = 1 } } } }
        local plugin = setmetatable({ characters = cache.characters, book_data = cache, log = function() end,
            getSeriesGraphStore = function() return store end }, { __index = UI })
        local ctx = { slug = "saga", book_index = 1, chapter_index = 5 }
        UI.feedSeriesGraphLoadedBook(plugin, graph, ctx, store, { index = 1 }, cache)
        UI.finishSeriesGraphRebuild(plugin, graph, ctx, store)
        assert.are.equal(1, #cache.characters)
        assert.are.equal(2, graph.people.I1.visible_from.book_index)
    end)
end)
