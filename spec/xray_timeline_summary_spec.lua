-- spec/xray_timeline_summary_spec.lua
-- Timeline summary, the shared visibility check, and the reading-break reminder
require("spec.spec_helper")
local UIManager = require("ui/uimanager")
local utils = require("xray_utils")
local modules = {
    require("xray_data"), require("xray_fetch"), require("xray_horizon"), require("xray_timeline_summary"),
}
local EntityListOverlay = require("xray_entity_list")

local DAY = 86400

describe("xray_timeline_summary", function()
    local plugin, queue, reply, prompts, saved_settings, saves, cancelled, unscheduled
    local old_schedule, old_unschedule, old_online, old_time, now

    local function texts(list)
        local res = {}
        for _, ev in ipairs(list) do table.insert(res, ev.event) end
        return table.concat(res, ";")
    end

    local function runQueue()
        local pending = queue
        queue = {}
        for _, fn in ipairs(pending) do fn() end
    end

    local function shown(kind)
        local last = _G.ui_tracker.last_shown
        return last and last.type == kind and last or nil
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs(modules) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        queue, reply, prompts, saved_settings, saves, cancelled, unscheduled =
            {}, { summary = "So far, so good." }, {}, {}, 0, {}, {}
        old_schedule, old_unschedule = UIManager.scheduleIn, UIManager.unschedule
        old_online, old_time = utils.isSilentNetworkAvailable, os.time
        now = 1000 * DAY
        os.time = function() return now end
        UIManager.scheduleIn = function(_, _, fn) table.insert(queue, fn) return fn end
        UIManager.unschedule = function(_, fn) table.insert(unscheduled, fn) end
        utils.isSilentNetworkAvailable = function() return true end
        _G.ui_tracker.shown, _G.ui_tracker.last_shown = {}, nil

        plugin.getCurrentDocPage = function() return 50 end
        plugin.getCurrentChapterIndex = function() return 3 end
        plugin.getChapterPageBounds = function() return 41, 60 end
        plugin.isAnthologyMode = function() return false end
        plugin.isXRayForegroundOpen = function() return false end
        plugin.saveCurrentBookCache = function() saves = saves + 1 end
        plugin.ai_helper = {
            settings = {},
            prompts = { timeline_summary = "%s|%s|%s|%s" },
            hasApiKey = function() return true end,
            buildComprehensiveRequest = function(_, _, _, _, prompt) table.insert(prompts, prompt) return {} end,
            makeRequestAsync = function() return 7 end,
            checkAsyncResult = function() return reply end,
            cancelAsyncChild = function(_, pid) table.insert(cancelled, pid) end,
            saveSettings = function(self, values)
                for k, v in pairs(values) do self.settings[k] = v saved_settings[k] = v end
            end,
        }
        plugin.timeline = {
            { chapter = "One", event = "First", page = 1, chapter_index = 1 },
            { chapter = "Two", event = "Second", page = 21, chapter_index = 2 },
            { chapter = "Four", event = "Future", page = 61, chapter_index = 4 },
        }
        plugin.book_data = { timeline = plugin.timeline }
    end)

    after_each(function()
        UIManager.scheduleIn, UIManager.unschedule = old_schedule, old_unschedule
        utils.isSilentNetworkAvailable, os.time = old_online, old_time
    end)

    describe("events", function()
        it("stops at the reading position", function()
            assert.are.equal("First;Second", texts(plugin:getTimelineSummaryEvents()))
        end)

        it("stops at the reading position even with full-book spoilers", function()
            plugin.ai_helper.settings.spoiler_setting = "full_book"
            assert.are.equal("First;Second", texts(plugin:getTimelineSummaryEvents()))
        end)

        it("leaves out earlier books and empty events", function()
            table.insert(plugin.timeline, 1, { chapter = "Book 1", event = "Old", source = "series_prior" })
            table.insert(plugin.timeline, 1, { chapter = "Book 2", event = "Older", source_book = "Two" })
            table.insert(plugin.timeline, 1, { chapter = "Blank", event = "---", page = 1, chapter_index = 1 })
            assert.are.equal("First;Second", texts(plugin:getTimelineSummaryEvents()))
        end)

        it("covers only the current story of an anthology", function()
            plugin.isAnthologyMode = function() return true end
            plugin.getCurrentStory = function() return { story_id = "toc_2" } end
            plugin.isStoryAfterCurrent = function() return false end
            plugin.getEntityStoryRole = function(_, ev, id) return ev.story_id == id and "current" or "other" end
            plugin.isEntityInCurrentStory = function(_, ev, story) return ev.story_id == story.story_id end
            plugin.timeline[1].story_id = "toc_1"
            plugin.timeline[2].story_id = "toc_2"
            local events, story = plugin:getTimelineSummaryEvents()
            assert.are.equal("Second", texts(events))
            assert.are.equal("toc_2", plugin:getTimelineSummaryKey(story))
        end)
    end)

    describe("shared visibility check", function()
        it("hides future events only when spoiler free", function()
            assert.is_true(plugin:isTimelineEventVisible(plugin.timeline[2], 3, 50, { is_spoiler_free = true }))
            assert.is_false(plugin:isTimelineEventVisible(plugin.timeline[3], 3, 50, { is_spoiler_free = true }))
            assert.is_true(plugin:isTimelineEventVisible(plugin.timeline[3], 3, 50, { is_spoiler_free = false }))
        end)

        it("hides later anthology stories unless showing all", function()
            plugin.getEntityStoryRole = function() return "other" end
            plugin.isStoryAfterCurrent = function() return true end
            local opts = { is_spoiler_free = true, is_anthology = true, cur_story = { story_id = "a" } }
            assert.is_false(plugin:isTimelineEventVisible(plugin.timeline[1], 3, 50, opts))
            opts.show_all = true
            assert.is_true(plugin:isTimelineEventVisible(plugin.timeline[1], 3, 50, opts))
        end)

        it("filters the Timeline list the same way", function()
            plugin.ai_helper.settings.spoiler_setting = "spoiler_free"
            local overlay = EntityListOverlay:new{ plugin = plugin, mode = "timeline", raw_items = plugin.timeline }
            overlay:prepareItems()
            assert.are.equal(2, overlay.unfiltered_visible_count)
        end)
    end)

    describe("saved summaries", function()
        local function save()
            plugin:generateTimelineSummary("short")
            runQueue()
        end

        local function lookup(length)
            return plugin:getSavedTimelineSummary(length or "short", (plugin:getTimelineSummaryEvents()))
        end

        it("saves the result and shows it", function()
            save()
            assert.are.equal("So far, so good.", lookup().text)
            assert.are.equal("Two", lookup().through_chapter)
            assert.are.equal(1, saves)
            assert.is_not_nil(shown("TextViewer"))
            assert.is_nil(plugin._timeline_summary_job)
        end)

        it("keeps the lengths apart", function()
            save()
            assert.is_nil(lookup("detailed"))
        end)

        it("is dropped when an event is added, edited or deleted", function()
            save()
            table.insert(plugin.timeline, 3, { chapter = "Three", event = "Third", page = 41, chapter_index = 2 })
            assert.is_nil(lookup())
            table.remove(plugin.timeline, 3)
            assert.is_not_nil(lookup())
            plugin.timeline[1].event = "Edited"
            assert.is_nil(lookup())
            plugin.timeline[1].event = "First"
            table.remove(plugin.timeline, 2)
            assert.is_nil(lookup())
        end)

        it("is not shown after going back", function()
            save()
            plugin.getCurrentDocPage = function() return 10 end
            plugin.getCurrentChapterIndex = function() return 1 end
            plugin.getChapterPageBounds = function() return 1, 20 end
            assert.is_nil(lookup())
        end)
    end)

    describe("request", function()
        it("sends only the visible events", function()
            plugin:generateTimelineSummary("short")
            assert.is_truthy(prompts[1]:find("First", 1, true))
            assert.is_truthy(prompts[1]:find("Second", 1, true))
            assert.is_falsy(prompts[1]:find("Future", 1, true))
        end)

        it("formats the English prompt", function()
            plugin.ai_helper.prompts = {}
            local prompt = plugin:buildTimelineSummaryPrompt((plugin:getTimelineSummaryEvents()), "detailed")
            assert.is_truthy(prompt:find("CHAPTER EVENTS", 1, true))
            assert.is_truthy(prompt:find("- Two: Second", 1, true))
            assert.is_truthy(prompt:find("at most 350 words", 1, true))
        end)

        it("saves nothing when the reply has no summary", function()
            reply = { event = "wrong shape" }
            plugin:generateTimelineSummary("short")
            runQueue()
            assert.is_nil(plugin.book_data.timeline_summaries)
            assert.is_not_nil(shown("InfoMessage"))
        end)

        it("gives up and cancels the child after the timeout", function()
            reply = nil
            plugin:generateTimelineSummary("short")
            now = now + 200
            runQueue()
            assert.are.equal(7, cancelled[1])
            assert.is_nil(plugin._timeline_summary_job)
        end)

        it("cancels the timer and child", function()
            reply = nil
            plugin:generateTimelineSummary("short")
            plugin:cancelTimelineSummary()
            assert.are.equal(7, cancelled[1])
            assert.are.equal(1, #unscheduled)
            runQueue()
            assert.are.equal(0, #queue)
        end)

        it("stops polling once destroyed", function()
            plugin:generateTimelineSummary("short")
            plugin.destroyed = true
            runQueue()
            assert.is_nil(plugin.book_data.timeline_summaries)
        end)

        it("stops background work to run the reader's request", function()
            local scan_stopped = false
            plugin.bg_fetch_active = true
            plugin.is_sequential_scan_active = true
            plugin.cancelSequentialChapterScan = function() scan_stopped = true end
            plugin.ai_helper._async_child_pid = 3
            plugin.ai_helper.cancelAsyncChild = function(self) self._async_child_pid = nil end
            assert.is_true(plugin:generateTimelineSummary("short"))
            assert.is_true(scan_stopped)
            assert.is_false(plugin.bg_fetch_active)
        end)

        it("leaves the reader's own requests running", function()
            plugin._active_ai_dialog = {}
            assert.is_false(plugin:generateTimelineSummary("short"))
            plugin._active_ai_dialog = nil
            plugin.is_sequential_scan_active, plugin.active_sequential_is_manual = true, true
            assert.is_false(plugin:generateTimelineSummary("short"))
            assert.are.equal(0, #prompts)
        end)

        it("refuses while busy, offline or with nothing to summarize", function()
            plugin._timeline_job = {}
            assert.is_false(plugin:generateTimelineSummary("short"))
            plugin._timeline_job = nil
            utils.isSilentNetworkAvailable = function() return false end
            assert.is_false(plugin:generateTimelineSummary("short"))
            utils.isSilentNetworkAvailable = function() return true end
            plugin.timeline = {}
            assert.is_false(plugin:generateTimelineSummary("short"))
            assert.are.equal(0, #prompts)
        end)

        it("opens its screens as modal so they sit above the Timeline", function()
            plugin:showTimelineSummaryPicker()
            assert.is_true(shown("ButtonDialog").args.modal)
            plugin:showTimelineSummary({ text = "Text" }, "short")
            assert.is_true(shown("TextViewer").args.modal)
        end)

        it("opens a saved summary from the picker without a new request", function()
            plugin:generateTimelineSummary("short")
            runQueue()
            plugin:showTimelineSummaryPicker()
            local short = shown("ButtonDialog").buttons[1][1]
            assert.is_truthy(short.text:find("✓", 1, true))
            short.callback()
            assert.are.equal(1, #prompts)
            assert.is_not_nil(shown("TextViewer"))
        end)
    end)

    describe("reading-break reminder", function()
        local stored

        before_each(function()
            stored = { xray_last_read_time = now - 10 * DAY }
            plugin.ui.doc_settings = {
                readSetting = function(_, k) return stored[k] end,
                saveSetting = function(_, k, v) stored[k] = v end,
            }
            plugin.ai_helper.settings.timeline_break_days = 7
        end)

        it("is off by default", function()
            plugin.ai_helper.settings.timeline_break_days = nil
            plugin:onTimelineReaderReady()
            assert.are.equal(0, #queue)
            assert.is_false(plugin:shouldOfferTimeline(now - 100 * DAY))
        end)

        it("offers after the chosen number of days", function()
            assert.is_false(plugin:shouldOfferTimeline(now - 6 * DAY))
            assert.is_true(plugin:shouldOfferTimeline(now - 7 * DAY))
        end)

        it("stays quiet with no events or another screen open", function()
            plugin.isXRayForegroundOpen = function() return true end
            assert.is_false(plugin:shouldOfferTimeline(now - 10 * DAY))
            plugin.isXRayForegroundOpen = function() return false end
            plugin.ai_helper._async_child_pid = 3
            assert.is_false(plugin:shouldOfferTimeline(now - 10 * DAY))
            plugin.ai_helper._async_child_pid = nil
            plugin.timeline = {}
            assert.is_false(plugin:shouldOfferTimeline(now - 10 * DAY))
        end)

        it("uses the time from before this session", function()
            plugin.loc = { t = function() return nil end } -- show the English text
            plugin:recordTimelineReadTime()
            assert.are.equal(now, stored.xray_last_read_time)
            plugin:onTimelineReaderReady()
            runQueue()
            assert.is_truthy(shown("ButtonDialog").title:find("10 days", 1, true))
        end)

        it("offers after a long sleep but not a short one", function()
            plugin:onTimelineSuspend()
            now = now + DAY
            plugin:onTimelineResume()
            runQueue()
            assert.is_nil(shown("ButtonDialog"))
            plugin:onTimelineSuspend()
            now = now + 8 * DAY
            plugin:onTimelineResume()
            runQueue()
            assert.is_not_nil(shown("ButtonDialog"))
        end)

        it("unschedules a pending offer on suspend", function()
            plugin:onTimelineReaderReady()
            local timer = plugin._timeline_offer_timer
            plugin:onTimelineSuspend()
            assert.are.equal(timer, unscheduled[1])
            assert.is_nil(plugin._timeline_offer_timer)
        end)

        it("turns itself off with Don't ask again", function()
            plugin:offerTimeline(now - 10 * DAY)
            shown("ButtonDialog").buttons[2][1].callback()
            assert.are.equal(0, saved_settings.timeline_break_days)
        end)
    end)
end)
