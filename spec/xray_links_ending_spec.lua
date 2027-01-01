require("spec/spec_helper")
local SeriesGraph, Text = require("xray_series_graph"), require("xray_relation_text")

-- A link the story breaks: the old word goes at the place of the break, and is still there before it.
describe("links that end", function()
    local store, graph
    local function gate(chapter) return { book_index = 1, chapter_index = chapter } end
    local function at(chapter) return { book_index = 1, chapter_index = chapter, page = 1 } end
    local function say(chapter, item)
        item.kind, item.type, item.visible_from = item.kind or "ASSO", item.type or "asso", gate(chapter)
        item.from, item.to = item.from or "Anna Reed", item.to or "Tom Cole"
        store:mergeAnalyzedRelations(graph, { relations = { item } }, { book_index = 1, chapter_index = chapter, language = "en" })
    end
    -- What A is to B, and B to A, on the screen
    local function shown(chapter, graph_)
        local out = {}
        for _, asso in ipairs(store:snapshotAt(graph_ or graph, at(chapter)).associations) do
            out[asso.from] = asso.rela
            out[asso.to] = out[asso.to] or asso.to_role
        end
        return out.I1, out.I2
    end
    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("saga_ending")
        graph.pair_language = "en"
        graph.people = {
            I1 = { id = "I1", name = "Anna Reed", aliases = {}, sex = "F", visible_from = gate(1) },
            I2 = { id = "I2", name = "Tom Cole", aliases = {}, sex = "M", visible_from = gate(1) },
        }
        graph.next_indi = 3
    end)

    it("lose the old word where it ends, on both sides", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(7, { from_role = "traitor", to_role = "victim", ends = { "ally" } })
        local a, b = shown(6)
        assert.are.equal("ally", a:lower())
        assert.are.equal("ally", (b or a):lower())
        a, b = shown(7)
        assert.are.equal("traitor", a)
        assert.are.equal("victim", b)
    end)

    it("do not lose what the break leaves standing, nor a family tie", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(3, { from_role = "creditor", to_role = "debtor" })
        say(4, { from_role = "cousin", to_role = "cousin" })
        say(7, { from_role = "enemy", to_role = "enemy", ends = "ally / cousin" })
        local words = {}
        for _, asso in ipairs(graph.associations) do words[#words + 1] = tostring(store:standingWords(asso, at(7))):lower() end
        local all = table.concat(words, " | ")
        assert.is_nil(all:find("ally", 1, true))
        for _, word in ipairs({ "creditor", "enemy", "cousin" }) do assert.truthy(all:find(word, 1, true), word .. " in " .. all) end
    end)

    it("can begin again, and the order in which chapters come does not matter", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(7, { from_role = "enemy", to_role = "enemy", ends = { "ally" } })
        say(5, { from_role = "ally", to_role = "ally" }) -- scanned again: before the break
        assert.are.equal("enemy", shown(8):lower())
        say(9, { from_role = "ally", to_role = "ally", ends = { "enemy" } })
        assert.are.equal("enemy", shown(8):lower())
        assert.are.equal("ally", shown(9):lower())
        say(7, { from_role = "enemy", to_role = "enemy", ends = { "ally" } }) -- fed again
        assert.are.equal("ally", shown(9):lower())
        assert.are.equal("enemy", shown(8):lower())
    end)

    it("do not show the shared word once it is over", function()
        say(2, { between = "allies" })
        say(7, { from_role = "traitor", to_role = "victim", ends = { "allies" } })
        local function row(chapter)
            for _, one in ipairs(store:buildStoredRelationRows(graph, "I1", at(chapter))) do if one.kind == "asso" then return one end end
        end
        assert.are.equal("allies", row(6).between_label)
        assert.is_nil(row(7).between_label)
        assert.are.equal("traitor", row(7).role)
    end)

    it("are not taken for what replaces them, when it holds the same word", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(3, { from_role = "cousin", to_role = "cousin" })
        say(7, { from_role = "former political ally", to_role = "former political ally", ends = { "ally" } })
        local all = tostring(shown(7)) .. tostring(select(2, shown(7)))
        assert.truthy(all:find("former political ally", 1, true), all)
        assert.is_nil(tostring(shown(6)):find("former", 1, true))
    end)

    it("keep what the reader wrote", function()
        say(2, { from_role = "ally", to_role = "ally" })
        store:editAssociation(graph, graph.associations[1], "rela", "old comrade")
        store:endWords(graph, "I1", "I2", { "old comrade" }, gate(7), function() return "enemy" end)
        assert.are.equal("old comrade", shown(8))
    end)

    it("ignore an end that contradicts itself or names no known word", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(7, { from_role = "ally", to_role = "ally", ends = { "ally" } })
        say(7, { from_role = "creditor", to_role = "debtor", ends = { "jailer" } })
        local words = tostring(store:standingWords(graph.associations[1], at(8))):lower()
        assert.truthy(words:find("ally", 1, true))
    end)

    it("disappear when nothing takes their place", function()
        say(2, { from_role = "ally", to_role = "ally" })
        store:endWords(graph, "I1", "I2", { "ally" }, gate(7), function() end)
        assert.are.equal(1, #store:snapshotAt(graph, at(6)).associations)
        assert.are.equal(0, #store:snapshotAt(graph, at(7)).associations)
    end)

    it("know a word by what it means", function()
        assert.are.equal(Text.meaning("ally"), Text.meaning("political ally"))
        assert.is_nil(Text.meaning("Constable of France"))
        assert.is_true(Text.holds({ text = "x" }))
    end)
end)
