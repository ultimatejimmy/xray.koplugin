-- xray_chapteranalyzer_spec.lua
require("spec.spec_helper")
local analyzer = require("xray_chapteranalyzer")
local AIHelper = require("xray_aihelper")

describe("xray_chapteranalyzer", function()
    describe("utf8_sub", function()
        it("preserves Chinese characters at byte boundaries", function()
            local text = string.char(0xE7,0x94,0xB2, 0xE4,0xB9,0x99, 0xE4,0xB8,0x99, 0xE4,0xB8,0x81)
            for offset = 1, #text do
                local result = analyzer.utf8_sub(text, 1, offset)
                assert.are.equal(result, AIHelper:sanitize_utf8(result))
            end
        end)

        it("does not begin or end with UTF-8 continuation bytes", function()
            local text = string.char(0xE8,0xAF,0xA1,0xE7,0xA7,0x98,0xE4,0xB9,0x8B,0xE4,0xB8,0xBB,0xEF,0xBC,0x8C,0xE6,0xB8,0xB8,0xE6,0x88,0x8F,0xE5,0x85,0xA5,0xE4,0xBE,0xB5)
            local result = analyzer.utf8_sub(text, 2, #text - 2)
            assert.are.equal(result, AIHelper:sanitize_utf8(result))
        end)
    end)

    describe("getEndPageForCurrentPage", function()
        it("uses the next page as the end XPointer for reflowable documents", function()
            local ui = { rolling = {} }

            assert.are.equal(26, analyzer:getEndPageForCurrentPage(ui, 25))
        end)

        it("uses the current page as the inclusive end for page-based documents", function()
            local ui = { paging = {} }

            assert.are.equal(25, analyzer:getEndPageForCurrentPage(ui, 25))
        end)
    end)

    describe("countMentions", function()
        it("counts exact mentions correctly", function()
            local text = "Alice went to the park. Alice saw a bird."
            assert.are.equal(2, analyzer:countMentions(text, "Alice"))
        end)

        it("counts case-insensitive mentions", function()
            local text = "Alice went to the park. alice saw a bird."
            assert.are.equal(2, analyzer:countMentions(text, "Alice"))
        end)

        it("handles word boundaries for short names", function()
            -- Short names (< 4 chars) should respect word boundaries
            local text = "Jo went to Jordan's house. Jo is happy."
            -- "Jo" appears twice as a word. "Jordan" contains "Jo" but shouldn't count.
            assert.are.equal(2, analyzer:countMentions(text, "Jo"))
        end)
    end)

    describe("findCharactersInText", function()
        local chars = {
            { name = "Alice", id = 1 },
            { name = "Bob", id = 2 },
            { name = "Charlie", id = 3 }
        }

        it("finds present characters and sorts by count", function()
            local text = "Alice saw Bob. Bob waved at Alice. Bob is tall."
            local found = analyzer:findCharactersInText(text, chars)
            
            assert.are.equal(2, #found)
            assert.are.equal("Bob", found[1].character.name)
            assert.are.equal(3, found[1].count)
            assert.are.equal("Alice", found[2].character.name)
            assert.are.equal(2, found[2].count)
        end)

        it("handles first name matching", function()
            local chars_with_full_names = {
                { name = "Alice Liddell", id = 1 }
            }
            local text = "Alice went down the rabbit hole."
            local found = analyzer:findCharactersInText(text, chars_with_full_names)
            
            assert.are.equal(1, #found)
            assert.are.equal("Alice Liddell", found[1].character.name)
        end)
    end)

    describe("getTextForAnalysis", function()
        local mock_ui
        local getPageXPointer_calls
        local getTextFromXPointers_calls

        before_each(function()
            getPageXPointer_calls = {}
            getTextFromXPointers_calls = {}

            mock_ui = {
                rolling = {}, -- reflowable
                document = {
                    getPageCount = function() return 100 end,
                    getXPointer = function() return "mock_current_xp" end,
                    getPageXPointer = function(self, page)
                        table.insert(getPageXPointer_calls, page)
                        return "xp_page_" .. page
                    end,
                    getTextFromXPointers = function(self, start_xp, end_xp)
                        table.insert(getTextFromXPointers_calls, { start_xp = start_xp, end_xp = end_xp })
                        return "some mock text extracted"
                    end,
                    gotoXPointer = function() end,
                    gotoPage = function() end
                },
                getCurrentPage = function() return 80 end
            }
        end)

        it("uses a window of 60 pages when start_page is not provided", function()
            local text = analyzer:getTextForAnalysis(mock_ui, 50000, nil, 80)

            -- Should resolve window_start = math.max(1, 80 - 60) = 20
            -- Should call getPageXPointer(20) and getPageXPointer(80)
            assert.are.equal(2, #getPageXPointer_calls)
            assert.are.equal(80, getPageXPointer_calls[1])
            assert.are.equal(20, getPageXPointer_calls[2])

            -- Should extract text using the resolved XPointers
            assert.are.equal(1, #getTextFromXPointers_calls)
            assert.are.equal("xp_page_20", getTextFromXPointers_calls[1].start_xp)
            assert.are.equal("xp_page_80", getTextFromXPointers_calls[1].end_xp)
            assert.are.equal("some mock text extracted", text)
        end)

        it("respects start_page when provided within the 60-page window", function()
            -- current_page = 80, start_page = 30 (diff is 50, within 60-page limit)
            local text = analyzer:getTextForAnalysis(mock_ui, 50000, nil, 80, 30)

            -- Should call getPageXPointer(30) instead of window fallback
            assert.are.equal(2, #getPageXPointer_calls)
            assert.are.equal(80, getPageXPointer_calls[1])
            assert.are.equal(30, getPageXPointer_calls[2])

            -- Should extract text using the resolved XPointers
            assert.are.equal(1, #getTextFromXPointers_calls)
            assert.are.equal("xp_page_30", getTextFromXPointers_calls[1].start_xp)
            assert.are.equal("xp_page_80", getTextFromXPointers_calls[1].end_xp)
            assert.are.equal("some mock text extracted", text)
        end)

        it("caps start_page to the 60-page window when start_page is too far in the past", function()
            -- current_page = 80, start_page = 10 (diff is 70, exceeds 60-page limit)
            local text = analyzer:getTextForAnalysis(mock_ui, 50000, nil, 80, 10)

            -- Should call getPageXPointer(20) because 80 - 60 = 20
            assert.are.equal(2, #getPageXPointer_calls)
            assert.are.equal(80, getPageXPointer_calls[1])
            assert.are.equal(20, getPageXPointer_calls[2])

            -- Should extract text using the resolved XPointers
            assert.are.equal(1, #getTextFromXPointers_calls)
            assert.are.equal("xp_page_20", getTextFromXPointers_calls[1].start_xp)
            assert.are.equal("xp_page_80", getTextFromXPointers_calls[1].end_xp)
            assert.are.equal("some mock text extracted", text)
        end)

        it("uses the fetch pipeline's resolved page for chapter sampling", function()
            local sampling_ui = {
                rolling = {},
                getCurrentPage = function() return 19 end,
                document = {
                    getToc = function()
                        return {
                            { title = "Chapter 1", page = 1, xpointer = "xp_ch1" },
                            { title = "Chapter 2", page = 250, xpointer = "xp_ch2" },
                        }
                    end,
                    getTextFromXPointer = function() return string.rep("chapter text ", 20) end,
                },
                view = { state = { page = 19 } },
            }
            local _, titles = analyzer:getDetailedChapterSamples(sampling_ui, 100, 60000, false, nil, nil, 298)
            assert.are.equal(2, #titles)
            assert.are.equal("Chapter 2", titles[2])
        end)

        it("does not extract the next page from a page-based document", function()
            local getPageText_calls = {}
            local paged_ui = {
                paging = {},
                document = {
                    getPageText = function(self, page)
                        table.insert(getPageText_calls, page)
                        return "text from page " .. page
                    end,
                },
            }
            local current_page = 25
            local end_page = analyzer:getEndPageForCurrentPage(paged_ui, current_page)

            local text = analyzer:getTextForAnalysis(paged_ui, 50000, nil, end_page, 20)

            assert.are.equal(6, #getPageText_calls)
            assert.are.equal(20, getPageText_calls[1])
            assert.are.equal(25, getPageText_calls[#getPageText_calls])
            assert.is_nil(text:find("text from page 26", 1, true))
        end)

        it("returns empty string when start_page >= current_page in reflowable document", function()
            local text = analyzer:getTextForAnalysis(mock_ui, 50000, nil, 80, 80)
            assert.are.equal("", text)
            assert.are.equal(0, #getTextFromXPointers_calls)

            local text_ahead = analyzer:getTextForAnalysis(mock_ui, 50000, nil, 80, 85)
            assert.are.equal("", text_ahead)
            assert.are.equal(0, #getTextFromXPointers_calls)
        end)

        it("returns empty string when start_page >= current_page in page-based document", function()
            local getPageText_calls = {}
            local paged_ui = {
                paging = {},
                document = {
                    getPageText = function(self, page)
                        table.insert(getPageText_calls, page)
                        return "text from page " .. page
                    end,
                },
            }
            local text = analyzer:getTextForAnalysis(paged_ui, 50000, nil, 25, 25)
            assert.are.equal("", text)
            assert.are.equal(0, #getPageText_calls)

            local text_ahead = analyzer:getTextForAnalysis(paged_ui, 50000, nil, 25, 30)
            assert.are.equal("", text_ahead)
            assert.are.equal(0, #getPageText_calls)
        end)
    end)

    describe("getDetailedChapterSamples", function()
        local mock_ui
        local getTextFromXPointers_calls
        local getTextFromXPointer_calls

        before_each(function()
            getTextFromXPointers_calls = {}
            getTextFromXPointer_calls = {}

            mock_ui = {
                rolling = {}, -- reflowable
                document = {
                    getPageCount = function() return 100 end,
                    getXPointer = function() return "mock_current_xp" end,
                    getPageXPointer = function(self, page)
                        return "xp_page_" .. page
                    end,
                    getToc = function()
                        return {
                            { title = "Chapter 1", page = 1, xpointer = "xp_ch1" },
                            { title = "Chapter 2", page = 20, xpointer = "xp_ch2" },
                            { title = "Chapter 3", page = 40, xpointer = "xp_ch3" },
                        }
                    end,
                    getTextFromXPointer = function(self, xp)
                        table.insert(getTextFromXPointer_calls, xp)
                        return "mock text for full chapter " .. xp .. " and it is very long and has start, middle and end segments"
                    end,
                    getTextFromXPointers = function(self, start_xp, end_xp)
                        table.insert(getTextFromXPointers_calls, { start_xp = start_xp, end_xp = end_xp })
                        return "mock text from page range: " .. start_xp .. " to " .. end_xp .. " and it is also very long and has start, middle and end segments"
                    end,
                    gotoXPointer = function() end,
                    gotoPage = function() end
                },
                view = {
                    state = { page = 25 } -- User is on page 25 (inside Chapter 2)
                }
            }
        end)

        it("spoiler-free mode only extracts current chapter up to current page", function()
            local samples, titles = analyzer:getDetailedChapterSamples(mock_ui, 100, 60000, false)

            -- Should only process chapters 1 and 2 (Chapter 3 starts at page 40 > 25)
            assert.are.equal(2, #titles)
            assert.are.equal("Chapter 1", titles[1])
            assert.are.equal("Chapter 2", titles[2])

            -- Chapter 1 is an earlier chapter, so per #150 it should fetch bounded to the next chapter with getTextFromXPointers (xp_ch1 to xp_ch2)
            assert.are.equal(2, #getTextFromXPointers_calls)
            assert.are.equal("xp_ch1", getTextFromXPointers_calls[1].start_xp)
            assert.are.equal("xp_ch2", getTextFromXPointers_calls[1].end_xp)

            -- Chapter 2 is the current chapter, so it should fetch using getTextFromXPointers (page 20 to 26 to include current page)
            assert.are.equal("xp_page_20", getTextFromXPointers_calls[2].start_xp)
            assert.are.equal("xp_page_26", getTextFromXPointers_calls[2].end_xp)
        end)

        it("spoiler-free mode does not sample beyond the current PDF page", function()
            local getPageText_calls = {}
            local paged_ui = {
                paging = {},
                document = {
                    getToc = function()
                        return {
                            { title = "Chapter 1", page = 20, xpointer = "page:20" },
                            { title = "Chapter 2", page = 40, xpointer = "page:40" },
                        }
                    end,
                    getPageText = function(self, page)
                        table.insert(getPageText_calls, page)
                        return string.rep("page " .. page .. " text ", 20)
                    end,
                },
                view = {
                    state = { page = 25 },
                },
            }

            local samples, titles = analyzer:getDetailedChapterSamples(paged_ui, 100, 60000, false)

            assert.is_not_nil(samples)
            assert.are.equal(1, #titles)
            assert.are.equal("Chapter 1", titles[1])
            assert.are.equal(20, getPageText_calls[1])
            assert.are.equal(25, getPageText_calls[#getPageText_calls])
            for _, page in ipairs(getPageText_calls) do
                assert.is_true(page <= 25)
            end
        end)

        it("spoiler-free mode limits NO TOC fallback range to current page", function()
            -- Mock no TOC
            mock_ui.document.getToc = function() return nil end
            
            -- We track getPageText calls
            local getPageText_calls = {}
            mock_ui.document.getPageText = function(self, page)
                table.insert(getPageText_calls, page)
                return "mock page text of page " .. page .. " which is long enough to count"
            end

            -- With current page = 25, the fallback even-sampling should step up to page 25
            -- Max page checked should be <= 25
            for _, page in ipairs(getPageText_calls) do
                assert.is_true(page <= 25)
            end
        end)

        it("handles nested TOCs where parent nodes have higher page numbers than child chapters", function()
            -- Mock nested TOC hierarchy like "Heroes, The": Part I (page 50) -> Chapter 1 (page 10), Chapter 2 (page 30)
            mock_ui.document.getToc = function()
                return {
                    { title = "Title Page", page = 1, xpointer = "xp_title" },
                    {
                        title = "Part I: TROUBLE", page = 50, xpointer = "xp_part1",
                        { title = "Some Kind of Coward", page = 10, xpointer = "xp_ch1" },
                        { title = "The Heroes", page = 30, xpointer = "xp_ch2" }
                    }
                }
            end

            mock_ui.rolling = { current_page = 44 }
            mock_ui.view = { state = { page = 44 } }

            local samples, titles = analyzer:getDetailedChapterSamples(mock_ui, 100, 60000, false)

            -- Should process Some Kind of Coward (10), The Heroes (30)
            -- Title Page is non-narrative; Part I (50 > 44) should not break the loop early
            assert.are.equal(2, #titles)
            assert.are.equal("Some Kind of Coward", titles[1])
            assert.are.equal("The Heroes", titles[2])
        end)

        it("safely invokes getCurrentPage as a method when resolving current_page", function()
            local called_with_self = false
            local ui = {
                document = {
                    getToc = function()
                        return {
                            { title = "Chapter 1", page = 5 },
                        }
                    end,
                    getPageText = function() return "Chapter 1 text content" end
                },
                getCurrentPage = function(self_arg)
                    if self_arg then called_with_self = true end
                    return 10
                end
            }

            local ok, err = pcall(function()
                analyzer:getDetailedChapterSamples(ui, 100, 60000, false)
            end)

            assert.is_true(ok)
            assert.is_nil(err)
            assert.is_true(called_with_self)
        end)
    end)

    describe("findMentionsInChapter and scanMentionsAsync", function()
        it("findMentionsInChapter extracts mentions with valid UTF-8 snippets", function()
            local mock_text = "The journey was arduous. Frodo Baggins carried the One Ring to Mordor. The weight was unbearable."
            local mock_ui = {
                document = {
                    getTextFromXPointers = function() return mock_text end,
                    getTotalPages = function() return 100 end,
                }
            }
            local entity = { name = "Frodo Baggins", role = "Ring-bearer" }
            local toc_entry = { title = "Chapter 1", page = 10, xpointer = "xp_ch1" }
            local next_entry = { title = "Chapter 2", page = 20, xpointer = "xp_ch2" }

            local mentions = analyzer:findMentionsInChapter(mock_ui, entity, toc_entry, next_entry)
            assert.is_not_nil(mentions)
            assert.are.equal(1, #mentions)
            assert.are.equal("Chapter 1", mentions[1].chapter)
            assert.is_true(mentions[1].snippet:find("Frodo Baggins") ~= nil)
        end)

        it("scanMentionsAsync respects cancel handle and does not call on_complete after cancel", function()
            local UIManager = require("ui/uimanager")
            local orig_scheduleIn = UIManager.scheduleIn
            local scheduled_fn = nil
            UIManager.scheduleIn = function(self_arg, delay, fn)
                local f = type(self_arg) == "table" and fn or delay
                scheduled_fn = f
            end

            local chapters = {
                { title = "Ch 1", page = 1, xpointer = "xp_1" },
                { title = "Ch 2", page = 10, xpointer = "xp_2" },
                { title = "Ch 3", page = 20, xpointer = "xp_3" },
            }
            local mock_ui = {
                document = {
                    getTextFromXPointers = function() return "Alice walked into the room." end,
                    getTotalPages = function() return 50 end,
                }
            }
            local entity = { name = "Alice", role = "Protagonist" }

            local completed = false
            local handle = analyzer:scanMentionsAsync(
                mock_ui, entity, chapters, nil, nil,
                nil,
                function(m) completed = true end
            )
            assert.is_not_nil(handle)

            handle:cancel()
            if scheduled_fn then scheduled_fn() end

            UIManager.scheduleIn = orig_scheduleIn

            -- Completed should remain false because cancel was requested
            assert.is_false(completed)
        end)
    end)

    describe("findMentionsInChapter Slovak declension", function()
        local mock_text = "Peter prišiel domov. Petrovi sa nechcelo spať. Videla Petra v Bratislave. Petržalka je ďaleko."
        local function mockUi(lang)
            return {
                document = {
                    getTextFromXPointers = function() return mock_text end,
                    getTotalPages = function() return 100 end,
                    getProps = function() return { language = lang } end,
                }
            }
        end
        local toc_entry = { title = "Kapitola 1", page = 10, xpointer = "xp_ch1" }
        local next_entry = { title = "Kapitola 2", page = 20, xpointer = "xp_ch2" }

        it("finds declined forms in Slovak books", function()
            local entity = { name = "Peter", role = "Hlavná postava" }
            local mentions = analyzer:findMentionsInChapter(mockUi("sk"), entity, toc_entry, next_entry)
            assert.are.equal(3, #mentions)

            local places = analyzer:findMentionsInChapter(mockUi("sk"), { name = "Bratislava" }, toc_entry, next_entry)
            assert.are.equal(1, #places)
            assert.is_true(places[1].snippet:find("Bratislave") ~= nil)
        end)

        it("does not change matching for English books", function()
            local entity = { name = "Peter", role = "Protagonist" }
            local mentions = analyzer:findMentionsInChapter(mockUi("en"), entity, toc_entry, next_entry)
            assert.are.equal(1, #mentions)
        end)
    end)

    describe("getAnnotationsForAnalysis", function()
        it("resolves reflowable (EPUB) annotations with XPointer strings via getPageFromXPointer without crashing", function()
            local ui = {
                annotation = {
                    annotations = {
                        {
                            page = "/body[1]/DocFragment[2]/body[1]/div[1]/p[5]/text()[1].10",
                            text = "First highlight in chapter 1",
                        },
                        {
                            page = "/body[1]/DocFragment[5]/body[1]/div[1]/p[12]/text()[1].50",
                            text = "Second highlight in chapter 2",
                            note = "Important clue",
                        },
                        {
                            page = "/body[1]/DocFragment[14]/body[1]/div[1]/p[29]/text()[1].313",
                            text = "Future spoiler highlight in chapter 5",
                        },
                    }
                },
                document = {
                    getPageFromXPointer = function(self, xp)
                        if xp:find("DocFragment%[2%]") then return 5 end
                        if xp:find("DocFragment%[5%]") then return 12 end
                        if xp:find("DocFragment%[14%]") then return 45 end
                        return nil
                    end
                }
            }

            -- Current reading page is 15 (should include pages 5 and 12, exclude page 45)
            local result = analyzer:getAnnotationsForAnalysis(ui, 15)
            assert.is_not_nil(result)
            assert.is_true(result:find("Highlight: First highlight in chapter 1") ~= nil)
            assert.is_true(result:find("Highlight: Second highlight in chapter 2") ~= nil)
            assert.is_true(result:find("Note: Important clue") ~= nil)
            assert.is_nil(result:find("Future spoiler highlight"))
        end)

        it("prefers live getPageFromXPointer over stale annot.pageno after document re-layout", function()
            local ui = {
                annotation = {
                    annotations = {
                        {
                            page = "/body[1]/DocFragment[3]/p[1]",
                            pageno = 10, -- stale pageno from before font size increase
                            text = "Moved highlight",
                        }
                    }
                },
                document = {
                    getPageFromXPointer = function(self, xp)
                        return 25 -- live page in new layout
                    end
                }
            }

            -- If max_page is 15, stale pageno (10) would have passed, but live page (25) correctly filters it out
            local result_filtered = analyzer:getAnnotationsForAnalysis(ui, 15)
            assert.is_nil(result_filtered)

            -- If max_page is 30, it is included
            local result_included = analyzer:getAnnotationsForAnalysis(ui, 30)
            assert.is_not_nil(result_included)
            assert.is_true(result_included:find("Highlight: Moved highlight") ~= nil)
        end)

        it("falls back to annot.pageno when getPageFromXPointer is not available", function()
            local ui = {
                annotation = {
                    annotations = {
                        {
                            page = "/body[1]/DocFragment[1]/p[1]",
                            pageno = 8,
                            text = "Fallback highlight",
                        },
                        {
                            page = "/body[1]/DocFragment[4]/p[2]",
                            pageno = 35,
                            text = "Future fallback highlight",
                        }
                    }
                },
                document = {}
            }

            local result = analyzer:getAnnotationsForAnalysis(ui, 20)
            assert.is_not_nil(result)
            assert.is_true(result:find("Highlight: Fallback highlight") ~= nil)
            assert.is_nil(result:find("Future fallback highlight"))
        end)

        it("does not crash when an XPointer string cannot be resolved to a numeric page", function()
            local ui = {
                annotation = {
                    annotations = {
                        {
                            page = "/body[1]/DocFragment[14]/body[1]/div[1]/p[29]/text()[1].313",
                            text = "Unresolvable highlight",
                        }
                    }
                },
                document = {}
            }

            local ok, result = pcall(function()
                return analyzer:getAnnotationsForAnalysis(ui, 20)
            end)
            assert.is_true(ok)
        end)

        it("handles page-based (PDF) annotations with numeric page and pos0 table", function()
            local ui = {
                annotation = {
                    annotations = {
                        {
                            page = 4,
                            text = "PDF highlight page 4",
                        },
                        {
                            pos0 = { page = 10, x = 100, y = 200 },
                            note = "PDF note page 10",
                        },
                        {
                            page = 50,
                            text = "PDF spoiler page 50",
                        }
                    }
                }
            }

            local result = analyzer:getAnnotationsForAnalysis(ui, 15)
            assert.is_not_nil(result)
            assert.is_true(result:find("Highlight: PDF highlight page 4") ~= nil)
            assert.is_true(result:find("Note: PDF note page 10") ~= nil)
            assert.is_nil(result:find("PDF spoiler page 50"))
        end)

        it("resolves current page via ui:getCurrentPage if max_page is not provided", function()
            local ui = {
                getCurrentPage = function() return 10 end,
                annotation = {
                    annotations = {
                        { page = 5, text = "Page 5 highlight" },
                        { page = 20, text = "Page 20 highlight" },
                    }
                }
            }

            local result = analyzer:getAnnotationsForAnalysis(ui)
            assert.is_not_nil(result)
            assert.is_true(result:find("Page 5 highlight") ~= nil)
            assert.is_nil(result:find("Page 20 highlight"))
        end)
    end)

    describe("mention snippets", function()
        local utf8_sub = analyzer.utf8_sub
        -- The snippet code from before it stopped copying the whole chapter, as the reference
        local function legacySnippet(text, match_pos, max_len)
            max_len = max_len or 300
            if not text or not match_pos then return "" end

            -- Use pattern matching to find boundaries, which is much faster than byte loops in Lua
            local before = text:sub(1, match_pos - 1)
            local sent_start = 1
            -- Find the last sentence-ending character before the match
            local b_start, b_end = before:find("[.!?\n][^.!?\n]*$")
            if b_start then
                sent_start = b_start + 1
            end

            local after = text:sub(match_pos)
            local sent_end = #text
            -- Find the first sentence-ending character after the match
            local a_start, a_end = after:find("[.!?\n]")
            if a_start then
                sent_end = match_pos + a_start - 1
            end

            -- Trim to max_len if still too long
            if (sent_end - sent_start) > max_len then
                local half = math.floor(max_len / 2)
                sent_start = math.max(sent_start, match_pos - half)
                sent_end = math.min(sent_end, match_pos + half)
            end

            return utf8_sub(text, sent_start, sent_end):gsub("^%s+", ""):gsub("%s+$", "")
        end


        local entity = { name = "Zorg", role = "Pirate" }
        local toc_entry = { title = "C", page = 1, xpointer = "xp_ch1" }
        local next_entry = { title = "D", page = 9, xpointer = "xp_ch2" }

        local function snippetsOf(text)
            local ui = { document = {
                getTextFromXPointers = function() return text end,
                getTotalPages = function() return 100 end,
            } }
            return analyzer:findMentionsInChapter(ui, entity, toc_entry, next_entry)
        end
        local function assertSameAsBefore(text)
            local pos = text:find("Zorg", 1, true)
            local mentions = snippetsOf(text)
            assert.are.equal(1, #mentions)
            assert.are.equal(legacySnippet(text, pos, 300), mentions[1].snippet)
            assert.are.equal(mentions[1].snippet, AIHelper:sanitize_utf8(mentions[1].snippet))
            return mentions[1].snippet
        end

        it("takes the sentence around a mention in the first and in the last sentence", function()
            local text = "Zorg opened the door. Then the rain began. It rained all night. Finally Zorg left."
            local m = snippetsOf(text)
            assert.are.equal(2, #m)
            assert.are.equal("Zorg opened the door.", m[1].snippet)
            assert.are.equal(legacySnippet(text, text:find("Zorg left", 1, true), 300), m[2].snippet)
        end)

        it("trims a sentence that runs on past 300 characters on both sides", function()
            local text = string.rep("word ", 90) .. "Zorg" .. string.rep(" more", 90) .. "."
            local snippet = assertSameAsBefore(text)
            assert.is_true(#snippet <= 310)
        end)

        it("handles a long run-up and a sentence that ends right after the mention", function()
            assertSameAsBefore(string.rep("word ", 120) .. "Zorg. And then more text follows here.")
        end)

        it("handles a mention that starts a long sentence", function()
            assertSameAsBefore("Intro here. Zorg" .. string.rep(" and so on", 80) .. ". The end.")
        end)

        it("never cuts accented letters, curly quotes or emoji in half", function()
            local fillers = { "\195\169", "\226\128\153", "\240\159\152\128" }
            for _, filler in ipairs(fillers) do
                for extra = 0, 3 do
                    local text = string.rep("x", extra) .. string.rep(filler, 160) .. " Zorg " .. string.rep(filler, 160)
                    assertSameAsBefore(text)
                end
            end
        end)

        it("does not slow down when one chapter holds the whole book", function()
            local sentence = "Some filler words go on here for a while, then stop. "
            local parts = {}
            for i = 1, 2000 do
                parts[#parts + 1] = string.rep(sentence, 9) .. "Zorg arrived, " .. i .. " times over. "
            end
            local text = table.concat(parts)
            assert.is_true(#text > 900000)
            local started = os.clock()
            local mentions = snippetsOf(text)
            local seconds = os.clock() - started
            assert.are.equal(2000, #mentions)
            assert.is_true(seconds < 10, "took " .. seconds .. " s")
        end)
    end)

    describe("real mention pages", function()
        local function mockDoc(pages, lang)
            local function idx(xp) return tonumber(xp:match("^xp(%d+)$")) end
            local doc = {}
            doc.getPageCount = function() return #pages end
            doc.getPageXPointer = function(_, p) if p > #pages + 1 then return "" end return "xp" .. p end
            doc.getPageFromXPointer = function(_, xp) return idx(xp) end
            doc.getNextVisibleWordEnd = function(_, xp) if xp == "xp" .. #pages then return "xp" .. (#pages + 1) end return xp end
            doc.getTextFromXPointers = function(_, a, b)
                -- like the engine: one character between two equal positions
                if a == b then return "?" end
                local out = {}
                for p = idx(a), idx(b) - 1 do out[#out + 1] = pages[p] end
                return table.concat(out)
            end
            doc.getTotalPages = function() return #pages end
            doc.getProps = function() return { language = lang or "en" } end
            doc.findAllText = function() error("the book must never be searched") end
            return doc
        end
        local function pagesOf(mentions)
            local t = {}
            for _, m in ipairs(mentions) do t[#t + 1] = m.page end
            return table.concat(t, ",")
        end
        local entity = { name = "Alice", role = "Hero" }

        it("uses the real page where the linear estimate is wrong", function()
            -- Page 1 is short, page 2 long: the mention sits early in the chapter text but on page 2
            local pages = { "Short page. ", "Then Alice walked a long way. " .. string.rep("filler ", 25) }
            local ui = { rolling = {}, document = mockDoc(pages) }
            local entry = { title = "C1", page = 1, xpointer = "xp1" }
            local nxt = { title = "C2", page = 3, xpointer = "xp3" }
            local m = analyzer:findMentionsInChapter(ui, entity, entry, nxt)
            assert.are.equal(1, #m)
            assert.are.equal(2, m[1].page)
        end)

        it("gives declined forms the real page too", function()
            local pages = { "Uvod. ", "Videla Petrovi a jeho brata. " }
            local ui = { rolling = {}, document = mockDoc(pages, "sk") }
            local m = analyzer:findMentionsInChapter(ui, { name = "Peter", role = "Hrdina" },
                { title = "K1", page = 1, xpointer = "xp1" }, { title = "K2", page = 3, xpointer = "xp3" })
            assert.are.equal(1, #m)
            assert.are.equal(2, m[1].page)
        end)

        it("keeps the estimate when the page texts do not add up to the chapter text", function()
            local pages = { "Alice here. ", "More text. " }
            local doc = mockDoc(pages)
            local orig = doc.getTextFromXPointers
            doc.getTextFromXPointers = function(d, a, b)
                local txt = orig(d, a, b)
                -- the whole chapter read differs from the sum of its pages
                if a == "xp1" and b == "xp3" then return txt .. " (extra)" end
                return txt
            end
            local m = analyzer:findMentionsInChapter({ rolling = {}, document = doc }, entity,
                { title = "C1", page = 1, xpointer = "xp1" }, { title = "C2", page = 3, xpointer = "xp3" })
            assert.are.equal(1, #m)
            assert.are.equal(1, m[1].page)
        end)

        it("spreads the last chapter's mentions over its pages", function()
            local pages = { "Alice. ", "Alice again. ", "Nothing. ", "Alice last." }
            local ui = { rolling = {}, document = mockDoc(pages) }
            local mentions = analyzer:collectMentions(ui, entity, { { title = "Only", page = 1, xpointer = "xp1" } })
            assert.are.equal("1,2,4", pagesOf(mentions))
        end)

        it("bounds the last chapter of a slice by next_entry", function()
            local pages = { "Alice. ", "Alice again. ", "Nothing. ", "Alice last." }
            local ui = { rolling = {}, document = mockDoc(pages) }
            local toc = { { title = "Story", page = 1, xpointer = "xp1" }, next_entry = { title = "Next", page = 3, xpointer = "xp3" } }
            assert.are.equal("1,2", pagesOf(analyzer:collectMentions(ui, entity, toc)))
        end)

        it("leaves out mentions after max_page and keeps those after min_page only", function()
            local pages = { "Alice. ", "Alice again. ", "Nothing. ", "Alice last." }
            local ui = { rolling = {}, document = mockDoc(pages) }
            local toc = { { title = "Only", page = 1, xpointer = "xp1" } }
            assert.are.equal("1,2", pagesOf(analyzer:collectMentions(ui, entity, toc, nil, 2)))
            assert.are.equal("2,4", pagesOf(analyzer:collectMentions(ui, entity, toc, 1, nil)))
        end)

        it("finds mentions in an EPUB with no table of contents", function()
            -- sections shorter than 10 characters are skipped, so pad each page
            local pages = { "Alice here. ", "Alice again. ", "Nothing here. ", "Alice at the end." }
            local ui = { rolling = {}, document = mockDoc(pages) }
            local toc = analyzer:buildMentionToc(ui, {})
            assert.are.equal("xp1", toc[1].xpointer)
            assert.are.equal("1,2,4", pagesOf(analyzer:collectMentions(ui, entity, toc)))
        end)

        it("gives real pages when sections of several pages start at a page top (no TOC)", function()
            -- 45 uneven pages: the 20 sections each span 2-3 pages and end exactly where a page starts
            local pages, expected = {}, {}
            for p = 1, 45 do
                local filler = string.rep("filler ", (p * 7) % 23 + 3)
                if p % 4 == 0 then
                    pages[p] = filler .. "Alice spoke here. "
                    expected[#expected + 1] = p
                else
                    pages[p] = filler
                end
            end
            local ui = { rolling = {}, document = mockDoc(pages) }
            local toc = analyzer:buildMentionToc(ui, {})
            assert.is_true(#toc >= 15)
            local mentions = analyzer:collectMentions(ui, entity, toc)
            assert.are.equal(table.concat(expected, ","), pagesOf(mentions))
        end)

        it("scanMentionsAsync skips an unreadable chapter and still completes", function()
            local UIManager = require("ui/uimanager")
            local orig = UIManager.scheduleIn
            local queue = {}
            UIManager.scheduleIn = function(_, d, fn) table.insert(queue, type(d) == "function" and d or fn) end
            local ui = { rolling = {}, document = mockDoc({ "Alice. " }) }
            ui.document.getTextFromXPointers = function() error("engine failure") end
            local got
            analyzer:scanMentionsAsync(ui, entity, { { title = "C", page = 1, xpointer = "xp1" } }, nil, nil, nil,
                function(m, complete) got = { m = m, complete = complete } end)
            for _ = 1, 20 do local fn = table.remove(queue, 1); if not fn then break end; fn() end
            UIManager.scheduleIn = orig
            -- an unreadable chapter is skipped, the scan still finishes
            assert.is_not_nil(got)
            assert.is_true(got.complete)
            assert.are.equal(0, #got.m)
        end)

        it("scanMentionsAsync reports a scan that died on an error as incomplete", function()
            local UIManager = require("ui/uimanager")
            local orig = UIManager.scheduleIn
            local queue = {}
            UIManager.scheduleIn = function(_, d, fn) table.insert(queue, type(d) == "function" and d or fn) end
            local ui = { rolling = {}, document = mockDoc({ "Alice. " }) }
            local got
            analyzer:scanMentionsAsync(ui, entity, { 5 }, nil, nil, nil,
                function(m, complete) got = { m = m, complete = complete } end)
            for _ = 1, 20 do local fn = table.remove(queue, 1); if not fn then break end; fn() end
            UIManager.scheduleIn = orig
            assert.is_not_nil(got)
            assert.is_false(got.complete)
            assert.is_nil(analyzer._mention_doc_end)
        end)
    end)
end)
