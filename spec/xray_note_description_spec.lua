require("spec/spec_helper")

describe("Description in the family tree file", function()
    local Rich = require("xray_rich_fields")
    local Gedcom = require("xray_gedcom")
    local SeriesGraph = require("xray_series_graph")

    it("stays the same however often the file is written and read", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("saga", "Saga")
        local tom = store:upsertCharacter(graph, { name = "Tom Hale", description = "A sailor.\nBorn at sea.", role = "Captain",
            physical_traits = "Tall", mental_traits = "Calm", decisive_actions = "Leaves the port" }, { book_index = 1, chapter_index = 1 })
        tom.age, tom.status = "30", "deceased"
        for _ = 1, 3 do
            local text = Gedcom.write(graph, {})
            assert.truthy(text:find("Rôle : Captain", 1, true))
            store:importParsedGedcom(graph, Gedcom.parse(text), { book_index = 1, chapter_index = 1 })
        end
        assert.are.equal("A sailor.\nBorn at sea.", graph.people[tom.id].description)
        assert.are.equal("Captain", graph.people[tom.id].role)
        assert.are.equal("Tall", graph.people[tom.id].physical_traits)
    end)

    it("is repaired in a tree that already has the lines, except in the reader's own text", function()
        local store = SeriesGraph:new()
        local graph = { people = {
            A = { description = "A sailor.\nRôle : Captain\nÂge : 30\nRôle : Captain\nHis role : unknown." },
            B = { description = "Mine.\nRôle : Captain", pins = { description = "Mine.\nRôle : Captain" } },
            C = { description = "Rôle : Captain" }, D = {},
        } }
        store:cleanDescriptions(graph)
        assert.are.equal("A sailor.\nHis role : unknown.", graph.people.A.description)
        assert.are.equal("Mine.\nRôle : Captain", graph.people.B.description)
        assert.is_nil(graph.people.C.description)
        assert.are.equal("Plain", Rich.descriptionOfNote("Plain"))
    end)
end)
