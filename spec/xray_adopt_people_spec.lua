require("spec/spec_helper")

describe("People of the tree without an entry", function()
    local plugin, graph, store, saved
    local UI = require("xray_graph_ui")

    before_each(function()
        store = require("xray_series_graph"):new()
        graph = store:emptyGraph("saga", "Saga")
        graph.people = {
            I1 = { id = "I1", name = "Anna Reed", aliases = {}, visible_from = { book_index = 1 } },
            I2 = { id = "I2", name = "Tom Hale", aliases = { "Tommy" }, role = "Sailor", description = "A sailor.", birth_date = "1801",
                visible_from = { book_index = 2, chapter_index = 3, page_hint = 40 }, states = { { book_index = 2, chapter_index = 5, description = "A captain." } } },
            I3 = { id = "I3", name = "Old King", aliases = {}, description = "A king.", visible_from = { book_index = 1, chapter_index = 9 } },
            I4 = { id = "I4", name = "Mrs Cole", aliases = {}, visible_from = { book_index = 2, chapter_index = 1 } },
            I5 = { id = "I5", name = "Later Man", aliases = {}, visible_from = { book_index = 3, chapter_index = 1 } },
            I6 = { id = "I6", name = "Gone Man", aliases = {}, visible_from = { book_index = 2, chapter_index = 1 } },
        }
        saved = 0
        plugin = setmetatable({
            characters = { { name = "Anna Reed", aliases = { "Mrs Cole" } } }, book_data = { series_index = 2 },
            isBlockedByDeletion = function(_, _, item) return item.name == "Gone Man" end,
            checkpointHorizonScan = function() saved = saved + 1 end, log = function() end,
        }, { __index = UI })
    end)

    it("get one, visible from the same chapter, once", function()
        assert.are.equal(2, plugin:adoptGraphPeople(graph, { book_index = 2 }))
        local tom, king = plugin.characters[2], plugin.characters[3]
        assert.are.equal("Tom Hale", tom.name)
        assert.is_nil(tom.source)
        assert.are.equal("I2", tom.graph_id)
        assert.are.equal("1801", tom.birth_date)
        assert.are.equal(3, tom.visible_from.chapter_index)
        assert.are.equal(5, tom.states[1].chapter_index)
        assert.are.equal("series_prior", king.source)
        assert.are.equal(1, king.source_book)
        assert.is_nil(king.visible_from)
        assert.are.equal(1, saved)
        assert.are.equal(0, plugin:adoptGraphPeople(graph, { book_index = 2 }))
        assert.are.equal(1, saved)
        table.insert(tom.aliases, "Changed")
        assert.are.equal(1, #graph.people.I2.aliases)
    end)

    it("do not end up in another volume's list", function()
        plugin.book_data.series_index = 1
        assert.are.equal(0, plugin:adoptGraphPeople(graph, { book_index = 2 }))
    end)
end)
