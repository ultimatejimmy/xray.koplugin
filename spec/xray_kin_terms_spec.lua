require("spec/spec_helper")

describe("relatives deduced from the tree", function()
    local Kin = require("xray_kin_terms")
    local store, graph

    before_each(function()
        store = require("xray_series_graph"):new()
        graph = store:emptyGraph("s", "S")
        local function person(id, sex) graph.people[id] = { id = id, name = id, sex = sex } end
        for _, id in ipairs({ "tom", "dad", "grandpa", "uncle", "half", "wifedad", "wifebro", "nephew", "cousin", "ally" }) do person(id, "M") end
        for _, id in ipairs({ "wife", "mum", "newwife", "sister", "aunt", "browife", "wifemum", "newkid", "her_ex" }) do person(id, "F") end
        graph.families = {
            F1 = { id = "F1", husb = "dad", wife = "mum", children = { "tom", "sister" } },
            F2 = { id = "F2", husb = "dad", wife = "newwife", children = { "half" } },
            F3 = { id = "F3", husb = "tom", wife = "wife", children = {} },
            F4 = { id = "F4", husb = "wifedad", wife = "wifemum", children = { "wife", "wifebro" } },
            F5 = { id = "F5", husb = "wifebro", wife = "browife", children = { "nephew" } },
            F6 = { id = "F6", husb = "grandpa", children = { "dad", "uncle" } },
            F7 = { id = "F7", husb = "uncle", wife = "aunt", children = { "cousin" } },
            F8 = { id = "F8", wife = "newwife", husb = "ally", children = { "newkid" } },
        }
    end)

    -- What `id` is to each of the others
    local function said(id, lang)
        local out = {}
        local index = store:buildKinIndex(graph, { full_book = true })
        for other, way in pairs(Kin.waysFrom(index, id)) do out[other] = Kin.describe(way, store:kinAbout(graph, index, lang or "fr")).text end
        return out
    end

    it("tells the wife's mother from the father's new wife", function()
        assert.are.equal("belle-mère", said("wifemum").tom)
        assert.are.equal("belle-mère", said("newwife").tom)
        assert.are.equal("mother-in-law", said("wifemum", "en").tom)
        assert.are.equal("stepmother", said("newwife", "en").tom)
        assert.are.equal("suegra", said("wifemum", "es").tom)
        assert.are.equal("madrastra", said("newwife", "es").tom)
        assert.are.equal("Schwiegermutter", said("wifemum", "de").tom)
    end)

    it("names the in-laws and the half and step family", function()
        local tom = said("tom")
        assert.are.equal("gendre", tom.wifedad)
        assert.are.equal("beau-frère", tom.wifebro)
        assert.are.equal("beau-frère", tom.browife)
        assert.are.equal("demi-frère", tom.half)
        assert.are.equal("quasi-frère", tom.newkid)
        assert.are.equal("beau-fils", tom.newwife)
        assert.are.equal("oncle par alliance", tom.nephew)
        assert.are.equal("neveu par alliance", tom.aunt)
        assert.are.equal("cousin", tom.cousin)
        assert.are.equal("petit-fils", tom.grandpa)
        assert.are.equal("belle-sœur", said("wife").sister)
    end)

    it("does not call the father's wife a stepmother while the mother may be her", function()
        graph.families.F1.wife = nil
        assert.are.equal("épouse du père", said("newwife").tom)
        assert.are.equal("wife of the father", said("newwife", "en").tom)
    end)

    it("puts up to three words together, then says it is distant", function()
        assert.are.equal("frère de la belle-fille", said("wifebro").dad)
        assert.are.equal("distant", Kin.describe({ path = { "a", "b", "c", "d", "e", "f", "g", "h" },
            steps = { "spouse", "spouse", "spouse", "spouse", "spouse", "spouse", "spouse" } },
            { sexOf = function() end, parentCount = function() return 2 end, lang = "en" }).kind)
    end)

    it("keeps of a written link only what the tree does not say", function()
        assert.are.equal("Rival", Kin.without("Rival / Beau-frère", { kind = "siblingInLaw" }))
        assert.is_nil(Kin.without("Belle-mère", { kind = "stepParent" }))
        assert.are.equal("Uncle", Kin.without("Uncle", { kind = "siblingInLaw" }))
        graph.associations = {
            { from = "wifebro", to = "tom", rela = "Rival / Beau-frère", from_role = "Rival / Beau-frère", to_role = "Beau-frère", note = "They quarrel." },
            { from = "wifemum", to = "tom", rela = "Belle-mère", note = "She welcomes him." },
            { from = "ally", to = "tom", rela = "Beau-frère" }, -- the tree says otherwise
        }
        local rows = {}
        for _, row in ipairs(store:listRelations(graph, "tom", { full_book = true, language = "fr" })) do
            rows[row.other_id] = (rows[row.other_id] and rows[row.other_id] .. " + " or "") .. row.kind .. ":" .. row.role
            if row.other_id == "wifemum" then assert.are.equal("She welcomes him.", row.note) end
        end
        assert.are.equal("marriage:beau-frère + asso:Rival", rows.wifebro)
        assert.are.equal("marriage:belle-mère", rows.wifemum)
        assert.is_truthy(rows.ally:find("asso:Beau-frère", 1, true))
        assert.are.equal(3, #graph.associations)
        assert.are.equal("Rival / Beau-frère", graph.associations[1].from_role)
    end)

    it("says both when a cousin is a brother-in-law too", function()
        graph.families.F9 = { id = "F9", husb = "cousin", wife = "sister", children = {} }
        local both
        for _, row in ipairs(store:listRelations(graph, "tom", { full_book = true, language = "fr" })) do if row.other_id == "cousin" then both = row end end
        local sentence = require("xray_graph_ui").relationSentence({ loc = { t = function(_, key) return key end } }, graph.people.tom, graph.people.cousin, both)
        assert.are.equal("cousin", both.role)
        assert.are.equal("tom is cousin and beau-frère of cousin", sentence)
    end)

    it("knows nothing the reader has not reached", function()
        graph.families.F3.visible_from = { book_index = 1, chapter_index = 9 }
        for _, row in ipairs(store:listRelations(graph, "tom", { book_index = 1, chapter_index = 2 })) do
            assert.are_not.equal("wifemum", row.other_id)
        end
    end)
end)
