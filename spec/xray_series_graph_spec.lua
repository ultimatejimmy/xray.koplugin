require("spec/spec_helper")

local SeriesGraph = require("xray_series_graph")
local Gedcom = require("xray_gedcom")

describe("xray_series_graph", function()
    local store
    local slug = "les_rois_maudits"

    before_each(function()
        os.execute("rm -rf /tmp/koreader")
        os.execute("mkdir -p /tmp/koreader/settings/xray/series")
        store = SeriesGraph:new()
    end)

    after_each(function()
        os.execute("rm -rf /tmp/koreader")
    end)

    it("stores one graph per series under settings/xray/series", function()
        local path = store:getGraphPath(slug)
        assert.truthy(path:find("/xray/series/" .. slug .. ".graph.lua", 1, true))
        local ged = store:getExportPath(slug)
        assert.truthy(ged:find("/xray/series/" .. slug .. ".ged", 1, true))
    end)

    it("feeds characters, aliases, gender and occupation from the book cache", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        local added
        graph, added = store:feedFromBook(graph, {
            characters = {
                {
                    name = "Philippe IV",
                    aliases = { "Philippe le Bel" },
                    role = "King",
                    gender = "Masculin",
                    occupation = "Roi de France",
                    description = "King of France.",
                    visible_from = { chapter_index = 1, page_hint = 3 },
                },
                {
                    name = "Jeanne de Champagne",
                    gender = "Féminin",
                    occupation = "Reine",
                    description = "Queen of France.",
                },
            },
        }, { book_index = 1, chapter_index = 1, slug = slug })

        assert.are.equal(2, added)
        local philippe = store:findPersonByName(graph, "Philippe le Bel")
        assert.is_not_nil(philippe)
        assert.are.equal("M", philippe.sex)
        assert.are.equal("Roi de France", philippe.occupation)
        assert.are.equal("King of France.", philippe.description)
        assert.are.equal(1, philippe.visible_from.book_index)

        assert.is_true(store:save(slug, graph))
        local loaded = store:load(slug)
        assert.is_not_nil(loaded)
        assert.is_not_nil(store:findPersonByName(loaded, "Jeanne de Champagne"))
        assert.are.equal("F", store:findPersonByName(loaded, "Jeanne de Champagne").sex)
    end)

    it("hides people and relations that are not yet visible at time T", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Philippe IV", gender = "Male", visible_from = { book_index = 1, chapter_index = 1 } },
                { name = "Louis", gender = "Male", visible_from = { book_index = 1, chapter_index = 4 } },
            },
        }, { book_index = 1 })

        local philippe = store:findPersonByName(graph, "Philippe IV")
        local louis = store:findPersonByName(graph, "Louis")
        store:addParentChild(graph, philippe.id, louis.id, { book_index = 1, chapter_index = 4 })

        local early = { book_index = 1, chapter_index = 2, page = 20 }
        assert.is_true(store:isPersonVisible(philippe, early))
        assert.is_false(store:isPersonVisible(louis, early))
        assert.are.equal(0, #store:listRelations(graph, philippe.id, early))

        local later = { book_index = 1, chapter_index = 4, page = 80 }
        assert.is_true(store:isPersonVisible(louis, later))
        local rels = store:listRelations(graph, philippe.id, later)
        assert.are.equal(1, #rels)
        assert.are.equal("child", rels[1].role)

        local snap = store:snapshotAt(graph, early)
        assert.is_not_nil(snap.people[philippe.id])
        assert.is_nil(snap.people[louis.id])
    end)

    it("keeps later-book facts hidden while reading an earlier volume", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:upsertCharacter(graph, {
            name = "Robert d'Artois",
            description = "A baron.",
        }, { book_index = 2, chapter_index = 1 })
        local robert = store:findPersonByName(graph, "Robert d'Artois")
        assert.is_false(store:isPersonVisible(robert, { book_index = 1, chapter_index = 20 }))
        assert.is_true(store:isPersonVisible(robert, { book_index = 2, chapter_index = 1 }))
    end)

    it("records blood FAM links separately from ASSO relations", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Philippe IV", gender = "Male" },
                { name = "Jeanne", gender = "Female" },
                { name = "Marigny", gender = "Male" },
            },
        }, { book_index = 1 })
        local p = store:findPersonByName(graph, "Philippe IV")
        local j = store:findPersonByName(graph, "Jeanne")
        local m = store:findPersonByName(graph, "Marigny")
        store:addSpouse(graph, p.id, j.id, { book_index = 1, chapter_index = 1 })
        store:addAssociation(graph, p.id, m.id, "Sovereign", "Marigny serves the king.", { book_index = 1 })

        local ctx = { full_book = true }
        local rels = store:listRelations(graph, p.id, ctx)
        local kinds = {}
        for _, row in ipairs(rels) do kinds[row.kind .. ":" .. row.role] = true end
        assert.is_true(kinds["blood:spouse"])
        assert.is_true(kinds["asso:Sovereign"])
    end)

    it("merges analyzed FAM and ASSO links without inventing people or duplicating", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Clémence de Hongrie", gender = "Female" },
                { name = "Louis X de France", gender = "Male" },
                { name = "Hugues de Bouville", gender = "Male" },
            },
        }, { book_index = 4 })
        local stats = store:mergeAnalyzedRelations(graph, {
            relations = {
                {
                    kind = "FAM", type = "spouse",
                    from = "Clémence de Hongrie", to = "Louis X de France",
                    quote = "Seconde épouse de Louis X.",
                    visible_from = { book_index = 3, chapter_index = 1 },
                },
                {
                    kind = "ASSO", type = "asso",
                    from = "Hugues de Bouville", to = "Clémence de Hongrie",
                    rela = "Protector",
                    note = "Curateur de son ventre.",
                    visible_from = { book_index = 4, chapter_index = 1 },
                },
                {
                    kind = "FAM", type = "spouse",
                    from = "Unknown Queen", to = "Louis X de France",
                },
            },
        }, { book_index = 4, chapter_index = 1 })

        assert.are.equal(2, stats.added)
        assert.are.equal(1, stats.skipped)

        local again = store:mergeAnalyzedRelations(graph, {
            relations = {
                { kind = "FAM", type = "spouse", from = "Louis X de France", to = "Clémence de Hongrie" },
            },
        }, { book_index = 4 })
        assert.are.equal(1, again.duplicates)

        local clemence = store:findPersonByName(graph, "Clémence de Hongrie")
        local rels = store:listRelations(graph, clemence.id, { full_book = true })
        local roles = {}
        for _, row in ipairs(rels) do roles[row.role] = graph.people[row.other_id].name end
        assert.are.equal("Louis X de France", roles.spouse)
        assert.are.equal("Hugues de Bouville", roles.Protector)
    end)

    it("stamps chapter relation gates and skips people not yet visible", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Louis X de France", gender = "Male", visible_from = { book_index = 2, chapter_index = 1 } },
                { name = "Clémence de Hongrie", gender = "Female", visible_from = { book_index = 2, chapter_index = 1 } },
                { name = "Future Heir", gender = "Male", visible_from = { book_index = 2, chapter_index = 12 } },
            },
        }, { book_index = 2, chapter_index = 1 })
        local stamped = store:stampChapterRelationGates({
            { kind = "FAM", type = "spouse", from = "Clémence de Hongrie", to = "Louis X de France" },
            { kind = "FAM", type = "parent", from = "Louis X de France", to = "Future Heir" },
        }, { book_index = 2, chapter_index = 4 })
        assert.are.equal(2, stamped[1].visible_from.book_index)
        assert.are.equal(4, stamped[1].visible_from.chapter_index)
        local stats = store:mergeAnalyzedRelations(graph, { relations = stamped }, {
            book_index = 2, chapter_index = 4, require_visible = true,
        })
        assert.are.equal(1, stats.added)
        assert.are.equal(1, stats.skipped)
        local clemence = store:findPersonByName(graph, "Clémence de Hongrie")
        local rels = store:listRelations(graph, clemence.id, { book_index = 2, chapter_index = 3 })
        assert.are.equal(0, #rels)
        rels = store:listRelations(graph, clemence.id, { book_index = 2, chapter_index = 4 })
        assert.are.equal(1, #rels)
    end)

    it("keeps two people apart when a polluted alias stole the other person's name", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Béatrice d'Hirson", aliases = { "Béatrice", "Béatrice de Hongrie", "Dauphine de Viennois" } },
            },
        }, { book_index = 3 })
        store:feedFromBook(graph, {
            characters = {
                { name = "Béatrice de Hongrie", aliases = { "Béatrice", "Dauphine de Viennois" }, description = "Fille de Charles Martel et sœur de Clémence de Hongrie." },
                { name = "Charles Martel de Hongrie" },
                { name = "Clémence de Hongrie" },
            },
        }, { book_index = 3 })
        local hirson = store:findPersonByPrimaryName(graph, "Béatrice d'Hirson")
        local hongrie = store:findPersonByPrimaryName(graph, "Béatrice de Hongrie")
        assert.is_not_nil(hirson)
        assert.is_not_nil(hongrie)
        assert.are_not.equal(hirson.id, hongrie.id)
    end)

    it("reloads a graph whose reserved key end was written bare", function()
        local path = store:getGraphPath(slug)
        local f = io.open(path, "w")
        f:write("return {\n  people = { I0001 = { id = \"I0001\", name = \"Philippe IV le Bel\" } },\n  families = {},\n  associations = {},\n  chapter_narratives = {\n    [\"1:2\"] = {\n      start = \"matin\",\n      end = \"soir\",\n    },\n  },\n}\n")
        f:close()
        local loaded = store:load(slug)
        assert.is_not_nil(loaded)
        assert.are.equal("soir", loaded.chapter_narratives["1:2"]["end"])
        assert.is_true(store:save(slug, loaded))
        local again = store:load(slug)
        assert.are.equal("soir", again.chapter_narratives["1:2"]["end"])
    end)

    it("builds tome chapter friezes from timeline summaries when narratives are missing", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedChapterNarratives(graph, {
            timeline = {
                { chapter = "[Book 1: Le Roi de fer]", event = "Recap." },
                { chapter_index = 1, chapter = "PROLOGUE", event = "Louis X meurt." },
                { chapter_index = 1, chapter = "PROLOGUE", event = "Le royaume est sans roi." },
                { chapter_index = 3, chapter = "I LA REINE BLANCHE", event = "Clémence porte le deuil blanc." },
            },
        }, { book_index = 4 })
        assert.is_nil(graph.chapter_narratives["4:nil"])
        assert.are.equal("PROLOGUE", graph.chapter_narratives["4:1"].chapter_title)
        assert.are.equal(2, #graph.chapter_narratives["4:1"].moments)
        assert.are.equal("Louis X meurt.", graph.chapter_narratives["4:1"].moments[1].summary)
        assert.are.equal("Clémence porte le deuil blanc.", graph.chapter_narratives["4:3"].moments[1].summary)
        assert.is_true(store:missingTimelineFriezes(store:emptyGraph(slug, "Les Rois maudits"), {
            timeline = {
                { chapter_index = 1, chapter = "PROLOGUE", event = "Louis X meurt." },
            },
        }, 4, { book_index = 4, chapter_index = 3 }))
        assert.is_false(store:missingTimelineFriezes(graph, {
            timeline = {
                { chapter_index = 1, chapter = "PROLOGUE", event = "Louis X meurt." },
                { chapter_index = 3, chapter = "I LA REINE BLANCHE", event = "Clémence porte le deuil blanc." },
            },
        }, 4, { book_index = 4, chapter_index = 3 }))
    end)

    it("does not file the current volume's opening chapters under tome 1", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedChapterNarratives(graph, {
            series_index = 1,
            chapter_narratives = {
                [1] = {
                    book_index = 1,
                    chapter_index = 1,
                    chapter_title = "PROLOGUE",
                    event = "Philippe le Bel règne.",
                },
                [3] = {
                    book_index = 1,
                    chapter_index = 3,
                    chapter_title = "I LA REINE SANS AMOUR",
                    event = "Isabelle reçoit Robert.",
                },
            },
        }, { book_index = 1 })
        store:feedChapterNarratives(graph, {
            series_index = 4,
            chapter_narratives = {
                [1] = {
                    book_index = 4,
                    chapter_index = 1,
                    chapter_title = "PROLOGUE",
                    start = "1316-06-05T00:00:00",
                    event = "Le royaume est sans roi.",
                },
                [3] = {
                    book_index = 4,
                    chapter_index = 3,
                    chapter_title = "I LA REINE BLANCHE",
                    event = "Clémence porte le deuil blanc.",
                },
            },
        }, { book_index = 1 })
        assert.are.equal("PROLOGUE", graph.chapter_narratives["1:1"].chapter_title)
        assert.are.equal("Philippe le Bel règne.", graph.chapter_narratives["1:1"].event)
        assert.are.equal("I LA REINE SANS AMOUR", graph.chapter_narratives["1:3"].chapter_title)
        assert.are.equal("PROLOGUE", graph.chapter_narratives["4:1"].chapter_title)
        assert.are.equal("I LA REINE BLANCHE", graph.chapter_narratives["4:3"].chapter_title)
        assert.are.equal(4, graph.chapter_narratives["4:3"].book_index)
    end)

    it("keeps chapter frieze moments independent from the book cache", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        local cache = {
            chapter_narratives = {
                [2] = {
                    chapter_index = 2,
                    chapter_title = "I LA REINE SANS AMOUR",
                    moments = { { label = "Arrivée", summary = "Robert arrive.", characters = { "Isabelle" } } },
                },
            },
        }
        store:feedChapterNarratives(graph, cache, { book_index = 1 })
        cache.chapter_narratives[2].moments[1].label = "changed"
        assert.are.equal("Arrivée", graph.chapter_narratives["1:2"].moments[1].label)
    end)

    it("does not merge later-book people just because a cache reused the same graph id", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Alain de Pareilles", graph_id = "I0002" },
            },
        }, { book_index = 1 })
        store:feedFromBook(graph, {
            characters = {
                { name = "Alips de Marigny", graph_id = "I0002", aliases = { "Madame de Marigny" } },
                { name = "Louis X", graph_id = "I0025", aliases = { "Le Hutin" } },
            },
        }, { book_index = 2 })
        assert.is_not_nil(store:findPersonByName(graph, "Alain de Pareilles"))
        assert.is_not_nil(store:findPersonByName(graph, "Alips de Marigny"))
        assert.is_not_nil(store:findPersonByName(graph, "Louis X"))
        local n = 0
        for _ in pairs(graph.people) do n = n + 1 end
        assert.are.equal(3, n)
    end)

    it("lists parents, then siblings, then children, then spouses, then other links", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Louis X", gender = "Male" },
                { name = "Clémence", gender = "Female" },
                { name = "Jean", gender = "Male" },
                { name = "Philippe IV", gender = "Male" },
                { name = "Marguerite", gender = "Female" },
                { name = "Charles", gender = "Male" },
                { name = "Mahaut", gender = "Female" },
            },
        }, { book_index = 4 })
        local louis = store:findPersonByName(graph, "Louis X")
        local clemence = store:findPersonByName(graph, "Clémence")
        local jean = store:findPersonByName(graph, "Jean")
        local philippe = store:findPersonByName(graph, "Philippe IV")
        local marguerite = store:findPersonByName(graph, "Marguerite")
        local charles = store:findPersonByName(graph, "Charles")
        local mahaut = store:findPersonByName(graph, "Mahaut")
        store:addSpouse(graph, louis.id, clemence.id, { book_index = 4 })
        store:addParentChild(graph, louis.id, jean.id, { book_index = 4 })
        store:addParentChild(graph, philippe.id, louis.id, { book_index = 4 })
        store:addParentChild(graph, philippe.id, charles.id, { book_index = 4 })
        store:addParentChild(graph, philippe.id, marguerite.id, { book_index = 4 })
        store:addAssociation(graph, louis.id, mahaut.id, "Rival", "A court rivalry.", { book_index = 4 })

        local rels = store:listRelations(graph, louis.id, { full_book = true })
        local roles = {}
        for _, row in ipairs(rels) do
            table.insert(roles, row.role)
        end
        assert.are.equal("parent,sibling,sibling,child,spouse,Rival", table.concat(roles, ","))
    end)

    describe("two people sharing a first name", function()
        local graph
        local function names(id, role)
            local out = {}
            for _, r in ipairs(store:listRelations(graph, id, { full_book = true })) do
                if r.role == role then table.insert(out, r.other_id) end
            end
            table.sort(out)
            return table.concat(out, ",")
        end
        before_each(function()
            graph = store:emptyGraph(slug, "Les Rois maudits")
            for _, id in ipairs({ "charles", "clemence", "beatrice_hongrie", "beatrice_hirson", "mahaut_hirson" }) do
                graph.people[id] = { id = id, name = id, aliases = {} }
            end
            store:addParentChild(graph, "charles", "clemence", {})
            store:addParentChild(graph, "charles", "beatrice_hongrie", {})
        end)

        it("does not give a sibling's parents to someone, even after a mix-up", function()
            -- The AI takes one Béatrice for the other once.
            store:addSibling(graph, "mahaut_hirson", "beatrice_hongrie", {})
            store:addSibling(graph, "mahaut_hirson", "beatrice_hirson", {})
            assert.are.equal("", names("mahaut_hirson", "parent"))
            assert.are.equal("", names("beatrice_hirson", "parent"))
            assert.are.equal("beatrice_hongrie", names("clemence", "sibling"))
            assert.are.equal("", names("beatrice_hirson", "uncle"))
            -- Removing the one wrong link undoes the whole mix-up.
            for _, r in ipairs(store:listRelations(graph, "mahaut_hirson", { full_book = true })) do
                if r.other_id == "beatrice_hongrie" then assert.is_true(store:removeRelation(graph, "mahaut_hirson", r)) end
            end
            assert.are.equal("beatrice_hirson", names("mahaut_hirson", "sibling"))
        end)

        it("exports the same siblings as it lists", function()
            store:addSibling(graph, "mahaut_hirson", "beatrice_hirson", {})
            local snap = store:snapshotAt(graph, { full_book = true })
            for _, fam in pairs(snap.families) do
                for _, a in ipairs(fam.children) do
                    for _, b in ipairs(fam.children) do
                        local x, y = store:childId(a), store:childId(b)
                        if x ~= y then assert.truthy(names(x, "sibling"):find(y, 1, true)) end
                    end
                end
            end
        end)

        it("reads sheets of two people with the same first name", function()
            graph.people.beatrice_hongrie.name, graph.people.beatrice_hirson.name = "Béatrice de Hongrie", "Béatrice d'Hirson"
            local ok, err = pcall(function()
                return store:harvestCacheKinship(graph, {
                    { name = "Béatrice de Hongrie", description = "Sœur de Clémence." },
                    { name = "Béatrice d'Hirson", description = "Nièce de Thierry." },
                }, { full_book = true })
            end)
            if not ok then error(err) end
        end)
    end)

    describe("relatives by marriage", function()
        local graph
        local function merge(...)
            return store:mergeAnalyzedRelations(graph, { relations = { ... } }, { full_book = true, language = "fr" })
        end
        local function row(id, other)
            local found = {}
            for _, r in ipairs(store:listRelations(graph, id, { full_book = true, language = "fr" })) do
                if r.other_id == other then table.insert(found, r.kind .. ":" .. r.role) end
            end
            table.sort(found)
            return table.concat(found, ",")
        end
        before_each(function()
            graph = store:emptyGraph(slug, "Les Rois maudits")
            for id, sex in pairs({ louis = "M", marguerite = "F", philippe = "M", mother = "F", eudes = "M", kid = "F" }) do
                graph.people[id] = { id = id, name = id, sex = sex, aliases = {} }
            end
            merge({ kind = "FAM", type = "spouse", from = "louis", to = "marguerite" },
                { kind = "FAM", type = "parent", from = "mother", to = "marguerite" },
                { kind = "FAM", type = "sibling", from = "louis", to = "philippe" },
                { kind = "FAM", type = "sibling", from = "marguerite", to = "eudes" })
        end)

        it("stores an in-law as an association, whichever field names it", function()
            merge({ kind = "FAM", type = "mother_in_law", from = "mother", to = "louis" })
            -- The tree proves it: it is told once, as deduced, and stays recorded
            assert.are.equal("marriage:belle-mère", row("louis", "mother"))
            assert.are.equal(2, #graph.associations)
            graph.families = {}
            assert.are.equal("asso:Belle-mère,asso:Gendre", row("louis", "mother"))
            local plugin, said = { loc = { t = function(_, key) return key end } }, {}
            local sentence = require("xray_graph_ui").relationSentence
            for _, r in ipairs(store:listRelations(graph, "louis", { full_book = true })) do
                if r.other_id == "mother" then said[sentence(plugin, graph.people.louis, graph.people.mother, r)] = true end
            end
            assert.is_true(said["louis is gendre of mother"])
            assert.is_true(said["mother is belle-mère of louis"])
            merge({ kind = "FAM", type = "sibling", rela = "beau-frère", from = "eudes", to = "louis" })
            assert.are.equal(3, #graph.associations)
            assert.are.equal("asso:beau-frère", row("louis", "eudes"):lower())
        end)

        it("does not take 'mother' or 'brother' as blood when a marriage explains it", function()
            merge({ kind = "FAM", type = "parent", from = "mother", to = "louis" },
                { kind = "FAM", type = "child", from = "louis", to = "mother" },
                { kind = "FAM", type = "sibling", from = "louis", to = "eudes" },
                { kind = "FAM", type = "sibling", from = "philippe", to = "marguerite" })
            assert.are.equal("marriage:belle-mère", row("louis", "mother"))
            assert.is_nil(row("louis", "eudes"):find("blood", 1, true))
            assert.is_nil(row("philippe", "marguerite"):find("blood", 1, true))
            assert.are.equal("blood:parent", row("marguerite", "mother"))
            assert.are.equal("blood:sibling", row("louis", "philippe"))
        end)

        it("never keeps spouses as siblings, in whichever order the links arrive", function()
            merge({ kind = "FAM", type = "sibling", from = "louis", to = "marguerite" })
            assert.are.equal("blood:spouse", row("louis", "marguerite"))
            merge({ kind = "FAM", type = "sibling", from = "philippe", to = "kid" })
            merge({ kind = "FAM", type = "spouse", from = "philippe", to = "kid" })
            assert.are.equal("blood:spouse", row("philippe", "kid"))
        end)

        it("does not turn an unknown family type into a marriage", function()
            merge({ kind = "FAM", type = "godfather", from = "eudes", to = "kid" })
            assert.is_nil(row("kid", "eudes"):find("spouse", 1, true))
        end)

        it("gives a child only the parents the text names", function()
            merge({ kind = "FAM", type = "parent", from = "louis", to = "kid" })
            assert.are.equal("blood:child", row("louis", "kid"))
            -- Perhaps the mother, perhaps not: neither "daughter" nor "stepdaughter"
            assert.are.equal("marriage:fille de l’époux", row("marguerite", "kid"))
            merge({ kind = "FAM", type = "parent", from = "marguerite", to = "kid" })
            assert.are.equal("blood:child", row("marguerite", "kid"))
            assert.are.equal("blood:parent", row("kid", "louis"))
        end)

        it("recognizes in-law words and leaves blood words alone", function()
            local Labels = require("xray_relation_labels")
            for text, kind in pairs({ ["Belle-sœur"] = "sibling", ["beaux-frères"] = "sibling", ["son-in-law"] = "child",
                ["Suegra"] = "parent", ["bru"] = "child", ["Schwägerin"] = "sibling" }) do
                assert.are.equal(kind, Labels.inLawKind(text))
            end
            for _, text in ipairs({ "frère", "mère", "Bruno", "belle amie", "brother", "grand-père" }) do
                assert.is_nil(Labels.inLawKind(text))
            end
        end)
    end)

    it("keeps a confirmed merge when another volume lists the old name on its own", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, { characters = { { name = "Hugues de Bouville" } } }, { book_index = 3 })
        local hugues = store:findPersonByName(graph, "Hugues de Bouville")
        store:confirmSamePerson(graph, hugues.id, "Messire de Bouville")
        for _ = 1, 2 do
            store:feedFromBook(graph, { characters = { { name = "Messire de Bouville" } } }, { book_index = 2 })
            store:feedFromBook(graph, { characters = { { name = "Hugues de Bouville" } } }, { book_index = 3 })
        end
        local count = 0
        for _ in pairs(graph.people) do count = count + 1 end
        assert.are.equal(1, count)
        assert.are.equal("Hugues de Bouville", graph.people[hugues.id].name)
    end)

    describe("blood relatives", function()
        local function graph_of(families, associations)
            local graph = store:emptyGraph(slug, "Les Rois maudits")
            graph.associations = associations or {}
            for i, fam in ipairs(families) do
                fam.id = "F" .. i
                graph.families[fam.id] = fam
                for _, id in ipairs({ fam.husb or false, fam.wife or false }) do
                    if id then graph.people[id] = graph.people[id] or { id = id, name = id } end
                end
                for _, child in ipairs(fam.children or {}) do
                    local id = store:childId(child)
                    graph.people[id] = graph.people[id] or { id = id, name = id }
                end
            end
            return graph
        end
        local function roles_of(graph, id, ctx)
            local roles, count = {}, 0
            for _, row in ipairs(store:listRelations(graph, id, ctx or { full_book = true })) do
                assert.is_nil(roles[row.other_id])
                roles[row.other_id] = row.role
                count = count + 1
            end
            return roles, count
        end

        it("deduces the wider family from parent and sibling links", function()
            local graph = graph_of({
                { husb = "greatgrandpa", children = { "grandpa", "greatuncle" } },
                { husb = "grandpa", wife = "grandma", children = { "father", "uncle" } },
                { husb = "father", wife = "mother", children = { "ego", "sister" } },
                { husb = "father", wife = "stepmother", children = { "half" } },
                { husb = "uncle", children = { "cousin" } },
                { husb = "cousin", children = { "distant" } },
                { wife = "sister", children = { "niece" } },
                -- Only a sibling record, with no parents.
                { children = { "mother", "aunt" } },
            })
            local roles = roles_of(graph, "ego")
            assert.are.equal("parent", roles.father)
            assert.are.equal("sibling", roles.sister)
            assert.are.equal("half_sibling", roles.half)
            assert.are.equal("grandparent", roles.grandma)
            assert.are.equal("great_grandparent", roles.greatgrandpa)
            assert.are.equal("uncle", roles.uncle)
            assert.are.equal("uncle", roles.aunt)
            assert.are.equal("great_uncle", roles.greatuncle)
            assert.are.equal("cousin", roles.cousin)
            assert.are.equal("distant_cousin", roles.distant)
            assert.are.equal("niece", roles.niece)
            assert.are.equal("step-parent", roles.stepmother)
            assert.are.equal("great_grandchild", roles_of(graph, "greatgrandpa").ego)
            assert.are.equal("great_niece", roles_of(graph, "greatuncle").ego)
        end)

        it("lists a relative once when families repeat or an association restates the link", function()
            local graph = graph_of({
                { husb = "father", children = { "ego" } },
                { husb = "father", wife = "mother", children = { "ego" } },
                { children = { "father", "uncle" } },
            }, {
                { from = "uncle", to = "ego", rela = "Uncle" },
            })
            local roles, count = roles_of(graph, "ego")
            assert.are.equal(3, count)
            assert.are.equal("uncle", roles.uncle)
        end)

        it("merges repeated sibling-only families and does not add them again on import", function()
            local graph = graph_of({
                { children = { { id = "a", visible_from = { book_index = 4 } }, "b" }, visible_from = { book_index = 4 } },
                { children = { "b", { id = "a", visible_from = { book_index = 1 } } }, visible_from = { book_index = 1 } },
                { children = { "a", "b", "c" } },
            })
            local function count()
                local n = 0
                for _ in pairs(graph.families) do n = n + 1 end
                return n
            end
            assert.are.equal(1, store:collapseDuplicateFamilies(graph))
            assert.are.equal(2, count())
            assert.are.equal(1, graph.families.F1.visible_from.book_index)
            assert.are.equal("sibling", roles_of(graph, "a", { book_index = 1 }).b)
            store:importParsedGedcom(graph, {
                people = { P1 = { id = "P1", name = "a" }, P2 = { id = "P2", name = "b" } },
                families = { X9 = { id = "X9", children = { { id = "P1" }, { id = "P2" } } } },
            }, { book_index = 4, import_chapter = 1 })
            assert.are.equal(2, count())
        end)

        local function remove(graph, id, other_id, role)
            for _, row in ipairs(store:listRelations(graph, id, { full_book = true })) do
                if row.other_id == other_id and row.role == role then
                    return store:removeRelation(graph, id, row)
                end
            end
            error("no " .. role .. " row for " .. other_id)
        end

        it("removes a wrong parent for good, keeping the other parent and the marriage", function()
            local graph = graph_of({ { husb = "louis", wife = "clemence", children = { "eudeline", "jean" } } })
            assert.is_true(remove(graph, "clemence", "eudeline", "child"))
            assert.are.equal("child of the spouse", roles_of(graph, "clemence").eudeline)
            assert.are.equal("child", roles_of(graph, "louis").eudeline)
            assert.are.equal("child", roles_of(graph, "clemence").jean)
            assert.are.equal("spouse", roles_of(graph, "clemence").louis)
            -- The next rebuild merges the same relations from the book caches again.
            store:mergeAnalyzedRelations(graph, { relations = {
                { kind = "FAM", type = "parent", from = "clemence", to = "eudeline" },
                { kind = "FAM", type = "child", from = "eudeline", to = "clemence" },
                { kind = "FAM", type = "parent", from = "louis", to = "eudeline" },
            } }, { full_book = true })
            assert.are.equal("child of the spouse", roles_of(graph, "clemence").eudeline)
            assert.are.equal("child", roles_of(graph, "louis").eudeline)
        end)

        it("keeps a removed link out of the file when an older GEDCOM is imported", function()
            local graph = graph_of({ { husb = "louis", wife = "clemence", children = { "eudeline", "jean" } } },
                { { from = "jean", to = "louis", rela = "Rival" } })
            assert.is_true(remove(graph, "clemence", "eudeline", "child"))
            assert.is_true(remove(graph, "louis", "jean", "Rival"))
            store:importParsedGedcom(graph, {
                people = { P1 = { id = "P1", name = "louis" }, P2 = { id = "P2", name = "clemence" },
                    P3 = { id = "P3", name = "eudeline" }, P4 = { id = "P4", name = "jean" } },
                families = { X1 = { id = "X1", husb = "P1", wife = "P2", children = { { id = "P3" }, { id = "P4" } } } },
                associations = { { from = "P4", to = "P1", rela = "Rival" } },
            }, { book_index = 4, import_chapter = 1 })
            for _, fam in pairs(graph.families) do
                if fam.wife == "clemence" then
                    for _, child in ipairs(fam.children) do assert.are_not.equal("eudeline", store:childId(child)) end
                end
            end
            assert.are.equal(0, #graph.associations)
            assert.are.equal("child", roles_of(graph, "louis").eudeline)
            assert.are.equal("child", roles_of(graph, "clemence").jean)
        end)

        it("removes only the chosen marriage or sibling link", function()
            local graph = graph_of({
                { husb = "h", wife = "w", children = { "kid" } },
                { children = { "a", "b", "c" } },
            })
            assert.is_true(remove(graph, "h", "w", "spouse"))
            assert.is_nil(roles_of(graph, "h").w)
            assert.are.equal("parent", roles_of(graph, "kid").h)
            assert.are.equal("parent", roles_of(graph, "kid").w)
            assert.is_true(remove(graph, "a", "b", "sibling"))
            assert.is_nil(roles_of(graph, "a").b)
            assert.are.equal("sibling", roles_of(graph, "a").c)
            assert.are.equal("sibling", roles_of(graph, "b").c)
        end)

        it("offers a stated uncle for editing even when the tree also implies it", function()
            local graph = graph_of({
                { husb = "father", children = { "ego" } }, { children = { "father", "uncle" } },
            }, { { from = "uncle", to = "ego", rela = "Oncle" } })
            local function row()
                for _, r in ipairs(store:listRelations(graph, "ego", { full_book = true })) do
                    if r.other_id == "uncle" then return r end
                end
            end
            assert.is_false(row().derived)
            assert.is_true(store:removeRelation(graph, "ego", row()))
            assert.is_true(row().derived)
            assert.is_false((store:removeRelation(graph, "ego", row())))
        end)

        it("treats siblings with a shared parent as deduced", function()
            local graph = graph_of({ { husb = "father", children = { "a", "b" } }, { children = { "a", "b" } } })
            for _, r in ipairs(store:listRelations(graph, "a", { full_book = true })) do
                if r.role == "sibling" then assert.is_true(r.derived) end
            end
        end)

        it("replaces a link, and leaves the graph alone when the new one is impossible", function()
            local graph = graph_of({ { husb = "a", children = { "b" } }, { husb = "b", children = { "c" } } })
            local row
            for _, r in ipairs(store:listRelations(graph, "b", { full_book = true })) do
                if r.other_id == "c" then row = r end
            end
            assert.is_false(store:stateRelation(graph, "b", "c", row, function() return nil end))
            assert.are.equal("child", roles_of(graph, "b").c)
            assert.is_true(store:stateRelation(graph, "b", "c", row, function()
                return store:addSibling(graph, "b", "c", {})
            end))
            assert.are.equal("sibling", roles_of(graph, "b").c)
            -- Stating a removed link again brings it back.
            assert.is_true(store:stateRelation(graph, "b", "c", nil, function()
                return store:addParentChild(graph, "b", "c", {})
            end))
            assert.are.equal("child", roles_of(graph, "b").c)
        end)

        it("reads stated kinship from either side", function()
            local graph = graph_of({ { children = { "a", "b" } }, { children = { "c", "d" } } }, {
                { from = "a", to = "c", rela = "Niece" },
                { from = "d", to = "a", rela = "Grandparent" },
            })
            assert.are.equal("uncle", roles_of(graph, "a").c)
            assert.are.equal("niece", roles_of(graph, "c").a)
            assert.are.equal("grandparent", roles_of(graph, "a").d)
        end)

        it("does not walk through links the reader has not reached or has deleted", function()
            local graph = graph_of({
                { husb = "father", children = { "ego" } },
                { husb = "grandpa", children = { { id = "father", visible_from = { book_index = 3 } }, "uncle" } },
            })
            assert.is_nil(roles_of(graph, "ego", { book_index = 1 }).uncle)
            assert.are.equal("uncle", roles_of(graph, "ego", { book_index = 4 }).uncle)
            graph.deleted_relationships = { ["father|ego"] = true }
            local _, count = roles_of(graph, "ego", { book_index = 4 })
            assert.are.equal(0, count)
        end)
    end)

    it("merges empty same-name stubs instead of cloning another generation", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Philippe IV de France", gender = "Male" },
                { name = "Jeanne de Navarre", gender = "Female", description = "Épouse de Philippe le Bel." },
                { name = "Louis X de France", gender = "Male", description = "Fils aîné de Philippe IV de France." },
            },
        }, { book_index = 4 })
        local philippe = store:findPersonByName(graph, "Philippe IV de France")
        local jeanne = store:findPersonByName(graph, "Jeanne de Navarre")
        local louis = store:findPersonByName(graph, "Louis X de France")
        store:addSpouse(graph, philippe.id, jeanne.id, { book_index = 4 })
        store:addParentChild(graph, philippe.id, louis.id, { book_index = 4 })
        store:addParentChild(graph, jeanne.id, louis.id, { book_index = 4 })
        -- Plant the reversed link that used to trigger endless cloning.
        for _, fam in pairs(graph.families) do
            if fam.husb == louis.id or fam.wife == louis.id then
                table.insert(fam.children, { id = jeanne.id })
            end
        end
        local planted = false
        for _, fam in pairs(graph.families) do
            if fam.husb == louis.id or fam.wife == louis.id then planted = true end
        end
        if not planted then
            graph.families.F0999 = { id = "F0999", husb = louis.id, children = { { id = jeanne.id } } }
        end

        graph.people.I0099 = {
            id = "I0099",
            name = "Louis X de France",
            aliases = {},
            books = {},
        }
        store:addParentChild(graph, philippe.id, "I0099", { book_index = 4 })

        local before = 0
        for _ in pairs(graph.people) do before = before + 1 end
        store:splitMergedGenerations(graph)
        local after = 0
        for _ in pairs(graph.people) do after = after + 1 end
        assert.are.equal(before - 1, after)
        assert.is_nil(graph.people.I0099)
        assert.is_not_nil(store:findPersonByName(graph, "Louis X de France"))

        local louis_parents = {}
        local jeanne_is_louis_child = false
        for _, fam in pairs(graph.families) do
            for _, child in ipairs(fam.children or {}) do
                local cid = type(child) == "table" and child.id or child
                if cid == louis.id then
                    if fam.husb then louis_parents[fam.husb] = true end
                    if fam.wife then louis_parents[fam.wife] = true end
                end
                if cid == jeanne.id and (fam.husb == louis.id or fam.wife == louis.id) then
                    jeanne_is_louis_child = true
                end
            end
        end
        assert.is_true(louis_parents[philippe.id])
        assert.is_false(jeanne_is_louis_child)
        assert.is_nil(store:addSibling(graph, philippe.id, louis.id, { book_index = 4 }))
    end)

    it("stores kinship and known English relation labels in the plugin language", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:upsertCharacter(graph, { name = "Hugues de Bouville", gender = "Male" }, { book_index = 4 })
        store:upsertCharacter(graph, { name = "Guccio Baglioni", gender = "Male" }, { book_index = 4 })
        store:upsertCharacter(graph, { name = "Marie de Cressay", gender = "Female" }, { book_index = 4 })
        local hugues = store:findPersonByName(graph, "Hugues de Bouville")
        local guccio = store:findPersonByName(graph, "Guccio Baglioni")

        store:mergeAnalyzedRelations(graph, {
            relations = {
                { kind = "FAM", type = "uncle", from = "Hugues de Bouville", to = "Guccio Baglioni" },
                { kind = "ASSO", type = "asso", from = "Guccio Baglioni", to = "Marie de Cressay", rela = "Ally", label = "Ally" },
            },
        }, { book_index = 4, full_book = true, language = "fr" })

        local uncle_rela
        for _, asso in ipairs(graph.associations) do
            if asso.from == hugues.id and asso.to == guccio.id then uncle_rela = asso.rela end
        end
        assert.are.equal("Oncle", uncle_rela)

        local ally_rela
        for _, asso in ipairs(graph.associations) do
            if asso.rela == "Allié" or asso.rela == "Ally" then ally_rela = asso.rela end
        end
        assert.are.equal("Allié", ally_rela)
    end)

    it("rewrites stored English relation labels when the graph is shown in French", function()
        local graph = store:emptyGraph(slug, "Les Rois maudits")
        store:upsertCharacter(graph, { name = "Jean de Cressay", gender = "Male" }, { book_index = 4 })
        store:upsertCharacter(graph, { name = "Pierre de Cressay", gender = "Male" }, { book_index = 4 })
        local jean = store:findPersonByName(graph, "Jean de Cressay")
        local pierre = store:findPersonByName(graph, "Pierre de Cressay")
        graph.pair_language = "en"
        store:addAssociation(graph, jean.id, pierre.id, "Rival / Uncle", nil, { language = "en", book_index = 4 })
        store:mergePairLabel(graph, jean.id, pierre.id, "Rival / Uncle", { language = "en", book_index = 4 })

        local changed = store:relocalizeRelationLabels(graph, "fr")
        assert.is_true(changed > 0)
        assert.are.equal("Rival / Oncle", graph.associations[1].rela)

        local snap = store:snapshotAt(graph, { book_index = 4, full_book = true, language = "fr" })
        local seen = {}
        for _, asso in ipairs(snap.associations) do seen[asso.rela] = true end
        for _, pair in ipairs(snap.pair_labels or {}) do seen[pair.label] = true end
        assert.is_nil(seen["Uncle"])
        assert.is_nil(seen["Rival / Uncle"])
        assert.is_true(seen["Oncle"] or seen["Rival / Oncle"])
    end)
end)

describe("xray_gedcom", function()
    it("writes website-dialect GEDCOM with QUOT, FAM and ASSO", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("demo", "Demo Series")
        store:feedFromBook(graph, {
            characters = {
                { name = "Philippe IV le Bel", aliases = { "Philippe le Bel" }, gender = "Male", occupation = "King", description = "King of France." },
                { name = "Jeanne de Champagne", gender = "Female", occupation = "Queen", description = "Queen of France." },
                { name = "Louis de Navarre", gender = "Male", description = "Heir." },
                { name = "Enguerrand de Marigny", gender = "Male", description = "Counsellor." },
            },
        }, { book_index = 1, full_book = true })

        local philippe = store:findPersonByName(graph, "Philippe IV le Bel")
        local jeanne = store:findPersonByName(graph, "Jeanne de Champagne")
        local louis = store:findPersonByName(graph, "Louis de Navarre")
        local marigny = store:findPersonByName(graph, "Enguerrand de Marigny")
        store:addSpouse(graph, philippe.id, jeanne.id)
        store:addParentChild(graph, philippe.id, louis.id)
        store:addParentChild(graph, jeanne.id, louis.id)
        store:addAssociation(graph, philippe.id, marigny.id, "Sovereign", "The king relies on Marigny.")

        local snap = store:snapshotAt(graph, { full_book = true })
        local ged = Gedcom.write(snap, { source = "Demo Series", first_mention_type = "First mention" })

        assert.truthy(ged:find("0 HEAD", 1, true))
        assert.truthy(ged:find("2 VERS 5.5", 1, true))
        assert.truthy(ged:find("1 CHAR UTF-8", 1, true))
        assert.truthy(ged:find(" INDI", 1, true))
        assert.truthy(ged:find("1 NAME Philippe IV le /Bel/", 1, true))
        assert.truthy(ged:find("2 NICK Philippe le Bel", 1, true))
        assert.truthy(ged:find("1 SEX M", 1, true))
        assert.truthy(ged:find("1 OCCU King", 1, true))
        assert.truthy(ged:find("2 TYPE First mention", 1, true))
        assert.truthy(ged:find("1 ASSO @", 1, true))
        assert.truthy(ged:find("2 RELA Sovereign", 1, true))
        assert.truthy(ged:find(" FAM", 1, true))
        assert.truthy(ged:find("1 HUSB @", 1, true))
        assert.truthy(ged:find("1 WIFE @", 1, true))
        assert.truthy(ged:find("1 CHIL @", 1, true))
        assert.truthy(ged:find("1 FAMS @", 1, true))
        assert.truthy(ged:find("1 FAMC @", 1, true))
        assert.truthy(ged:find("0 TRLR", 1, true))
        assert.is_nil(ged:find("ASSO @" .. marigny.id .. "@\n2 RELA Spouse"))
    end)

    it("omits future people from the exported snapshot", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("demo", "Demo")
        store:upsertCharacter(graph, { name = "Visible", description = "Here." }, { book_index = 1, chapter_index = 1 })
        store:upsertCharacter(graph, { name = "Future", description = "Later." }, { book_index = 1, chapter_index = 9 })
        local snap = store:snapshotAt(graph, { book_index = 1, chapter_index = 2 })
        local ged = Gedcom.write(snap, { source = "Demo" })
        assert.truthy(ged:find("Visible", 1, true))
        assert.is_nil(ged:find("Future", 1, true))
    end)

    it("parses the website dialect and imports FAM plus ASSO into the series graph", function()
        local ged = [[
0 HEAD
1 SOUR Le Roi de fer
1 GEDC
2 VERS 5.5
1 CHAR UTF-8

0 @I0001@ INDI
1 NAME Philippe IV /le Bel/
2 NICK Philippe le Bel
1 SEX M
1 OCCU Roi de France
1 QUOT "Au début du quatorzième siècle, Philippe IV régnait."
2 TYPE Première mention
1 NOTE Roi de fer.
2 CONT Rôle : Juge du bûcher.
1 ASSO @I0003@
2 RELA Souverain
2 NOTE Marigny sert le roi.
1 FAMS @F0001@

0 @I0002@ INDI
1 NAME Jeanne de /Champagne/
1 SEX F
1 OCCU Reine de France
1 NOTE Épouse de Philippe le Bel.
1 FAMS @F0001@

0 @I0003@ INDI
1 NAME Louis /de Navarre/
2 NICK Louis Hutin
1 SEX M
1 OCCU Roi de Navarre
1 NOTE Fils aîné du roi.
1 FAMC @F0001@

0 @F0001@ FAM
1 HUSB @I0001@
1 WIFE @I0002@
1 CHIL @I0003@
2 QUOT "Trois fils majeurs assuraient sa descendance."
1 QUOT "Sa fille était mariée au roi Edouard II d'Angleterre."

0 TRLR
]]
        assert.are.equal("Philippe IV le Bel", Gedcom.parseName("Philippe IV /le Bel/"))
        local parsed = Gedcom.parse(ged)
        assert.is_not_nil(parsed)
        assert.are.equal("Philippe IV le Bel", parsed.people.I0001.name)
        assert.are.equal("Louis de Navarre", parsed.people.I0003.name)
        assert.are.equal("Louis Hutin", parsed.people.I0003.aliases[1])
        assert.are.equal("F0001", next(parsed.families) and "F0001")
        assert.are.equal(1, #parsed.associations)
        assert.are.equal("Souverain", parsed.associations[1].rela)

        local store = SeriesGraph:new()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:feedFromBook(graph, {
            characters = {
                { name = "Philippe IV le Bel", aliases = { "Philippe le Bel" }, gender = "Male" },
                { name = "Louis X de France", aliases = { "Louis de Navarre", "Louis le Hutin" }, gender = "Male" },
            },
        }, { book_index = 4 })

        local stats
        graph, stats = store:importParsedGedcom(graph, parsed, {
            book_index = 1,
            import_chapter = 8,
            first_seen = {
                people = { I0001 = 1, I0002 = 1, I0003 = 1 },
                families = { F0001 = 1 },
                associations = { ["I0001>I0003>Souverain"] = 1 },
            },
        })
        assert.are.equal(1, stats.people_created)
        assert.are.equal(2, stats.people_matched)

        -- A short alias such as "Jeanne" must not steal Jeanne de Champagne.
        local probe = store:emptyGraph("probe", "Probe")
        store:upsertCharacter(probe, {
            name = "Jeanne de Bourgogne",
            aliases = { "Jeanne", "Petite Jeanne" },
            gender = "Female",
        }, { book_index = 4 })
        assert.is_nil(store:findPersonForGedcom(probe, { id = "I0099", name = "Jeanne de Champagne" }))
        assert.is_nil(store:findPersonForGedcom(probe, { id = "I0051", name = "Jeanne de Navarre", aliases = { "la petite Jeanne" } }))
        local father_probe = store:emptyGraph("probe2", "Probe")
        store:upsertCharacter(father_probe, { name = "Gautier d'Aunay", gender = "Male" }, { book_index = 1 })
        assert.is_nil(store:findPersonForGedcom(father_probe, { id = "I0043", name = "Gautier d'Aunay le père" }))

        local philippe = store:findPersonByName(graph, "Philippe le Bel")
        local louis = store:findPersonByName(graph, "Louis de Navarre")
        local jeanne = store:findPersonByName(graph, "Jeanne de Champagne")
        assert.is_not_nil(philippe)
        assert.is_not_nil(louis)
        assert.is_not_nil(jeanne)
        assert.are.equal("Roi de France", philippe.occupation)
        assert.are.equal(1, philippe.visible_from.book_index)

        local rels = store:listRelations(graph, louis.id, { book_index = 4, full_book = true })
        local parents = {}
        for _, row in ipairs(rels) do
            if row.role == "parent" then
                parents[graph.people[row.other_id].name] = true
            end
        end
        assert.is_true(parents["Philippe IV le Bel"])
        assert.is_true(parents["Jeanne de Champagne"])

        local p_rels = store:listRelations(graph, philippe.id, { book_index = 4, full_book = true })
        local kinds = {}
        for _, row in ipairs(p_rels) do kinds[row.kind .. ":" .. row.role] = graph.people[row.other_id].name end
        assert.are.equal("Jeanne de Champagne", kinds["blood:spouse"])
        assert.are.equal("Louis X de France", kinds["blood:child"])
        assert.are.equal("Louis X de France", kinds["asso:Souverain"])

        local early = store:listRelations(graph, philippe.id, { book_index = 1, chapter_index = 1, full_book = false })
        assert.is_true(#early >= 1)
    end)
end)
