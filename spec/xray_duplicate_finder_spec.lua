require("spec/spec_helper")
local Finder = require("xray_duplicate_finder")

describe("Duplicate finder", function()
    local function found(list)
        local out = {}
        for _, pair in ipairs(Finder.find(list)) do table.insert(out, pair.kind .. ": " .. pair.a.name .. " / " .. pair.b.name) end
        return table.concat(out, "; ")
    end

    it("finds names, shared aliases, parts of names and slips of spelling, the surest first", function()
        assert.are.equal("name: Anna Reed / Mrs Cole; alias: Tom Hale / Old Crow; part: Edwin V of Marsh / Edwin of Marsh; spelling: Baldwin Thorne / Baldvin Thorne", found({
            { name = "Baldwin Thorne" }, { name = "Anna Reed", aliases = { "Mrs Cole" } }, { name = "Edwin V of Marsh" }, { name = "Tom Hale", aliases = { "The Limper" } },
            { name = "Mrs Cole" }, { name = "Baldvin Thorne" }, { name = "Edwin of Marsh" }, { name = "Old Crow", aliases = { "the limper" } },
        }))
    end)

    it("does not take a title many people have, or a common word, for a name", function()
        assert.are.equal("", found({
            { name = "Ann", aliases = { "my lord" } }, { name = "Bea", aliases = { "my lord" } }, { name = "Cal", aliases = { "my lord" } }, { name = "Dan", aliases = { "my lord" } },
            { name = "Count of Marsh" }, { name = "Count of Thorne" }, { name = "Jean Marsh" }, { name = "Jeanne Marsh" }, { name = "North Tower" }, { name = "South Tower" },
        }))
    end)

    it("handles places and terms", function()
        assert.are.equal("page: Old Mill / The Mill House; part: The Harbour / Harbour; spelling: Bailiff / Bailiffs", found({
            { name = "Old Mill", wikipedia_url = "x" }, { name = "The Mill House", wikipedia_url = "x" }, { name = "The Harbour" }, { name = "Harbour" }, { name = "Bailiff" }, { name = "Bailiffs" },
        }))
    end)

    it("knows what speaks against a merge", function()
        assert.are.equal("number", Finder.obstacle({ name = "Edric III" }, { name = "Edric IV" }))
        assert.are.equal("gender", Finder.obstacle({ name = "A", gender = "homme" }, { name = "B", gender = "Female" }))
        assert.are.equal("birth", Finder.obstacle({ name = "A", birth_date = "1801" }, { name = "B", birth_date = "1830-01-02" }))
        assert.is_nil(Finder.obstacle({ name = "A", birth_date = "1801" }, { name = "B", birth_date = "ABT 1830", birth_estimated = true }))
        local store = require("xray_series_graph"):new()
        local graph = store:emptyGraph("saga", "Saga")
        store:feedFromBook(graph, { characters = { { name = "A" }, { name = "B" } } }, { book_index = 1 })
        assert.is_nil(Finder.obstacle({ name = "A" }, { name = "B" }, { graph = graph, store = store }))
        store:addParentChild(graph, store:findPersonByName(graph, "A").id, store:findPersonByName(graph, "B").id, {})
        assert.are.equal("relatives", Finder.obstacle({ name = "A" }, { name = "B" }, { graph = graph, store = store }))
    end)
end)
