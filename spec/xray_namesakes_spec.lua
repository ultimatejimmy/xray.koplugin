require("spec/spec_helper")
local SeriesGraph = require("xray_series_graph")

-- A parent and a child of one name, in any language: told apart by what is known of them, never by words
describe("two people of one name", function()
    local store, graph
    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("n", "N")
        graph.people.I1 = { id = "I1", name = "Анна", aliases = {}, books = { 1 }, birth_date = "1270", sex = "F" }
        graph.people.I2 = { id = "I2", name = "Анна", aliases = { "Аннушка" }, books = { 1 }, birth_date = "ABT 1301", sex = "F" }
    end)
    local function found(sheet) sheet.name = "Анна" return store:findPersonForCharacter(graph, sheet).id end

    it("are told by the number the sheet carries, by birth, by another name", function()
        assert.equals("I1", found({ graph_id = "I1", birth_date = "1300" }))
        assert.equals("I2", found({ birth_date = "1303" }))
        assert.equals("I1", found({ birth_date = "ABT 1268" }))
        assert.equals("I2", found({ aliases = { "Аннушка" } }))
    end)
    it("are told by sex, and the same one is always chosen when nothing tells", function()
        graph.people.I1.sex = "M"
        assert.equals("I2", found({ gender = "F" }))
        graph.people.I1.sex, graph.people.I2.aliases = "F", {}
        for _ = 1, 3 do assert.equals("I1", found({})) end
    end)

    it("each said to be the parent of the other: birth tells which is the child", function()
        graph.families = { F1 = { id = "F1", wife = "I1", children = { "I2" } }, F2 = { id = "F2", wife = "I2", children = { "I1" } } }
        assert.equals(1, store:breakImpossibleParentLinks(graph))
        local children = {}
        for _, family in pairs(graph.families) do for _, child in ipairs(family.children) do children[#children + 1] = (family.wife or "?") .. ">" .. store:childId(child) end end
        assert.equals("I1>I2", table.concat(children, " "))
    end)
    it("a parent named otherwise in the words of a sheet stays: only the links count", function()
        graph.people.I3 = { id = "I3", name = "Hugo", aliases = {}, books = { 1 } }
        graph.people.I2.description = "Fille de Hugo."
        graph.families = { F1 = { id = "F1", wife = "I1", children = { "I2" } } }
        assert.equals(0, store:breakImpossibleParentLinks(graph))
    end)
end)
