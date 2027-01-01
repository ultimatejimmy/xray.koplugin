require("spec/spec_helper")
local Facts = require("xray_reference_facts")
local SeriesGraph = require("xray_series_graph")
local utils = require("xray_utils")

describe("Verified family facts", function()
    local index = Facts.index({ people = {
        { names = { "Saint Louis", "Louis IX" }, birth = "1215", parents = { "Louis VIII" }, spouses = { "Marguerite" },
            create_from = { book_index = 1, chapter_index = 24 } },
        { names = { "Louis VIII" }, birth = "1187", spouses = { "Blanche" } },
        { names = { "Robert de Clermont" }, birth = "1256", parents = { "Louis IX" } },
        { names = { "Louis X" }, birth = "1289", parents = { "Philippe IV" }, spouses = { "Clémence" } },
        { names = { "Jeanne" }, parents = { "Louis X" } },
    }, links = { { from = "Caëtani", to = "Stefaneschi", was = "oncle", rela = "cousin" } } })
    local store, graph, original

    local function id_of(name)
        for id, person in pairs(graph.people) do if person.name == name then return id end end
    end
    local function parents_of(name)
        local found = {}
        for _, fam in pairs(graph.families) do
            for _, child in ipairs(fam.children or {}) do
                if (child.id or child) == id_of(name) then
                    for _, role in ipairs({ "husb", "wife" }) do
                        if fam[role] then table.insert(found, graph.people[fam[role]].name) end
                    end
                end
            end
        end
        table.sort(found)
        return table.concat(found, ",")
    end

    before_each(function()
        original = Facts.forSeries
        Facts.forSeries = function() return index end
        store = SeriesGraph:new()
        -- The mix-up as it was: Louis X answers to the name of Saint Louis and has his family.
        graph = store:emptyGraph("saga", "Saga")
        graph.next_indi = 20
        graph.people = {
            I1 = { id = "I1", name = "Louis X", sex = "M", aliases = { "Le Hutin", "Saint Louis", "Louis IX", "Louis VI le Gros" } },
            I2 = { id = "I2", name = "Blanche", sex = "F", aliases = {} },
            I3 = { id = "I3", name = "Robert de Clermont", sex = "M", aliases = {} },
            I4 = { id = "I4", name = "Louis VIII", sex = "M", aliases = {} },
            I5 = { id = "I5", name = "Jeanne", sex = "F", aliases = {} },
            I6 = { id = "I6", name = "Caëtani", aliases = {} },
            I7 = { id = "I7", name = "Stefaneschi", aliases = {} },
        }
        graph.families = {
            F1 = { id = "F1", husb = "I1", wife = "I2", children = { { id = "I5" } } },
            F2 = { id = "F2", husb = "I1", children = { { id = "I3" }, { id = "I5" } } },
            F3 = { id = "F3", husb = "I4", children = { { id = "I1" } } },
        }
        graph.associations = {
            { from = "I1", to = "I3", rela = "grand-père" },
            { from = "I6", to = "I7", rela = "Oncle" },
        }
    end)
    after_each(function() Facts.forSeries = original end)

    it("knows that a ruler's number names different people", function()
        assert.is_true(utils.isOtherNumber("Louis IX", "Louis X de France"))
        assert.is_true(utils.isOtherNumber("Édouard II", "Édouard III"))
        assert.is_false(utils.isOtherNumber("Saint Louis", "Louis IX"))
        assert.is_false(utils.isOtherNumber("Louis le Hutin", "Louis X"))
        assert.is_false(utils.isOtherNumber("Philippe V", "Philippe de Poitiers"))
        assert.is_false(utils.isOtherNumber("Philippe IV", "Louis X"))
    end)

    it("gives Saint Louis his own place and family back", function()
        store:applyReferenceFacts("saga", graph)
        assert.are.equal("Le Hutin", table.concat(graph.people.I1.aliases, ","))
        assert.is_not_nil(id_of("Saint Louis"))
        assert.are.equal("Saint Louis", parents_of("Robert de Clermont"))
        assert.are.equal("Louis VIII", parents_of("Saint Louis"))
        assert.are.equal("", parents_of("Louis X"))
        assert.are.equal("Louis X", (parents_of("Jeanne"):gsub(",Louis X", "")))
        for _, fam in pairs(graph.families) do assert.is_false(fam.husb == "I1" and fam.wife == "I2") end
        assert.are.equal(1, #graph.associations)
        assert.are.equal("cousin", graph.associations[1].rela)
    end)

    it("stays right when the volumes are fed again", function()
        store:applyReferenceFacts("saga", graph)
        store:feedFromBook(graph, { characters = { { name = "Saint Louis", aliases = { "Roi Louis" }, description = "Aïeul canonisé." } } }, { book_index = 1 })
        store:mergeAnalyzedRelations(graph, { relations = {
            { kind = "FAM", type = "parent", from = "Saint Louis", to = "Robert de Clermont" },
            { kind = "FAM", type = "parent", from = "Louis X", to = "Robert de Clermont" },
        } }, { book_index = 4, full_book = true })
        assert.are.equal("Saint Louis", parents_of("Robert de Clermont"))
        local removed, added = Facts.applyFamily(index, graph, store)
        assert.are.equal(0, removed + added)
    end)

    it("leaves a link the reader edited or removed alone", function()
        graph.edited_pairs = { ["I1|I3"] = { book_index = 4 } }
        graph.deleted_relationships = { ["I4|I1|parent"] = true }
        store:applyReferenceFacts("saga", graph)
        assert.are.equal("Louis X,Saint Louis", parents_of("Robert de Clermont"))
    end)

    it("does not show one ruler's sheet for the other after an old mix-up", function()
        local saint = { name = "Saint Louis", graph_id = "I1" }
        local king = { name = "Louis X", graph_id = "I1" }
        graph.people.I1.occupation = "Roi de Navarre"
        store:applyReferenceFacts("saga", graph)
        local plugin = { characters = { saint, king }, loadOrCreateSeriesGraph = function() return graph, nil, store end }
        assert.are.equal(king, require("xray_graph_ui").findBookCharacterForPerson(plugin, graph.people.I1))
        assert.is_nil(require("xray_sheet").enrichCharacter(plugin, saint).occupation)
        assert.are.equal("Roi de Navarre", require("xray_sheet").enrichCharacter(plugin, king).occupation)
        -- Under an earlier title only the stored id leads to him, never the ancestor's sheet.
        local prince = { name = "Prince de Navarre", graph_id = "I1" }
        plugin.characters = { saint, prince }
        plugin._series_graph, plugin.getSeriesGraphStore = graph, function() return store end
        assert.are.equal(prince, require("xray_graph_ui").findBookCharacterForPerson(plugin, graph.people.I1))
    end)

    it("does not add a person again when an earlier volume uses another of their names", function()
        local names = Facts.index({ people = { { names = { "Louis X de France", "Louis X", "Louis de Navarre" }, aliases = { "Louis X" } } } })
        Facts.forSeries = function() return names end
        graph.people = { I1 = { id = "I1", name = "Louis X de France", aliases = { "Louis de Navarre" } } }
        graph.families, graph.associations = {}, {}
        for _ = 1, 2 do
            store:applyReferenceFacts("saga", graph) -- keeps only the listed aliases
            store:feedFromBook(graph, { characters = { { name = "Louis de Navarre", aliases = { "Louis X" } } } }, { book_index = 1 })
            store:feedFromBook(graph, { characters = { { name = "Louis X" } } }, { book_index = 2 })
        end
        local people = {}
        for _, person in pairs(graph.people) do table.insert(people, person.name) end
        assert.are.equal("Louis X de France", table.concat(people, ","))
    end)

    it("shows the verified text instead of what each volume wrote", function()
        local facts = Facts.index({ people = { { names = { "Saint Louis" }, fields = { description = "Verified", role = "Roi" } } } })
        local function person()
            return { name = "Saint Louis", description = "Guess", visible_from = { book_index = 1 },
                states = { { book_index = 1, chapter_index = 1, description = "Older guess", role = "?", status = "dead" } } }
        end
        local saint = person()
        assert.are.equal(1, Facts.apply(facts, { saint }))
        local view = store:resolvePersonAt(saint, { book_index = 4, chapter_index = 1 })
        assert.are.equal("Verified", view.description)
        assert.are.equal("Roi", view.role)
        assert.are.equal("dead", view.status)
        assert.are.equal(0, Facts.apply(facts, { saint }))
        local edited = person()
        edited.pins = { description = {} }
        Facts.apply(facts, { edited })
        assert.are.equal("Older guess", edited.states[1].description)
    end)

    it("goes through tables in the same order each time", function()
        local seen = {}
        local t = { ["4:10"] = 1, ["4:9"] = 1, ["1:2"] = 1, I0010 = 1 }
        for key in utils.sortedPairs(t) do
            table.insert(seen, key)
            t.I0010 = nil
        end
        assert.are.equal("1:2 4:9 4:10", table.concat(seen, " "))
    end)

    it("tells the AI which people of a chapter share a given name", function()
        local note = require("xray_fetch").sameGivenNameNote({
            { name = "Louis X", birth_date = "1289" }, { name = "Saint Louis", birth_date = "1215", status = "dead" }, { name = "Mahaut" },
        }, "On parla de Louis, puis de Mahaut.")
        assert.truthy(note:find("Louis X (born 1289) | Saint Louis (born 1215, dead)", 1, true))
        assert.is_nil(note:find("Mahaut", 1, true))
    end)
end)
