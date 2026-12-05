-- spec/xray_timeline_edit_spec.lua
-- Editing, deleting and regenerating timeline events
require("spec.spec_helper")
local UIManager = require("ui/uimanager")
local utils = require("xray_utils")
local modules = {
    require("xray_data"), require("xray_fetch"), require("xray_temporal_gates"), require("xray_horizon"),
    require("xray_entity_edit"), require("xray_timeline_edit"), require("xray_edit_page"),
}

describe("xray_timeline_edit", function()
    local plugin, queue, reply
    local old_schedule, old_online

    local function events()
        local res = {}
        for _, ev in ipairs(plugin.timeline) do table.insert(res, ev.chapter .. "=" .. ev.event) end
        return table.concat(res, ";")
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs(modules) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        queue, reply = {}, { event = "Rewritten" }
        old_schedule, old_online = UIManager.scheduleIn, utils.isSilentNetworkAvailable
        UIManager.scheduleIn = function(_, _, fn) table.insert(queue, fn) return fn end
        utils.isSilentNetworkAvailable = function() return true end
        plugin.getCurrentDocPage = function() return 90 end
        plugin.ui.document.getPageCount = function() return 100 end
        plugin.chapter_analyzer = { getTextFromPageRange = function() return "Chapter text." end }
        plugin.cache_manager = {
            saveCache = function() return true end,
            asyncSaveCache = function() return true end,
            loadCache = function() return {} end,
            isReadOnly = function() return false end,
        }
        plugin.ai_helper = {
            settings = {},
            prompts = { timeline_event_rebuild = "%s|%s|%d|%s" },
            hasApiKey = function() return true end,
            buildComprehensiveRequest = function() return {} end,
            makeRequestAsync = function() return 7 end,
            checkAsyncResult = function() return reply end,
            cancelAsyncChild = function() end,
        }
        plugin.timeline = {
            { chapter = "One", event = "First", page = 1, chapter_index = 1 },
            { chapter = "Two", event = "Second", page = 21, chapter_index = 2 },
        }
        plugin.characters, plugin.locations, plugin.terms, plugin.historical_figures = {}, {}, {}, {}
        plugin.book_data = { timeline = plugin.timeline }
    end)

    after_each(function()
        UIManager.scheduleIn, utils.isSilentNetworkAvailable = old_schedule, old_online
    end)

    it("keeps edited wording when the AI sends the chapter again", function()
        assert.is_true(plugin:editTimelineEvent(plugin.timeline[1], "Mine"))
        plugin.timeline[1].event = "AI again"
        plugin:applyTimelineChoices()
        assert.are.equal("One=Mine;Two=Second", events())
        plugin:resetTimelineEvent(plugin.timeline[1])
        assert.are.equal("One=AI again;Two=Second", events())
        assert.is_nil(plugin.book_data.timeline_choices)
    end)

    it("does not let a deleted event return, and restores it", function()
        plugin:deleteTimelineEvent(plugin.timeline[1])
        table.insert(plugin.timeline, 1, { chapter = "One", event = "Back again", page = 1, chapter_index = 1 })
        plugin:applyTimelineChoices()
        assert.are.equal("Two=Second", events())
        local deleted = plugin:getDeletedTimelineChoices()
        assert.are.equal(1, #deleted)
        assert.is_true(plugin:restoreTimelineEvent(deleted[1]))
        assert.are.equal("One=First;Two=Second", events())
    end)

    it("survives a full fetch", function()
        plugin:editTimelineEvent(plugin.timeline[1], "Mine")
        plugin:deleteTimelineEvent(plugin.timeline[2])
        plugin.ui.document.getToc = function()
            return { { title = "One", page = 1 }, { title = "Two", page = 21 } }
        end
        plugin.assignTimelinePages = function(_, list)
            for _, ev in ipairs(list) do
                ev.page = ev.chapter == "One" and 1 or 21
                ev.chapter_index = ev.chapter == "One" and 1 or 2
            end
        end
        plugin:finalizeXRayData({
            characters = { { name = "A", description = "B" } }, locations = {}, terms = {}, historical_figures = {},
            timeline = { { chapter = "One", event = "Fresh one" }, { chapter = "Two", event = "Fresh two" } },
        }, "Title", "Author", "", false, true, 80)
        assert.are.equal("One=Mine", events())
    end)

    it("applies choices after a chapter update", function()
        plugin:deleteTimelineEvent(plugin.timeline[2])
        plugin:mergeSequentialChapterDelta({ timeline_event = "Second again" },
            { toc_index = 2, title = "Two", page = 21 }, 2, true)
        assert.are.equal("One=First", events())
    end)

    it("regenerates one event with fresh AI text", function()
        plugin:editTimelineEvent(plugin.timeline[1], "Mine")
        local done = false
        assert.is_true(plugin:regenerateTimelineEvent(plugin.timeline[1], function() done = true end))
        table.remove(queue, 1)()
        assert.is_true(done)
        assert.are.equal("One=Rewritten;Two=Second", events())
        assert.is_nil(plugin.book_data.timeline_choices)
    end)

    it("leaves the event alone when regeneration fails", function()
        reply = false
        plugin:regenerateTimelineEvent(plugin.timeline[1])
        table.remove(queue, 1)()
        assert.are.equal("One=First;Two=Second", events())
        assert.is_nil(plugin._timeline_job)
    end)

    it("reads no further than the reader inside the current chapter", function()
        plugin.getCurrentDocPage = function() return 30 end
        local start, stop = plugin:getTimelineEventPages({ page = 21, end_page = 40 })
        assert.are.equal(21, start)
        assert.are.equal(30, stop)
    end)

    it("offers edit and delete on the editor and card", function()
        local rows = { { { text = "Close" } } }
        plugin:addTimelineButtons(rows, plugin.timeline[1])
        assert.are.equal(3, #rows[1])
        local editor = plugin:showTimelineEditor(plugin.timeline[1])
        assert.are.equal("First", editor.description.value)
        assert.is_nil(editor.reset)
    end)

    it("passes a regeneration reply through the real parser", function()
        local AIHelper = require("xray_aihelper")
        local helper = setmetatable({ log = function() end, getFallbackStrings = function() return {} end },
            { __index = AIHelper })
        assert.are.equal("Short summary", helper:parseAIResponse([[{"event":"Short summary"}]]).event)
    end)
end)
