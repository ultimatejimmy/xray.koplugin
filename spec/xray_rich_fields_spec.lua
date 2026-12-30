require("spec/spec_helper")

local RichFields = require("xray_rich_fields")
local SeriesGraph = require("xray_series_graph")
local Gedcom = require("xray_gedcom")

describe("xray_rich_fields", function()
    it("merges richer character fields without wiping existing aliases", function()
        local character = {
            name = "Philippe IV le Bel",
            aliases = { "le Roi de fer" },
            description = "Roi de France.",
        }
        RichFields.mergeCharacterRichFields(character, {
            physical_traits = "Grand, froid, regard pâle",
            mental_traits = "Secret, obstiné",
            opinions = "Le roi tient le royaume avant l'Église",
            decisive_actions = "Fait arrêter les Templiers",
            quotes = { "Je cite au tribunal de Dieu" },
            first_mention = "Philippe le Bel entra.",
            birth = { date = "1268", place = "Fontainebleau" },
        })
        assert.are.equal("le Roi de fer", character.aliases[1])
        assert.are.equal("Grand, froid, regard pâle", character.physical_traits)
        assert.are.equal("Le roi tient le royaume avant l'Église", character.opinions)
        assert.are.equal("Je cite au tribunal de Dieu", character.quotes[1])
        assert.are.equal("1268", character.birth_date)
        RichFields.mergeCharacterRichFields(character, {
            quotes = { "Je cite au tribunal de Dieu", "Nogaret, allez." },
        })
        assert.are.equal(2, #character.quotes)
    end)

    it("stores a dated chapter frieze on the cache and timeline", function()
        local plugin = {
            characters = { { name = "Isabelle de France" } },
            timeline = { { chapter = "I LA REINE SANS AMOUR", event = "Isabelle reçoit Robert.", chapter_index = 2, page = 5 } },
            book_data = {},
        }
        RichFields.mergeChapterRichFields(plugin, {
            new_characters = {},
            character_profiles = {
                { name = "Isabelle de France", mental_traits = "Lucide et blessée" },
            },
            timeline_event = {
                chapter = "I LA REINE SANS AMOUR",
                event = "Isabelle reçoit Robert à Westminster.",
                date = "1314-03-15",
                place = "Westminster",
                start = "1314-03-15T14:00:00",
                moments = {
                    { at = "1314-03-15T15:00:00", label = "Arrivée de Robert", summary = "Robert est annoncé.", characters = { "Isabelle de France" } },
                },
            },
        }, { title = "I LA REINE SANS AMOUR", page = 5, toc_index = 2 }, 2, { book_index = 1 })
        assert.are.equal("Lucide et blessée", plugin.characters[1].mental_traits)
        assert.are.equal("1314-03-15", plugin.timeline[1].date)
        assert.are.equal("Westminster", plugin.timeline[1].place)
        assert.are.equal(1, #plugin.timeline[1].moments)
        local narrative = plugin.book_data.chapter_narratives["I LA REINE SANS AMOUR_5"]
        assert.are.equal("1314-03-15T14:00:00", narrative.start)
    end)

    it("keeps an estimated birth year and chapter travels", function()
        local character = { name = "Clémence de Hongrie" }
        RichFields.mergeCharacterRichFields(character, {
            birth = { date = "1293", estimated = true },
        })
        assert.are.equal("ABT 1293", character.birth_date)
        assert.is_true(character.birth_estimated)
        RichFields.mergeCharacterRichFields(character, {
            birth = { date = "1293", place = "Naples" },
        })
        assert.are.equal("1293", character.birth_date)
        assert.is_false(character.birth_estimated)

        local plugin = {
            characters = { { name = "Clémence de Hongrie" } },
            timeline = {},
            book_data = {},
        }
        RichFields.mergeChapterRichFields(plugin, {
            timeline_event = {
                location = "Manoir de Vincennes",
                moments = {
                    { label = "Départ", summary = "La reine quitte Vincennes.", place = "Manoir de Vincennes", characters = { "Clémence de Hongrie" } },
                    { label = "Arrivée", summary = "Elle arrive au palais.", place = "Palais de la Cité", characters = { "Clémence de Hongrie" } },
                },
                travels = {
                    { from = "Manoir de Vincennes", to = "Palais de la Cité", characters = { "Clémence de Hongrie" } },
                },
            },
        }, { title = "I LA REINE BLANCHE", page = 12, toc_index = 3 }, 3, { book_index = 4 })
        local narrative = plugin.book_data.chapter_narratives["I LA REINE BLANCHE_12"]
        assert.are.equal("Palais de la Cité", narrative.moments[2].place)
        assert.are.equal("Manoir de Vincennes", narrative.travels[1].from)
        assert.are.equal("Palais de la Cité", narrative.travels[1].to)
    end)

    it("estimates a missing birth year from a stated age", function()
        local character = { name = "Louis X", age = "25" }
        assert.is_true(RichFields.estimateBirthFromAge(character, 1314))
        assert.are.equal("ABT 1289", character.birth_date)
        assert.is_true(character.birth_estimated)
    end)

    it("never invents a birth year from the words of a sheet", function()
        local mother = { name = "Blanche", description = "Mère de Robert, elle défend son fils." }
        RichFields.estimateMissingBirths({
            characters = { mother },
            book_data = { chapter_narratives = { ["4:1"] = { date = "1316-07-16" } } },
        }, { silent = true })
        assert.is_nil(mother.birth_date)
    end)

    it("does not replace a date by a longer guess", function()
        local king = { name = "Louis", birth_date = "1289" }
        RichFields.mergeCharacterRichFields(king, { birth_date = "ABT 1304" })
        assert.are.equal("1289", king.birth_date)
        RichFields.mergeCharacterRichFields(king, { birth_date = "1289-10-04" })
        assert.are.equal("1289-10-04", king.birth_date)
    end)

    it("ignores an age the AI left null", function()
        local person = { name = "Louis" }
        RichFields.mergeCharacterRichFields(person, { age = function() end })
        assert.is_nil(person.age)
    end)

    describe("verified births", function()
        local Births = require("xray_reference_facts")
        local index = Births.index({ people = {
            { names = { "Louis X", "Louis de Navarre" }, birth = "1289-10-04" },
            { names = { "Clémence" }, birth = "ABT 1293" },
            { names = { "Le sergent" }, birth = false },
        } })

        it("win over guesses, and empty an unknown date", function()
            local people = {
                { name = "Louis de Navarre", birth_date = "ABT 1304", birth_estimated = true },
                { name = "Clémence", birth_date = "ABT 1276" },
                { name = "Le sergent", birth_date = "ABT 1286" },
                { name = "Autre", aliases = { "Louis X" }, birth_date = "ABT 1270" },
            }
            assert.are.equal(3, Births.apply(index, people))
            assert.are.equal("1289-10-04", people[1].birth_date)
            assert.is_nil(people[1].birth_estimated)
            assert.are.equal("ABT 1293", people[2].birth_date)
            assert.is_true(people[2].birth_estimated)
            assert.is_nil(people[3].birth_date)
            assert.are.equal("ABT 1270", people[4].birth_date)
            RichFields.mergeCharacterRichFields(people[1], { birth_date = "ABT 1304 environ" })
            RichFields.mergeCharacterRichFields(people[2], { birth_date = "1300" })
            assert.are.equal("1289-10-04", people[1].birth_date)
            assert.are.equal("ABT 1293", people[2].birth_date)
        end)

        it("give way to the reader's own correction", function()
            local pinned = { name = "Louis X", birth_date = "1290", pins = { birth_date = { value = "1290" } } }
            local edited = { name = "Clémence", birth_date = "ABT 1270", user_edits = { { fields = { birth_date = "1292" } } } }
            assert.are.equal(0, Births.apply(index, { pinned, edited }))
            assert.are.equal("1290", pinned.birth_date)
        end)
    end)

    it("exports website note labels, quotes, events, and a narrative sidecar", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:upsertCharacter(graph, {
            name = "Philippe IV le Bel",
            occupation = "Roi de France",
            description = "Roi de fer.",
            physical_traits = "Grand et froid",
            mental_traits = "Secret",
            opinions = "Le roi avant le pape",
            decisive_actions = "Arrête les Templiers",
            first_mention = "Le roi entra.",
            quotes = { "Je cite au tribunal de Dieu" },
            birth_date = "1268",
            events = { { type = "Arrestation", date = "13 OCT 1307", note = "Les Templiers sont arrêtés." } },
        }, { book_index = 1 })
        graph.chapter_narratives = {
            ["1:2"] = {
                book_index = 1,
                chapter_index = 2,
                chapter_title = "I LA REINE SANS AMOUR",
                start = "1314-03-15T14:00:00",
                location = "Westminster",
                moments = { { label = "Arrivée", summary = "Robert arrive.", characters = { "Philippe IV le Bel" } } },
            },
        }
        local snap = store:snapshotAt(graph, { full_book = true, book_index = 1, chapter_index = 8 })
        local ged = Gedcom.write(snap, { first_mention_type = "Première mention" })
        assert.truthy(ged:find("Traits physiques : Grand et froid", 1, true))
        assert.truthy(ged:find("Opinions : Le roi avant le pape", 1, true))
        assert.truthy(ged:find("Actions décisives principales : Arrête les Templiers", 1, true))
        assert.truthy(ged:find("1 QUOT", 1, true))
        assert.truthy(ged:find("1 EVEN", 1, true))
        assert.truthy(ged:find("1 BIRT", 1, true))
        local parsed = Gedcom.parse(ged)
        local found
        for _, p in pairs(parsed.people) do found = p end
        assert.are.equal("Grand et froid", found.physical_traits)
        assert.are.equal("Le roi avant le pape", found.opinions)
        local sidecar = RichFields.buildSidecar(snap, { book_index = 1, chapter_index = 8 })
        assert.are.equal("xray-character-map-sidecar", sidecar.format)
        assert.are.equal(1, #sidecar.books)
        local cast = sidecar.books[1].chapters[1].narrative.moments[1].characters[1]
        assert.truthy(cast == "Philippe IV le Bel" or tostring(cast):find("@", 1, true))
        local person
        for _, p in pairs(sidecar.people) do person = p end
        assert.are.equal("Le roi avant le pape", person.opinions)
    end)

    it("reads legacy political_opinions under the Opinions label", function()
        local character = {
            name = "Philippe IV le Bel",
            political_opinions = "Le roi avant le pape",
        }
        RichFields.mergeCharacterRichFields(character, {
            opinions_politiques = "Le royaume avant l'Église",
        })
        assert.are.equal("Le roi avant le pape Le royaume avant l'Église", character.opinions)
        local sheet = RichFields.formatCharacterSheet(character, nil)
        assert.truthy(sheet:find("Opinions : Le roi avant le pape", 1, true))
        assert.falsy(sheet:find("Opinions politiques", 1, true))
        local parsed = RichFields.parseNoteFields("Opinions politiques : Le roi avant le pape")
        assert.are.equal("Le roi avant le pape", parsed.opinions)
        local parsed_new = RichFields.parseNoteFields("Opinions : Vues morales et sociales")
        assert.are.equal("Vues morales et sociales", parsed_new.opinions)
        local lines = RichFields.gedcomNoteLines({ political_opinions = "Le roi avant le pape" })
        assert.are.equal("Opinions : Le roi avant le pape", lines[1])
    end)

    it("keeps GEDCOM relations when new chapter relations are merged", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        local philippe = store:upsertCharacter(graph, { name = "Philippe IV le Bel" }, { book_index = 1 })
        local jeanne = store:upsertCharacter(graph, { name = "Jeanne de Navarre" }, { book_index = 1 })
        store:addSpouse(graph, philippe.id, jeanne.id, { visible_from = { book_index = 1, chapter_index = 1 } })
        local before = 0
        for _ in pairs(graph.families) do before = before + 1 end
        local stats = store:mergeAnalyzedRelations(graph, {
            relations = {
                { kind = "FAM", type = "spouse", from = "Philippe IV le Bel", to = "Jeanne de Navarre" },
                { kind = "ASSO", from = "Philippe IV le Bel", to = "Jeanne de Navarre", rela = "Époux" },
            },
        }, { book_index = 1, chapter_index = 3 })
        local after = 0
        for _ in pairs(graph.families) do after = after + 1 end
        assert.are.equal(before, after)
        assert.is_true((stats.duplicates or 0) >= 1)
        local rels = store:listRelations(graph, philippe.id, { full_book = true })
        assert.is_true(#rels >= 1)
    end)

    it("restores empty narrative moments from the timeline", function()
        local cache = {
            timeline = {
                {
                    chapter = "I LA REINE SANS AMOUR",
                    chapter_index = 2,
                    moments = { { at = "Après-midi", label = "Arrivée", summary = "Robert arrive.", characters = { "Isabelle de France" } } },
                },
            },
            chapter_narratives = {
                [2] = { chapter_title = "I LA REINE SANS AMOUR", chapter_index = 2, moments = {} },
            },
        }
        RichFields.restoreNarrativeMoments(cache)
        assert.are.equal("Arrivée", cache.chapter_narratives[2].moments[1].label)
        cache.chapter_narratives[2].moments[1].label = "changed"
        assert.are.equal("Arrivée", cache.timeline[1].moments[1].label)
    end)

    it("exports chapter friezes and dense people fields in the sidecar", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:upsertCharacter(graph, {
            name = "Philippe IV le Bel",
            description = "Roi de France.",
            physical_traits = "Grand et froid",
            opinions = "Le roi avant le pape",
            age = "46",
            quotes = { "Je cite au tribunal de Dieu" },
        }, { book_index = 1, chapter_index = 1 })
        store:feedChapterNarratives(graph, {
            chapter_narratives = {
                [2] = {
                    chapter_index = 2,
                    chapter_title = "I LA REINE SANS AMOUR",
                    start = "1314-03-15T14:00:00",
                    ["end"] = "1314-03-15T18:00:00",
                    moments = { { at = "1314-03-15T14:00:00", label = "Arrivée", summary = "Robert arrive.", characters = { "Philippe IV le Bel" } } },
                },
            },
        }, { book_index = 1 })
        local sidecar = RichFields.buildSidecar(graph, { book_index = 1, chapter_index = 8 })
        assert.are.equal(1, #sidecar.books)
        assert.are.equal("Arrivée", sidecar.books[1].chapters[1].narrative.moments[1].label)
        local current = RichFields.buildSidecar(graph, {
            book_index = 4,
            chapter_index = 3,
            chapter_title = "I LA REINE BLANCHE",
        })
        assert.are.equal(2, #current.books)
        assert.are.equal(4, current.books[2].index)
        assert.are.equal(3, current.books[2].chapters[1].chapter_index)
        assert.are.equal("I LA REINE BLANCHE", current.books[2].chapters[1].title)
        local person
        for _, p in pairs(sidecar.people) do person = p end
        assert.are.equal("Roi de France.", person.description)
        assert.are.equal("46", person.age)
        assert.are.equal("Grand et froid", person.physical_traits)
    end)

    it("shows age with a natural chapter date instead of an ISO timestamp", function()
        local plugin = {
            loc = {
                t = function(_, key)
                    local labels = {
                        years_old = "ans",
                        age_in_this_chapter = "dans ce chapitre",
                    }
                    return labels[key] or key
                end,
                getLanguage = function() return "fr" end,
            },
            getCurrentDocPage = function() return 87 end,
            getCurrentChapterIndex = function() return 6 end,
            book_data = {
                series_index = 4,
                chapter_narratives = {
                    ["4:6"] = {
                        chapter_index = 6,
                        start = "1316-07-05T04:00:00",
                        date_label = "Début juillet 1316",
                    },
                },
            },
        }
        local text = RichFields.ageDisplayForCharacter(plugin, {
            name = "Eliabel de Cressay",
            birth_date = "ABT 1275",
        })
        assert.are.equal("~41 ans dans ce chapitre (Début juillet 1316)", text)
        assert.are.equal("Juillet 1316", RichFields.formatNarrativeDate({
            start = "1316-07-05T04:00:00",
        }, plugin.loc))
    end)
end)
