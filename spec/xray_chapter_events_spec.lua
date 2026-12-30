require("spec/spec_helper")

describe("events of the chapter being read", function()
    local SeriesGraph = require("xray_series_graph")
    local Companion = require("xray_companion")
    local store, graph

    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("s", "S")
        graph.people = {
            I1 = { id = "I1", name = "Anna Reed", aliases = {}, visible_from = { book_index = 1, chapter_index = 1 } },
            I2 = { id = "I2", name = "Mark Cole", aliases = { "Mark", "Old Mark Cole" }, visible_from = { book_index = 2, chapter_index = 5, page_hint = 80 } },
            I3 = { id = "I3", name = "Mark Hale", aliases = { "Mark" }, visible_from = { book_index = 1, chapter_index = 2 } },
        }
        graph.chapter_narratives = {
            ["2:4"] = { book_index = 2, chapter_index = 4, page = 40, note = "All of it.", moments = { { label = "x", summary = "Mark Cole", characters = {} } } },
            ["2:5"] = { book_index = 2, chapter_index = 5, page = 60, note = "How it ends.", source_quote = "q", span_label = "June", moments = {
                { label = "One", summary = "Anna waits for Mark.", characters = { "Anna Reed" } },
                { label = "Two", summary = "Someone comes in.", characters = { "Mark Cole" } },
                { label = "Three", summary = "Old Mark Cole leaves.", characters = {} },
                { label = "Four", summary = "Night.", characters = { "Anna Reed" } },
            } },
        }
    end)

    local function at(pct, page, extra)
        local ctx = { book_index = 2, chapter_index = 5, page = page, chapter_pct = pct }
        for k, v in pairs(extra or {}) do ctx[k] = v end
        local found = store:snapshotAt(graph, ctx).chapter_narratives
        local labels = {}
        for _, moment in ipairs(found["2:5"].moments) do table.insert(labels, moment.label) end
        return table.concat(labels, " "), found["2:5"], found["2:4"], ctx
    end

    it("appear as the reader comes to them", function()
        local labels, chapter, earlier = at(0, 60)
        assert.are.equal("One", labels)
        assert.is_nil(chapter.note)
        assert.is_nil(chapter.source_quote)
        assert.are.equal("June", chapter.span_label)
        assert.is_true(chapter.reached_only)
        assert.is_nil(earlier.reached_only)
        local _, _, _, ctx = at(0, 60)
        local sidecar = require("xray_rich_fields").buildSidecar(store:snapshotAt(graph, ctx), ctx)
        local sent = {}
        for _, item in ipairs(sidecar.books[1].chapters) do sent[item.chapter_index] = item.narrative.reached_only or false end
        assert.are.same({ [4] = false, [5] = true }, sent)
        assert.are.equal("All of it.", earlier.note) -- a finished chapter is whole
        assert.are.equal(1, #earlier.moments)
        assert.are.equal("One Two Three", (at(0.5, 85)))
        labels, chapter = at(0.97, 99)
        assert.are.equal("One Two Three Four", labels)
        assert.are.equal("How it ends.", chapter.note)
        assert.is_nil(chapter.reached_only)
        assert.are.equal(4, #graph.chapter_narratives["2:5"].moments) -- the tree keeps everything
        assert.are.equal("How it ends.", graph.chapter_narratives["2:5"].note)
    end)

    it("tell where the story is, not all the places of the chapter", function()
        local chapter = graph.chapter_narratives["2:5"]
        chapter.location = "Orly and the castle of Villemont"
        chapter.moments[1].place, chapter.moments[2].place = "Orly", "Castle of Villemont"
        chapter.travels = { { from = "Brest", to = "Orly" }, { from = "Orly", to = "Villemont" } }
        local ahead = { unreached_places = { villemont = true } }
        local _, now = at(0, 60)
        assert.are.equal("Orly", now.location)
        assert.are.equal(1, #now.travels)
        _, now = at(0.5, 85, ahead)
        assert.are.equal("Orly", now.location)
        assert.are.equal(1, #now.travels)
        _, now = at(0.5, 85)
        assert.are.equal("Castle of Villemont", now.location)
        assert.are.equal(2, #now.travels)
        _, now = at(0.97, 99)
        assert.are.equal("Orly and the castle of Villemont", now.location)
    end)

    it("wait for somebody not met yet, or leave them out of the list", function()
        local labels, chapter = at(0.8, 70)
        assert.are.equal("One Two Four", labels) -- the text of "Three" names Mark Cole
        assert.are.equal(0, #chapter.moments[2].characters)
        assert.are.equal(1, #graph.chapter_narratives["2:5"].moments[2].characters)
        assert.are.equal("One Two Four", (at(nil, 70))) -- place unknown: only the people decide
        assert.are.equal("One Two Three Four", (at(0, 60, { full_book = true })))
    end)

    it("start where the text names the people who are new in them", function()
        local moments = graph.chapter_narratives["2:5"].moments
        moments[2].characters, moments[3].summary = { "Anna Reed", "Mark Hale", "Someone", "Other One" }, "Later."
        local named = { ["mark hale"] = 64, ["other one"] = 66, someone = 63, ["anna reed"] = 60 }
        assert.are.equal("One", (at(0.3, 63, { first_named = named })))
        assert.are.equal("One Two", (at(0.3, 64, { first_named = named })))
        assert.are.equal("One", (at(0.05, 64, { first_named = named }))) -- named early, in passing
        assert.are.equal("One Two Three", (at(0.5, 85, { first_named = named }))) -- nobody new: its rank decides
    end)

    it("are sent to the website when one more is reached", function()
        local host = setmetatable({ characters = {}, _series_graph = graph, getSeriesGraphStore = function() return store end,
            isPositionGateUnlocked = function() return true end }, { __index = Companion })
        local _, _, _, first = at(0, 60)
        local _, _, _, later = at(0.5, 85)
        host._companion_has_snapshot, host._companion_last = true, { book_index = 2, chapter_index = 5 }
        host._companion_snapshot_at = { book_index = 2, chapter_index = 5, named = Companion.NAMED_LISTS, met = host:companionPeopleMet(first) }
        assert.is_false(host:companionNeedsSnapshot(first))
        assert.is_true(host:companionNeedsSnapshot(later))
        assert.are_not.equal(Companion.companionVisibilitySignature(store:snapshotAt(graph, { book_index = 2, chapter_index = 5, page = 85, chapter_pct = 0.2 })),
            Companion.companionVisibilitySignature(store:snapshotAt(graph, later)))
    end)
end)
