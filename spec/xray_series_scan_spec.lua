require("spec/spec_helper")

local Scan = require("xray_series_scan")
local SeriesGraph = require("xray_series_graph")

describe("xray_series_scan", function()
    local plugin
    local toc

    before_each(function()
        os.execute("rm -rf /tmp/koreader")
        os.execute("mkdir -p /tmp/koreader/settings/xray/series")
        toc = {
            { title = "PROLOGUE", page = 1, xpointer = "xp1" },
            { title = "PREMIÈRE PARTIE LA MALÉDICTION", page = 3, xpointer = "xp2" },
            { title = "I LA REINE SANS AMOUR", page = 5, xpointer = "xp3" },
            { title = "II LES PRISONNIERS DU TEMPLE", page = 12, xpointer = "xp4" },
            { title = "III LES BRUS DU ROI", page = 20, xpointer = "xp5" },
            { title = "IV NOTRE-DAME ÉTAIT BLANCHE", page = 28, xpointer = "xp6" },
            { title = "V MARGUERITE DE BOURGOGNE, REINE DE NAVARRE", page = 36, xpointer = "xp7" },
            { title = "VI LE CONSEIL DU ROI", page = 44, xpointer = "xp8" },
            { title = "VII LA TOUR DES AMOURS", page = 52, xpointer = "xp9" },
            { title = "VIII « JE CITE AU TRIBUNAL DE DIEU…»", page = 60, xpointer = "xp10" },
            { title = "IX LES TIRE-LAINE", page = 70, xpointer = "xp11" },
            { title = "RÉPERTOIRE BIOGRAPHIQUE", page = 200, xpointer = "xp12" },
        }
        plugin = {
            loc = { t = function(_, key) return key end },
            ui = { document = { file = "/books/tome4.epub" } },
            book_data = { characters = { { name = "Current Reader" } } },
            characters = { { name = "Current Reader" } },
            locations = {},
            terms = {},
            timeline = {},
            chapters_fetched = {},
            cache_manager = {
                loadCache = function(_, path)
                    if path == "/books/tome1.epub" then
                        return {
                            last_fetch_page = 10,
                            characters = { { name = "Philippe IV", gedcom_id = "I0001" } },
                            locations = {},
                            terms = {},
                            timeline = {},
                            chapters_fetched = {},
                        }
                    end
                    return nil
                end,
                saveCache = function() return true end,
            },
            log = function() end,
        }
        for k, v in pairs(Scan) do plugin[k] = v end
    end)

    after_each(function()
        os.execute("rm -rf /tmp/koreader")
    end)

    it("builds narrative chapters and numbers roman-titled chapters across the book", function()
        local chapters = plugin:buildSeriesScanChapters(toc)
        local titles = {}
        for _, ch in ipairs(chapters) do table.insert(titles, ch.title) end
        assert.are.equal("PROLOGUE", titles[1])
        assert.are.equal(0, chapters[1].numbered_index)
        assert.are.equal(0, chapters[1].narrative_chapter)
        assert.are.equal("I LA REINE SANS AMOUR", titles[2])
        assert.are.equal(1, chapters[2].narrative_chapter)
        assert.are.equal("IX LES TIRE-LAINE", titles[10])
        assert.are.equal(8, chapters[9].numbered_index)
        assert.are.equal(9, chapters[10].numbered_index)
        for _, title in ipairs(titles) do
            assert.is_nil(title:find("PARTIE", 1, true))
            assert.is_nil(title:find("RÉPERTOIRE", 1, true))
        end
    end)

    it("defaults tome 1 to the first chapter after GEDCOM coverage", function()
        local chapters = plugin:buildSeriesScanChapters(toc)
        local graph = {
            imported_gedcom = "/ged/le-roi-de-fer/up-to-chapter-8.ged",
            gedcom_coverage = { book_index = 1, through_chapter = 8 },
        }
        local start_index = plugin:defaultSeriesScanStart({ index = 1 }, chapters, {
            last_fetch_page = 527,
        }, graph)
        assert.are.equal("IX LES TIRE-LAINE", chapters[start_index].title)
        assert.are.equal(9, chapters[start_index].numbered_index)
    end)

    it("does not skip post-GEDCOM chapters just because last_fetch_page covers the book", function()
        local chapter = { title = "IX LES TIRE-LAINE", page = 70, numbered_index = 9 }
        assert.is_false(plugin:isSeriesScanChapterComplete(chapter, {
            last_fetch_page = 527,
            chapters_fetched = {},
        }, { gedcom_coverage = 8 }))
        assert.is_true(plugin:isSeriesScanChapterComplete(
            { title = "VIII « JE CITE AU TRIBUNAL DE DIEU…»", page = 60, numbered_index = 8 },
            { last_fetch_page = 10, chapters_fetched = {} },
            { gedcom_coverage = 8 }
        ))
    end)

    it("defaults other books to the first incomplete chapter", function()
        local chapters = plugin:buildSeriesScanChapters({
            { title = "PROLOGUE", page = 1 },
            { title = "I CHÂTEAU-GAILLARD", page = 8 },
            { title = "II MONSEIGNEUR ROBERT D'ARTOIS", page = 20 },
            { title = "III LA DERNIÈRE CHANCE D'ÊTRE REINE", page = 40 },
        })
        local cache = {
            last_fetch_page = 25,
            chapters_fetched = {},
            timeline = {},
        }
        local start_index = plugin:defaultSeriesScanStart({ index = 2 }, chapters, cache, {})
        assert.are.equal("III LA DERNIÈRE CHANCE D'ÊTRE REINE", chapters[start_index].title)
    end)

    it("does not skip already cached chapters when enriching", function()
        local chapter = { title = "I CHÂTEAU-GAILLARD", page = 8, toc_index = 3 }
        local cache = {
            last_fetch_page = 184,
            chapters_fetched = { ["I CHÂTEAU-GAILLARD_8"] = true },
            timeline = {},
        }
        assert.is_true(plugin:isSeriesScanChapterComplete(chapter, cache))
        assert.is_false(plugin:isSeriesScanChapterComplete(chapter, cache, { enrich = true }))
        cache.chapters_enriched = { ["I CHÂTEAU-GAILLARD_8"] = true }
        assert.is_true(plugin:isSeriesScanChapterComplete(chapter, cache, { enrich = true }))
    end)

    it("defaults enrich mode to the first chapter that still needs relations and richer fields", function()
        local chapters = plugin:buildSeriesScanChapters(toc)
        local graph = {
            imported_gedcom = "/ged/le-roi-de-fer/up-to-chapter-8.ged",
            gedcom_coverage = { book_index = 1, through_chapter = 8 },
        }
        local cache = {
            last_fetch_page = 527,
            chapters_fetched = { ["PROLOGUE_1"] = true, ["I LA REINE SANS AMOUR_5"] = true },
        }
        local skip_start = plugin:defaultSeriesScanStart({ index = 1 }, chapters, cache, graph)
        assert.are.equal("IX LES TIRE-LAINE", chapters[skip_start].title)
        local enrich_start = plugin:defaultSeriesScanStart({ index = 1 }, chapters, cache, graph, { enrich = true })
        assert.are.equal("PROLOGUE", chapters[enrich_start].title)
    end)

    it("keeps the enrich flag and selected books across pause and resume", function()
        local job = {
            slug = "les_rois_maudits",
            paused = true,
            enrich = true,
            books = {
                { index = 1, title = "Le Roi de fer", path = "/books/tome1.epub", start_index = 1 },
                { index = 2, title = "La Reine étranglée", path = "/books/tome2.epub", start_index = 1 },
                { index = 3, title = "Les Poisons de la Couronne", path = "/books/tome3.epub", start_index = 1 },
            },
            book_i = 2,
            chapter_i = 4,
        }
        plugin._series_scan_job = job
        plugin:pauseSeriesScan("plugin destroyed")
        plugin._series_scan_job = nil
        local loaded = plugin:loadSeriesScanJob("les_rois_maudits")
        assert.is_true(loaded.enrich)
        assert.are.equal(3, #loaded.books)
        assert.are.equal(2, loaded.book_i)
        assert.are.equal(4, loaded.chapter_i)
    end)

    it("skips chapters already complete in cache", function()
        local chapter = { title = "I CHÂTEAU-GAILLARD", page = 8, toc_index = 3 }
        assert.is_true(plugin:isSeriesScanChapterComplete(chapter, {
            chapters_fetched = { ["I CHÂTEAU-GAILLARD_8"] = true },
        }))
        assert.is_true(plugin:isSeriesScanChapterComplete(chapter, {
            last_fetch_page = 184,
            chapters_fetched = {},
            timeline = {},
        }))
        assert.is_false(plugin:isSeriesScanChapterComplete(chapter, {
            last_fetch_page = 4,
            chapters_fetched = {},
            timeline = { { chapter = "[Book 1: Le Roi de fer]" } },
        }))
    end)

    it("does not treat prior-book timeline labels as this book's completed chapters", function()
        local chapter = { title = "IV LA CRÉANCE", page = 90 }
        local cache = {
            last_fetch_page = 10,
            chapters_fetched = {},
            timeline = { { chapter = "IV LA CRÉANCE" } },
            _scan_toc_titles = { ["i château-gaillard"] = true },
        }
        assert.is_false(plugin:isSeriesScanChapterComplete(chapter, cache))
    end)

    it("fills missing TOC pages from this book's cached timeline", function()
        local chapters = plugin:buildSeriesScanChapters({
            { title = "I CHÂTEAU-GAILLARD", xpointer = "xp1" },
            { title = "II MONSEIGNEUR ROBERT D'ARTOIS", xpointer = "xp2" },
        })
        plugin:fillSeriesScanChapterPages(chapters, {
            timeline = {
                { chapter = "[Book 1: Le Roi de fer]", page = 3 },
                { chapter = "I CHÂTEAU-GAILLARD", page = 10 },
                { chapter = "II MONSEIGNEUR ROBERT D'ARTOIS", page = 25 },
            },
        })
        assert.are.equal(10, chapters[1].page)
        assert.are.equal(25, chapters[2].page)
    end)

    it("does not skip later tome 2 chapters when background TOC pages are smaller than last_fetch_page", function()
        local chapters = plugin:buildSeriesScanChapters({
            { title = "VI LA CHASSE AUX CARDINAUX", page = 16 },
            { title = "VII UN QUITUS EN ÉCHANGE D’UN PONTIFE", page = 17 },
            { title = "VIII LA LETTRE DU DÉSESPOIR", page = 18 },
        })
        local cache = {
            last_fetch_page = 184,
            chapters_fetched = {},
            timeline = {
                { chapter = "VI LA CHASSE AUX CARDINAUX", page = 173 },
                { chapter = "VII UN QUITUS EN ÉCHANGE D’UN PONTIFE", page = 197 },
                { chapter = "VIII LA LETTRE DU DÉSESPOIR", page = 210 },
            },
        }
        plugin:fillSeriesScanChapterPages(chapters, cache)
        assert.are.equal(197, chapters[2].page)
        assert.is_true(plugin:isSeriesScanChapterComplete(chapters[1], cache))
        assert.is_false(plugin:isSeriesScanChapterComplete(chapters[2], cache))
        local start_index = plugin:defaultSeriesScanStart({ index = 2 }, chapters, cache, {})
        assert.are.equal("VII UN QUITUS EN ÉCHANGE D’UN PONTIFE", chapters[start_index].title)
    end)

    it("infers GEDCOM coverage from the imported snapshot path", function()
        local n = plugin:gedcomCoverageForBook({
            imported_gedcom = "/Users/juansero29/Projects/gedcom_character_map_graphs/public/ged/les-rois-maudits/le-roi-de-fer/up-to-chapter-8.ged",
        }, 1)
        assert.are.equal(8, n)
        assert.is_nil(plugin:gedcomCoverageForBook({
            imported_gedcom = "/ged/le-roi-de-fer/up-to-chapter-8.ged",
        }, 2))
    end)

    it("forgets an old import once the book is analysed on this device", function()
        local graph = { gedcom_coverage = { book_index = 4, through_chapter = 10 }, chapter_narratives = { { book_index = 3, chapter_index = 1 } } }
        assert.are.equal(10, plugin:gedcomCoverageForBook(graph, 4))
        table.insert(graph.chapter_narratives, { book_index = 4, chapter_index = 1 })
        assert.is_nil(plugin:gedcomCoverageForBook(graph, 4))
        local chapters = plugin:buildSeriesScanChapters(toc)
        assert.are.equal(1, plugin:defaultSeriesScanStart({ index = 4 }, chapters, { chapters_fetched = {} }, graph))
    end)

    it("keeps the currently open book data while merging another book's cache", function()
        local other = {
            characters = { { name = "Philippe IV" } },
            locations = {},
            terms = {},
            timeline = {},
            chapters_fetched = {},
        }
        plugin.mergeSequentialChapterDelta = function(self_plugin)
            table.insert(self_plugin.characters, { name = "Jacques de Molay" })
        end
        plugin:withSeriesScanBookState(
            { path = "/books/tome1.epub", index = 1 },
            other,
            { ui = { document = { file = "/books/tome1.epub" } } },
            function()
                plugin:mergeSequentialChapterDelta({}, { title = "IX LES TIRE-LAINE" }, 11, true)
            end
        )
        assert.are.equal("Current Reader", plugin.characters[1].name)
        assert.are.equal(1, #plugin.characters)
        assert.are.equal("Jacques de Molay", other.characters[2].name)
        assert.are.equal("/books/tome4.epub", plugin.ui.document.file)
    end)

    it("feeds scanned characters into the series graph without dropping GEDCOM ids", function()
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("les_rois_maudits", "Les Rois maudits")
        store:upsertCharacter(graph, { name = "Philippe IV le Bel", gedcom_id = "I0001" }, { book_index = 1 })
        local person = store:findPersonForCharacter(graph, { name = "Philippe IV le Bel" })
        person.gedcom_id = "I0001"
        store:save("les_rois_maudits", graph)

        plugin.loadOrCreateSeriesGraph = function()
            return store:load("les_rois_maudits"), { slug = "les_rois_maudits", book_index = 4 }, store
        end
        plugin:feedSeriesGraphFromScan(
            { index = 1, path = "/books/tome1.epub" },
            { characters = { { name = "Philippe IV le Bel", description = "Roi de fer" } } }
        )
        local saved = store:load("les_rois_maudits")
        local fed = store:findPersonForCharacter(saved, { name = "Philippe IV le Bel" })
        assert.are.equal("I0001", fed.gedcom_id)
        assert.are.equal("Roi de fer", fed.description)
    end)

    it("can merge chapter relations after feeding scanned people", function()
        local GraphUI = require("xray_graph_ui")
        local store = SeriesGraph:new()
        plugin.getSeriesGraphStore = function() return store end
        plugin.loadOrCreateSeriesGraph = function()
            local graph = store:load("les_rois_maudits") or store:emptyGraph("les_rois_maudits", "Les Rois maudits")
            return graph, { slug = "les_rois_maudits", series_name = "Les Rois maudits", book_index = 4, chapter_index = 1 }, store
        end
        plugin.mergeChapterDeltaRelations = GraphUI.mergeChapterDeltaRelations
        plugin.characters = {
            { name = "Louis X de France", gender = "Male" },
            { name = "Clémence de Hongrie", gender = "Female" },
        }
        plugin:mergeChapterDeltaRelations({
            relations = {
                { kind = "FAM", type = "spouse", from = "Clémence de Hongrie", to = "Louis X de France" },
                { kind = "FAM", type = "spouse", from = "Unknown Queen", to = "Louis X de France" },
            },
        }, {
            book_index = 2,
            chapter_index = 5,
            characters = plugin.characters,
        })
        local saved = store:load("les_rois_maudits")
        local clemence = store:findPersonByName(saved, "Clémence de Hongrie")
        local hidden = store:listRelations(saved, clemence.id, { book_index = 2, chapter_index = 4 })
        local visible = store:listRelations(saved, clemence.id, { book_index = 2, chapter_index = 5 })
        assert.are.equal(0, #hidden)
        assert.are.equal(1, #visible)
        assert.is_nil(store:findPersonByName(saved, "Unknown Queen"))
        -- The reader is in volume 4, but these people come from volume 2
        assert.are.equal(2, clemence.visible_from.book_index)
    end)

    it("persists and reloads a paused scan job", function()
        local job = {
            slug = "les_rois_maudits",
            paused = true,
            books = { { index = 1, path = "/books/tome1.epub", start_index = 10 } },
            book_i = 1,
            chapter_i = 10,
        }
        assert.is_true(plugin:saveSeriesScanJob(job))
        local loaded = plugin:loadSeriesScanJob("les_rois_maudits")
        assert.is_not_nil(loaded)
        assert.is_not_nil(loaded.books)
        assert.are.equal(1, loaded.books[1].index)
        assert.are.equal(10, loaded.chapter_i)
        assert.is_true(loaded.paused)
    end)

    it("keeps the relationship catch-up flag on a paused scan job", function()
        local job = {
            slug = "les_rois_maudits",
            paused = true,
            then_analyze = true,
            books = { { index = 1, path = "/books/tome1.epub", start_index = 1 } },
            book_i = 1,
            chapter_i = 1,
        }
        assert.is_true(plugin:saveSeriesScanJob(job))
        local loaded = plugin:loadSeriesScanJob("les_rois_maudits")
        assert.is_true(loaded.then_analyze)
    end)

    it("starts relationship catch-up by itself when the finished scan asked for it", function()
        local started = 0
        local offered = 0
        plugin.startGraphAnalyze = function()
            started = started + 1
            return true
        end
        plugin.offerSeriesScanAnalyze = function()
            offered = offered + 1
        end
        plugin:_seriesScanDone({
            slug = "les_rois_maudits",
            then_analyze = true,
            books = { { index = 1, path = "/books/tome1.epub" } },
            book_i = 2,
        }, true)
        assert.are.equal(1, started)
        assert.are.equal(0, offered)
    end)

    it("turns relationship catch-up on by default for an enriching scan", function()
        plugin.ai_helper = { hasApiKey = function() return true end }
        plugin._seriesScanProcess = function() end
        assert.is_true(plugin:startSeriesScan({
            slug = "les_rois_maudits",
            enrich = true,
            books = { { index = 1, path = "/books/tome1.epub", start_index = 1 } },
        }))
        assert.is_true(plugin._series_scan_job.then_analyze)
        plugin._series_scan_job.running = false
        plugin._series_scan_job = nil
    end)

    it("stops the open book at the chapter currently being read", function()
        plugin.ui = { document = { file = "/books/tome4.epub" } }
        plugin.ai_helper = { settings = { spoiler_setting = "spoiler_free" } }
        plugin.getCurrentDocPage = function() return 15 end
        plugin.getCurrentChapterIndex = function() return 3 end
        local chapters = {
            { title = "PROLOGUE", toc_index = 1, scan_index = 1 },
            { title = "PREMIÈRE PARTIE", toc_index = 2, scan_index = 2 },
            { title = "I LA REINE BLANCHE", toc_index = 3, scan_index = 3 },
            { title = "II PLUS TARD", toc_index = 4, scan_index = 4 },
        }
        assert.are.equal(3, plugin:seriesScanHorizonIndex({ path = "/books/tome4.epub" }, chapters))
        assert.is_nil(plugin:seriesScanHorizonIndex({ path = "/books/tome1.epub" }, chapters))
        local job = {
            chapter_i = 4,
            enrich = true,
            books = {{
                path = "/books/tome4.epub",
                start_index = 1,
                end_index = 3,
                cache = { chapters_enriched = {} },
                chapters = chapters,
            }},
            book_i = 1,
        }
        assert.is_nil(plugin:_seriesScanNextChapter(job))
    end)

    it("marks the open book cache as enriched so a later save keeps the scan", function()
        local RichFields = require("xray_rich_fields")
        plugin.book_data = {
            characters = { { name = "Current Reader" } },
            chapters_fetched = {},
        }
        plugin.chapters_enriched = nil
        local cache = plugin:loadSeriesScanCache("/books/tome4.epub")
        assert.are.equal(plugin.book_data, cache)
        local chapter = { title = "PROLOGUE", page = 4, toc_index = 1 }
        RichFields.markChapterEnriched(cache, chapter, 1)
        plugin:rememberSeriesScanEnrichment({ path = "/books/tome4.epub" }, cache)
        local key = RichFields.chapterKey(chapter, 1)
        assert.is_true(plugin.book_data.chapters_enriched[key])
        assert.are.equal(2, plugin.book_data.enrichment_version)
        assert.is_true(plugin.chapters_enriched[key])
    end)

    it("keeps the scan review short enough for the start buttons", function()
        local prepared = {
            { index = 1, title = "Le Roi de fer", start_index = 1, chapters = { { title = "PROLOGUE" } } },
            { index = 2, title = "La Reine Étranglée", start_index = 1, chapters = { { title = "PROLOGUE" } } },
            { index = 3, title = "Les Poisons De La Couronne", start_index = 1, chapters = { { title = "PROLOGUE" } } },
            { index = 4, title = "La Loi Des Mâles", start_index = 1, chapters = { { title = "PROLOGUE" } } },
        }
        local title = plugin:seriesScanReviewTitle(prepared, true, true)
        local lines = 1
        for _ in title:gmatch("\n") do lines = lines + 1 end
        assert.is_true(lines <= 8)
        assert.is_truthy(title:find("missing relationships", 1, true) or title:find("relations", 1, true))
        assert.is_nil(title:find("Already cached chapters will be re-read", 1, true))
    end)

    it("still offers relationship catch-up when the scan did not ask to chain it", function()
        local started = 0
        local offered = 0
        plugin.startGraphAnalyze = function()
            started = started + 1
            return true
        end
        plugin.offerSeriesScanAnalyze = function()
            offered = offered + 1
        end
        plugin:_seriesScanDone({
            slug = "les_rois_maudits",
            books = { { index = 1, path = "/books/tome1.epub" } },
            book_i = 2,
        }, true)
        assert.are.equal(0, started)
        assert.are.equal(1, offered)
    end)

    it("keeps every selected book when a multi-book scan is paused and resumed", function()
        local job = {
            slug = "les_rois_maudits",
            paused = true,
            books = {
                { index = 1, title = "Le Roi de fer", path = "/books/tome1.epub", start_index = 10 },
                { index = 2, title = "La Reine étranglée", path = "/books/tome2.epub", start_index = 17 },
                { index = 3, title = "Les Poisons de la Couronne", path = "/books/tome3.epub", start_index = 1 },
            },
            book_i = 1,
            chapter_i = 27,
        }
        plugin._series_scan_job = job
        plugin:pauseSeriesScan("plugin destroyed")
        plugin._series_scan_job = nil
        local loaded = plugin:loadSeriesScanJob("les_rois_maudits")
        assert.are.equal(3, #loaded.books)
        assert.are.equal(2, loaded.books[2].index)
        assert.are.equal(3, loaded.books[3].index)
        plugin.getCurrentSeriesInfo = function()
            return { slug = "les_rois_maudits", name = "Les Rois maudits", index = 4 }
        end
        plugin.ai_helper = { hasApiKey = function() return true end }
        local started
        plugin.startSeriesScan = function(_, resumed)
            started = resumed
            return true
        end
        plugin._series_scan_job = nil
        assert.is_true(plugin:resumeSeriesScan())
        assert.are.equal(3, #started.books)
        assert.are.equal("/books/tome2.epub", started.books[2].path)
    end)

    it("does not mark the series scan finished while later selected books remain", function()
        local job = {
            slug = "les_rois_maudits",
            books = {
                { index = 1, path = "/books/tome1.epub" },
                { index = 2, path = "/books/tome2.epub" },
            },
            book_i = 2,
            chapter_i = 1,
        }
        plugin:_seriesScanDone(job, true)
        local saved = plugin:loadSeriesScanJob("les_rois_maudits")
        assert.is_not_nil(saved)
        assert.are.equal(2, saved.books[2].index)
        assert.is_true(saved.paused)
        plugin:_seriesScanFinishBook({
            books = job.books,
            book_i = 1,
            chapter_i = 31,
        })
        assert.are.equal(2, job.book_i)
    end)

    it("extracts background chapter text from XPointers without calling getPageText", function()
        local called_page_text = false
        local document = {
            getPageText = function()
                called_page_text = true
                error("getPageText should not run for a background book")
            end,
            getTextFromXPointers = function(_, start_xp, end_xp)
                return "IX LES TIRE-LAINE texte du chapitre assez long pour le scan " .. tostring(start_xp) .. tostring(end_xp)
            end,
            getEndXPointer = function() return "xp-end" end,
        }
        local text = plugin:extractSeriesScanChapterText(
            { owned = true, document = document, ui = { document = document } },
            { title = "IX LES TIRE-LAINE", xpointer = "xp11", page = 70, end_page = 80 },
            { xpointer = "xp12" }
        )
        assert.is_false(called_page_text)
        assert.truthy(text:find("texte du chapitre", 1, true))
    end)

    it("opens the current book without creating a second document", function()
        plugin.ui.document.file = "/books/tome4.epub"
        local handle = plugin:openSeriesScanDocument("/books/tome4.epub")
        assert.is_false(handle.owned)
        assert.are.equal(plugin.ui.document, handle.document)
    end)

    it("shows a multi-select book list from the series scan action", function()
        plugin.listSeriesScanBooks = function()
            return {
                { index = 1, title = "Le Roi de fer", path = "/books/tome1.epub" },
                { index = 2, title = "La Reine étranglée", path = "/books/tome2.epub" },
            }, { slug = "les_rois_maudits", name = "Les Rois maudits" }
        end
        plugin.getCurrentSeriesInfo = function()
            return { slug = "les_rois_maudits", name = "Les Rois maudits", index = 4 }
        end
        plugin:showSeriesScanDialog()
        local last = _G.ui_tracker.last_shown
        assert.are.equal("Menu", last.type)
        assert.truthy(last.args.item_table[1].text:find("Le Roi de fer", 1, true))
        assert.truthy(last.args.item_table[2].text:find("La Reine", 1, true))
    end)

    it("keeps chapter progress toasts on screen long enough to read", function()
        assert.is_true(Scan.CHAPTER_TOAST_TIMEOUT >= 8)
        assert.is_true(Scan.SCAN_MESSAGE_TIMEOUT >= 8)
    end)

    it("shows a paused-scan button dialog with resume, close, and the real menu path", function()
        plugin.getCurrentSeriesInfo = function()
            return { slug = "les_rois_maudits", name = "Les Rois maudits", index = 4 }
        end
        plugin:saveSeriesScanJob({
            slug = "les_rois_maudits",
            paused = true,
            books = { { index = 1, path = "/books/tome1.epub", start_index = 10 } },
            book_i = 1,
            chapter_i = 10,
        })
        local resumed = false
        plugin.resumeSeriesScan = function()
            resumed = true
            return true
        end
        plugin:onSeriesScanReaderReady()
        local last = _G.ui_tracker.last_shown
        assert.are.equal("ButtonDialog", last.type)
        local title = last.title or (last.args and last.args.title) or ""
        assert.truthy(title:find("X-Ray", 1, true))
        assert.truthy(title:find("Series", 1, true))
        assert.truthy(title:find("Series scan paused", 1, true))
        assert.truthy(title:find("X-Ray - Series scan paused", 1, true))
        assert.truthy(title:find("Resume", 1, true))
        assert.is_nil(title:find("Content & Fetch Settings", 1, true))
        assert.is_nil(title:find("Series Context", 1, true))
        local buttons = last.buttons or last.args.buttons
        assert.are.equal("Resume scan", buttons[1][1].text)
        assert.are.equal("Close", buttons[1][2].text)
        buttons[1][1].callback()
        assert.is_true(resumed)
    end)

    it("rebuilds the series graph from previous-book caches without importing unread current-book people", function()
        local GraphUI = require("xray_graph_ui")
        local store = SeriesGraph:new()
        plugin.getSeriesGraphStore = function() return store end
        plugin.loadOrCreateSeriesGraph = function()
            local graph = store:load("les_rois_maudits") or store:emptyGraph("les_rois_maudits", "Les Rois maudits")
            return graph, {
                slug = "les_rois_maudits",
                series_name = "Les Rois maudits",
                book_index = 4,
                chapter_index = 3,
                page = 12,
                full_book = false,
            }, store
        end
        plugin.seriesBookCaches = GraphUI.seriesBookCaches
        plugin.cacheSliceForSeriesGraph = GraphUI.cacheSliceForSeriesGraph
        for name, fn in pairs(GraphUI) do
            if plugin[name] == nil then plugin[name] = fn end
        end
        plugin.rebuildSeriesGraphFromCaches = GraphUI.rebuildSeriesGraphFromCaches
        plugin.listSeriesScanBooks = function()
            return {
                { index = 1, path = "/books/tome1.epub" },
                { index = 4, path = "/books/tome4.epub" },
            }
        end
        plugin.cache_manager = {
            loadCache = function(_, path)
                if path == "/books/tome1.epub" then
                    return {
                        characters = {
                            { name = "Philippe IV le Bel", visible_from = { chapter_index = 1 }, description = "Roi de fer." },
                            { name = "Guillaume de Nogaret", visible_from = { chapter_index = 3 }, description = "Légiste." },
                        },
                        chapter_narratives = {
                            ["1"] = { chapter_index = 1, chapter_title = "PROLOGUE", summary = "La malédiction." },
                        },
                        chapter_relations = {
                            ["1:1"] = {
                                { kind = "ASSO", from = "Guillaume de Nogaret", to = "Philippe IV le Bel", rela = "Conseiller" },
                            },
                        },
                        timeline = {},
                    }
                end
                return {
                    characters = {
                        { name = "Clémence de Hongrie", visible_from = { chapter_index = 1, page_hint = 4 }, description = "Veuve." },
                        { name = "Future Heir", visible_from = { chapter_index = 20, page_hint = 300 }, description = "Trop tôt." },
                    },
                    chapter_narratives = {
                        ["3"] = { chapter_index = 3, chapter_title = "I LA REINE BLANCHE", summary = "Début." },
                        ["20"] = { chapter_index = 20, chapter_title = "PLUS TARD", summary = "Spoiler." },
                    },
                    timeline = {},
                }
            end,
        }
        local graph = plugin:rebuildSeriesGraphFromCaches()
        assert.is_not_nil(store:findPersonByName(graph, "Philippe IV le Bel"))
        assert.is_not_nil(store:findPersonByName(graph, "Guillaume de Nogaret"))
        assert.is_not_nil(store:findPersonByName(graph, "Clémence de Hongrie"))
        assert.is_nil(store:findPersonByName(graph, "Future Heir"))
        assert.is_not_nil(graph.chapter_narratives["1:1"])
        assert.is_not_nil(graph.chapter_narratives["4:3"])
        assert.is_nil(graph.chapter_narratives["4:20"])
        local philippe = store:findPersonByName(graph, "Philippe IV le Bel")
        local rels = store:listRelations(graph, philippe.id, { book_index = 1, chapter_index = 1, full_book = true })
        assert.is_true(#rels >= 1)
    end)
end)
