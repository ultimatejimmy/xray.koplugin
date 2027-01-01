require("spec/spec_helper")

local GraphUI = require("xray_graph_ui")

describe("xray_graph_ui relationship sentences", function()
    local plugin = { loc = nil }

    it("reads family links as a full sentence from the sheet character", function()
        local clemence = { name = "Clémence de Hongrie", sex = "F" }
        local louis = { name = "Louis X de France", sex = "M" }
        local charles = { name = "Charles Martel de Hongrie", sex = "M" }
        local jeanne = { name = "Jeanne de Bourgogne", sex = "F" }

        assert.are.equal(
            "Clémence de Hongrie is wife of Louis X de France",
            GraphUI.relationSentence(plugin, clemence, louis, { kind = "blood", role = "spouse" })
        )
        assert.are.equal(
            "Clémence de Hongrie is daughter of Charles Martel de Hongrie",
            GraphUI.relationSentence(plugin, clemence, charles, { kind = "blood", role = "parent" })
        )
        local marie = { name = "Marie de Hongrie", sex = "F" }
        assert.are.equal(
            "Clémence de Hongrie is granddaughter of Marie de Hongrie",
            GraphUI.relationSentence(plugin, clemence, marie, { kind = "blood", role = "grandparent" })
        )
        assert.are.equal(
            "Clémence de Hongrie is mother of Jeanne de Bourgogne",
            GraphUI.relationSentence(plugin, clemence, jeanne, { kind = "blood", role = "child" })
        )
    end)

    it("does not rebuild the series graph while opening a chapter whose graph is current", function()
        local rebuilt = 0
        local opener = {
            loc = nil,
            getSeriesGraphContext = function()
                return { book_index = 4, chapter_index = 3 }
            end,
            companionGraphIsStale = function() return false end,
            rebuildSeriesGraphFromCaches = function()
                rebuilt = rebuilt + 1
            end,
        }
        assert.is_false(GraphUI.refreshCompanionRelationsOnChapterChange(opener, 12))
        assert.are.equal(0, rebuilt)
    end)

    it("reuses the series graph when opening relationships for the same chapter", function()
        local rebuilt = 0
        local loaded = 0
        local graph = { series_slug = "rois", people = {}, built_book = 4, built_chapter = 3 }
        local plugin = {
            loc = nil,
            _series_graph = graph,
            getSeriesGraphContext = function()
                return { slug = "rois", book_index = 4, chapter_index = 3, series_name = "Rois" }
            end,
            getSeriesGraphStore = function()
                return {
                    load = function()
                        loaded = loaded + 1
                        return graph
                    end,
                    getGraphPath = function() return "/tmp/rois.graph.lua" end,
                }
            end,
            rebuildSeriesGraphFromCaches = function()
                rebuilt = rebuilt + 1
            end,
        }
        setmetatable(plugin, { __index = GraphUI })
        local reused = GraphUI.loadSeriesGraphForView(plugin)
        assert.are.equal(graph, reused)
        assert.are.equal(0, rebuilt)
        assert.are.equal(0, loaded)
    end)

    it("reads an incoming association from the other character", function()
        local clemence = { name = "Clémence de Hongrie", sex = "F" }
        local eudeline = { name = "Dame Eudeline", sex = "F" }
        assert.are.equal(
            "Dame Eudeline is servante of Clémence de Hongrie",
            GraphUI.relationSentence(plugin, clemence, eudeline, {
                kind = "asso",
                role = "Servante",
                outgoing = false,
            })
        )
    end)
end)
