--[[
    xray_plot_recap.lua
    AI plot recap ("story so far") up to the reader's current position.

    The recap is built from two spoiler-safe sources:
      1. X-Ray timeline events for chapters the reader has already finished.
      2. Raw text from the end of the covered chapters up to the current page.
    The AI is asked to retell both as one narrative, never past the current page.

    Also offers a recap automatically when the book is reopened (or the device
    resumed) after a configurable break.
--]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local utils = require(plugin_path .. "xray_utils")

local M = {}

local DEFAULT_LENGTH = "medium"
local DEFAULT_AUTO_DAYS = 3
local DAY_SECONDS = 24 * 60 * 60
-- Text budgets (characters) for the raw-text part of the prompt
local TEXT_BUDGET_WITH_TIMELINE = 40000
local TEXT_BUDGET_TEXT_ONLY = 60000
-- A cached recap is reused while the reader is at most this many pages past it
local CACHE_REUSE_PAGES = 3
-- Below this page the book has barely started and a recap makes no sense
local MIN_RECAP_PAGE = 3

local LENGTH_GUIDANCE = {
    short = "1 short paragraph (about 80-120 words).",
    medium = "3-4 paragraphs (about 250-350 words).",
    long = "6-8 paragraphs (about 600-800 words), covering every significant plot thread.",
}

local function getSettings(self)
    return (self.ai_helper and self.ai_helper.settings) or {}
end

function M:getPlotRecapLength()
    local len = getSettings(self).plot_recap_length
    if LENGTH_GUIDANCE[len] then return len end
    return DEFAULT_LENGTH
end

-- Days of inactivity before a recap is offered; 0 disables the offer
function M:getPlotRecapAutoDays()
    local days = tonumber(getSettings(self).plot_recap_auto_days)
    if days == nil then return DEFAULT_AUTO_DAYS end
    return math.max(0, days)
end

-- Flat TOC as a list of { title, page, depth } sorted by page, parents first
local function getFlatToc(self)
    local raw_toc
    pcall(function()
        if self.ui and self.ui.document and self.ui.document.getToc then
            raw_toc = self.ui.document:getToc()
        end
    end)
    local flat = utils:flattenTOC(raw_toc) or {}
    local toc = {}
    for _, ch in ipairs(flat) do
        local p = tonumber(ch.page)
        if not p and ch.xpointer and self.ui.document.getPageFromXPointer then
            pcall(function() p = self.ui.document:getPageFromXPointer(ch.xpointer) end)
        end
        if p then table.insert(toc, { title = ch.title, page = p, depth = tonumber(ch.depth) or 1 }) end
    end
    table.sort(toc, function(a, b)
        if a.page ~= b.page then return a.page < b.page end
        return a.depth < b.depth
    end)
    return toc, raw_toc
end

local function normTitle(s)
    if type(s) ~= "string" then return "" end
    return s:lower():gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
end

--[[
    First page after the TOC section a timeline event summarizes, or nil when
    that section runs to the end of the book (or the book has no TOC).
    The section is the TOC entry at the event's page whose title matches the
    event; otherwise the outermost entry there, which is the safe choice: in a
    nested TOC ("Part 2" > "Chapter 5") the event may cover the whole part.
--]]
local function sectionEndPage(toc, ev_page, ev_title)
    local anchor = nil
    local want = normTitle(ev_title)
    for _, ch in ipairs(toc) do
        if ch.page == ev_page then
            if want ~= "" and normTitle(ch.title) == want then anchor = ch; break end
            if not anchor or ch.depth < anchor.depth then anchor = ch end
        end
    end
    if not anchor then
        -- Event page is not a TOC start: use the section it falls into
        for _, ch in ipairs(toc) do
            if ch.page < ev_page then anchor = ch else break end
        end
    end
    if not anchor then return nil end
    for _, ch in ipairs(toc) do
        if ch.page > ev_page and ch.depth <= anchor.depth then return ch.page end
    end
    return nil
end

--[[
    Timeline events the reader has fully read: the TOC section each event
    summarizes must end at or before the current page. The event of the
    section being read is excluded on purpose because it summarizes pages
    that are still ahead.
    Returns the event lines and the page where uncovered text begins.
--]]
function M:collectPlotRecapEvents(current_page, toc, raw_toc, cur_story)
    local lines = {}
    local covered_until = nil
    if not self.timeline or #self.timeline == 0 then return lines, nil end

    if self.assignTimelinePages and raw_toc then
        pcall(function() self:assignTimelinePages(self.timeline, raw_toc, false) end)
    end

    for _, ch in ipairs(toc) do ch.depth = ch.depth or 1 end
    local cur_chapter_idx = self.getCurrentChapterIndex and self:getCurrentChapterIndex(current_page)

    local events = {}
    for _, ev in ipairs(self.timeline) do
        local text = type(ev) == "table" and (ev.event or ev.description)
        local is_prior_book = ev.source == "series_prior" or ev.source_book ~= nil
        if type(text) == "string" and text ~= "" and text ~= "---" and not is_prior_book then
            local pg = tonumber(ev.page)
            local finished, section_end = false, nil
            if pg then
                section_end = sectionEndPage(toc, pg, ev.chapter)
                finished = section_end ~= nil and section_end <= current_page
            else
                local ci = tonumber(ev.chapter_index)
                finished = ci ~= nil and cur_chapter_idx ~= nil and ci < cur_chapter_idx
            end
            if finished and cur_story and self.isEntityInCurrentStory then
                finished = self:isEntityInCurrentStory(ev, cur_story)
            end
            if finished then
                ev._recap_end = section_end
                table.insert(events, ev)
            end
        end
    end

    table.sort(events, function(a, b)
        local pa, pb = tonumber(a.page) or 0, tonumber(b.page) or 0
        if pa ~= pb then return pa < pb end
        return (tonumber(a.chapter_index) or 0) < (tonumber(b.chapter_index) or 0)
    end)

    for _, ev in ipairs(events) do
        local chapter = (type(ev.chapter) == "string" and ev.chapter ~= "") and ev.chapter or nil
        local text = (ev.event or ev.description):gsub("%s+", " ")
        table.insert(lines, chapter and ("- " .. chapter .. ": " .. text) or ("- " .. text))
        local e = ev._recap_end
        if e and (not covered_until or e > covered_until) then covered_until = e end
        ev._recap_end = nil
    end
    return lines, covered_until
end

--[[
    Builds the prompt context for the recap. Returns nil plus an error key
    when there is nothing to summarize.
--]]
function M:buildPlotRecapContext(current_page)
    if not self.ui or not self.ui.document then return nil, "plot_recap_no_text" end
    current_page = current_page or self:getCurrentDocPage()

    local cur_story = nil
    if self.isAnthologyMode and self:isAnthologyMode() and self.getCurrentStory then
        local ok, story = pcall(function() return self:getCurrentStory(current_page) end)
        if ok and type(story) == "table" then cur_story = story end
    end

    local toc, raw_toc = getFlatToc(self)
    local event_lines, covered_until = self:collectPlotRecapEvents(current_page, toc, raw_toc, cur_story)

    -- Raw text starts where the timeline coverage ends, so chapters read since
    -- the last X-Ray fetch are not lost. Without a timeline it starts at the
    -- beginning of the book (getTextForAnalysis keeps the most recent part).
    local text_start = nil
    local budget = TEXT_BUDGET_TEXT_ONLY
    if #event_lines > 0 then
        budget = TEXT_BUDGET_WITH_TIMELINE
        text_start = covered_until
    end

    if not self.chapter_analyzer then
        local ChapterAnalyzer = require(plugin_path .. "xray_chapteranalyzer")
        self.chapter_analyzer = ChapterAnalyzer:new{ plugin = self }
    end
    local story_text = nil
    pcall(function()
        story_text = self.chapter_analyzer:getTextForAnalysis(self.ui, budget, nil, current_page, text_start, nil, cur_story)
    end)
    if type(story_text) ~= "string" then story_text = "" end
    story_text = story_text:gsub("^%s+", ""):gsub("%s+$", "")

    if #event_lines == 0 and #story_text < 200 then
        return nil, "plot_recap_no_text"
    end

    return {
        recap_events = (#event_lines > 0) and table.concat(event_lines, "\n") or "None available. Rely on the story text below.",
        recap_text = (story_text ~= "") and story_text or "None available.",
        recap_length = LENGTH_GUIDANCE[self:getPlotRecapLength()],
        story_title = cur_story and cur_story.story_title or nil,
        used_timeline = #event_lines > 0,
    }
end

local function closeDialog(dlg)
    if dlg then
        dlg.tap_close_callback = nil
        UIManager:close(dlg)
    end
end

local function showMessageDialog(self, text)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dlg
    dlg = ButtonDialog:new{
        modal = true,
        title = text,
        buttons = {{{ text = (self.loc:t("ok") or "OK"), callback = function() UIManager:close(dlg) end }}},
    }
    UIManager:show(dlg)
end

-- Entry point from the menu: shows a fresh cached recap or generates a new one
function M:showPlotRecap(force_refresh)
    if self.destroyed or not self.ui or not self.ui.document then return end
    local current_page = self:getCurrentDocPage()
    local cached = (self.book_data and self.book_data.plot_recap) or self._plot_recap_session
    if not force_refresh and type(cached) == "table" and type(cached.text) == "string" and cached.text ~= "" then
        local cp = tonumber(cached.page)
        -- Never reuse a recap written further into the book than the reader is now
        if cp and cp <= current_page and current_page - cp <= CACHE_REUSE_PAGES
            and cached.length == self:getPlotRecapLength() then
            self:displayPlotRecap(cached)
            return
        end
    end
    self:fetchPlotRecap(current_page)
end

function M:fetchPlotRecap(current_page)
    if self.destroyed or not self.ui or not self.ui.document then return end

    if self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid) then
        self:cancelActiveAIRequest("Previous AI request replaced by plot recap")
    end
    if not self.ai_helper then
        local AIHelper = require(plugin_path .. "xray_aihelper")
        self.ai_helper = AIHelper
        self.ai_helper:init(self.path)
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end
    if not self.ai_helper:hasApiKey() then
        showMessageDialog(self, (self.loc:t("error_no_api_key") or "API Key Required"))
        return
    end

    current_page = current_page or self:getCurrentDocPage()
    if current_page < MIN_RECAP_PAGE then
        showMessageDialog(self, (self.loc:t("plot_recap_too_early") or "You have only just started this book. There is nothing to recap yet."))
        return
    end

    local props = self.ui.document:getProps() or {}
    local title = utils:sanitizeMetadata(props.title)
    local author = utils:sanitizeMetadata(props.authors)
    local ButtonDialog = require("ui/widget/buttondialog")
    local wait_msg, request_pid, result_file
    local is_cancelled = false

    local function cancelRequest(reason)
        if is_cancelled then return end
        is_cancelled = true
        if request_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
            self.ai_helper:cancelAsyncChild(request_pid)
        end
        if result_file then pcall(os.remove, result_file) end
        if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
        closeDialog(wait_msg)
        wait_msg = nil
        if self._active_ai_cancel == cancelRequest then self._active_ai_cancel = nil end
        self:log("XRayPlugin: " .. (reason or "Plot recap cancelled"))
    end

    local function finishRequest()
        if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
        if self._active_ai_cancel == cancelRequest then self._active_ai_cancel = nil end
        closeDialog(wait_msg)
        wait_msg = nil
        if result_file then pcall(os.remove, result_file) end
    end

    local function showError(err_code, err_msg)
        local friendly_title, friendly_text = utils:getFriendlyError(err_code, err_msg, self.loc)
        local msg = friendly_title or (self.loc:t("error") or "Error")
        if friendly_text and friendly_text ~= "" then msg = msg .. "\n\n" .. friendly_text end
        showMessageDialog(self, msg)
    end

    wait_msg = ButtonDialog:new{
        modal = true,
        title = (self.loc:t("plot_recap_generating") or "Writing the story so far…") .. "\n\n" .. title,
        tap_close_callback = function() cancelRequest("Plot recap cancelled by user") end,
        buttons = {{{
            text = (self.loc:t("cancel") or "Cancel"),
            is_enter_default = true,
            callback = function() cancelRequest("Plot recap cancelled by user") end,
        }}},
    }
    self._active_ai_dialog = wait_msg
    self._active_ai_cancel = cancelRequest
    UIManager:show(wait_msg)

    -- Let the wait dialog paint before the (blocking) text extraction runs
    UIManager:scheduleIn(0.5, function()
        if is_cancelled then return end
        if self.destroyed or not self.ui or not self.ui.document then
            cancelRequest("Plot recap stopped because the document closed")
            return
        end

        local context, ctx_err = self:buildPlotRecapContext(current_page)
        if is_cancelled then return end
        if not context then
            finishRequest()
            showMessageDialog(self, self.loc:t("plot_recap_no_text") or "Could not read any text from this book to summarize.")
            return
        end

        local pid, res_file_or_err, err_msg = self.ai_helper:startAIRequest(title, author, context, "plot_recap")
        if not pid then
            finishRequest()
            showError(res_file_or_err, err_msg)
            return
        end
        request_pid = pid
        result_file = res_file_or_err

        local started_at = os.time()
        local timeout = 600
        local function poll()
            if is_cancelled then return end
            if self.destroyed or not self.ui or not self.ui.document then
                cancelRequest("Plot recap stopped because the document closed")
                return
            end
            if os.time() - started_at > timeout then
                cancelRequest("Plot recap timed out")
                showMessageDialog(self, (self.loc:t("error_timeout") or "Request timed out"))
                return
            end
            local res, err_code, res_err = self.ai_helper:checkAsyncResult(result_file, request_pid)
            if res == nil then
                UIManager:scheduleIn(1, poll)
                return
            end
            if is_cancelled then return end
            finishRequest()

            local text = type(res) == "table" and (res.recap or res.summary or res.plot_recap)
            if type(text) ~= "string" or text:match("^%s*$") then
                showError(err_code or "error_parse", res_err)
                return
            end
            text = text:gsub("\\n", "\n"):gsub("^%s+", ""):gsub("%s+$", "")

            local recap = {
                text = text,
                page = current_page,
                length = self:getPlotRecapLength(),
                generated_at = os.time(),
                used_timeline = context.used_timeline,
            }
            self:storePlotRecap(recap)
            self:displayPlotRecap(recap)
        end
        UIManager:scheduleIn(1, poll)
    end)
end

function M:storePlotRecap(recap)
    if not self.ui or not self.ui.document or not self.ui.document.file then return end
    if not self.cache_manager then
        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    end
    -- Without an X-Ray cache the recap stays in memory for this session, so a
    -- cache file holding nothing but a recap is never created.
    self._plot_recap_session = recap
    if not self.book_data then
        self.book_data = self.cache_manager:loadCache(self.ui.document.file)
        if not self.book_data then return end
    end
    self.book_data.plot_recap = recap
    if self.saveCurrentBookCache then
        self:saveCurrentBookCache(self.book_data)
    else
        self.cache_manager:asyncSaveCache(self.ui.document.file, self.book_data)
    end
end

function M:displayPlotRecap(recap)
    if not recap or type(recap.text) ~= "string" then return end
    local TextViewer = require("ui/widget/textviewer")

    local total_pages = nil
    pcall(function() total_pages = self.ui.document:getPageCount() end)
    local header_fmt = (self.loc:t("plot_recap_position") or "Up to page %d of %d")
    local header = total_pages and header_fmt:format(recap.page or 0, total_pages)
        or (self.loc:t("plot_recap_position_short") or "Up to page %d"):format(recap.page or 0)
    local body = header .. "\n\n" .. recap.text
    if recap.used_timeline == false then
        body = body .. "\n\n" .. (self.loc:t("plot_recap_text_only_note") or "Tip: fetch X-Ray data for this book to give the recap the full chapter timeline, not just the most recent pages.")
    end

    local viewer
    viewer = TextViewer:new{
        modal = true,
        title = (self.loc:t("plot_recap_title") or "Story So Far"),
        text = body,
        buttons_table = {{
            {
                text = (self.loc:t("plot_recap_regenerate") or "Regenerate"),
                callback = function()
                    UIManager:close(viewer)
                    UIManager:nextTick(function() self:showPlotRecap(true) end)
                end,
            },
            {
                text = (self.loc:t("close") or "Close"),
                is_enter_default = true,
                callback = function() UIManager:close(viewer) end,
            },
        }},
    }
    UIManager:show(viewer)
end

-- ── Automatic offer after a reading break ────────────────────────────────────

-- Called once per document open: remembers when the book was last read
function M:capturePlotRecapReadTime()
    local ds = self.ui and self.ui.doc_settings
    if not ds or type(ds.readSetting) ~= "function" then return end
    if not self._plot_recap_read_time_captured then
        self._plot_recap_prev_read_time = tonumber(ds:readSetting("xray_last_read_time"))
        self._plot_recap_read_time_captured = true
    end
end

-- Called on SaveSettings (autosave, suspend, close)
function M:recordPlotRecapReadTime()
    local ds = self.ui and self.ui.doc_settings
    if not ds or type(ds.saveSetting) ~= "function" then return end
    if not self._plot_recap_read_time_captured then self:capturePlotRecapReadTime() end
    ds:saveSetting("xray_last_read_time", os.time())
end

function M:shouldOfferPlotRecap(last_read_time, now)
    local days = self:getPlotRecapAutoDays()
    if days <= 0 or not last_read_time then return false end
    now = now or os.time()
    if now - last_read_time < days * DAY_SECONDS then return false end
    if not (self.ai_helper and self.ai_helper.hasApiKey and self.ai_helper:hasApiKey()) then return false end
    if (self:getCurrentDocPage() or 1) < MIN_RECAP_PAGE then return false end
    -- Do not interrupt an AI request or a dialog the plugin already shows
    if self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid) then return false end
    return true
end

function M:offerPlotRecap(last_read_time)
    if self.destroyed or not self.ui or not self.ui.document then return end
    if not self:shouldOfferPlotRecap(last_read_time) then return end

    local days_away = math.floor((os.time() - last_read_time) / DAY_SECONDS)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dlg
    dlg = ButtonDialog:new{
        modal = true,
        title = (self.loc:t("plot_recap_offer_title") or "Welcome back!") .. "\n\n"
            .. (self.loc:t("plot_recap_offer_text") or "You haven't read this book for %d days. Want a quick recap of the story so far?"):format(days_away),
        buttons = {
            {
                { text = (self.loc:t("plot_recap_offer_no") or "No thanks"), callback = function() UIManager:close(dlg) end },
                {
                    text = (self.loc:t("plot_recap_offer_yes") or "Show recap"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dlg)
                        UIManager:nextTick(function() self:showPlotRecap() end)
                    end,
                },
            },
            {
                {
                    text = (self.loc:t("plot_recap_offer_disable") or "Don't ask again"),
                    callback = function()
                        UIManager:close(dlg)
                        if self.ai_helper then self.ai_helper:saveSettings({ plot_recap_auto_days = 0 }) end
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
end

-- Book opened: compare with the time stored when it was last read
function M:checkPlotRecapOnOpen()
    self:capturePlotRecapReadTime()
    local prev = self._plot_recap_prev_read_time
    if not prev or self:getPlotRecapAutoDays() <= 0 then return end
    UIManager:scheduleIn(6, function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        self:offerPlotRecap(prev)
    end)
end

function M:notePlotRecapSuspend()
    self._plot_recap_suspend_time = os.time()
end

-- Device woke up with the book still open
function M:checkPlotRecapOnResume()
    local suspended_at = self._plot_recap_suspend_time
    self._plot_recap_suspend_time = nil
    if not suspended_at or self:getPlotRecapAutoDays() <= 0 then return end
    UIManager:scheduleIn(3, function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        self:offerPlotRecap(suspended_at)
    end)
end

-- ── Settings cards ──────────────────────────────────────────────────────────

function M:showPlotRecapLengthSettings()
    local XRaySettingsCard = require(plugin_path .. "xray_settings_card")
    XRaySettingsCard.show(self, {
        title = (self.loc:t("plot_recap_length_title") or "Recap Length"),
        options = {
            { text = (self.loc:t("plot_recap_length_short") or "Short (1 paragraph)"), value = "short" },
            { text = (self.loc:t("plot_recap_length_medium") or "Medium (3-4 paragraphs)"), value = "medium" },
            { text = (self.loc:t("plot_recap_length_long") or "Detailed (6-8 paragraphs)"), value = "long" },
        },
        get_current_func = function() return self:getPlotRecapLength() end,
        save_func = function(val)
            self.ai_helper:saveSettings({ plot_recap_length = val })
            UIManager:setDirty(nil, "ui")
        end,
        about_text = (self.loc:t("plot_recap_length_about") or "Controls how long the AI plot recap is. Longer recaps cover more side plots but take a bit longer to generate."),
    })
end

function M:showPlotRecapAutoSettings()
    local XRaySettingsCard = require(plugin_path .. "xray_settings_card")
    local days_fmt = (self.loc:t("plot_recap_auto_after_days") or "After %d days away")
    XRaySettingsCard.show(self, {
        title = (self.loc:t("plot_recap_auto_title") or "Offer Recap After a Break"),
        options = {
            { text = (self.loc:t("plot_recap_auto_off") or "Never (menu only)"), value = 0 },
            { text = (self.loc:t("plot_recap_auto_after_1_day") or "After 1 day away"), value = 1 },
            { text = days_fmt:format(3), value = 3 },
            { text = days_fmt:format(7), value = 7 },
            { text = days_fmt:format(14), value = 14 },
        },
        get_current_func = function() return self:getPlotRecapAutoDays() end,
        save_func = function(val)
            self.ai_helper:saveSettings({ plot_recap_auto_days = val })
            UIManager:setDirty(nil, "ui")
        end,
        about_text = (self.loc:t("plot_recap_auto_about") or "When you open a book (or wake your device) after not reading it for a while, X-Ray offers a short AI recap of the story up to where you stopped.\n\nNothing is sent to the AI unless you accept. Each recap uses [B]one[/B] AI API call."),
    })
end

return M
