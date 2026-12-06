-- spec/xray_plot_recap_spec.lua
-- AI plot recap ("story so far"): spoiler-safe context building, caching and the break offer
require("spec/spec_helper")

describe("X-Ray Plot Recap", function()
    local PlotRecap
    local DAY = 24 * 60 * 60

    setup(function()
        PlotRecap = require("xray_plot_recap")
    end)

    -- Plugin stand-in with the recap mixin applied and a 4-chapter book
    local function makePlugin(opts)
        opts = opts or {}
        local p = {}
        for k, v in pairs(PlotRecap) do p[k] = v end
        p.current_page = opts.page or 25
        p.log = function() end
        p.loc = { t = function(_, key) return key end }
        p.ai_helper = {
            settings = opts.settings or {},
            hasApiKey = function() return opts.has_key ~= false end,
            saveSettings = function(self_ai, s) for k, v in pairs(s) do self_ai.settings[k] = v end end,
        }
        p.timeline = opts.timeline or {}
        p.ui = {
            document = {
                file = "book.epub",
                getToc = function()
                    return {
                        { title = "Chapter 1", page = 1 },
                        { title = "Chapter 2", page = 10 },
                        { title = "Chapter 3", page = 20 },
                        { title = "Chapter 4", page = 30 },
                    }
                end,
                getProps = function() return { title = "Book", authors = "Author" } end,
                getPageCount = function() return 40 end,
            },
            doc_settings = opts.doc_settings,
        }
        p.getCurrentDocPage = function(self) return self.current_page end
        p.getCurrentChapterIndex = function(_, page)
            if page >= 30 then return 4 elseif page >= 20 then return 3 elseif page >= 10 then return 2 end
            return 1
        end
        p.text_calls = {}
        p.chapter_analyzer = {
            getTextForAnalysis = function(_, _, max_len, _, current_page, start_page)
                table.insert(p.text_calls, { max_len = max_len, current_page = current_page, start_page = start_page })
                return opts.text or string.rep("The story goes on. ", 30)
            end,
        }
        return p
    end

    local function timeline()
        return {
            { chapter = "Chapter 3", event = "Current chapter event (has spoilers)", page = 20 },
            { chapter = "Chapter 1", event = "Anna arrives in town.", page = 1 },
            { chapter = "Chapter 4", event = "Future event.", page = 30 },
            { chapter = "Chapter 2", event = "Anna meets Tom.", page = 10 },
            { chapter = "[Book 1]", event = "Prior book recap.", source = "series_prior" },
        }
    end

    describe("settings", function()
        it("defaults to medium length and ignores unknown values", function()
            assert.are.equal("medium", makePlugin():getPlotRecapLength())
            assert.are.equal("long", makePlugin({ settings = { plot_recap_length = "long" } }):getPlotRecapLength())
            assert.are.equal("medium", makePlugin({ settings = { plot_recap_length = "huge" } }):getPlotRecapLength())
        end)

        it("defaults to a 3-day break offer, 0 disables it", function()
            assert.are.equal(3, makePlugin():getPlotRecapAutoDays())
            assert.are.equal(0, makePlugin({ settings = { plot_recap_auto_days = 0 } }):getPlotRecapAutoDays())
            assert.are.equal(0, makePlugin({ settings = { plot_recap_auto_days = -5 } }):getPlotRecapAutoDays())
            assert.are.equal(7, makePlugin({ settings = { plot_recap_auto_days = 7 } }):getPlotRecapAutoDays())
        end)
    end)

    describe("collectPlotRecapEvents", function()
        it("keeps only finished chapters of the current book, in reading order", function()
            local p = makePlugin({ page = 25, timeline = timeline() })
            local toc = {
                { title = "Chapter 1", page = 1 }, { title = "Chapter 2", page = 10 },
                { title = "Chapter 3", page = 20 }, { title = "Chapter 4", page = 30 },
            }
            local lines, covered_until = p:collectPlotRecapEvents(25, toc, nil, nil)
            assert.are.equal(2, #lines)
            assert.are.equal("- Chapter 1: Anna arrives in town.", lines[1])
            assert.are.equal("- Chapter 2: Anna meets Tom.", lines[2])
            -- Chapter 2 ends where Chapter 3 starts
            assert.are.equal(20, covered_until)
        end)

        it("treats a part event as unfinished while the reader is inside that part", function()
            local p = makePlugin({ page = 25, timeline = {
                { chapter = "Part 1", event = "Part one events.", page = 1 },
                { chapter = "Part 2", event = "Whole part two, including its ending.", page = 10 },
            } })
            local toc = {
                { title = "Part 1", page = 1, depth = 1 },
                { title = "Part 2", page = 10, depth = 1 },
                { title = "Chapter 3", page = 10, depth = 2 },
                { title = "Chapter 4", page = 20, depth = 2 },
                { title = "Part 3", page = 40, depth = 1 },
            }
            local lines, covered_until = p:collectPlotRecapEvents(25, toc, nil, nil)
            assert.are.equal(1, #lines)
            assert.are.equal("- Part 1: Part one events.", lines[1])
            assert.are.equal(10, covered_until)
        end)

        it("matches a chapter event to its own TOC entry in a nested TOC", function()
            local p = makePlugin({ page = 25, timeline = {
                { chapter = "Chapter 3", event = "Chapter three events.", page = 10 },
            } })
            local toc = {
                { title = "Part 2", page = 10, depth = 1 },
                { title = "Chapter 3", page = 10, depth = 2 },
                { title = "Chapter 4", page = 20, depth = 2 },
                { title = "Part 3", page = 40, depth = 1 },
            }
            local lines, covered_until = p:collectPlotRecapEvents(25, toc, nil, nil)
            assert.are.equal(1, #lines)
            assert.are.equal(20, covered_until)
        end)

        it("includes nothing when the book has no TOC", function()
            local p = makePlugin({ page = 25, timeline = timeline() })
            local lines = p:collectPlotRecapEvents(25, {}, nil, nil)
            assert.are.equal(0, #lines)
        end)

        it("never includes the event of the chapter being read", function()
            local p = makePlugin({ page = 20, timeline = timeline() })
            local toc = { { page = 1 }, { page = 10 }, { page = 20 }, { page = 30 } }
            local lines = p:collectPlotRecapEvents(20, toc, nil, nil)
            for _, l in ipairs(lines) do
                assert.is_nil(l:find("spoilers", 1, true))
                assert.is_nil(l:find("Future", 1, true))
            end
        end)

        it("falls back to chapter_index when an event has no page", function()
            local p = makePlugin({ page = 25, timeline = {
                { event = "Early event", chapter_index = 1 },
                { event = "Now event", chapter_index = 3 },
            } })
            local lines = p:collectPlotRecapEvents(25, { { page = 1 }, { page = 20 } }, nil, nil)
            assert.are.equal(1, #lines)
            assert.are.equal("- Early event", lines[1])
        end)
    end)

    describe("buildPlotRecapContext", function()
        it("uses timeline events plus the current chapter text", function()
            local p = makePlugin({ page = 25, timeline = timeline() })
            local ctx = p:buildPlotRecapContext(25)
            assert.is_truthy(ctx)
            assert.is_true(ctx.used_timeline)
            assert.is_truthy(ctx.recap_events:find("Anna meets Tom", 1, true))
            assert.is_nil(ctx.recap_events:find("Future event", 1, true))
            assert.are.equal(20, p.text_calls[1].start_page)
            assert.are.equal(25, p.text_calls[1].current_page)
            assert.are.equal(40000, p.text_calls[1].max_len)
        end)

        it("starts the text after the last chapter the timeline covers", function()
            local p = makePlugin({ page = 35, timeline = {
                { chapter = "Chapter 1", event = "Anna arrives in town.", page = 1 },
            } })
            local ctx = p:buildPlotRecapContext(35)
            assert.is_truthy(ctx)
            assert.are.equal(10, p.text_calls[1].start_page)
        end)

        it("reads from the book start when there is no timeline", function()
            local p = makePlugin({ page = 25 })
            local ctx = p:buildPlotRecapContext(25)
            assert.is_truthy(ctx)
            assert.is_false(ctx.used_timeline)
            assert.is_nil(p.text_calls[1].start_page)
            assert.are.equal(60000, p.text_calls[1].max_len)
        end)

        it("limits an anthology recap to the current story", function()
            local p = makePlugin({ page = 25 })
            local story = { story_id = "toc_3", story_title = "Chapter 3", start_page = 20, end_page = 29 }
            p.isAnthologyMode = function() return true end
            p.getCurrentStory = function() return story end
            local story_arg
            p.chapter_analyzer.getTextForAnalysis = function(_, _, _, _, _, _, _, bounds)
                story_arg = bounds
                return string.rep("The story goes on. ", 30)
            end
            local ctx = p:buildPlotRecapContext(25)
            assert.is_truthy(ctx)
            assert.are.equal("Chapter 3", ctx.story_title)
            assert.are.equal(story, story_arg)
        end)

        it("fails cleanly when there is nothing to summarize", function()
            local p = makePlugin({ page = 25, text = "" })
            local ctx, err = p:buildPlotRecapContext(25)
            assert.is_nil(ctx)
            assert.are.equal("plot_recap_no_text", err)
        end)
    end)

    describe("showPlotRecap caching", function()
        local function withStubs(p)
            p.fetched, p.displayed = 0, 0
            p.fetchPlotRecap = function() p.fetched = p.fetched + 1 end
            p.displayPlotRecap = function() p.displayed = p.displayed + 1 end
            return p
        end

        it("reuses a recap written a few pages back", function()
            local p = withStubs(makePlugin({ page = 25 }))
            p.book_data = { plot_recap = { text = "Recap", page = 23, length = "medium" } }
            p:showPlotRecap()
            assert.are.equal(1, p.displayed)
            assert.are.equal(0, p.fetched)
        end)

        it("regenerates when the cached recap is ahead of the reader (spoiler)", function()
            local p = withStubs(makePlugin({ page = 25 }))
            p.book_data = { plot_recap = { text = "Recap", page = 30, length = "medium" } }
            p:showPlotRecap()
            assert.are.equal(0, p.displayed)
            assert.are.equal(1, p.fetched)
        end)

        it("regenerates when the reader moved on or the length changed", function()
            local p = withStubs(makePlugin({ page = 25 }))
            p.book_data = { plot_recap = { text = "Recap", page = 10, length = "medium" } }
            p:showPlotRecap()
            p.book_data.plot_recap = { text = "Recap", page = 25, length = "short" }
            p:showPlotRecap()
            assert.are.equal(2, p.fetched)
        end)

        it("keeps the recap in memory only when the book has no X-Ray cache", function()
            local p = makePlugin({ page = 25 })
            local saved = 0
            p.cache_manager = {
                loadCache = function() return nil end,
                asyncSaveCache = function() saved = saved + 1 end,
            }
            p:storePlotRecap({ text = "Recap", page = 25, length = "medium" })
            assert.is_nil(p.book_data)
            assert.are.equal(0, saved)
            withStubs(p)
            p:showPlotRecap()
            assert.are.equal(1, p.displayed)
        end)

        it("saves the recap into an existing X-Ray cache", function()
            local p = makePlugin({ page = 25 })
            local saved_data = nil
            p.cache_manager = { asyncSaveCache = function(_, _, data) saved_data = data end }
            p.book_data = { characters = {} }
            p:storePlotRecap({ text = "Recap", page = 25, length = "medium" })
            assert.are.equal("Recap", saved_data.plot_recap.text)
        end)

        it("regenerates on explicit refresh", function()
            local p = withStubs(makePlugin({ page = 25 }))
            p.book_data = { plot_recap = { text = "Recap", page = 25, length = "medium" } }
            p:showPlotRecap(true)
            assert.are.equal(1, p.fetched)
        end)
    end)

    describe("break offer", function()
        it("offers only after the configured break with a key and some progress", function()
            local now = os.time()
            local p = makePlugin({ page = 25 })
            assert.is_true(p:shouldOfferPlotRecap(now - 4 * DAY, now))
            assert.is_false(p:shouldOfferPlotRecap(now - 2 * DAY, now))
            assert.is_false(p:shouldOfferPlotRecap(nil, now))

            assert.is_false(makePlugin({ page = 25, has_key = false }):shouldOfferPlotRecap(now - 9 * DAY, now))
            assert.is_false(makePlugin({ page = 1 }):shouldOfferPlotRecap(now - 9 * DAY, now))
            assert.is_false(makePlugin({ page = 25, settings = { plot_recap_auto_days = 0 } })
                :shouldOfferPlotRecap(now - 99 * DAY, now))
        end)

        it("does not interrupt a running AI request", function()
            local now = os.time()
            local p = makePlugin({ page = 25 })
            p._active_ai_cancel = function() end
            assert.is_false(p:shouldOfferPlotRecap(now - 9 * DAY, now))
        end)

        it("captures the previous read time before recording a new one", function()
            local store = { xray_last_read_time = 1000 }
            local ds = {
                readSetting = function(_, k) return store[k] end,
                saveSetting = function(_, k, v) store[k] = v end,
            }
            local p = makePlugin({ doc_settings = ds })
            p:recordPlotRecapReadTime()
            assert.are.equal(1000, p._plot_recap_prev_read_time)
            assert.is_true(store.xray_last_read_time >= os.time() - 5)
            -- A later capture keeps the value from when the book was opened
            p:capturePlotRecapReadTime()
            assert.are.equal(1000, p._plot_recap_prev_read_time)
        end)

        it("shows the welcome-back dialog when the book was away long enough", function()
            local p = makePlugin({ page = 25 })
            _G.ui_tracker.last_shown = nil
            p:offerPlotRecap(os.time() - 5 * DAY)
            assert.is_truthy(_G.ui_tracker.last_shown)
            assert.are.equal("ButtonDialog", _G.ui_tracker.last_shown.type)
        end)

        it("'Don't ask again' turns the offer off", function()
            local p = makePlugin({ page = 25 })
            p:offerPlotRecap(os.time() - 5 * DAY)
            local dlg = _G.ui_tracker.last_shown
            dlg.buttons[2][1].callback()
            assert.are.equal(0, p.ai_helper.settings.plot_recap_auto_days)
        end)
    end)

    describe("prompt", function()
        it("builds a plot_recap prompt with events, text and length", function()
            local AIHelper = require("xray_aihelper")
            local orig_prompts, orig_settings = AIHelper.prompts, AIHelper.settings
            AIHelper.prompts = dofile("xray.koplugin/prompts/en.lua")
            AIHelper.settings = AIHelper.settings or {}
            local prompt = AIHelper:createPrompt("Book", "Author", {
                recap_events = "- Chapter 1: Anna arrives in town.",
                recap_text = "Tom opened the door.",
                recap_length = "1 short paragraph (about 80-120 words).",
            }, "plot_recap")
            AIHelper.prompts, AIHelper.settings = orig_prompts, orig_settings
            assert.is_truthy(prompt:find("Anna arrives in town", 1, true))
            assert.is_truthy(prompt:find("Tom opened the door.", 1, true))
            assert.is_truthy(prompt:find("1 short paragraph", 1, true))
            assert.is_truthy(prompt:find("ANTI-SPOILER", 1, true))
            assert.is_truthy(prompt:find('"recap"', 1, true))
            assert.is_nil(prompt:find("Extract plot_recap data", 1, true))
        end)
    end)
end)
