require("spec/spec_helper")

describe("what a link is called", function()
    local Text = require("xray_relation_text")
    local SeriesGraph = require("xray_series_graph")

    local function at(chapter) return { book_index = 1, chapter_index = chapter } end
    local function short(words, opts)
        local aspects = {}
        for i, word in ipairs(words) do aspects[i] = { text = word } end
        return Text.short(aspects, opts)
    end

    it("says two short things at most", function()
        assert.are.equal("Protecteur / Complice", short({ "Protecteur", "Protecteur bienveillant", "Maître de fait de la ville", "Complice" }))
        assert.are.equal("Conseiller / allié", short({ "Conseiller militaire", "allié politique" }))
        assert.are.equal("Servante", short({ "Servante", "Servante dévouée et ancienne nourrice du vieux duc" }))
        assert.are.equal("valet", short({ "valet", "Serviteur", "Écuyer" }))
        assert.are.equal("loyal advisor", short({ "loyal advisor" }))
        assert.are.equal("Marchand de draps très", short({ "Marchand de draps très extraordinairement riche" }))
    end)

    it("prefers the tie to the office somebody holds", function()
        local holder = { occupation = "Capitaine du port, notaire" }
        assert.are.equal("Allié", short({ "Capitaine du port", "Allié" }, { holder = holder }))
        assert.are.equal("Allié", short({ "nouveau maire", "Allié", "Notaire" }, { holder = holder }))
        assert.are.equal("Notaire", short({ "Notaire" }, { holder = holder })) -- better than nothing
    end)

    it("keeps what the reader wrote, and two people together stay whole", function()
        assert.are.equal("Celui qui lui a tout appris du métier", Text.short({ { text = "Celui qui lui a tout appris du métier", kept = true } }))
        assert.are.equal("frère et sœur", short({ "frère et sœur" }, { pair = true }))
    end)

    describe("in the graph", function()
        local store, graph
        before_each(function()
            store = SeriesGraph:new()
            graph = store:emptyGraph("s", "S")
            graph.pair_language = "fr"
            for id, name in pairs({ I1 = "Anna Reed", I2 = "Tom Hale" }) do
                graph.people[id] = { id = id, name = name, visible_from = at(1) }
            end
        end)
        local function say(word, chapter, note) store:addAssociation(graph, "I1", "I2", word, note, { visible_from = at(chapter) }) end
        local function seen(chapter) return (store:linkText(graph, graph.associations[1], { book_index = 1, chapter_index = chapter })) end

        it("shows each word from the chapter that says it, however often the books are read again", function()
            for _ = 1, 3 do
                say("Protecteur", 2)
                say("Complice", 5)
                say("nouveau pape", 9)
                say("Ennemi", 9)
                store:normalizeAssociations(graph)
            end
            assert.are.equal(1, #graph.associations)
            assert.are.equal("Protecteur", seen(2))
            assert.are.equal("Protecteur", seen(4))
            assert.are.equal("Protecteur / Complice", seen(5))
            assert.are.equal("Complice / Ennemi", seen(9))
            local snap = store:snapshotAt(graph, { book_index = 1, chapter_index = 3, language = "fr" })
            assert.are.equal("Protecteur", snap.associations[1].rela)
        end)

        it("finds the places of words an older version had joined", function()
            graph.associations = { { from = "I1", to = "I2", rela = "Protecteur / Complice / Rival / Oncle", visible_from = at(2) } }
            store:mergePairLabel(graph, "I1", "I2", "Complice", { visible_from = at(6) })
            store:normalizeAssociations(graph)
            assert.are.equal("Protecteur / Oncle", seen(2)) -- nobody knows when "Rival" was said: it waits
            assert.is_nil(seen(8):find("Rival", 1, true))
            assert.truthy(seen(8):find("Complice", 1, true))
            say("Rival", 7)
            store:normalizeAssociations(graph)
            assert.is_nil(seen(6):find("Rival", 1, true))
            assert.truthy(seen(7):find("Rival", 1, true))
        end)

        it("does not tell the note of a later chapter early", function()
            say("Allié", 2, "They travel together.")
            say("Allié", 8, "They betray the king together.")
            assert.are.equal("They travel together.", graph.associations[1].note)
        end)

        it("gives each word back to its own chapter when a book is rebuilt", function()
            say("Protecteur", 2)
            say("Complice", 5)
            store:normalizeAssociations(graph)
            local out = store:exportRelationsToCache(graph)
            assert.are.equal("Protecteur", out["1:2"][1].rela)
            assert.are.equal("Complice", out["1:5"][1].rela)
        end)

        it("leaves alone what the reader wrote, and recognises a link by the words on screen", function()
            say("Protecteur", 2)
            say("Conseiller militaire", 3)
            say("allié politique", 3)
            store:normalizeAssociations(graph)
            assert.is_true(store:linkSays(graph.associations[1], seen(3)))
            assert.is_false(store:linkSays(graph.associations[1], "Ennemi"))
            store:editAssociation(graph, graph.associations[1], "rela", "Presque un père pour cette enfant perdue")
            store:normalizeAssociations(graph)
            assert.are.equal("Presque un père pour cette enfant perdue", seen(3))
        end)
    end)
end)
