-- xray_data_spec.lua
require("spec/spec_helper")

describe("xray_data", function()
    local xray_data

    setup(function()
        xray_data = require("xray_data")
    end)

    describe("normalizeChapterName", function()
        it("should handle digits", function()
            assert.are.equal("1", xray_data:normalizeChapterName("Chapter 1"))
            assert.are.equal("12", xray_data:normalizeChapterName("Ch. 12"))
        end)

        it("should handle written numbers", function()
            assert.are.equal("1", xray_data:normalizeChapterName("Chapter One"))
            assert.are.equal("20", xray_data:normalizeChapterName("Twenty"))
        end)

        it("should handle Roman numerals", function()
            assert.are.equal("4", xray_data:normalizeChapterName("IV"))
            assert.are.equal("9", xray_data:normalizeChapterName("Chapter IX"))
        end)

        it("should strip prefixes", function()
            assert.are.equal("intro", xray_data:normalizeChapterName("Chapter Intro"))
            assert.are.equal("prologue", xray_data:normalizeChapterName("Book Prologue"))
        end)
    end)

    describe("isNonNarrativeChapter", function()
        it("should identify non-narrative chapters", function()
            assert.is_true(xray_data:isNonNarrativeChapter("Table of Contents"))
            assert.is_true(xray_data:isNonNarrativeChapter("About the Author"))
            assert.is_true(xray_data:isNonNarrativeChapter("Cover"))
        end)

        it("should identify narrative chapters", function()
            assert.is_false(xray_data:isNonNarrativeChapter("Chapter 1"))
            assert.is_false(xray_data:isNonNarrativeChapter("The Journey Begins"))
        end)
    end)

    describe("isMoreCompleteName", function()
        it("should return true if new name contains old name", function()
            assert.is_true(xray_data:isMoreCompleteName("John Watson", "Watson"))
            assert.is_true(xray_data:isMoreCompleteName("Dr. John Watson", "John Watson"))
        end)

        it("should return false if names are unrelated", function()
            assert.is_false(xray_data:isMoreCompleteName("Sherlock", "Watson"))
        end)

        it("should return false for possessive, relational, or partial-word matches", function()
            assert.is_false(xray_data:isMoreCompleteName("Nicks Dad", "Nick"))
            assert.is_false(xray_data:isMoreCompleteName("Nick's Dad", "Nick"))
            assert.is_false(xray_data:isMoreCompleteName("Nick’s Dad", "Nick"))
            assert.is_false(xray_data:isMoreCompleteName("Nicholas", "Nick"))
            assert.is_true(xray_data:isMoreCompleteName("Nick Carraway", "Nick"))
        end)
    end)

    describe("deduplicateByName", function()
        it("should merge aliases and promote names", function()
            local list = {
                { name = "John Watson", aliases = {"Watson"} },
                { name = "Watson", aliases = {"Doctor"} }
            }
            local result = xray_data:deduplicateByName(list, "name")
            assert.are.equal(1, #result)
            assert.are.equal("John Watson", result[1].name)
            local aliases = {}
            for _, a in ipairs(result[1].aliases) do aliases[a:lower()] = true end
            assert.is_true(aliases["doctor"])
            assert.is_true(aliases["watson"])
        end)

        it("should keep distinct characters like Nick and Nicks Dad separate", function()
            local list = {
                { name = "Nick", aliases = {} },
                { name = "Nicks Dad", aliases = {} }
            }
            local result = xray_data:deduplicateByName(list, "name")
            assert.are.equal(2, #result)
            assert.are.equal("Nick", result[1].name)
            assert.are.equal("Nicks Dad", result[2].name)
        end)
    end)

    describe("mention layout tag on merge", function()
        it("deduplicateByName drops the tag when the layouts differ, keeps it when equal", function()
            local list = {
                { name = "John Watson", aliases = { "Watson" }, mentions = { { page = 1 } }, mention_layout = "A:100" },
                { name = "Watson", mentions = { { page = 2 } }, mention_layout = "B:150" },
            }
            local result = xray_data:deduplicateByName(list, "name")
            assert.are.equal(1, #result)
            assert.are.equal(2, #result[1].mentions)
            assert.is_nil(result[1].mention_layout)

            local same = xray_data:deduplicateByName({
                { name = "John Watson", aliases = { "Watson" }, mentions = { { page = 1 } }, mention_layout = "A:100" },
                { name = "Watson", mentions = { { page = 2 } }, mention_layout = "A:100" },
            }, "name")
            assert.are.equal("A:100", same[1].mention_layout)
        end)

        it("mergeEntryItems drops the tag only when the incoming mentions came from another layout", function()
            local a = { name = "Arthur", mentions = { { page = 1 } }, mention_layout = "A:100" }
            local b = { name = "Artie", mentions = { { page = 2 } }, mention_layout = "B:150" }
            xray_data:mergeEntryItems({ a, b }, a, b)
            assert.are.equal(2, #a.mentions)
            assert.is_nil(a.mention_layout)

            local c = { name = "Carl", mentions = { { page = 1 } }, mention_layout = "A:100" }
            local d = { name = "Karl", mentions = {}, mention_layout = "B:150" }
            xray_data:mergeEntryItems({ c, d }, c, d)
            assert.are.equal("A:100", c.mention_layout)
        end)
    end)

    describe("assignTimelinePages", function()
        it("should match by exact name", function()
            local timeline = { { chapter = "Chapter 1" } }
            local toc = { { title = "Chapter 1", page = 5 } }
            xray_data:assignTimelinePages(timeline, toc)
            assert.are.equal(5, timeline[1].page)
        end)

        it("should match by leading number", function()
            local timeline = { { chapter = "1" } }
            local toc = { { title = "Chapter 1: The Start", page = 10 } }
            xray_data:assignTimelinePages(timeline, toc)
            assert.are.equal(10, timeline[1].page)
        end)

        it("should match multiple chapters with same number to sequential TOC entries", function()
            local timeline = { 
                { chapter = "1.1" },
                { chapter = "1.2" }
            }
            local toc = { 
                { title = "Chapter 1 Part 1", page = 10 },
                { title = "Chapter 1 Part 2", page = 20 }
            }
            xray_data:assignTimelinePages(timeline, toc)
            assert.are.equal(10, timeline[1].page)
            assert.are.equal(20, timeline[2].page)
        end)

        it("keeps positions of events the sequential scan already placed (issue #188)", function()
            local toc = {}
            for i = 1, 20 do toc[i] = { title = "Chapter " .. i, page = i * 10, toc_index = i } end
            local timeline = {
                { chapter = "Chapter 4 (1/3)", page = 40, end_page = 43, chapter_index = 4 },
                { chapter = "Chapter 4 (2/3)", page = 44, end_page = 47, chapter_index = 4 },
                { chapter = "Chapter 4 (3/3)", page = 48, end_page = 49, chapter_index = 4 },
                { chapter = "Chapter 15", page = 150, end_page = 150, chapter_index = 15 },
            }
            for _ = 1, 3 do
                xray_data:assignTimelinePages(timeline, toc, false)
                xray_data:sortTimelineByTOC(timeline)
            end
            assert.are.same({ 40, 44, 48, 150 }, { timeline[1].page, timeline[2].page, timeline[3].page, timeline[4].page })
            assert.are.same({ 4, 4, 4, 15 }, { timeline[1].chapter_index, timeline[2].chapter_index, timeline[3].chapter_index, timeline[4].chapter_index })
        end)

        it("does not match a short number inside a longer one by substring", function()
            local timeline = { { chapter = "1" } }
            local toc = { { title = "Chapter 15", page = 150 } }
            xray_data:assignTimelinePages(timeline, toc, false)
            assert.is_nil(timeline[1].page)
        end)

        it("strips a (n/m) segment suffix when matching unplaced events", function()
            local timeline = { { chapter = "Chapter 4 (2/3)" } }
            local toc = { { title = "Chapter 4", page = 40 } }
            xray_data:assignTimelinePages(timeline, toc, false)
            assert.are.equal(40, timeline[1].page)
        end)
    end)

    describe("filterOrphanTimelineEvents", function()
        it("should drop events without page numbers when TOC exists", function()
            local timeline = {
                { chapter = "Chapter 1", page = 10 },
                { chapter = "CHAPTER EIGHTEND" },
                { chapter = "Chapter 2", page = 25 },
            }
            local toc = { { title = "Chapter 1", page = 10 }, { title = "Chapter 2", page = 25 } }
            local filtered = xray_data:filterOrphanTimelineEvents(timeline, toc)
            assert.are.equal(2, #filtered)
            assert.are.equal("Chapter 1", filtered[1].chapter)
            assert.are.equal("Chapter 2", filtered[2].chapter)
        end)

        it("should preserve series_prior events even if page is negative or missing", function()
            local timeline = {
                { chapter = "[Book 1]", page = -999, source = "series_prior" },
                { chapter = "Chapter 1", page = 10 },
                { chapter = "CHAPTER HALLUCINATED" },
            }
            local toc = { { title = "Chapter 1", page = 10 } }
            local filtered = xray_data:filterOrphanTimelineEvents(timeline, toc)
            assert.are.equal(2, #filtered)
            assert.are.equal("[Book 1]", filtered[1].chapter)
            assert.are.equal("Chapter 1", filtered[2].chapter)
        end)

        it("should preserve all events if book has no TOC", function()
            local timeline = {
                { chapter = "Part 1" },
                { chapter = "Part 2" },
            }
            local filtered = xray_data:filterOrphanTimelineEvents(timeline, {})
            assert.are.equal(2, #filtered)
        end)
    end)

    describe("sortDataByFrequency", function()
        it("counts declined Polish name forms when the output language is Polish", function()
            local plugin = setmetatable({ ai_helper = { getEffectiveOutputLanguage = function() return "pl" end } },
                { __index = xray_data })
            local list = {
                { name = "Bartek", role = "Postać drugoplanowa" },
                { name = "Kasia", role = "Postać drugoplanowa" },
            }
            -- "Kasia" appears once in the nominative but four more times declined;
            -- "martwy" must not count for a stem like "mart" and similar.
            local text = "Bartek i Kasia. Bartek widzi Kasię. Bez Kasi. Z Kasią. Bartek woła: Kasiu!"
            plugin:sortDataByFrequency(list, text, "name")
            assert.are.equal("Kasia", list[1].name)
        end)

        it("does not apply Polish inflection to other languages", function()
            local plugin = setmetatable({ ai_helper = { getEffectiveOutputLanguage = function() return "en" end } },
                { __index = xray_data })
            local list = {
                { name = "Bartek", role = "Supporting" },
                { name = "Kasia", role = "Supporting" },
            }
            plugin:sortDataByFrequency(list, "Bartek i Kasia. Bartek widzi Kasię. Bez Kasi. Z Kasią. Bartek woła: Kasiu!", "name")
            assert.are.equal("Bartek", list[1].name)
        end)

        it("scores Polish role labels", function()
            local list = {
                { name = "Epizod", role = "Postać epizodyczna" },
                { name = "Bohater", role = "Główny bohater" },
                { name = "Druga", role = "Postać drugoplanowa" },
            }
            xray_data:sortDataByFrequency(list, "", "name")
            assert.are.equal("Bohater", list[1].name)
            assert.are.equal("Druga", list[2].name)
            assert.are.equal("Epizod", list[3].name)
        end)

        it("matches Polish role stems only at a word start", function()
            local list = {
                { name = "Friend", role = "Supporting friend" },
                { name = "Sherlock", role = "Celebrated detective" },
            }
            xray_data:sortDataByFrequency(list, "", "name")
            -- "brat" inside "celebrated" must not turn the detective into a side character
            assert.are.equal("Sherlock", list[1].name)
        end)

        it("should rank protagonists higher", function()
            local list = {
                { name = "Sidekick", role = "Supporting" },
                { name = "Hero", role = "Protagonist" }
            }
            xray_data:sortDataByFrequency(list, "Hero Hero Sidekick", "name")
            assert.are.equal("Hero", list[1].name)
        end)

        it("should rank investigator and partner roles high", function()
            local list = {
                { name = "Witness", role = "Minor" },
                { name = "Cormoran Strike", role = "Private Investigator" },
                { name = "Robin Ellacott", role = "Investigative Partner" },
            }
            xray_data:sortDataByFrequency(list, "Strike Strike Robin Ellacott Witness", "name")
            assert.are.equal("Cormoran Strike", list[1].name)
            assert.are.equal("Robin Ellacott", list[2].name)
            assert.are.equal(1, list[1].sort_order)
            assert.are.equal(2, list[2].sort_order)
        end)

        it("should rank recurring series characters with occurrences above minor characters and clear source=series_prior", function()
            local list = {
                { name = "Minor Character", role = "Supporting", sort_order = 1 },
                { name = "Cormoran Strike", role = "Private Investigator", source = "series_prior", source_book = 1, sort_order = 11001 },
                { name = "Old Prior Guy", role = "Victim", source = "series_prior", source_book = 1, sort_order = 11002 },
            }
            local text = "Strike was walking down the street. Cormoran Strike talked to the Minor Character."
            xray_data:sortDataByFrequency(list, text, "name")

            -- Cormoran Strike appears in text, so is promoted to active series character and sorted to top
            assert.are.equal("Cormoran Strike", list[1].name)
            assert.are.equal(1, list[1].sort_order)
            assert.is_nil(list[1].source)
            assert.is_true(list[1].is_series)

            -- Minor Character is active in current book
            assert.are.equal("Minor Character", list[2].name)
            assert.are.equal(2, list[2].sort_order)

            -- Old Prior Guy has 0 mentions in current text, so stays in 10000+ range
            assert.are.equal("Old Prior Guy", list[3].name)
            assert.are.equal("series_prior", list[3].source)
            assert.is_true(list[3].sort_order >= 10000)
        end)
    end)

    describe("rankUnsortedEntries", function()
        it("slots a late main character above the existing cast by role", function()
            local list = {
                { name = "A", role = "Supporting", sort_order = 1 },
                { name = "B", role = "Minor", sort_order = 2 },
                { name = "Late Hero", role = "Protagonist" },
                { name = "Extra", role = "Background extra" },
            }
            xray_data:rankUnsortedEntries(list)
            local by = {}
            for _, e in ipairs(list) do by[e.name] = e.sort_order end
            assert.are.equal(1, by["Late Hero"])
            assert.are.equal(2, by["A"])
            assert.are.equal(3, by["B"])
            assert.are.equal(4, by["Extra"])
        end)

        it("gives every unranked entry a distinct rank and leaves prior-book ranks alone", function()
            local list = {
                { name = "Old Loc", sort_order = 1 },
                { name = "New Loc 1" },
                { name = "New Loc 2" },
                { name = "Prior", source = "series_prior", sort_order = 11001 },
            }
            xray_data:rankUnsortedEntries(list)
            assert.are.equal(1, list[1].sort_order)
            assert.are.equal(2, list[2].sort_order)
            assert.are.equal(3, list[3].sort_order)
            assert.are.equal(11001, list[4].sort_order)
        end)
    end)

    describe("isExternalEntry and deduplicateByName external preservation", function()
        it("identifies external entries while excluding ai and series_prior", function()
            assert.is_true(xray_data:isExternalEntry({ name = "Paul", source = "external" }))
            assert.is_true(xray_data:isExternalEntry({ name = "Paul", source = "bookorbit" }))
            assert.is_false(xray_data:isExternalEntry({ name = "Paul", source = "ai" }))
            assert.is_false(xray_data:isExternalEntry({ name = "Paul", source = "series_prior" }))
            assert.is_false(xray_data:isExternalEntry({ name = "Paul" }))
        end)

        it("preserves external entry fields when an AI-generated duplicate is deduplicated", function()
            local ext = {
                name = "Paul",
                aliases = { "Paul Atreides" },
                role = "Imported Role",
                description = "Imported bio",
                source = "external",
                states = { { chapter_index = 1, description = "Imported state 1" } },
            }
            local ai_dup = {
                name = "Paul Atreides",
                role = "AI Role",
                description = "AI bio",
                states = { { chapter_index = 2, description = "AI state 2" } },
            }
            local result = xray_data:deduplicateByName({ ext, ai_dup }, "name")
            assert.are.equal(1, #result)
            assert.are.equal("Paul", result[1].name)
            assert.are.equal("Imported Role", result[1].role)
            assert.are.equal("Imported bio", result[1].description)
            assert.are.equal(1, #result[1].states)
        end)
    end)
end)

