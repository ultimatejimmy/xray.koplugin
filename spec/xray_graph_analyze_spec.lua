require("spec/spec_helper")

local SeriesGraph = require("xray_series_graph")
local Analyze = require("xray_graph_analyze")

describe("xray_graph_analyze", function()
    local store
    local plugin

    before_each(function()
        os.execute("rm -rf /tmp/koreader")
        os.execute("mkdir -p /tmp/koreader/settings/xray/series")
        store = SeriesGraph:new()
        plugin = {
            loc = { t = function(_, key) return key end },
            ai_helper = {
                getTargetLanguageMandate = function() return "LANG" end,
            },
        }
        for k, v in pairs(Analyze) do plugin[k] = v end
    end)

    after_each(function()
        os.execute("rm -rf /tmp/koreader")
    end)

    it("asks chapter_delta prompts to return relations for that chapter only", function()
        local AIHelper = require("xray_aihelper")
        AIHelper.path = "xray.koplugin"
        AIHelper.current_language = "fr"
        AIHelper:loadLanguage()
        local prompt = AIHelper:buildChapterDeltaPrompt("La Reine étranglée", "Maurice Druon", "I", "Louis X", "Louis parle.")
        assert.truthy(prompt:find("relations", 1, true))
        assert.truthy(prompt:find("do NOT invent", 1, true) or prompt:find("N'inventez pas", 1, true) or prompt:find("Do NOT invent", 1, true))
        assert.truthy(prompt:find("Louis parle.", 1, true))
    end)

    it("builds a compact manifest of known people only", function()
        local manifest = plugin:buildGraphAnalyzeManifest({
            { id = "I0014", name = "Clémence de Hongrie", role = "Reine", description = "Seconde épouse de Louis X." },
            { id = "I0002", name = "Louis X de France", aliases = { "Louis X" } },
        })
        assert.truthy(manifest:find("Clémence de Hongrie", 1, true))
        assert.truthy(manifest:find("Louis X de France", 1, true))
        assert.truthy(manifest:find("Seconde épouse de Louis X.", 1, true))
    end)

    it("asks only for relations among known characters and marks spoiler bounds", function()
        local prompt = plugin:buildGraphAnalyzePrompt({
            { id = "I0014", name = "Clémence de Hongrie", description = "Veuve de Louis X." },
            { id = "I0002", name = "Louis X de France" },
        }, {
            series_name = "Les Rois maudits",
            book_index = 4,
            chapter_index = 1,
            page = 9,
            full_book = false,
        }, "Clémence pleure Louis.", "- Clémence de Hongrie: Veuve de Louis X.")

        assert.truthy(prompt:find("do NOT invent new people", 1, true))
        assert.truthy(prompt:find("kind=FAM", 1, true))
        assert.truthy(prompt:find("kind=ASSO", 1, true))
        assert.truthy(prompt:find("grandparent", 1, true))
        assert.truthy(prompt:find("Blood and family links are mandatory", 1, true))
        assert.truthy(prompt:find("Spoiler-free mode", 1, true))
        assert.truthy(prompt:find("Clémence pleure Louis.", 1, true))
        assert.truthy(prompt:find("CATCH-UP", 1, true))
        assert.truthy(prompt:find("LANG", 1, true))
        assert.truthy(prompt:find("not in the output language", 1, true))
        assert.is_nil(prompt:find("Ally, Rival, Mentor, Servant", 1, true))
        assert.is_nil(prompt:find("full book", 1, true))
    end)

    it("requires chapter relation labels to use the selected output language", function()
        local AIHelper = require("xray_aihelper")
        AIHelper.current_language = "fr"
        AIHelper.resolved_language = "fr"
        local instruction = AIHelper:chapterDeltaRelationsInstruction(false)
        local mandate = AIHelper:getTargetLanguageMandate()
        local language = AIHelper:relationLanguageInstruction()
        assert.truthy(language:find("Mother%-in%-law"))
        assert.truthy(language:find("never proof of blood"))
        assert.is_nil(instruction:find("Ally, Rival, Mentor, Servant", 1, true))
        assert.truthy(instruction:find("output language", 1, true))
        assert.truthy(mandate:find("French", 1, true))
        assert.truthy(mandate:find("rela", 1, true))
        assert.truthy(language:find("French", 1, true))
        assert.truthy(language:find("Do not write relation labels in English", 1, true))
    end)

    it("accepts a relations payload and rejects unrelated AI data", function()
        assert.is_not_nil(plugin:parseGraphAnalyzePayload({ relations = {} }))
        assert.is_not_nil(plugin:parseGraphAnalyzePayload({ families = {}, associations = {} }))
        assert.is_nil(plugin:parseGraphAnalyzePayload({ characters = {} }))
        assert.is_nil(plugin:parseGraphAnalyzePayload("nope"))
    end)

    it("collects only visible people from the series graph", function()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:upsertCharacter(graph, { name = "Clémence de Hongrie" }, { book_index = 4, chapter_index = 1 })
        store:upsertCharacter(graph, { name = "Future Heir" }, { book_index = 4, chapter_index = 20 })
        local people = plugin:collectGraphAnalyzePeople(graph, { book_index = 4, chapter_index = 2 }, store)
        local names = {}
        for _, person in ipairs(people) do names[person.name] = true end
        assert.is_true(names["Clémence de Hongrie"])
        assert.is_nil(names["Future Heir"])
    end)

    it("splits large character lists into overlapping catch-up batches", function()
        local people = {}
        for i = 1, 20 do
            table.insert(people, { name = "Person " .. i })
        end
        local windows = plugin:splitGraphAnalyzePeople(people)
        assert.is_true(#windows >= 2)
        assert.is_true(#windows[1] <= 16)
        assert.are.equal("Person 1", windows[1][1].name)
        assert.are.equal("Person 20", windows[#windows][#windows[#windows]].name)
    end)

    it("builds chapter batches from cached sheets instead of one alpha-sorted dump", function()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:upsertCharacter(graph, { name = "Louis X de France" }, { book_index = 2, chapter_index = 1 })
        store:upsertCharacter(graph, { name = "Clémence de Hongrie" }, { book_index = 2, chapter_index = 1 })
        store:upsertCharacter(graph, { name = "Future Heir" }, { book_index = 2, chapter_index = 12 })
        plugin.listSeriesScanBooks = function()
            return { { index = 2, title = "La Reine étranglée", path = "/books/tome2.epub" } }
        end
        plugin.cache_manager = {
            loadCache = function()
                return {
                    characters = {
                        { name = "Louis X de France", visible_from = { chapter_index = 1 }, description = "Roi." },
                        { name = "Clémence de Hongrie", visible_from = { chapter_index = 1 }, description = "Reine." },
                        { name = "Future Heir", visible_from = { chapter_index = 12 }, description = "Trop tôt." },
                    },
                    timeline = {
                        { chapter = "I LE ROI", chapter_index = 1, page = 10 },
                        { chapter = "XII PLUS TARD", chapter_index = 12, page = 200 },
                    },
                }
            end,
        }
        local batches = plugin:buildGraphAnalyzeBatches(graph, {
            slug = "les_rois_maudits",
            book_index = 2,
            chapter_index = 3,
            full_book = false,
        }, store)
        assert.is_true(#batches >= 1)
        local names = table.concat(batches[1].names, ",")
        assert.truthy(names:find("Louis X de France", 1, true))
        assert.truthy(names:find("Clémence de Hongrie", 1, true))
        assert.is_nil(names:find("Future Heir", 1, true))
        assert.are.equal(1, batches[1].chapter_index)
    end)

    it("catches up a finished previous book in one chapter pass", function()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        plugin.listSeriesScanBooks = function()
            return {
                { index = 1, title = "Le Roi de fer", path = "/books/tome1.epub" },
                { index = 4, title = "La Loi des mâles", path = "/books/tome4.epub" },
            }
        end
        plugin.ui = { document = { file = "/books/tome4.epub" } }
        plugin.characters = {
            { name = "Clémence de Hongrie", visible_from = { chapter_index = 1, page_hint = 4 } },
            { name = "Louis X de France", visible_from = { chapter_index = 1, page_hint = 4 } },
        }
        plugin.timeline = {
            { chapter = "PROLOGUE", chapter_index = 1, page = 4 },
            { chapter = "I LA REINE BLANCHE", chapter_index = 3, page = 8 },
        }
        plugin.cache_manager = {
            loadCache = function(_, path)
                if path == "/books/tome1.epub" then
                    return {
                        characters = {
                            { name = "Philippe IV le Bel", visible_from = { chapter_index = 1 } },
                            { name = "Guillaume de Nogaret", visible_from = { chapter_index = 3 } },
                        },
                        timeline = {
                            { chapter = "PROLOGUE", chapter_index = 1, page = 4 },
                            { chapter = "I LA REINE SANS AMOUR", chapter_index = 3, page = 8 },
                        },
                    }
                end
                return { characters = {}, timeline = {} }
            end,
        }
        local batches = plugin:buildGraphAnalyzeBatches(graph, {
            slug = "les_rois_maudits",
            book_index = 4,
            chapter_index = 3,
            page = 12,
            full_book = false,
        }, store)
        local tome1 = 0
        for _, batch in ipairs(batches) do
            if batch.book_index == 1 then
                tome1 = tome1 + 1
                assert.are.equal(3, batch.chapter_index)
            end
            assert.is_true((batch.book_index or 0) <= 4)
            if batch.book_index == 4 then
                assert.is_true((batch.chapter_index or 0) <= 3)
            end
        end
        assert.are.equal(1, tome1)
    end)

    it("persists and reloads a paused catch-up job", function()
        local job = {
            slug = "les_rois_maudits",
            paused = true,
            batches = {
                { book_index = 2, chapter_index = 9, title = "IX", names = { "Louis X de France", "Clémence de Hongrie" } },
            },
            batch_i = 1,
            added = 3,
        }
        assert.is_true(plugin:saveGraphAnalyzeJob(job))
        local loaded = plugin:loadGraphAnalyzeJob("les_rois_maudits")
        assert.is_not_nil(loaded)
        assert.are.equal(1, loaded.batch_i)
        assert.are.equal(3, loaded.added)
        assert.is_true(loaded.paused)
        assert.are.equal("Clémence de Hongrie", loaded.batches[1].names[2])
    end)

    it("points a paused catch-up back to the Series menu", function()
        local instructions = plugin:getGraphAnalyzePausedInstructions()
        assert.truthy(instructions:find("X-Ray", 1, true))
        assert.truthy(instructions:find("Series", 1, true))
        assert.truthy(instructions:find("Catch up missing relationships", 1, true))
        assert.truthy(instructions:find("Resume", 1, true))
        assert.is_nil(instructions:find("Content & Fetch Settings", 1, true))
        assert.is_nil(instructions:find("Series Context", 1, true))
    end)

    it("builds previous-book batches from cached sheets even if the graph only has current-book gates", function()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:upsertCharacter(graph, { name = "Philippe IV le Bel" }, { book_index = 4, chapter_index = 1 })
        store:upsertCharacter(graph, { name = "Guillaume de Nogaret" }, { book_index = 4, chapter_index = 3 })
        plugin.listSeriesScanBooks = function()
            return {
                { index = 1, title = "Le Roi de fer", path = "/books/tome1.epub" },
                { index = 4, title = "La Loi des mâles", path = "/books/tome4.epub" },
            }
        end
        plugin.ui = { document = { file = "/books/tome4.epub" } }
        plugin.characters = {
            { name = "Clémence de Hongrie", visible_from = { chapter_index = 1, page_hint = 4 } },
        }
        plugin.cache_manager = {
            loadCache = function(_, path)
                if path == "/books/tome1.epub" then
                    return {
                        characters = {
                            { name = "Philippe IV le Bel", visible_from = { chapter_index = 1 }, description = "Roi." },
                            { name = "Guillaume de Nogaret", visible_from = { chapter_index = 1 }, description = "Légiste." },
                        },
                        timeline = {
                            { chapter = "PROLOGUE", chapter_index = 1, page = 4 },
                        },
                    }
                end
                return { characters = {}, timeline = {} }
            end,
        }
        local batches = plugin:buildGraphAnalyzeBatches(graph, {
            slug = "les_rois_maudits",
            book_index = 4,
            chapter_index = 3,
            page = 12,
            full_book = false,
        }, store)
        local found_tome1 = false
        for _, batch in ipairs(batches) do
            if batch.book_index == 1 then
                found_tome1 = true
                local names = table.concat(batch.names, ",")
                assert.truthy(names:find("Philippe IV le Bel", 1, true))
                assert.truthy(names:find("Guillaume de Nogaret", 1, true))
            end
        end
        assert.is_true(found_tome1)
    end)

    it("builds a cache-only prompt for one chosen pair", function()
        local prompt = plugin:buildPairRelationPrompt(
            { name = "Clémence de Hongrie", description = "Élevée par sa grand-mère Marie de Hongrie." },
            { name = "Marie de Hongrie", description = "Grand-mère de Clémence de Hongrie." },
            { series_name = "Les Rois maudits", book_index = 4, chapter_index = 3, page = 17 },
            "PERSON A: Clémence de Hongrie\nPERSON B: Marie de Hongrie"
        )
        assert.truthy(prompt:find("Use ONLY the cached notes", 1, true))
        assert.truthy(prompt:find("Do not use unread book text", 1, true))
        assert.truthy(prompt:find("Clémence de Hongrie", 1, true))
        assert.truthy(prompt:find("Marie de Hongrie", 1, true))
        assert.truthy(prompt:find("grandparent", 1, true))
        assert.is_nil(prompt:find("BOOK TEXT", 1, true))
    end)
end)
