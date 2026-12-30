-- On-demand AI summary of the timeline, and the reminder to open it after a break
--
-- The summary is built only from the timeline events the reader can already see,
-- never from book text, so it cannot reveal more than the Timeline does.
--
-- book_data.timeline_summaries[story_id | "book"][length] =
--     { text, signature, through_chapter, event_count, generated_at }

local UIManager = require("ui/uimanager")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local REQUEST_TIMEOUT = 180
local POLL_INTERVAL = 2
local OFFER_DELAY = 4
local DAY_SECONDS = 86400
local LENGTHS = {
    short = "Two short paragraphs of 2-3 sentences each, with only the main points, at most 80 words in total. "
        .. "Vary the rhythm but keep sentences under 25 words, and start a new paragraph when the story shifts.",
    detailed = "Cover every significant event, at most 350 words. Use far fewer if the events are brief. "
        .. "Write several short paragraphs of 2-3 sentences, one per phase of the story, separated by a blank line, "
        .. "so it reads easily on a small screen. Vary the rhythm but keep sentences under 25 words, "
        .. "and put events in the order they happened.",
}

local function eventText(ev)
    local text = ev.event or ev.description
    if type(text) ~= "string" or text == "---" or not text:match("%S") then return nil end
    return text
end

-- Changes whenever the covered events do: added, edited, deleted or fewer
-- because the reader went back
local function signatureOf(events)
    local parts = {}
    for _, ev in ipairs(events) do
        table.insert(parts, tostring(ev.chapter_index or "") .. "|" .. tostring(ev.page or "") .. "|" .. (eventText(ev) or ""))
    end
    local joined = table.concat(parts, "\n")
    local hash = 5381
    for i = 1, #joined do
        hash = (hash * 33 + joined:byte(i)) % 4294967296
    end
    return string.format("%08x", hash)
end

local function notify(text)
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{ text = text, timeout = 4, modal = true })
end

-- ── Summary data ────────────────────────────────────────────────────────────

-- Events of the current book (and story) up to the reading position. This
-- applies even with full-book spoilers on: a "so far" summary ends here.
function M:getTimelineSummaryEvents()
    local events = {}
    if not self.timeline or #self.timeline == 0 or not self.ui or not self.ui.document then
        return events, nil
    end
    local cur_page = self.getReadingProgressPage and self:getReadingProgressPage() or self:getCurrentDocPage()
    local cur_chap = self.getCurrentChapterIndex and self:getCurrentChapterIndex(cur_page)
    local is_anthology = self.isAnthologyMode and self:isAnthologyMode() or false
    local cur_story = nil
    if is_anthology and self.getCurrentStory then
        cur_story = self:getCurrentStory(cur_page)
    end
    local opts = {
        is_spoiler_free = true, enforce_position = true,
        is_anthology = is_anthology, cur_story = cur_story, show_all = false,
    }
    for _, ev in ipairs(self.timeline) do
        if type(ev) == "table" and eventText(ev) and ev.source ~= "series_prior" and ev.source_book == nil
            and self:isTimelineEventVisible(ev, cur_chap, cur_page, opts)
            and (not cur_story or not self.isEntityInCurrentStory or self:isEntityInCurrentStory(ev, cur_story)) then
            table.insert(events, ev)
        end
    end
    return events, cur_story
end

function M:getTimelineSummaryKey(cur_story)
    return (cur_story and cur_story.story_id) or "book"
end

-- The saved summary of this length, only if it covers exactly these events
function M:getSavedTimelineSummary(length, events, cur_story)
    local all = self.book_data and self.book_data.timeline_summaries
    local story = all and all[self:getTimelineSummaryKey(cur_story)]
    local saved = story and story[length]
    if saved and type(saved.text) == "string" and saved.text ~= "" and saved.signature == signatureOf(events) then
        return saved
    end
    return nil
end

local function storeSummary(self, length, events, cur_story, text)
    local saved = {
        text = text,
        signature = signatureOf(events),
        through_chapter = events[#events].chapter,
        event_count = #events,
        generated_at = os.time(),
    }
    self.book_data = self.book_data or {}
    self.book_data.timeline_summaries = self.book_data.timeline_summaries or {}
    local key = self:getTimelineSummaryKey(cur_story)
    self.book_data.timeline_summaries[key] = self.book_data.timeline_summaries[key] or {}
    self.book_data.timeline_summaries[key][length] = saved
    if self.saveCurrentBookCache then self:saveCurrentBookCache(self.book_data) end
    return saved
end

function M:buildTimelineSummaryPrompt(events, length)
    local helper = self.ai_helper
    local lines = {}
    for _, ev in ipairs(events) do
        local text = eventText(ev):gsub("%s+", " ")
        if type(ev.chapter) == "string" and ev.chapter ~= "" then
            table.insert(lines, "- " .. ev.chapter .. ": " .. text)
        else
            table.insert(lines, "- " .. text)
        end
    end
    if not helper.prompts and helper.loadLanguage then helper:loadLanguage() end
    local template = (helper.prompts and helper.prompts.timeline_summary)
        or require(plugin_path .. "prompts/en").timeline_summary
    local props = self.ui.document.getProps and self.ui.document:getProps() or {}
    local prompt = string.format(template, utils:sanitizeMetadata(props.title),
        utils:sanitizeMetadata(props.authors), LENGTHS[length] or LENGTHS.short, table.concat(lines, "\n"))
    if helper.getTargetLanguageMandate then prompt = prompt .. "\n\n" .. helper:getTargetLanguageMandate() end
    if helper.sanitize_utf8 then prompt = helper:sanitize_utf8(prompt) end
    return prompt
end

-- ── Request ─────────────────────────────────────────────────────────────────

function M:cancelTimelineSummary()
    local job = self._timeline_summary_job
    self._timeline_summary_job = nil
    if not job then return end
    job.cancelled = true
    if job.timer then UIManager:unschedule(job.timer) end
    if job.pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
        self.ai_helper:cancelAsyncChild(job.pid)
    end
    if job.result_file then os.remove(job.result_file) end
    if job.message then UIManager:close(job.message) end
end

function M:generateTimelineSummary(length, on_done)
    local helper = self.ai_helper
    if not helper then return false end
    local busy = self.loc:t("regenerate_busy") or "X-Ray is busy with another request. Try again shortly."
    if (helper.hasApiKey and not helper:hasApiKey()) or not utils:isSilentNetworkAvailable() then
        notify(self.loc:t("timeline_summary_offline") or "Summaries need a connection and an API key.")
        return false
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end

    local events, cur_story = self:getTimelineSummaryEvents()
    if #events == 0 then
        notify(self.loc:t("timeline_summary_no_events") or "There are no timeline events to summarize yet.")
        return false
    end
    if not self:stopBackgroundAIForManualRequest() then
        notify(busy)
        return false
    end
    local request = helper:buildComprehensiveRequest(nil, nil, nil, self:buildTimelineSummaryPrompt(events, length))
    if not request then return false end

    local job = {}
    job.result_file = require("datastorage"):getSettingsDir() .. "/xray/summary_" .. tostring(os.time()) .. ".json"
    job.pid = helper:makeRequestAsync(request, job.result_file, { wait = true })
    if not job.pid then
        notify(busy)
        return false
    end
    self._timeline_summary_job = job
    local InfoMessage = require("ui/widget/infomessage")
    job.message = InfoMessage:new{ text = self.loc:t("timeline_summary_generating") or "Writing the summary...", modal = true }
    UIManager:show(job.message)

    local started = os.time()
    local function poll()
        if job.cancelled or self.destroyed then return end
        local data = helper:checkAsyncResult(job.result_file, job.pid)
        if data == nil and os.difftime(os.time(), started) < REQUEST_TIMEOUT then
            job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll) or poll
            return
        end
        local text = type(data) == "table" and (data.summary or data.recap)
        if type(text) == "string" then
            text = text:gsub("\\n", "\n"):match("^%s*(.-)%s*$")
        end
        -- A finished request has nothing left to cancel
        if data ~= nil then job.pid, job.result_file = nil, nil end
        self:cancelTimelineSummary()
        if type(text) ~= "string" or text == "" then
            notify(self.loc:t("timeline_summary_failed") or "The summary could not be written.")
            return
        end
        local saved = storeSummary(self, length, events, cur_story, text)
        self:showTimelineSummary(saved, length)
        if on_done then on_done() end
    end
    job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll) or poll
    return true
end

-- ── Screens ─────────────────────────────────────────────────────────────────

function M:showTimelineSummaryPicker()
    local events, cur_story = self:getTimelineSummaryEvents()
    if #events == 0 then
        notify(self.loc:t("timeline_summary_no_events") or "There are no timeline events to summarize yet.")
        return
    end
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local function button(length, label)
        local saved = self:getSavedTimelineSummary(length, events, cur_story)
        return {
            text = saved and (label .. " ✓") or label,
            is_enter_default = length == "short",
            callback = function()
                UIManager:close(dialog)
                if saved then
                    self:showTimelineSummary(saved, length)
                else
                    self:generateTimelineSummary(length)
                end
            end,
        }
    end
    -- The Timeline is modal: anything shown over it must be too, or it draws underneath
    dialog = ButtonDialog:new{
        modal = true,
        title = self.loc:t("timeline_summary_title") or "Summarize the Timeline",
        buttons = {{
            button("short", self.loc:t("timeline_summary_short") or "Short"),
            button("detailed", self.loc:t("timeline_summary_detailed") or "Detailed"),
        }},
    }
    UIManager:show(dialog)
end

function M:showTimelineSummary(saved, length)
    if self._timeline_summary_viewer then
        UIManager:close(self._timeline_summary_viewer)
        self._timeline_summary_viewer = nil
    end
    local text = saved.text
    if saved.through_chapter and saved.through_chapter ~= "" then
        text = text .. "\n\n" .. string.format(self.loc:t("timeline_summary_through") or "Summary through: %s", saved.through_chapter)
    end
    local TextViewer = require("ui/widget/textviewer")
    local viewer
    local function close()
        UIManager:close(viewer)
        self._timeline_summary_viewer = nil
    end
    viewer = TextViewer:new{
        modal = true,
        title = self.loc:t("timeline_summary_title") or "Summarize the Timeline",
        text = text,
        buttons_table = {{
            {
                text = self.loc:t("timeline_summary_regenerate") or "Regenerate",
                callback = function()
                    close()
                    UIManager:nextTick(function() self:generateTimelineSummary(length) end)
                end,
            },
            { text = self.loc:t("close") or "Close", callback = close },
        }},
    }
    self._timeline_summary_viewer = viewer
    UIManager:show(viewer)
end

-- ── Reading-break reminder ──────────────────────────────────────────────────

-- Days away before the Timeline is offered; 0 is off
function M:getTimelineBreakDays()
    local settings = self.ai_helper and self.ai_helper.settings
    return math.max(0, tonumber(settings and settings.timeline_break_days) or 0)
end

-- Once per open book, before this session overwrites the stored time
function M:captureTimelineReadTime()
    local ds = self.ui and self.ui.doc_settings
    if self._timeline_read_time_captured or not ds or not ds.readSetting then return end
    self._timeline_prev_read_time = tonumber(ds:readSetting("xray_last_read_time"))
    self._timeline_read_time_captured = true
end

function M:recordTimelineReadTime()
    local ds = self.ui and self.ui.doc_settings
    if not ds or not ds.saveSetting then return end
    self:captureTimelineReadTime()
    ds:saveSetting("xray_last_read_time", os.time())
end

function M:shouldOfferTimeline(since, now)
    local days = self:getTimelineBreakDays()
    if days == 0 or not since or (now or os.time()) - since < days * DAY_SECONDS then return false end
    if self.destroyed or not self.ui or not self.ui.document then return false end
    -- Never on top of another X-Ray screen or request
    if self._active_ai_dialog or self._active_ai_cancel or self._timeline_summary_job then return false end
    if self.ai_helper and self.ai_helper._async_child_pid then return false end
    if self.isXRayForegroundOpen and self:isXRayForegroundOpen() then return false end
    return #self:getTimelineSummaryEvents() > 0
end

function M:offerTimeline(since)
    local now = os.time()
    if not self:shouldOfferTimeline(since, now) then return end
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    dialog = ButtonDialog:new{
        modal = true,
        title = string.format(self.loc:t("timeline_offer_text") or "You haven't read this book in %d days. Open the timeline?",
            math.floor((now - since) / DAY_SECONDS)),
        buttons = {
            {
                {
                    text = self.loc:t("timeline_offer_not_now") or "Not now",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = self.loc:t("timeline_offer_open") or "Open timeline",
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dialog)
                        UIManager:nextTick(function() self:showTimeline() end)
                    end,
                },
            },
            {
                {
                    text = self.loc:t("timeline_offer_never") or "Don't ask again",
                    callback = function()
                        UIManager:close(dialog)
                        self.ai_helper:saveSettings({ timeline_break_days = 0 })
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function M:cancelTimelineOffer()
    if self._timeline_offer_timer then
        UIManager:unschedule(self._timeline_offer_timer)
        self._timeline_offer_timer = nil
    end
end

function M:scheduleTimelineOffer(since)
    self:cancelTimelineOffer()
    if not since or self:getTimelineBreakDays() == 0 then return end
    self._timeline_offer_timer = function()
        self._timeline_offer_timer = nil
        self:offerTimeline(since)
    end
    UIManager:scheduleIn(OFFER_DELAY, self._timeline_offer_timer)
end

function M:onTimelineReaderReady()
    self:captureTimelineReadTime()
    self:scheduleTimelineOffer(self._timeline_prev_read_time)
end

function M:onTimelineSuspend()
    self._timeline_suspend_time = os.time()
    self:cancelTimelineOffer()
    self:cancelTimelineSummary()
end

-- The device woke with the book still open
function M:onTimelineResume()
    local since = self._timeline_suspend_time
    self._timeline_suspend_time = nil
    self:scheduleTimelineOffer(since)
end

function M:showTimelineBreakSettings()
    local XRaySettingsCard = require(plugin_path .. "xray_settings_card")
    local options = { { text = self.loc:t("timeline_break_off") or "Off", value = 0 } }
    for _, days in ipairs({ 3, 7, 14, 30 }) do
        table.insert(options, {
            text = string.format(self.loc:t("timeline_break_days_n") or "%d days", days),
            value = days,
        })
    end
    XRaySettingsCard.show(self, {
        title = self.loc:t("timeline_break_setting_title") or "Timeline Reminder",
        options = options,
        get_current_func = function() return self:getTimelineBreakDays() end,
        save_func = function(val)
            self.ai_helper:saveSettings({ timeline_break_days = val })
            UIManager:setDirty(nil, "ui")
        end,
        about_text = self.loc:t("timeline_break_setting_desc") or "When you come back to a book after this many days, X-Ray offers to open its Timeline so you can catch up. The reminder itself makes no AI calls.",
    })
end

return M
