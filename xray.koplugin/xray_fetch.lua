-- X-Ray AI Fetching and Network Functions

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local InputDialog = require("ui/widget/inputdialog")
local logger = require("logger")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")
local conductor = require(plugin_path .. "xray_conductor")
local Evidence = require(plugin_path .. "xray_evidence")
local XRayLogger = require(plugin_path .. "xray_logger")

local function log(msg)
    pcall(function()
        if type(XRayLogger) == "table" and XRayLogger.log then XRayLogger:log(msg)
        elseif type(logger) == "table" and logger.log then logger:log(msg)
        elseif type(logger) == "function" then logger(msg) end
    end)
end

local function warn(msg)
    pcall(function()
        if type(XRayLogger) == "table" and XRayLogger.warn then XRayLogger:warn(msg)
        elseif type(logger) == "table" and logger.warn then logger.warn(msg)
        elseif type(logger) == "function" then logger(msg) end
    end)
end

local function bookHasEntities(b, sm)
    if not b or type(b) ~= "table" then return false end
    if sm and sm.hasBookEntities then return sm.hasBookEntities(b) end
    if SeriesManager and SeriesManager.hasBookEntities then return SeriesManager.hasBookEntities(b) end
    return ((b.characters and #b.characters > 0) or
            (b.locations and #b.locations > 0) or
            (b.terms and #b.terms > 0) or
            (b.timeline and #b.timeline > 0)) and true or false
end

local function _truncateSafe(text, limit)
    return (utils:getTruncatedText(text, limit))
end

local function _getCurrentPage(plugin)
    return utils:getCurrentPage(plugin)
end

local function _locText(plugin, key, fallback)
    if plugin and plugin.loc and plugin.loc.t then
        local text = plugin.loc:t(key)
        if text and text ~= key then return text end
    end
    return fallback
end

-- Background chapter work should stay readable without blocking the page.
local function _chapterScanToast(text, timeout)
    if not text or text == "" then return end
    if not text:find("^X%-Ray") then text = "X-Ray: " .. text end -- always say who speaks
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification then
        UIManager:show(Notification:new{ text = text, timeout = timeout or 3 })
        return
    end
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 3 })
end

local M = {}

log("XRayFetch BUILD force-assign-1705")

-- Some call paths pass a plugin/self that predates the hash-index helpers; attach
-- the module implementations so fast lookups and index rebuilds always work.
local FETCH_FUNCTION_NAMES = {
    "mergeSequentialChapterDelta",
    "queueSequentialChapterScan",
    "findEntityFast",
    "rebuildEntityIndex",
    "indexNewEntity",
}

-- Some call paths pass a plugin/self that predates the hash-index helpers or holds
-- stale copies of these functions; pin the current module implementations so the
-- merge always uses the index builders and never hits a nil method.
local function ensure_entity_helpers(self)
    if type(self) ~= "table" then return end
    log(string.format("XRayFetch ENSURE self=%s M.index=%s self.index=%s M.rebuild=%s self.rebuild=%s",
        tostring(self), tostring(M.indexNewEntity ~= nil), tostring(self.indexNewEntity ~= nil),
        tostring(M.rebuildEntityIndex ~= nil), tostring(self.rebuildEntityIndex ~= nil)))
    local changed = 0
    for _, k in ipairs(FETCH_FUNCTION_NAMES) do
        local v = M[k]
        if type(v) == "function" and self[k] ~= v then
            self[k] = v
            changed = changed + 1
        end
    end
    if changed > 0 and self.log then
        self:log(string.format("XRayPlugin: Refreshed %d fetch functions on self", changed))
    end
end

function M:isRequestTimedOut(started_at, timeout_seconds)
    return os.difftime(os.time(), started_at or os.time()) >= timeout_seconds
end

-- Something else needs the place, or nobody is there any more. The request goes on and its
-- answer is kept. A reader who presses Cancel goes through the request's own button instead.
function M:cancelActiveAIRequest(reason)
    if self.ai_helper and self.ai_helper.keepAnswers then
        self.ai_helper:keepAnswers(function() self:leaveActiveAIRequest(reason) end)
    else
        self:leaveActiveAIRequest(reason)
    end
end

function M:leaveActiveAIRequest(reason)
    if self._active_ai_cancel then
        local ok, err = pcall(self._active_ai_cancel, reason or "AI request cancelled")
        if not ok then
            self:log("XRayPlugin: Active AI cancellation callback failed: " .. tostring(err))
        end
    end
    -- The registered callback may be stale or may have failed before reaching
    -- its owned child. A global lifecycle cancellation must not leave whatever
    -- child the helper currently owns running.
    if self.ai_helper and self.ai_helper._async_child_pid then
        self.ai_helper:cancelAsyncChild()
    end
    if self._active_sequential_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
        self.ai_helper:cancelAsyncChild(self._active_sequential_pid)
        self._active_sequential_pid = nil
    end
    self._active_ai_cancel = nil
    if self._active_ai_dialog then
        UIManager:close(self._active_ai_dialog)
        self._active_ai_dialog = nil
    end
    self._active_fetch_generation = nil
    self.bg_fetch_active = false
    self.bg_fetch_pending = false
end

-- Frees the AI helper for something the reader just asked for by stopping
-- background work. Returns false if the reader's own request is still running.
function M:stopBackgroundAIForManualRequest()
    if self._active_ai_dialog or self._timeline_job or self._timeline_summary_job
        or (self.isGraphAnalyzeActive and self:isGraphAnalyzeActive())
        or (self._graph_analyze_job and self._graph_analyze_job.running)
        or (self.is_sequential_scan_active and self.active_sequential_is_manual) then
        return false
    end
    if self.clearPendingBackgroundFetch then self:clearPendingBackgroundFetch() end
    if self.is_sequential_scan_active and not self.active_sequential_user_requested and self.cancelSequentialChapterScan then
        self:cancelSequentialChapterScan(true)
    end
    -- The rebuild stays queued on its entry and runs again later
    if self.cancelEntityRebuild then
        if self.ai_helper and self.ai_helper.keepAnswers then
            self.ai_helper:keepAnswers(function() self:cancelEntityRebuild() end)
        else
            self:cancelEntityRebuild()
        end
    end
    if self.bg_fetch_active or (self.ai_helper and self.ai_helper._async_child_pid) then
        self:cancelActiveAIRequest("Background request replaced by a manual one")
    end
    return not (self.ai_helper and self.ai_helper._async_child_pid)
end

-- Whether the timeline tells this chapter: { title, page, index in `toc` }. The page of an event
-- belongs to the layout it was made in, so it only tells apart chapters of the same name. Else a
-- scanned chapter looked missing after a change of layout, and was sent to the AI, and paid for, again.
function M:chapterHasEvent(entry, toc)
    local norm = self:normalizeChapterName(entry.title)
    local namesakes = 0
    for _, other in ipairs(toc or {}) do
        if self:normalizeChapterName(other.title or "") == norm then namesakes = namesakes + 1 end
    end
    local number = self.narrativeChapterForTocIndex and self:narrativeChapterForTocIndex(entry.index)
    for _, ev in ipairs(self.timeline or {}) do
        if self:normalizeChapterName(ev.chapter or "") == norm
            and (not ev.page or ev.page == entry.page or namesakes <= 1 or (number and tonumber(ev.chapter_index) == number)) then
            return true
        end
    end
    return false
end

local function sanitizeMetadata(val)
    return utils:sanitizeMetadata(val)
end

function M:fetchFromAI()
    require("ui/network/manager"):runWhenOnline(function() 
        if self.destroyed or not self.ui or not self.ui.document then return end
        local current_page = self.ui:getCurrentPage()
        local total_pages = (type(self.ui.document.getPageCount) == "function" and self.ui.document:getPageCount()) or 1
        local reading_percent = math.floor((current_page / total_pages) * 100)
        local spoiler_setting = self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
        
        if spoiler_setting == "full_book" then
            self:continueWithFetch(100)
        else
            self:continueWithFetch(reading_percent)
        end
    end)
end

function M:updateFromAI()
    require("ui/network/manager"):runWhenOnline(function() 
        if self.destroyed or not self.ui or not self.ui.document then return end
        local current_page = self.ui:getCurrentPage()
        local total_pages = (type(self.ui.document.getPageCount) == "function" and self.ui.document:getPageCount()) or 1
        local reading_percent = math.floor((current_page / total_pages) * 100)
        local spoiler_setting = self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
        
        local last_fetch_page = nil
        if self.book_data and self.book_data.last_fetch_page then
            last_fetch_page = self.book_data.last_fetch_page
        end
        self:log("XRayPlugin: updateFromAI - last_fetch_page=" .. tostring(last_fetch_page))
        
        if spoiler_setting == "full_book" then
            self:continueWithFetch(100, true)
        else
            self:continueWithFetch(reading_percent, true, last_fetch_page)
        end
    end)
end

-- `opts.passage`: the text the words were selected in, when it is not the page being read but the
-- description on the sheet of `opts.sheet`.
-- The passage says who or what it is; a little of the story around it is enough
local LOOKUP_SAMPLES = 12000
local LOOKUP_POLL = 0.5

-- What the reader looks at: the widget on top, notices left out
local function _widgetInFront()
    local stack = UIManager._window_stack
    for i = type(stack) == "table" and #stack or 0, 1, -1 do
        local widget = stack[i].widget
        if widget and not widget.toast and not widget.invisible then return widget end
    end
end

-- The AI answers while the reader goes on reading. The sheet opens if they are still where they
-- asked; elsewhere a notice says it is ready. A second word waits for the first.
function M:fetchSingleWord(text, pos0, pos1, opts)
    opts = opts or {}
    if type(text) == "table" then
        text = text.text or text.word or text.selection_text or ""
    end
    text = tostring(text or "")

    require("ui/network/manager"):runWhenOnline(function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end

        if self._word_lookup then
            self._word_lookups = self._word_lookups or {}
            local known = self._word_lookup == text
            for _, waiting in ipairs(self._word_lookups) do known = known or waiting.text == text end
            if not known then
                local later = { at_page = _getCurrentPage(self) }
                for k, v in pairs(opts) do later[k] = v end
                table.insert(self._word_lookups, { text = text, pos0 = pos0, pos1 = pos1, opts = later })
            end
            _chapterScanToast(_locText(self, "lookup_started", "Looking for “%s”… You can go on reading."):format(_truncateSafe(text, 30)), 3)
            return
        end

        if self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid) then
            self:cancelActiveAIRequest("Previous AI request replaced by single word lookup")
        end
        
        local current_page = opts.at_page or _getCurrentPage(self)
        local total_pages = (type(self.ui.document.getPageCount) == "function" and self.ui.document:getPageCount()) or 1
        local reading_percent = math.floor((current_page / math.max(1, total_pages)) * 100)
        local spoiler_setting = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
        
        local limit_percent = reading_percent
        if spoiler_setting == "full_book" then limit_percent = 100 end

        if self.ai_helper and type(self.ai_helper.hasApiKey) == "function" and not self.ai_helper:hasApiKey() then
            if self.showWelcomeCard then
                self:showWelcomeCard()
            else
                local ButtonDialog = require("ui/widget/buttondialog")
                local title, text_msg = utils:getFriendlyError("error_api", "invalid api key", self.loc)
                local err_dlg
                err_dlg = ButtonDialog:new{
                    modal = true,
                    title = title .. "\n\n" .. text_msg,
                    text = text_msg,
                    buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_dlg then UIManager:close(err_dlg) end end }}}
                }
                UIManager:show(err_dlg)
            end
            return
        end

        local request_pid
        local result_file
        local is_cancelled = false
        local in_front = _widgetInFront()
        self._word_lookup = text
        local function finished()
            if self._word_lookup ~= text then return end
            self._word_lookup = nil
            local waiting = self._word_lookups and table.remove(self._word_lookups, 1)
            if waiting and not self.destroyed then
                UIManager:scheduleIn(0.5, function()
                    if not self.destroyed then self:fetchSingleWord(waiting.text, waiting.pos0, waiting.pos1, waiting.opts) end
                end)
            end
        end
        local function cancelLookup(reason, notify_user)
            if is_cancelled then return end
            is_cancelled = true
            if request_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                self.ai_helper:cancelAsyncChild(request_pid)
            end
            if result_file then pcall(function() os.remove(result_file) end) end
            if self._active_ai_cancel == cancelLookup then self._active_ai_cancel = nil end
            finished()
            self:log("XRayPlugin: " .. (reason or "Single word lookup cancelled"))
            if notify_user then
                UIManager:show(InfoMessage:new{ text = notify_user, timeout = 5 })
            end
        end
        self._active_ai_cancel = cancelLookup
        _chapterScanToast(_locText(self, "lookup_started", "Looking for “%s”… You can go on reading."):format(_truncateSafe(text, 30)), 3)
        UIManager:forceRePaint()

        -- First tick: just let the dialog fully render, then yield back to event loop.
        -- Second tick: start the actual work. This two-step approach ensures the progress
        -- bar borders are fully committed to screen before the CPU starts blocking.
        UIManager:scheduleIn(0.3, function()
            if is_cancelled then return end
            if self.destroyed or not self.ui or not self.ui.document then
                cancelLookup("Single word lookup cancelled because the document or plugin is unavailable", self.loc and self.loc:t("document_unavailable") or "Document unavailable")
                return
            end
            UIManager:scheduleIn(0.3, function()
            if is_cancelled then return end
            if self.destroyed or not self.ui or not self.ui.document then
                cancelLookup("Single word lookup cancelled because the document or plugin is unavailable", self.loc and self.loc:t("document_unavailable") or "Document unavailable")
                return
            end
            if not self.chapter_analyzer then self.chapter_analyzer = require(plugin_path .. "xray_chapteranalyzer"):new() end
            
            local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
            local current_story = is_anthology and self:getCurrentStory(current_page) or nil

            -- 1. Distributed chapter samples (Start/Mid/End of each chapter up to current)
            local samples, chapter_titles = self.chapter_analyzer:getDetailedChapterSamples(
                self.ui, 100, LOOKUP_SAMPLES, limit_percent == 100, nil, nil, current_page, current_story)
            
            -- 2. Immediate book text (Previous and Current page for maximum context relevance)
            local end_page = self.chapter_analyzer:getEndPageForCurrentPage(self.ui, current_page)
            local start_page = math.max(1, current_page - 1)
            if current_story then
                start_page = math.max(start_page, current_story.start_page)
                end_page = math.min(end_page, current_story.end_page)
            end
            local raw_book_text = opts.passage or self.chapter_analyzer:getTextFromPageRange(self.ui, start_page, end_page, 25000) or ""
            local book_text = raw_book_text
            -- #150: Clamp single-word lookup text so it doesn't leak remainder of the page beyond the target
            if text and text ~= "" and #raw_book_text > 0 then
                if self.personLookupRules then
                    book_text = require(plugin_path .. "xray_person_lookup").clampPassage(raw_book_text, text)
                else
                    local s_pos = raw_book_text:lower():find(text:lower(), 1, true)
                    if s_pos then
                        book_text = raw_book_text:sub(1, math.min(#raw_book_text, s_pos + #text + 200))
                    end
                end
            end
            local passage = book_text
            
            local context_prefix = "SEARCH TARGET: \"" .. text .. "\"\n"
                .. "IMPORTANT: The reader highlighted exactly this text. It IS a meaningful term from this book.\n"
                .. "Even if the exact phrase does not appear in the page samples below, it was highlighted on the reader's current page. Treat it as a valid term and provide its definition.\n\n"
            if opts.passage then
                context_prefix = "SEARCH TARGET: \"" .. text .. "\"\n"
                    .. "The reader selected exactly this text in the notes about \"" .. tostring(opts.sheet or "") .. "\", given below. "
                    .. "It is a meaningful name or term of this book. Say who or what it is there.\n\n"
            end
            book_text = context_prefix .. (book_text or "")
            
            -- Always inject a direct reference to ensure the AI validates the term
            if book_text and text ~= "" then
                book_text = book_text .. "\n\n[TERM HIGHLIGHTED BY READER — MUST DEFINE]: \"" .. text .. "\""
            end
            
            self:log("fetchSingleWord: extracted book_text length: " .. tostring(book_text and #book_text or 0))
            
            local context = {
                reading_percent = limit_percent,
                chapter_samples = samples,
                book_text = book_text,
                story_title = current_story and current_story.story_title or nil,
                story_id = current_story and current_story.story_id or nil,
                reader_corrections = self.getReaderCorrections
                    and self:getReaderCorrections(current_story and current_story.story_id),
            }
            if self.personLookupRules then
                local ok_rules, rules = pcall(self.personLookupRules, self, text, passage)
                if ok_rules then
                    context.person_rules = rules
                else
                    self:log("XRayPlugin: person lookup rules failed: " .. tostring(rules))
                end
            end

            local DataStorage = require("datastorage")
            local settings_xray_dir = DataStorage:getSettingsDir() .. "/xray"
            
            -- Clean up orphaned fetch files
            pcall(function()
                local ok, lfs = pcall(require, "libs/libkoreader-lfs")
                if not ok or type(lfs) ~= "table" then
                    ok, lfs = pcall(require, "lfs")
                end
                if ok and lfs and lfs.dir then
                    for file in lfs.dir(settings_xray_dir) do
                        if file:find("^sw_fetch_.*%.json$") then
                            os.remove(settings_xray_dir .. "/" .. file)
                        end
                    end
                end
            end)

            if is_cancelled then return end
            if self.destroyed or not self.ui or not self.ui.document then
                cancelLookup("Single word lookup cancelled because the document or plugin is unavailable", self.loc and self.loc:t("document_unavailable") or "Document unavailable")
                return
            end

            -- Cancel any existing background fetch child before starting targeted inline fetch
            if self.ai_helper and self.ai_helper._async_child_pid then
                local function leave() self.ai_helper:cancelAsyncChild() end
                if self.ai_helper.keepAnswers then self.ai_helper:keepAnswers(leave) else leave() end
            end

            result_file = settings_xray_dir .. "/sw_fetch_" .. tostring(os.time()) .. ".json"
            local pid, err_code, err_msg = self.ai_helper:lookupSingleWordAsync(text, context, result_file)
            request_pid = pid
            if not request_pid then
                if self._active_ai_cancel == cancelLookup then self._active_ai_cancel = nil end
                finished()
                self:log("XRayPlugin: Failed to start async lookup: " .. tostring(err_msg or err_code))
                local ButtonDialog = require("ui/widget/buttondialog")
                local title, text_msg = utils:getFriendlyError(err_code or "error_api", err_msg or "Failed to start background process", self.loc)
                local err_dlg
                err_dlg = ButtonDialog:new{
                    modal = true,
                    title = title .. "\n\n" .. text_msg,
                    text = text_msg,
                    buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_dlg then UIManager:close(err_dlg) end end }}}
                }
                UIManager:show(err_dlg)
                return
            end

            local request_started_at = os.time()
            local request_timeout = 300
            local function poll()
                if is_cancelled then return end
                if self.destroyed or not self.ui or not self.ui.document then
                    cancelLookup("Single word lookup cancelled because the document or plugin is unavailable", self.loc and self.loc:t("document_unavailable") or "Document unavailable")
                    return
                end

                if not self.ai_helper or not self.ai_helper.checkAsyncResult then
                    cancelLookup("Single word lookup stopped because the AI helper is unavailable", self.loc and self.loc:t("error_api") or "AI service unavailable")
                    return
                end
                local data, p_err_code, p_err_msg = self.ai_helper:checkAsyncResult(result_file, request_pid)
                if data == nil then
                    if not self:isRequestTimedOut(request_started_at, request_timeout) then
                        UIManager:scheduleIn(LOOKUP_POLL, poll)
                    else
                        cancelLookup("Single word lookup timed out")
                        local ButtonDialog = require("ui/widget/buttondialog")
                        local title, text_msg = utils:getFriendlyError("error_timeout", nil, self.loc)
                        local err_dlg
                        err_dlg = ButtonDialog:new{
                            modal = true,
                            title = title .. "\n\n" .. text_msg,
                            text = text_msg,
                            buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_dlg then UIManager:close(err_dlg) end end }}}
                        }
                        UIManager:show(err_dlg)
                    end
                elseif data == false then
                    if self._active_ai_cancel == cancelLookup then self._active_ai_cancel = nil end
                    finished()
                    self:log("XRayPlugin: Single word lookup failed: " .. tostring(p_err_msg))
                    local ButtonDialog = require("ui/widget/buttondialog")
                    local title, text_msg = utils:getFriendlyError(p_err_code, p_err_msg, self.loc)
                    local err_dlg
                    err_dlg = ButtonDialog:new{
                        modal = true,
                        title = title .. "\n\n" .. text_msg,
                        text = text_msg,
                        buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_dlg then UIManager:close(err_dlg) end end }}}
                    }
                    UIManager:show(err_dlg)
                else
                    if self._active_ai_cancel == cancelLookup then self._active_ai_cancel = nil end
                    if type(data) == "table" then data.passage = passage end
                    local still_there = _widgetInFront() == in_front and _getCurrentPage(self) == current_page
                    local ok, err = pcall(self._processSingleWordResult, self, data, text, book_text, current_page, not still_there)
                    finished()
                    if not ok then error(err, 0) end
                end
            end
            UIManager:scheduleIn(LOOKUP_POLL, poll)
            end) -- end inner scheduleIn(0.3)
        end) -- end outer scheduleIn(0.3)
    end)
end

-- `quietly`: the reader is doing something else, a notice is enough
function M:_processSingleWordResult(result, text, book_text, current_page, quietly)
    if self.destroyed or not self.ui or not self.ui.document then return end
    local safe_text = type(text) == "string" and text or tostring(text or "")
    if type(result) ~= "table" then
        local err = self.loc:t("entity_not_found", safe_text:sub(1, 20))
        UIManager:show(InfoMessage:new{ text = err, timeout = 5 })
        return
    end

    if result.is_valid == true or result.is_valid == "true" then
        local item = result.item
        local raw_type = tostring(result.type or ""):lower():gsub("%s+", "_")
        local item_type = raw_type
        if item_type == "historical" or item_type == "historicalfigure" then
            item_type = "historical_figure"
        end
        if type(item) ~= "table" or not item.name then
            local err = result.error_message or self.loc:t("entity_not_found", safe_text:sub(1, 20))
            UIManager:show(InfoMessage:new{ text = err, timeout = 5 })
            return
        end
        
        -- Ensure tables exist before trying to merge
        self.characters = self.characters or {}
        self.locations = self.locations or {}
        self.historical_figures = self.historical_figures or {}
        self.terms = self.terms or {}

        -- The companion graph is built from characters. A person the reader
        -- asked to analyze must be stored as a character, even if the model
        -- labels a real historical person as a historical figure.
        if item_type == "historical_figure" then
            if (not item.description or item.description == "") and item.biography then
                item.description = item.biography
            end
            item_type = "character"
        end
        if item_type == "character" then
            if type(item.aliases) ~= "table" then item.aliases = {} end
            if type(text) == "string" and text ~= "" and (item.name or ""):lower() ~= text:lower() then
                local seen_alias = false
                for _, alias in ipairs(item.aliases) do
                    if tostring(alias):lower() == text:lower() then
                        seen_alias = true
                        break
                    end
                end
                if not seen_alias then table.insert(item.aliases, text) end
            end
        end

        -- Merge into our tables
        local target_list
        if item_type == "character" then
            target_list = self.characters
        elseif item_type == "location" then
            target_list = self.locations
        elseif item_type == "historical_figure" then
            target_list = self.historical_figures
        elseif item_type == "term" then
            target_list = self.terms
        end

        if target_list then
            local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
            local current_story = is_anthology and self:getCurrentStory(current_page) or nil
            if is_anthology and current_story then
                item.story_id = item.story_id or current_story.story_id
                item.story_title = item.story_title or current_story.story_title
            end

            -- Resolve current chapter title for history tracking
            local chapter_title = nil
            if self.ui and self.ui.document and current_page then
                local toc = utils:flattenTOC(self.ui.document:getToc())
                if toc then
                    local max_p = -1
                    for _, entry in ipairs(toc) do
                        if entry.page then
                            local p = tonumber(entry.page)
                            if p and p <= current_page and p >= max_p then
                                max_p = p
                                chapter_title = entry.title
                            end
                        end
                    end
                end
            end

            local category = item_type == "historical_figure" and "historical_figures" or (item_type .. "s")
            if self.applyNameChoices then
                item = self:applyNameChoices({ item }, category, item.story_id)[1]
            end
            if self.restoreDeletedByLookup then
                self:restoreDeletedByLookup(item, category, item.story_id)
            end

            -- Where the reader is. A page alone would mean another passage in another layout.
            local here = self._buildGateForPage and current_page and self:_buildGateForPage(current_page)
                or { chapter_index = self.getCurrentChapterIndex and self:getCurrentChapterIndex(current_page) or 1,
                    page_hint = current_page, chapter_pct = 0.0 }
            here.book_index = tonumber(self.book_data and (self.book_data.series_index or self.book_data.book_index))
            local held_death
            local answered_names = { item.name, text }
            local is_looked_up_person = item_type == "character" and self.findLookedUpPerson ~= nil
            if is_looked_up_person then
                local PersonLookup = require(plugin_path .. "xray_person_lookup")
                held_death = PersonLookup.tidyAnswer(item, result.passage, safe_text, PersonLookup.storyYear(self))
                local known = self:findLookedUpPerson(item, safe_text)
                if known then item.name = known.name end
            end
            local function copyGate()
                local copy = {}
                for k, v in pairs(here) do copy[k] = v end
                return copy
            end

            -- Check if already exists (case-insensitive)
            local found = false
            local entry = item
            for _, existing in ipairs(target_list) do
                local name_match = (existing.name or ""):lower() == (item.name or ""):lower()
                local story_match = true
                if is_anthology and current_story then
                    local ex_st = existing.story_id or (self.resolveEntityStory and self:resolveEntityStory(existing))
                    story_match = (ex_st == (item.story_id or current_story.story_id))
                end
                if name_match and story_match then
                    local cur_chap = 1
                    if self.getCurrentChapterIndex then
                        cur_chap = self:getCurrentChapterIndex() or 1
                    end
                    local preserved_states = existing.states
                    -- Update description/role while preserving states table if present
                    for k, v in pairs(item) do
                        -- The other fields of a person are completed below, never replaced
                        local replaces = not is_looked_up_person or k == "role" or k == "description"
                            or k == "status" or k == "story_id" or k == "story_title"
                        if replaces and (k ~= "states" or not preserved_states) then
                            existing[k] = v
                        end
                    end
                    existing.states = preserved_states
                    entry = existing

                    if existing.states and #existing.states > 0 then
                        local has_unlocked = false
                        for _, st in ipairs(existing.states) do
                            if self:isPositionGateUnlocked(st, cur_chap, current_page) then
                                has_unlocked = true
                                break
                            end
                        end
                        if not has_unlocked then
                            local desc_k = item_type == "historical_figure" and "biography" or "description"
                            local sw_desc = item[desc_k] or item.description or ""
                            local new_st = {
                                chapter_index = cur_chap,
                                chapter_title = chapter_title or ("Chapter " .. tostring(cur_chap)),
                                page_hint = current_page,
                                chapter_pct = here.chapter_pct,
                                ch_start_page = here.ch_start_page,
                                ch_end_page = here.ch_end_page,
                                role = item.role or existing.role or "Character",
                                status = item.status or existing.status or "alive",
                                description = sw_desc,
                                evidence = "Lookup at page " .. tostring(current_page)
                            }
                            table.insert(existing.states, 1, new_st)
                        end
                    end
                    if existing.visible_from and not self:isPositionGateUnlocked(existing.visible_from, cur_chap, current_page) then
                        existing.visible_from = copyGate()
                        -- A later chapter had been noted as the first mention
                        if item.first_mention then existing.first_mention = item.first_mention end
                    end
                    if is_looked_up_person then
                        existing.aliases = type(existing.aliases) == "table" and existing.aliases or {}
                        for _, alias in ipairs(item.aliases or {}) do
                            local key, known_alias = utils.nameKey(alias), utils.nameKey(alias) == utils.nameKey(existing.name)
                            for _, own in ipairs(existing.aliases) do
                                if utils.nameKey(own) == key then known_alias = true end
                            end
                            if not known_alias then table.insert(existing.aliases, alias) end
                        end
                        local gates = existing.alias_visible_from
                        local alias_gate = type(gates) == "table" and gates[safe_text:lower()]
                        if alias_gate and not self:isPositionGateUnlocked(alias_gate, cur_chap, current_page) then
                            gates[safe_text:lower()] = copyGate()
                        end
                        require(plugin_path .. "xray_rich_fields").mergeCharacterRichFields(existing, item, copyGate())
                    end
                    
                    -- Record history for single word lookup
                    local desc_key = item_type == "historical_figure" and "biography" or "description"
                    if existing[desc_key] and existing[desc_key] ~= "" then
                        existing.history = existing.history or {}
                        local dup = false
                        for _, entry in ipairs(existing.history) do
                            if entry.page == current_page then
                                entry[desc_key] = existing[desc_key]
                                entry.chapter = chapter_title or entry.chapter
                                dup = true; break
                            end
                        end
                        if not dup then
                            local hist_entry = { page = current_page, chapter = chapter_title or "",
                                chapter_index = here.chapter_index, ch_start_page = here.ch_start_page, ch_end_page = here.ch_end_page }
                            hist_entry[desc_key] = existing[desc_key]
                            table.insert(existing.history, hist_entry)
                        end
                    end
                    found = true
                    break
                end
            end
            if not found then
                local desc_key = item_type == "historical_figure" and "biography" or "description"
                if item[desc_key] and item[desc_key] ~= "" then
                    local hist_entry = { page = current_page, chapter = chapter_title or "",
                        chapter_index = here.chapter_index, ch_start_page = here.ch_start_page, ch_end_page = here.ch_end_page }
                    hist_entry[desc_key] = item[desc_key]
                    item.history = { hist_entry }
                end
                -- Current-book characters without a gate stay off the companion graph.
                if item_type == "character" and type(item.visible_from) ~= "table" then
                    item.visible_from = copyGate()
                end
                table.insert(target_list, item)
            end
            
            if is_looked_up_person then
                self:holdDeath(entry, held_death, here)
                self:joinSamePerson(entry)
            end
            -- Visibility is remembered per page, and this page has just changed
            self._visibility_cache = nil

            target_list = self:deduplicateByName(target_list, "name")
            if item_type == "character" then
                self.characters = target_list
            elseif item_type == "location" then
                self.locations = target_list
            elseif item_type == "historical_figure" then
                self.historical_figures = target_list
            elseif item_type == "term" then
                self.terms = target_list
            end

            -- Sort and save cache
            self:sortDataByFrequency(target_list, book_text, "name")
            if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
            
            local doc_file = self.ui and self.ui.document and self.ui.document.file
            if not self.book_data then
                self.book_data = (doc_file and self.cache_manager:loadCache(doc_file)) or {}
            end
            local updated = self.book_data
            updated.characters = self.characters
            updated.locations = self.locations
            updated.historical_figures = self.historical_figures
            updated.terms = self.terms
            updated.timeline = self.timeline
            updated.book_type = self.book_type or updated.book_type
            updated.author_info = self.author_info or updated.author_info
            updated.images = (self.images and #self.images > 0 and self.images) or updated.images or (self.book_data and self.book_data.images)
            updated.last_fetch_page = updated.last_fetch_page
            
            if is_looked_up_person and self.addLookupRelations then
                local ok_links, err_links = pcall(function()
                    self:addLookupRelations(result.relations, entry, answered_names, here)
                end)
                if not ok_links then self:log("XRayPlugin: links of the looked up person not saved: " .. tostring(err_links)) end
            end

            if doc_file then
                self.cache_manager:asyncSaveCache(doc_file, updated)
            end
            if self.scheduleCompanionSync then
                pcall(function() self:scheduleCompanionSync() end)
            end
            item = entry
            require(plugin_path .. "xray_reader_words").choose(self, text, item, item_type, { page = current_page, no_search = true })

            -- Update entity underlines for the newly fetched entity if feature is enabled
            local settings = self.ai_helper and self.ai_helper.settings or {}
            if settings.entity_footnotes_enabled == true then
                if self.addEntityToUnderlines then
                    self:addEntityToUnderlines(item, item_type)
                elseif self.scanBookForEntities then
                    self:scanBookForEntities()
                end
            end
        end
        
        -- Always show result if it's valid, even if it didn't merge into a target_list
        if quietly then
            _chapterScanToast(_locText(self, "lookup_ready", "“%s” is ready: tap the word to open its sheet."):format(_truncateSafe(item.name, 30)), 5)
        else
            self.lookup_manager:showResult(item, item_type, { lookup_text = text, page = current_page })
        end
    else
        local err = result.error_message or self.loc:t("entity_not_found", safe_text:sub(1, 20))
        UIManager:show(InfoMessage:new{ text = err, timeout = 5 })
    end
end

function M:continueWithFetch(reading_percent, is_update, last_fetch_page, is_silent, batch_end_page, on_complete_cb)
    local completed = false
    local function notifyComplete(success, err_code, err_msg)
        if completed then return end
        completed = true
        if is_silent and self._auto_chapter_fetch_announced then
            self._auto_chapter_fetch_announced = nil
            if success then
                _chapterScanToast(_locText(self, "auto_chapter_fetch_done",
                    "Chapter extraction finished."))
            elseif err_code ~= "ALREADY_COVERED" and err_code ~= "cancelled" then
                _chapterScanToast(_locText(self, "auto_chapter_fetch_failed",
                    "Chapter extraction did not finish."), 4)
            end
        end
        if on_complete_cb then
            pcall(on_complete_cb, success, err_code, err_msg)
        end
    end

    if self.destroyed or not self.ui or not self.ui.document then
        notifyComplete(false, "cancelled")
        return
    end
    local doc_file = self.ui.document.file
    if not doc_file then
        notifyComplete(false, "cancelled")
        return
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end
    if self.ui.doc_settings and self.ui.doc_settings.flush then
        pcall(function() self.ui.doc_settings:flush() end)
    end

    if is_silent then
        local is_low, avail_kb = utils:isLowMemory(30 * 1024)
        if is_low then
            self.bg_fetch_pending = false
            local msg = string.format("XRayPlugin: Available memory is critically low (%d KB < 30 MB), skipping background fetch to prevent OOM", avail_kb or 0)
            self:log(msg)
warn(msg)
            notifyComplete(false, "low_memory", msg)
            return
        end
    end

    local has_active_request = self._active_ai_cancel
        or (self.ai_helper and self.ai_helper._async_child_pid)
    if is_silent and has_active_request then
        self.bg_fetch_pending = false
        self:log("XRayPlugin: Skipping background fetch because another AI request is active")
        notifyComplete(false, "busy")
        return
    elseif not is_silent and has_active_request then
        self:cancelActiveAIRequest("Previous AI request replaced by manual fetch")
    end
    self._fetch_generation = (self._fetch_generation or 0) + 1
    local fetch_generation = self._fetch_generation
    self._active_fetch_generation = fetch_generation
    self.bg_fetch_active = true

    local function clearFetchState()
        if self._active_fetch_generation == fetch_generation then
            self._active_fetch_generation = nil
            self.bg_fetch_active = false
        end
    end

    if not self.ai_helper then
        local AIHelper = require(plugin_path .. "xray_aihelper")
        self.ai_helper = AIHelper
        self.ai_helper:init(self.path)
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end

    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()

    -- Invalidate timeline if the current timeline length setting is greater than what was cached
    if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
    local cached = self.book_data or self.cache_manager:loadCache(doc_file)
    if cached and cached.timeline and #cached.timeline > 0 then
        local s = self.ai_helper and self.ai_helper.settings or {}
        local current_len = s.timeline_event_len or 200
        local cached_len = cached.timeline_event_len
        local is_full_replacement = not is_update and not is_silent and not batch_end_page and not is_anthology
        if is_full_replacement and cached_len and current_len > cached_len then
            self:log("XRayPlugin: timeline_event_len increased from " .. tostring(cached_len) .. " to " .. tostring(current_len) .. ". Regenerating timeline.")
            self.timeline = {}
            cached.timeline = {}
            if self.book_data then
                self.book_data.timeline = {}
            end
        end
    end

    local props = self.ui.document:getProps() or {}
    local title = sanitizeMetadata(props.title)
    local author = sanitizeMetadata(props.authors)

    -- For manual (non-silent) fetches, show a ButtonDialog with a Cancel button.
    -- We use the async path for ALL fetches so we never need Trapper:dismissableRunInSubprocess
    -- (which requires an InfoMessage widget and breaks with ButtonDialog).
    local wait_msg
    local is_cancelled = false
    local result_file
    local request_pid
    local cancelActiveRequest

    local function finishActiveRequest()
        request_pid = nil
        result_file = nil
        clearFetchState()
        if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
        if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end
    end

    cancelActiveRequest = function(reason)
        if is_cancelled then return end
        is_cancelled = true
        if request_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
            self.ai_helper:cancelAsyncChild(request_pid)
        end
        if result_file then
            pcall(function() os.remove(result_file) end)
        end
        if wait_msg then
            UIManager:close(wait_msg)
        end
        finishActiveRequest()
        self:log("XRayPlugin: " .. reason)
        notifyComplete(false, "cancelled", reason)
    end

    self._active_ai_cancel = cancelActiveRequest

    if not is_silent then
        local ButtonDialog = require("ui/widget/buttondialog")
        local fetch_text = is_update
            and (self.loc:t("updating_ai", self.ai_provider or "AI") or "Updating X-Ray...")
            or  (self.loc:t("fetching_ai",  self.ai_provider or "AI") or "Fetching X-Ray...")
        local wait_sub = title .. "\n\n" .. (self.loc:t("fetching_wait") or "This may take a moment.\nTap Cancel to stop.")
        wait_msg = ButtonDialog:new{
            modal = true,
            title = fetch_text .. "\n\n" .. wait_sub,
            text  = wait_sub,
            tap_close_callback = function()
                cancelActiveRequest("Fetch cancelled by user")
            end,
            buttons = {{{
                text = self.loc:t("cancel") or "Cancel",
                is_enter_default = true,
                callback = function()
                    cancelActiveRequest("Fetch cancelled by user")
                end
            }}}
        }
        self._active_ai_dialog = wait_msg
        UIManager:show(wait_msg)
    end

    UIManager:scheduleIn(0.5, function()
        if is_cancelled or self.destroyed or not self.ui or not self.ui.document then
            clearFetchState()
            cancelActiveRequest(self.destroyed
                and "Fetch stopped because plugin was destroyed"
                or "Fetch stopped because the document was closed")
            return
        end
        if not self.chapter_analyzer then self.chapter_analyzer = require(plugin_path .. "xray_chapteranalyzer"):new() end

        local current_page = batch_end_page
            or (self.getReadingProgressPage and self:getReadingProgressPage())
            or self.ui:getCurrentPage()
        if is_anthology == nil then
            is_anthology = self.isAnthologyMode and self:isAnthologyMode()
        end
        local current_story = nil
        if is_anthology then
            current_story = self:getCurrentStory(current_page)
        end

        local first_missing_page = last_fetch_page
        if is_anthology and current_story then
            local story_state = self.book_data and self.book_data.story_fetch_state and self.book_data.story_fetch_state[current_story.story_id]
            if is_update then
                first_missing_page = story_state and story_state.last_fetch_page and (story_state.last_fetch_page + 1) or current_story.start_page
            else
                first_missing_page = current_story.start_page
            end
        end

        local is_repair_mode = false
        if is_update then
            local toc = utils:flattenTOC(self.ui.document:getToc())
            local candidate_chapters = {}
            for i = #toc, 1, -1 do
                local entry = toc[i]
                if entry.page and entry.page <= current_page then
                    if not is_anthology or not current_story or (entry.page >= current_story.start_page and entry.page <= (current_story.end_page or current_page)) then
                        if not self:isNonNarrativeChapter(entry.title)
                            and not (self.isTocChapterContainer and self:isTocChapterContainer(entry, toc, i)) then
                            table.insert(candidate_chapters, { title = entry.title, page = entry.page, index = i })
                            if #candidate_chapters >= 3 then break end
                        end
                    end
                end
            end
            for _, entry in ipairs(candidate_chapters) do
                local found = self:chapterHasEvent(entry, toc)
                if not found then
                    is_repair_mode = true
                    if not first_missing_page or entry.page < first_missing_page then
                        first_missing_page = entry.page
                        self:log("XRayPlugin: Repair mode active: recovering missing chapter '" .. tostring(entry.title) .. "' starting at page " .. tostring(entry.page))
                    end
                end
            end
        end

        local end_page_analysis = current_page
        local spoiler_setting = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
        if is_anthology and current_story then
            if spoiler_setting == "full_book" then
                end_page_analysis = self.chapter_analyzer:getEndPageForCurrentPage(self.ui, current_story.end_page)
            elseif batch_end_page then
                local raw_target = math.min(batch_end_page, current_story.end_page)
                end_page_analysis = self.chapter_analyzer:getEndPageForCurrentPage(self.ui, raw_target)
            else
                local raw_target = math.min(current_page, current_story.end_page)
                end_page_analysis = self.chapter_analyzer:getEndPageForCurrentPage(self.ui, raw_target)
            end
        elseif spoiler_setting ~= "full_book" or batch_end_page then
            local raw_target = batch_end_page or current_page
            end_page_analysis = self.chapter_analyzer:getEndPageForCurrentPage(self.ui, raw_target)
        end

        if is_repair_mode and first_missing_page then
            local min_needed = self.chapter_analyzer:getEndPageForCurrentPage(self.ui, first_missing_page)
            if not end_page_analysis or end_page_analysis < min_needed then
                end_page_analysis = min_needed
            end
        end

        -- A cached page can outlive pagination changes or be ahead of the
        -- reader's current position. In that case an incremental XPointer
        -- range would be empty/reversed; use the current chapter context.
        local stale_cached_position = false
        if not is_repair_mode and first_missing_page and first_missing_page >= end_page_analysis then
            if is_silent then
                self:log("XRayPlugin: Silent fetch aborted - current page already covered (last_fetch_page="
                    .. tostring(first_missing_page) .. ", end_page=" .. tostring(end_page_analysis) .. ")")
                if wait_msg then UIManager:close(wait_msg) end
                finishActiveRequest()
                notifyComplete(false, "ALREADY_COVERED")
                return
            end
            -- #150: When reader has navigated backward, aborting avoids rewriting earlier descriptions with future knowledge
            self:log("XRayPlugin: Position already covered (last_fetch_page=" .. tostring(first_missing_page)
                .. " >= end_page=" .. tostring(end_page_analysis) .. "). Aborting update to avoid rewriting descriptions with future knowledge.")
            if wait_msg then UIManager:close(wait_msg) end
            local translated = self.loc:t("no_new_text")
            local message = (translated and translated ~= "no_new_text") and translated
                or "No new text was available at your current position; X-Ray is already up to date here."
            UIManager:show(InfoMessage:new{ text = message, timeout = 4 })
            finishActiveRequest()
            notifyComplete(false, "ALREADY_COVERED")
            return
        end

        if is_silent then
            self._auto_chapter_fetch_announced = true
            _chapterScanToast(_locText(self, "auto_chapter_fetch_started",
                "Extracting the current chapter in the background."))
        end
        local book_text = self.chapter_analyzer:getTextForAnalysis(self.ui, 20000, nil, end_page_analysis, first_missing_page, nil, current_story)
        local known_chapters = {}
        if is_update and self.timeline then
            for _, ev in ipairs(self.timeline) do
                if ev.chapter then known_chapters[self:normalizeChapterName(ev.chapter)] = true end
            end
        end

        UIManager:scheduleIn(0, function()
            if is_cancelled or self.destroyed or not self.ui or not self.ui.document then
                clearFetchState()
                cancelActiveRequest(self.destroyed
                    and "Fetch stopped because plugin was destroyed"
                    or "Fetch stopped because the document was closed")
                return
            end

            local is_full_book = (reading_percent == 100 and not batch_end_page)
            local samples, chapter_titles = self.chapter_analyzer:getDetailedChapterSamples(
                self.ui, 200, 150000, is_full_book, first_missing_page, known_chapters, current_page, current_story)
            local annots = self.chapter_analyzer:getAnnotationsForAnalysis(self.ui, current_page)

            if (not book_text or #book_text < 10) and not samples then
                if wait_msg then UIManager:close(wait_msg) end
                local message = self.loc:t("error_extract_text") or "Error: Could not extract book text."
                if is_update and stale_cached_position then
                    local translated = self.loc:t("no_new_text")
                    message = (translated and translated ~= "no_new_text") and translated
                        or "No new text was available at your current position; X-Ray is already up to date here."
                end
                if not is_silent then UIManager:show(InfoMessage:new{ text = message, timeout = 5 }) end
                self:log("XRayPlugin: Text extraction failed" .. (is_silent and " (silent)" or ""))
                finishActiveRequest()
                notifyComplete(false, "error_extract")
                return
            end

            local existing_chars = is_update and self.characters or nil
            local existing_locs = is_update and self.locations or nil
            local existing_hist = is_update and self.historical_figures or nil
            if is_anthology and current_story then
                if existing_chars then
                    local f = {}
                    for _, c in ipairs(existing_chars) do
                        if self:isEntityInCurrentStory(c, current_story) then table.insert(f, c) end
                    end
                    existing_chars = f
                end
                if existing_locs then
                    local f = {}
                    for _, l in ipairs(existing_locs) do
                        if self:isEntityInCurrentStory(l, current_story) then table.insert(f, l) end
                    end
                    existing_locs = f
                end
                if existing_hist then
                    local f = {}
                    for _, h in ipairs(existing_hist) do
                        if self:isEntityInCurrentStory(h, current_story) then table.insert(f, h) end
                    end
                    existing_hist = f
                end
            end

            local context = {
                reading_percent = reading_percent,
                spoiler_free = reading_percent < 100,
                filename = self.ui.document.file:match("([^/\\]+)$"),
                series = props.series or props.Series,
                chapter_samples = samples,
                chapter_titles = chapter_titles,
                annotations = annots,
                book_text = book_text,
                existing_characters = self.getPromptEntries and self:getPromptEntries(existing_chars) or existing_chars,
                existing_locations = self.getPromptEntries and self:getPromptEntries(existing_locs) or existing_locs,
                existing_historical_figures = self.getPromptEntries and self:getPromptEntries(existing_hist) or existing_hist,
                reader_corrections = self.getReaderCorrections
                    and self:getReaderCorrections(current_story and current_story.story_id),
                book_type = is_anthology and "anthology" or self.book_type,
                story_title = current_story and current_story.story_title or nil,
                story_id = current_story and current_story.story_id or nil,
            }

            local req_params, err_code, err_msg = self.ai_helper:buildComprehensiveRequest(title, author, context)
            if not req_params then
                if wait_msg then UIManager:close(wait_msg) end
                self:log("XRayPlugin: Failed to build request: " .. tostring(err_msg))
                finishActiveRequest()
                notifyComplete(false, err_code, err_msg)
                if not is_silent then
                    if not self.ai_helper:hasApiKey() and self.showWelcomeCard then
                        self:showWelcomeCard()
                    else
                        local ButtonDialog = require("ui/widget/buttondialog")
                        local title, text = utils:getFriendlyError(err_code, err_msg, self.loc)
                        local err_box
                        err_box = ButtonDialog:new{
                            title = title .. "\n\n" .. text,
                            text = text,
                            buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                        }
                        UIManager:show(err_box)
                    end
                end
                return
            end

            local DataStorage = require("datastorage")
            local settings_xray_dir = DataStorage:getSettingsDir() .. "/xray"

            -- Clean up any orphaned fetch files from previous cancelled/timed-out fetches in this session
            pcall(function()
                local ok, lfs = pcall(require, "libs/libkoreader-lfs")
                if not ok or type(lfs) ~= "table" then
                    ok, lfs = pcall(require, "lfs")
                end
                if ok and lfs and lfs.dir then
                    for file in lfs.dir(settings_xray_dir) do
                        if file:find("^bg_fetch_.*%.json$") then
                            os.remove(settings_xray_dir .. "/" .. file)
                        end
                    end
                end
            end)

            if not is_silent then
                conductor.reclaimMemory("soft", "xray")
            end

            result_file = settings_xray_dir .. "/bg_fetch_" .. tostring(os.time()) .. "_" .. tostring(fetch_generation) .. ".json"
            local started = self.ai_helper:makeRequestAsync(req_params, result_file)
            self:log("XRayPlugin: fetch:1118 makeRequestAsync fired")
            if not started then
                if wait_msg then UIManager:close(wait_msg) end
                self:log("XRayPlugin: Failed to start async fetch")
                pcall(function() os.remove(result_file) end)
                result_file = nil
                finishActiveRequest()
                notifyComplete(false, "error_start")
                return
            end
            request_pid = started

            local request_started_at = os.time()
            local request_timeout = 600
            local function poll()
                if is_cancelled then return end
                if self.destroyed then
                    cancelActiveRequest("Fetch stopped because plugin was destroyed")
                    return
                end
                if not self.ui or not self.ui.document then
                    cancelActiveRequest("Fetch stopped because the document was closed")
                    return
                end
                local data, p_err_code, p_err_msg = self.ai_helper:checkAsyncResult(result_file, request_pid)
                if data == nil then
                    if not self:isRequestTimedOut(request_started_at, request_timeout) then
                        UIManager:scheduleIn(2, poll)
                    else
                        cancelActiveRequest("Fetch timed out")
                        if not is_silent then
                            local ButtonDialog = require("ui/widget/buttondialog")
                            local title, text = utils:getFriendlyError("error_timeout", nil, self.loc)
                            local err_box
                            err_box = ButtonDialog:new{
                                modal = true,
                                title = title .. "\n\n" .. text,
                                text = text,
                                buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                            }
                            UIManager:show(err_box)
                        end
                    end
                elseif data == false then
                    if wait_msg then UIManager:close(wait_msg) end
                    finishActiveRequest()
                    self:log("XRayPlugin: Fetch failed: " .. tostring(p_err_msg))
                    notifyComplete(false, p_err_code, p_err_msg)
                    if not is_silent then
                        local ButtonDialog = require("ui/widget/buttondialog")
                        local title, text = utils:getFriendlyError(p_err_code, p_err_msg, self.loc)
                        local err_box
                        err_box = ButtonDialog:new{
                            modal = true,
                            title = title .. "\n\n" .. text,
                            text = text,
                            buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                        }
                        UIManager:show(err_box)
                    end
                else
                    if wait_msg then UIManager:close(wait_msg) end
                    finishActiveRequest()
                    self:finalizeXRayData(data, title, author, book_text, is_update, is_silent, current_page, first_missing_page)
                    notifyComplete(true)
                end
            end
            UIManager:scheduleIn(2, poll)
        end)
    end)
end

function M:updateEntityDescPreservingPrior(existing, new_desc, key)
    if not existing then return nil end
    if self.isExternalEntry and self:isExternalEntry(existing) then return nil end
    if not new_desc or new_desc == "" then return nil end
    local field = key or "description"
    local exist_desc = existing[field] or existing.description or ""
    if type(exist_desc) == "string" and exist_desc:find("%[From Book [%d%.]+%]") then
        local prior_parts = {}
        for sec in (exist_desc .. "\n\n"):gmatch("(.-)\n%s*\n+") do
            local trimmed = sec:match("^%s*(.-)%s*$")
            if trimmed and trimmed:find("^%[From Book [%d%.]+%]") then
                table.insert(prior_parts, trimmed)
            end
        end
        if #prior_parts > 0 then
            local combined = SeriesManager.reorderSeriesDescription(new_desc .. "\n\n" .. table.concat(prior_parts, "\n\n"))
            existing[field] = combined
            if field ~= "description" then existing.description = combined end
            return new_desc
        end
    end
    existing[field] = new_desc
    if field ~= "description" then existing.description = new_desc end
    return new_desc
end

function M:markSeriesSyncDirty(slug, index, title, author, doc_file, has_explicit_index)
    if not slug or not index then return end
    self._pending_series_sync = {
        slug = slug,
        index = index,
        title = title,
        author = author,
        doc_file = doc_file,
        has_explicit_index = has_explicit_index
    }
end

function M:flushSeriesSync()
    local pending = self._pending_series_sync
    if not pending or not self.series_manager then return end
    self._pending_series_sync = nil
    -- The library holds this volume under its number: the series is made from its rows, there is nothing to copy.
    -- Comparing them read every volume again at each opening.
    local Library = require(plugin_path .. "xray_library")
    local held = Library.available() and Library.keepsVolume(pending.slug, pending.index, pending.doc_file)

    local book_data = self.book_data
    if not book_data and pending.doc_file and self.cache_manager then
        book_data = self.cache_manager:loadCache(pending.doc_file)
    end
    if not book_data then return end

    if pending.title and not (book_data.title or book_data.book_title) then
        book_data.book_title = pending.title
    end
    if pending.author and not (book_data.author or book_data.book_author or book_data.authors) then
        book_data.author = pending.author
    end

    pcall(function()
        if not held then
            self.series_manager:syncBookToSeriesCache(pending.slug, pending.index, book_data, pending.doc_file, pending.has_explicit_index)
            self:log("XRayPlugin: Flushed deferred series sync for " .. tostring(pending.slug))
        end
        local reusable = self.seriesGraphIsReusable and self:seriesGraphIsReusable()
        if reusable then
            self:log("XRayPlugin: Series graph current; skipping rebuild")
        elseif self._details_sheet_open then
            self:log("XRayPlugin: Series graph rebuild deferred while details sheet is open")
            self._pending_series_graph_rebuild = true
        elseif self.scheduleRebuildSeriesGraphFromCaches then
            pcall(function() self:scheduleRebuildSeriesGraphFromCaches() end)
        elseif self.syncSeriesGraphFromBook then
            pcall(function() self:syncSeriesGraphFromBook() end)
        end
    end)
end

function M:finalizeXRayData(final_book_data, title, author, book_text, is_update, is_silent, current_page, window_start_page)
    if self.destroyed or not self.ui or not self.ui.document then return end
    final_book_data.book_title = title
    final_book_data.author = author

    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local current_story = nil
    if is_anthology then
        current_story = self:getCurrentStory(current_page)
        if current_story then
            local function tagList(list)
                if not list then return end
                for _, item in ipairs(list) do
                    if not item.story_id then item.story_id = current_story.story_id end
                    if not item.story_title then item.story_title = current_story.story_title end
                end
            end
            tagList(final_book_data.characters)
            tagList(final_book_data.historical_figures)
            tagList(final_book_data.locations)
            tagList(final_book_data.terms)
            tagList(final_book_data.timeline)
        end
    end

    -- Frequency Sorting
    final_book_data.characters = self:sortDataByFrequency(final_book_data.characters, book_text, "name")
    final_book_data.historical_figures = self:sortDataByFrequency(final_book_data.historical_figures, book_text, "name")
    final_book_data.locations = self:sortDataByFrequency(final_book_data.locations, book_text, "name")
    final_book_data.terms = self:deduplicateByName(final_book_data.terms or {}, "name")
    final_book_data.terms = self:sortDataByFrequency(final_book_data.terms, book_text, "name")

    -- Filter non-narrative timeline entries the AI may have hallucinated
    if final_book_data.timeline then
        local filtered_timeline = {}
        for _, ev in ipairs(final_book_data.timeline) do
            if not self:isNonNarrativeChapter(ev.chapter) then
                table.insert(filtered_timeline, ev)
            else
                self:log("XRayPlugin: Filtered non-narrative timeline entry: " .. tostring(ev.chapter))
            end
        end
        final_book_data.timeline = filtered_timeline
    end

    -- Guard: never overwrite existing data with an all-empty result
    local char_count = #(final_book_data.characters or {})
    local loc_count  = #(final_book_data.locations or {})
    local tl_count   = #(final_book_data.timeline or {})
    local hist_count = #(final_book_data.historical_figures or {})
    local term_count = #(final_book_data.terms or {})

    if char_count == 0 and loc_count == 0 and tl_count == 0 and hist_count == 0 and term_count == 0 then
        self:log("XRayPlugin: AI returned all-empty data — aborting cache write to protect existing data")
        if not is_silent then
            local msg = "The AI returned no data.\n\nThis usually means the book sample was too short. Try reading further into the book, then fetch again."
            UIManager:show(InfoMessage:new{ text = msg, timeout = 8 })
        end
        self.bg_fetch_active = false
        return  -- do NOT touch self.characters / self.locations / cache
    end

    -- Resolve current chapter title for history tracking
    local chapter_title = nil
    if self.ui and self.ui.document and current_page then
        local toc = utils:flattenTOC(self.ui.document:getToc())
        if toc then
            local max_p = -1
            for _, entry in ipairs(toc) do
                if entry.page then
                    local p = tonumber(entry.page)
                    if p and p <= current_page and p >= max_p then
                        max_p = p
                        chapter_title = entry.title
                    end
                end
            end
        end
    end

    -- Entries the user deleted stay deleted. A full fetch replaces the lists, so only
    -- listed names (not their aliases) may let an incoming entry through.
    if self.filterDeletedItems then
        for _, key in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
            if final_book_data[key] then
                final_book_data[key] = self:filterDeletedItems(final_book_data[key], key, nil, not is_update)
            end
        end
    end

    if is_update then
        self:seedGatesFromExisting(final_book_data, current_story)
    end

    self:populateBatchTemporalGates(final_book_data, current_page, window_start_page)

    -- A full fetch replaces the lists, so remember which entries carry manual edits
    local edited_before = not is_update and self.collectEditedEntries and self:collectEditedEntries()

    if is_update then
        -- Ensure tables exist before attempting to merge/insert
        self.characters = self.characters or {}
        self.historical_figures = self.historical_figures or {}
        self.locations = self.locations or {}
        self.timeline = self.timeline or {}

        local match_story = function(existing_item, new_item)
            if not is_anthology or not current_story then return true end
            local ex_st = existing_item.story_id or (self.resolveEntityStory and self:resolveEntityStory(existing_item))
            local new_st = new_item.story_id or current_story.story_id
            return ex_st == new_st
        end

        -- Merge characters
        local match_char = function(existing_char, new_char)
            if not match_story(existing_char, new_char) then return false end
            local ex_name = type(existing_char.name) == "string" and existing_char.name:lower() or ""
            local new_name = type(new_char.name) == "string" and new_char.name:lower() or ""
            if ex_name ~= "" and ex_name == new_name then return true end
            if new_name ~= "" and existing_char.aliases and type(existing_char.aliases) == "table" then
                for _, a in ipairs(existing_char.aliases) do
                    if type(a) == "string" and a:lower() == new_name then return true end
                end
            end
            if ex_name ~= "" and new_char.aliases and type(new_char.aliases) == "table" then
                for _, a in ipairs(new_char.aliases) do
                    if type(a) == "string" and a:lower() == ex_name then return true end
                end
            end
            return false
        end

        for _, new_char in ipairs(final_book_data.characters or {}) do
            local found = false
            for _, existing_char in ipairs(self.characters) do
                if match_char(existing_char, new_char) then
                    if self.adoptPriorEntity then self:adoptPriorEntity(existing_char) end
                    existing_char.role = new_char.role or existing_char.role
                    if new_char.aliases and type(new_char.aliases) == "table" then
                        existing_char.aliases = existing_char.aliases or {}
                        local seen_a = {}
                        for _, a in ipairs(existing_char.aliases) do
                            if type(a) == "string" then seen_a[a:lower()] = true end
                        end
                        for _, a in ipairs(new_char.aliases) do
                            if type(a) == "string" and a ~= "" and not seen_a[a:lower()] then
                                table.insert(existing_char.aliases, a)
                                seen_a[a:lower()] = true
                            end
                        end
                    end
                    -- Update existing description while preserving prior series context
                    if new_char.description and new_char.description ~= "" then
                        local clean_desc = self:updateEntityDescPreservingPrior(existing_char, new_char.description, "description")
                        
                        if not existing_char.visible_from and new_char.visible_from then
                            existing_char.visible_from = new_char.visible_from
                        end
                        if existing_char.source_book and SeriesManager.hasPriorSection(existing_char.description) then
                            -- The prior-book section covers earlier pages; a baseline state would show new text there
                            existing_char.states = existing_char.states or {}
                        elseif (not existing_char.states or #existing_char.states == 0) and existing_char.description and existing_char.description ~= "" then
                            local b_page = (existing_char.visible_from and existing_char.visible_from.page_hint)
                                or (existing_char.history and existing_char.history[1] and existing_char.history[1].page) or 1
                            local b_chap = (existing_char.visible_from and existing_char.visible_from.chapter_index)
                                or (self.getCurrentChapterIndex and self:getCurrentChapterIndex(b_page)) or 1
                            existing_char.states = {
                                {
                                    chapter_index = b_chap,
                                    chapter_title = "",
                                    page_hint = b_page,
                                    chapter_pct = (existing_char.visible_from and existing_char.visible_from.chapter_pct) or 0.0,
                                    role = existing_char.role,
                                    status = existing_char.status or "alive",
                                    description = existing_char.description,
                                    evidence = "Initial appearance",
                                }
                            }
                        end
                        if existing_char.states and current_page then
                            local upd_chap = (self.getCurrentChapterIndex and self:getCurrentChapterIndex(current_page)) or 1
                            local last_st = existing_char.states[#existing_char.states]
                            local upd_desc = clean_desc or new_char.description
                            if not last_st or (last_st.page_hint or 0) < current_page then
                                table.insert(existing_char.states, {
                                    chapter_index = upd_chap,
                                    chapter_title = chapter_title or "",
                                    page_hint = current_page,
                                    chapter_pct = 0.0,
                                    role = new_char.role or existing_char.role,
                                    status = new_char.status or existing_char.status or "alive",
                                    description = upd_desc,
                                    evidence = "Incremental update",
                                })
                            elseif last_st and last_st.page_hint == current_page then
                                last_st.description = upd_desc
                            end
                        end

                        -- Record history with clean current-book description
                        existing_char.history = existing_char.history or {}
                        local dup = false
                        for _, entry in ipairs(existing_char.history) do
                            if entry.page == current_page then
                                entry.description = clean_desc or new_char.description
                                entry.chapter = chapter_title or entry.chapter
                                dup = true
                                break
                            end
                        end
                        if not dup then
                            table.insert(existing_char.history, {
                                page = current_page,
                                chapter = chapter_title or "",
                                description = clean_desc or new_char.description
                            })
                        end
                    end
                    if existing_char.source == "series_prior" then
                        existing_char.is_series = true
                        existing_char.from_series = true
                        existing_char.source = nil
                    end
                    found = true
                    break
                end
            end
            if not found then
                if new_char.description and new_char.description ~= "" then
                    new_char.history = {
                        {
                            page = current_page,
                            chapter = chapter_title or "",
                            description = new_char.description
                        }
                    }
                end
                table.insert(self.characters, new_char)
            end
        end
        -- Dedup then re-sort the entire character list by frequency in the current context
        self.characters = self:deduplicateByName(self.characters, "name")
        if book_text and #book_text > 0 then
            self:sortDataByFrequency(self.characters, book_text, "name")
        end
        -- Merge historical figures
        for _, new_fig in ipairs(final_book_data.historical_figures or {}) do
            local found = false
            for _, existing_fig in ipairs(self.historical_figures or {}) do
                if type(existing_fig.name) == "string"
                    and type(new_fig.name) == "string"
                    and existing_fig.name:lower() == new_fig.name:lower()
                    and match_story(existing_fig, new_fig) then
                    if new_fig.biography and new_fig.biography ~= "" then
                        existing_fig.biography = new_fig.biography
                        
                        -- Record history
                        existing_fig.history = existing_fig.history or {}
                        local dup = false
                        for _, entry in ipairs(existing_fig.history) do
                            if entry.page == current_page then
                                entry.biography = new_fig.biography
                                entry.chapter = chapter_title or entry.chapter
                                dup = true
                                break
                            end
                        end
                        if not dup then
                            table.insert(existing_fig.history, {
                                page = current_page,
                                chapter = chapter_title or "",
                                biography = new_fig.biography
                            })
                        end
                    end
                    existing_fig.role = new_fig.role
                    if existing_fig.source == "series_prior" then
                        existing_fig.is_series = true
                        existing_fig.from_series = true
                        existing_fig.source = nil
                    end
                    found = true
                    break
                end
            end
            if not found then
                if new_fig.biography and new_fig.biography ~= "" then
                    new_fig.history = {
                        {
                            page = current_page,
                            chapter = chapter_title or "",
                            biography = new_fig.biography
                        }
                    }
                end
                table.insert(self.historical_figures, new_fig)
            end
        end
        self.historical_figures = self:deduplicateByName(self.historical_figures, "name")
        -- Merge locations
        for _, new_loc in ipairs(final_book_data.locations or {}) do
            local found = false
            for _, existing_loc in ipairs(self.locations or {}) do
                if type(existing_loc.name) == "string"
                    and type(new_loc.name) == "string"
                    and existing_loc.name:lower() == new_loc.name:lower()
                    and match_story(existing_loc, new_loc) then
                    if self.adoptPriorEntity then self:adoptPriorEntity(existing_loc) end
                    if new_loc.description and new_loc.description ~= "" then
                        local clean_desc = self:updateEntityDescPreservingPrior(existing_loc, new_loc.description, "description")
                        
                        -- Record history
                        existing_loc.history = existing_loc.history or {}
                        local dup = false
                        for _, entry in ipairs(existing_loc.history) do
                            if entry.page == current_page then
                                entry.description = clean_desc or new_loc.description
                                entry.chapter = chapter_title or entry.chapter
                                dup = true
                                break
                            end
                        end
                        if not dup then
                            table.insert(existing_loc.history, {
                                page = current_page,
                                chapter = chapter_title or "",
                                description = clean_desc or new_loc.description
                            })
                        end
                    end
                    if existing_loc.source == "series_prior" then
                        existing_loc.is_series = true
                        existing_loc.from_series = true
                        existing_loc.source = nil
                    end
                    found = true
                    break
                end
            end
            if not found then
                if new_loc.description and new_loc.description ~= "" then
                    new_loc.history = {
                        {
                            page = current_page,
                            chapter = chapter_title or "",
                            description = new_loc.description
                        }
                    }
                end
                table.insert(self.locations, new_loc)
            end
        end
        self.locations = self:deduplicateByName(self.locations, "name")
        -- Merge terms
        self.terms = self.terms or {}
        for _, new_term in ipairs(final_book_data.terms or {}) do
            local found = false
            for _, existing in ipairs(self.terms) do
                if type(existing.name) == "string"
                    and type(new_term.name) == "string"
                    and existing.name:lower() == new_term.name:lower()
                    and match_story(existing, new_term) then
                    if self.adoptPriorEntity then self:adoptPriorEntity(existing) end
                    if new_term.definition and new_term.definition ~= "" then
                        self:updateEntityDescPreservingPrior(existing, new_term.definition, "definition")
                    end
                    existing.expanded = new_term.expanded or existing.expanded
                    existing.aliases = new_term.aliases or existing.aliases
                    existing._norm_aliases = nil
                    if existing.source == "series_prior" then
                        existing.is_series = true
                        existing.from_series = true
                        existing.source = nil
                    end
                    found = true; break
                end
            end
            if not found then table.insert(self.terms, new_term) end
        end
        self.terms = self:deduplicateByName(self.terms, "name")
        if book_text and #book_text > 0 then
            self:sortDataByFrequency(self.terms, book_text, "name")
        end
        -- Merge book_type
        if final_book_data.book_type then
            self.book_type = final_book_data.book_type
        end

        -- Segregate series_prior timeline items from current book timeline items
        local prior_timeline = {}
        local current_timeline = {}
        for _, ev in ipairs(self.timeline or {}) do
            if ev.source == "series_prior" then
                table.insert(prior_timeline, ev)
            else
                table.insert(current_timeline, ev)
            end
        end

        local toc = self.ui and self.ui.document and self.ui.document.getToc and self.ui.document:getToc() or {}
        local incoming_timeline = final_book_data.timeline or {}
        self:assignTimelinePages(incoming_timeline, toc, true)
        if self.filterOrphanTimelineEvents then
            incoming_timeline = self:filterOrphanTimelineEvents(incoming_timeline, toc)
        end

        for _, new_event in ipairs(incoming_timeline) do
            local found = false
            local new_norm = self:normalizeChapterName(new_event.chapter or "")
            for _, existing_event in ipairs(current_timeline) do
                local exist_norm = self:normalizeChapterName(existing_event.chapter or "")
                if new_norm == exist_norm and match_story(existing_event, new_event) then
                    if new_event.page and existing_event.page and
                       tonumber(new_event.page) == tonumber(existing_event.page) then
                        existing_event.event = new_event.event or existing_event.event
                        existing_event.chapter = new_event.chapter or existing_event.chapter
                        found = true
                        break
                    end
                end
            end
            if not found then table.insert(current_timeline, new_event) end
        end

        if self.filterOrphanTimelineEvents then
            current_timeline = self:filterOrphanTimelineEvents(current_timeline, toc)
        end

        self.timeline = {}
        for _, ev in ipairs(current_timeline) do table.insert(self.timeline, ev) end
        for _, ev in ipairs(prior_timeline) do table.insert(self.timeline, ev) end
        self:sortTimelineByTOC(self.timeline)
    else
        if is_anthology and current_story then
            local function mergeNonUpdateList(existing_list, new_list, desc_field)
                local kept = {}
                for _, item in ipairs(existing_list or {}) do
                    if not self:isEntityInCurrentStory(item, current_story) then
                        table.insert(kept, item)
                    end
                end
                for _, item in ipairs(new_list or {}) do
                    if desc_field and item[desc_field] and item[desc_field] ~= "" then
                        item.history = item.history or {
                            {
                                page = current_page,
                                chapter = chapter_title or "",
                                [desc_field] = item[desc_field],
                            }
                        }
                    end
                    table.insert(kept, item)
                end
                return kept
            end

            self.characters = mergeNonUpdateList(self.characters, final_book_data.characters, "description")
            self.historical_figures = mergeNonUpdateList(self.historical_figures, final_book_data.historical_figures, "biography")
            self.locations = mergeNonUpdateList(self.locations, final_book_data.locations, "description")
            self.terms = mergeNonUpdateList(self.terms, final_book_data.terms or {}, nil)

            local prior_timeline = {}
            local kept_timeline = {}
            for _, ev in ipairs(self.timeline or {}) do
                if ev.source == "series_prior" then
                    table.insert(prior_timeline, ev)
                elseif not self:isEntityInCurrentStory(ev, current_story) then
                    table.insert(kept_timeline, ev)
                end
            end

            local current_timeline = final_book_data.timeline or {}
            local toc = self.ui and self.ui.document and self.ui.document.getToc and self.ui.document:getToc() or {}
            self:assignTimelinePages(current_timeline, toc, true)
            if self.filterOrphanTimelineEvents then
                current_timeline = self:filterOrphanTimelineEvents(current_timeline, toc)
            end

            self.timeline = {}
            for _, ev in ipairs(kept_timeline) do table.insert(self.timeline, ev) end
            for _, ev in ipairs(current_timeline) do table.insert(self.timeline, ev) end
            for _, ev in ipairs(prior_timeline) do table.insert(self.timeline, ev) end
            self:sortTimelineByTOC(self.timeline)
            self.book_type = "anthology"
        else
            self.characters = final_book_data.characters
            for _, char in ipairs(self.characters or {}) do
                if char.description and char.description ~= "" then
                    char.history = char.history or {
                        {
                            page = current_page,
                            chapter = chapter_title or "",
                            description = char.description
                        }
                    }
                end
            end
            self.historical_figures = final_book_data.historical_figures
            for _, fig in ipairs(self.historical_figures or {}) do
                if fig.biography and fig.biography ~= "" then
                    fig.history = fig.history or {
                        {
                            page = current_page,
                            chapter = chapter_title or "",
                            biography = fig.biography
                        }
                    }
                end
            end
            self.locations = final_book_data.locations
            for _, loc in ipairs(self.locations or {}) do
                if loc.description and loc.description ~= "" then
                    loc.history = loc.history or {
                        {
                            page = current_page,
                            chapter = chapter_title or "",
                            description = loc.description
                        }
                    }
                end
            end
            self.terms = final_book_data.terms or {}
            self.book_type = final_book_data.book_type

            -- Preserve series_prior items when non-merge update/fetch overwrites current timeline
            local prior_timeline = {}
            for _, ev in ipairs(self.timeline or {}) do
                if ev.source == "series_prior" then
                    table.insert(prior_timeline, ev)
                end
            end

            local current_timeline = final_book_data.timeline or {}
            local toc = self.ui and self.ui.document and self.ui.document.getToc and self.ui.document:getToc() or {}
            self:assignTimelinePages(current_timeline, toc, true)
            if self.filterOrphanTimelineEvents then
                current_timeline = self:filterOrphanTimelineEvents(current_timeline, toc)
            end

            self.timeline = {}
            for _, ev in ipairs(current_timeline) do table.insert(self.timeline, ev) end
            for _, ev in ipairs(prior_timeline) do table.insert(self.timeline, ev) end
            self:sortTimelineByTOC(self.timeline)
        end
    end

    -- If we don't have author info in memory, check if the cache already has it
    if not self.author_info then
        if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
        local doc_file = (self.ui and self.ui.document) and self.ui.document.file
        local existing = (doc_file and self.cache_manager:loadCache(doc_file)) or self.book_data
        if existing and existing.author_info then
            self.author_info = existing.author_info
        end
    end

    if edited_before then self:carryEditsOver(edited_before) end
    if self.applyTimelineChoices then
        if not self.book_data then
            local doc_file = (self.ui and self.ui.document) and self.ui.document.file
            self.book_data = (doc_file and self.cache_manager and self.cache_manager:loadCache(doc_file)) or {}
        end
        self:applyTimelineChoices()
    end

    if not self.book_data then
        local doc_file = (self.ui and self.ui.document) and self.ui.document.file
        self.book_data = (doc_file and self.cache_manager:loadCache(doc_file)) or {}
    end
    local updated_data = self.book_data
    -- A full fetch lists merged entries separately again
    if self.applyEntityMerges then self:applyEntityMerges() end
    updated_data.book_title = title
    updated_data.author = author
    updated_data.characters = self.characters
    updated_data.historical_figures = self.historical_figures
    updated_data.locations = self.locations
    updated_data.terms = self.terms
    updated_data.book_type = self.book_type or updated_data.book_type
    updated_data.timeline = self.timeline
    updated_data.chapters_fetched = self.chapters_fetched or updated_data.chapters_fetched
    updated_data.chapters_enriched = self.chapters_enriched or updated_data.chapters_enriched
    updated_data.author_info = self.author_info or updated_data.author_info
    updated_data.images = (self.images and #self.images > 0 and self.images) or updated_data.images or (self.book_data and self.book_data.images)
    updated_data.last_fetch_page = current_page
    if self.ui and self.ui.document and self.ui.document.getCurrentPos then
        local ok_pos, pos = pcall(function() return self.ui.document:getCurrentPos() end)
        if ok_pos and pos then updated_data.last_fetch_xpointer = pos end
    elseif self.ui and self.ui.rolling and self.ui.rolling.getCurrentPos then
        local ok_pos, pos = pcall(function() return self.ui.rolling:getCurrentPos() end)
        if ok_pos and pos then updated_data.last_fetch_xpointer = pos end
    end
    
    local s = self.ai_helper and self.ai_helper.settings or {}
    updated_data.timeline_event_len = s.timeline_event_len or 200

    if is_anthology and current_story then
        updated_data.story_fetch_state = updated_data.story_fetch_state or {}
        local s_state = updated_data.story_fetch_state[current_story.story_id] or {
            story_id = current_story.story_id,
            story_title = current_story.story_title,
        }
        s_state.story_id = current_story.story_id
        s_state.story_title = current_story.story_title
        s_state.last_fetch_page = current_page
        s_state.terms_fetched = true
        updated_data.story_fetch_state[current_story.story_id] = s_state
    end

    self.book_data = updated_data
    local doc_file = (self.ui and self.ui.document) and self.ui.document.file
    local defer_series_save = false

    -- If book is part of a series, update series metadata and handle initial series context merge if needed
    if self.series_manager and (updated_data.series_slug or (self.ui and self.ui.document)) then
        pcall(function()
            local props = self.ui and self.ui.document and self.ui.document:getProps() or {}
            local series_info = self.series_manager:getSeriesInfo(updated_data, props, title, author)
            local slug = (series_info and series_info.slug) or updated_data.series_slug
            local index = series_info and series_info.index
            if slug and index then
                if series_info.has_explicit_index ~= false then
                    updated_data.series_index = index
                end
                if series_info.name and not updated_data.series then
                    updated_data.series = series_info.name
                end
                if slug and not updated_data.series_slug then
                    updated_data.series_slug = slug
                end

                -- Defer writing current book into the series file until close/suspend
                self:markSeriesSyncDirty(slug, index, title, author, doc_file, series_info.has_explicit_index)

                -- Check if series context needs to be loaded/merged
                local s_setting = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.series_context_enabled
                local already_loaded = (self.series_context_loaded or updated_data.series_context_loaded)
                if is_update and already_loaded then
                    -- Prior books keep growing after the first merge. Re-read their
                    -- caches so character sheets pick up the missing earlier volumes.
                    local function absorbSeriesSheets()
                        self.series_context_loaded = true
                        updated_data.series_context_loaded = true
                        updated_data.characters = self.characters
                        updated_data.locations = self.locations
                        updated_data.terms = self.terms
                        updated_data.timeline = self.timeline
                    end
                    if self.refreshSeriesContextFromLocalPriors then
                        defer_series_save = true
                        self:refreshSeriesContextFromLocalPriors(function()
                            if self.destroyed then return end
                            absorbSeriesSheets()
                            if doc_file and self.cache_manager and self.cache_manager.asyncSaveCache then
                                self.cache_manager:asyncSaveCache(doc_file, updated_data)
                            end
                        end)
                    else
                        absorbSeriesSheets()
                    end
                elseif s_setting ~= false and index > 1 then
                    -- Initial fetch or full non-update overwrite: check if all prior books are cached in SeriesCache
                    local cache_data = self.series_manager:loadSeriesCache(slug)
                    if cache_data and cache_data.books then
                        local all_priors_cached = true
                        local whole_priors = SeriesManager.wholeIndicesBefore(index)
                        for _, p_idx in ipairs(whole_priors) do
                            local b = cache_data.books[p_idx]
                            if not bookHasEntities(b, self.series_manager) then
                                all_priors_cached = false
                                break
                            end
                        end
                        if all_priors_cached then
                            local prior_indices = self.series_manager.getExpectedPriorIndices
                                and self.series_manager:getExpectedPriorIndices(series_info, cache_data.books, doc_file)
                                or whole_priors
                            for _, p_idx in ipairs(prior_indices) do
                                local b = cache_data.books[p_idx]
                                if not bookHasEntities(b, self.series_manager) then
                                    all_priors_cached = false
                                    break
                                end
                            end
                            if all_priors_cached then
                                self:log("XRayPlugin: Series: Post-fetch auto-restoring cached series context for " .. tostring(slug))
                                self:mergeSeriesContext(cache_data, series_info, book_text, true)
                                updated_data.characters = self.characters
                                updated_data.locations = self.locations
                                updated_data.terms = self.terms
                                updated_data.timeline = self.timeline
                                updated_data.series_context_loaded = self.series_context_loaded
                            end
                        end
                    end
                end
            end
        end)
    end

    if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
    local cache_saved = false
    if not defer_series_save then
        cache_saved = doc_file and self.cache_manager:asyncSaveCache(doc_file, updated_data)
    end

    UIManager:scheduleIn(1, function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        local reading_percent = 100
        if self.ui and self.ui.document and self.ui.document.getPageCount and current_page then
            local page_count = self.ui.document:getPageCount()
            if page_count and page_count > 0 then
                reading_percent = math.floor((current_page / page_count) * 100)
            end
        end
        local spoiler_setting = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
        if spoiler_setting == "full_book" then reading_percent = 100 end
        self:runPostFetchDuplicateCheck(title, author, reading_percent, is_silent, book_text)
    end)

    if is_silent then
        self:log(string.format("XRayPlugin: Silent merge complete - Chars: %d, Locs: %d, Events: %d, Cache: %s",
            #self.characters, #self.locations, #self.timeline,
            defer_series_save and "pending series sheets" or (cache_saved and "saved" or "failed")))
    else
        local fetch_complete = self.loc:t("ai_fetch_complete_msg") or "AI Fetch Complete!"
        local cache_success = self.loc:t("cache_save_success") or "✓ Cache updated."
        local cache_fail = self.loc:t("cache_save_failed") or "✗ Cache failed."
        local label_chars = self.loc:t("entity_label_characters") or "Characters"
        local label_locs = self.loc:t("entity_label_locations") or "Locations"
        local label_timeline = self.loc:t("menu_timeline") or "Timeline"
        local summary = string.format("%s\n\n%s: %d\n%s: %d\n%s: %d\n\n%s", 
            fetch_complete,
            label_chars, #self.characters,
            label_locs, #self.locations,
            label_timeline, #self.timeline,
            cache_saved and cache_success or cache_fail)

        local success_dialog
        local ButtonDialog = require("ui/widget/buttondialog")
        success_dialog = ButtonDialog:new{ modal = true, title = (self.loc:t("fetch_successful") or "Fetch successful") .. "\n\n" .. summary, buttons = {{{ text = self.loc:t("ok"), callback = function() 
            UIManager:close(success_dialog) 
        end }}} }
        UIManager:show(success_dialog)
    end

    if self.scanBookForEntities and self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.entity_footnotes_enabled == true then
        UIManager:scheduleIn(2, function()
            if not self.destroyed and self.scanBookForEntities then
                self:scanBookForEntities()
            end
        end)
    end

    self:scheduleGateRefinement()
end

function M:runPostFetchDuplicateCheck(title, author, reading_percent, is_silent, book_text)
    if self.destroyed then return end
    if not self.ui or not self.ui.document or not self.ui.getCurrentPage then
        self:log("XRayPlugin: Skipping duplicate check because the reader document is unavailable")
        return
    end
    if self._unit_scan_in_progress then
        self:log("XRayPlugin: Deferring duplicate check because unit scan is in progress")
        UIManager:scheduleIn(5, function()
            if self.destroyed or not self.ui or not self.ui.document then return end
            self:runPostFetchDuplicateCheck(title, author, reading_percent, is_silent, book_text)
        end)
        return
    end
    if not self.ai_helper or not self.ai_helper.hasApiKey or not self.ai_helper:hasApiKey() then return end
    if self.ai_helper.settings and self.ai_helper.settings.auto_dupe_check_enabled == false then return end

    local DataStorage = require("datastorage")
    local settings_xray_dir = DataStorage:getSettingsDir() .. "/xray"

    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local current_story = nil
    if is_anthology then
        current_story = self:getCurrentStory(self.ui:getCurrentPage())
    end

    local target_characters = self.characters or {}
    local target_locations = self.locations or {}
    if is_anthology then
        if self.buildDuplicateCandidates then
            target_characters = self:buildDuplicateCandidates(target_characters, current_story)
            target_locations = self:buildDuplicateCandidates(target_locations, current_story)
        elseif current_story then
            local c_filt = {}
            for _, c in ipairs(target_characters) do
                if self:isEntityInCurrentStory(c, current_story) then table.insert(c_filt, c) end
            end
            target_characters = c_filt

            local l_filt = {}
            for _, l in ipairs(target_locations) do
                if self:isEntityInCurrentStory(l, current_story) then table.insert(l_filt, l) end
            end
            target_locations = l_filt
        end
    end

    local scope_story_id = current_story and current_story.story_id or nil

    -- Run checks for characters and locations in sequence using async subprocesses
    local doc = self.ui and self.ui.document
    local function checkListAsync(list, list_name, entity_label, on_done)
        if not list or #list < 2 then on_done(nil); return end
        if self.hasUncheckedEntries and not self:hasUncheckedEntries(list, list_name) then
            self:log("XRayPlugin: Duplicate check skipped, nothing new in " .. list_name)
            on_done(nil)
            return
        end

        local function runCheck(slot_done)
            if self.destroyed or not self.ui or self.ui.document ~= doc then
                slot_done()
                return
            end
            local unique_id = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
            local result_file = settings_xray_dir .. "/dupe_res_" .. list_name .. "_" .. unique_id .. ".json"

            self:log("XRayPlugin: Starting async duplicate check for " .. list_name)
            local pid = self.ai_helper:findDuplicatesAsync(title, author, list, entity_label, reading_percent, result_file, scope_story_id, self.differentPairs and self:differentPairs(),
                self.uncheckedNames and self:uncheckedNames(list, list_name))
            if not pid then
                self:log("XRayPlugin: Failed to start async duplicate check for " .. list_name)
                slot_done()
                on_done(nil)
                return
            end

            local poll_count = 0
            local max_polls = 150 -- 5 minutes at 2s intervals
            local function poll()
                if self.destroyed or not self.ui or not self.ui.document then
                    pcall(function() os.remove(result_file) end)
                    if pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                        self.ai_helper:cancelAsyncChild(pid)
                    end
                    slot_done()
                    return
                end
                poll_count = poll_count + 1
                local data, p_err_code, p_err_msg = self.ai_helper:checkAsyncResult(result_file, pid)
                if data == nil then
                    if poll_count < max_polls then
                        UIManager:scheduleIn(2, poll)
                    else
                        self:log("XRayPlugin: Async duplicate check for " .. list_name .. " timed out")
                        pcall(function() os.remove(result_file) end)
                        if pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                            self.ai_helper:cancelAsyncChild(pid)
                        end
                        slot_done()
                        on_done(nil)
                    end
                elseif data == false then
                    self:log("XRayPlugin: Async duplicate check for " .. list_name .. " failed: " .. tostring(p_err_msg))
                    slot_done()
                    on_done(nil)
                else
                    self:log("XRayPlugin: Async duplicate check for " .. list_name .. " succeeded")
                    local pairs_found = data.duplicate_pairs or data.DuplicatePairs
                    if self.markEntriesChecked then self:markEntriesChecked(list, list_name) end
                    slot_done()
                    on_done(pairs_found)
                end
            end
            UIManager:scheduleIn(2, poll)
        end

        if is_silent then
            conductor.runSlot(self, {
                task = "post_fetch_dup_check_" .. tostring(list_name),
                priority = "idle_bg",
                dedupe_key = "xray:post_fetch_dup_check_" .. tostring(list_name),
                subprocess = true,
                document = doc,
                run = runCheck,
                on_rejected = function()
                    on_done(nil)
                end,
            })
        else
            runCheck(function() end)
        end
    end

    checkListAsync(target_characters, "characters",
        self.loc:t("entity_label_characters") or "characters",
        function(char_pairs)
            checkListAsync(target_locations, "locations",
                self.loc:t("entity_label_locations") or "locations",
                function(loc_pairs)
                    local has_chars = char_pairs and #char_pairs > 0
                    local has_locs  = loc_pairs  and #loc_pairs  > 0

                    if not has_chars and not has_locs then return end

                    self.pending_duplicate_review = {
                        story_id   = scope_story_id,
                        characters = has_chars and char_pairs or nil,
                        locations  = has_locs and loc_pairs or nil,
                    }
                    self:log("XRayPlugin: Stored " .. tostring(has_chars and #char_pairs or 0) .. " char and " .. tostring(has_locs and #loc_pairs or 0) .. " loc duplicate pairs for review (scope: " .. tostring(scope_story_id) .. ")")

                    if not is_silent then
                        UIManager:scheduleIn(0.5, function()
                            if self.destroyed or not self.ui or not self.ui.document then return end
                            if has_chars then
                                self.pending_duplicate_review.characters = nil
                                self:walkDuplicatePairs(self.characters, "characters", char_pairs)
                            elseif has_locs then
                                self.pending_duplicate_review.locations = nil
                                self:walkDuplicatePairs(self.locations, "locations", loc_pairs)
                            end
                        end)
                    end
                end
            )
        end
    )
end

function M:fetchMoreEntities(entity_type)
    require("ui/network/manager"):runWhenOnline(function() 
        if self.destroyed or not self.ui or not self.ui.document then return end
        local doc_file = self.ui.document.file
        if not doc_file then return end

        if self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid) then
            self:cancelActiveAIRequest("Previous AI request replaced by user fetch")
        end

        if not self.ai_helper then
            local AIHelper = require(plugin_path .. "xray_aihelper")
            self.ai_helper = AIHelper
            self.ai_helper:init(self.path)
        end
        if not self.ai_helper:hasApiKey() then
            local ButtonDialog = require("ui/widget/buttondialog")
            local key_dlg
            key_dlg = ButtonDialog:new{
                modal = true,
                title = self.loc:t("error_no_api_key") or "API Key Required",
                buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if key_dlg then UIManager:close(key_dlg) end end }}}
            }
            UIManager:show(key_dlg)
            return
        end

        local props = self.ui.document:getProps() or {}
        local title = sanitizeMetadata(props.title)
        local author = sanitizeMetadata(props.authors)
        local current_page = self.ui:getCurrentPage()
        local reading_percent = math.floor((current_page / self.ui.document:getPageCount()) * 100)
        local spoiler_setting = self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
        
        if spoiler_setting == "full_book" then
            reading_percent = 100
        end
        
        local is_terms = (entity_type == "terms")
        local section_name = is_terms and "more_terms" or "more_characters"
        local dialog_title_text = is_terms
            and (self.loc:t("extracting_more_terms") or "Extracting additional terms...")
            or  (self.loc:t("extracting_more_characters") or "Extracting additional characters...")

        local menu_to_close = is_terms and self.terms_menu or self.char_menu

        local wait_msg
        local request_pid
        local result_file
        local is_cancelled = false
        local ButtonDialog = require("ui/widget/buttondialog")

        local function cancelActiveRequest(reason)
            if is_cancelled then return end
            is_cancelled = true
            if request_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                self.ai_helper:cancelAsyncChild(request_pid)
            end
            if result_file then
                pcall(function() os.remove(result_file) end)
            end
            if wait_msg then
                local dlg = wait_msg
                wait_msg = nil
                dlg.tap_close_callback = nil
                UIManager:close(dlg)
            end
            if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
            if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end
            self:log("XRayPlugin: " .. (reason or "Fetch more cancelled"))
        end

        wait_msg = ButtonDialog:new{
            modal = true,
            title = dialog_title_text .. "\n\n" .. title,
            tap_close_callback = function()
                cancelActiveRequest("Fetch cancelled by user")
            end,
            buttons = {{{
                text = self.loc:t("cancel") or "Cancel",
                is_enter_default = true,
                callback = function()
                    cancelActiveRequest("Fetch cancelled by user")
                end
            }}}
        }
        self._active_ai_dialog = wait_msg
        self._active_ai_cancel = cancelActiveRequest
        UIManager:show(wait_msg)
        
        UIManager:scheduleIn(0.5, function()
            if is_cancelled or self.destroyed or not self.ui or not self.ui.document then
                cancelActiveRequest("Fetch stopped because plugin was destroyed or document closed")
                return
            end
            if not self.chapter_analyzer then self.chapter_analyzer = require(plugin_path .. "xray_chapteranalyzer"):new() end
            
            -- EVEN SAMPLING: Divide the readable range into equal segments
            local current_page = self.ui:getCurrentPage()
            local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
            local current_story = is_anthology and self:getCurrentStory(current_page) or nil

            local pages_per_sample = 20
            local chars_per_sample = 10000
            local num_samples = 6
            
            -- Track call count to shift windows on each invocation
            self.more_fetch_call_count = self.more_fetch_call_count or {}
            self.more_fetch_call_count[entity_type] = (self.more_fetch_call_count[entity_type] or 0) + 1
            local call_num = self.more_fetch_call_count[entity_type]
            local offset = (call_num - 1) * pages_per_sample
            self:log("XRayPlugin: More " .. entity_type .. " call #" .. call_num .. " (offset: " .. offset .. " pages)")
            
            -- Divide readable range into equal segments
            local readable_start = 1
            local readable_end = math.max(1, current_page)
            if current_story then
                readable_start = current_story.start_page or 1
                readable_end = math.min(current_page, current_story.end_page or current_page)
            end
            local readable_pages = math.max(1, readable_end - readable_start + 1)
            local segment_size = math.floor(readable_pages / num_samples)
            if segment_size < pages_per_sample then segment_size = pages_per_sample end
            
            local text_parts = {}
            for i = 0, num_samples - 1 do
                local segment_start = readable_start + (i * segment_size)
                local sample_start = math.min(segment_start + offset, readable_end - pages_per_sample)
                sample_start = math.max(readable_start, sample_start)
                
                -- Wrap around within the segment if the offset pushes past the segment boundary
                local segment_end = segment_start + segment_size
                if sample_start >= segment_end and i < num_samples - 1 then
                    sample_start = segment_start + ((offset) % segment_size)
                    sample_start = math.max(readable_start, math.min(sample_start, readable_end - pages_per_sample))
                end
                
                if sample_start <= readable_end then
                    local end_page = math.min(sample_start + pages_per_sample, readable_end)
                    local sample = self.chapter_analyzer:getTextFromPageRange(self.ui, sample_start, end_page, chars_per_sample)
                    if sample and #sample > 100 then
                        table.insert(text_parts, "[SECTION " .. (i + 1) .. "]\n" .. sample)
                        self:log("XRayPlugin: More " .. entity_type .. " sample " .. (i + 1) .. " pages " .. sample_start .. "-" .. end_page .. ": " .. #sample .. " chars")
                    end
                end
            end
            local book_text = table.concat(text_parts, "\n\n---\n\n")
            
            local exclude_list = {}
            local source_list = is_terms and (self.terms or {}) or (self.characters or {})
            for _, item in ipairs(source_list) do
                if item.name then
                    if not is_anthology or not current_story or self:isEntityInCurrentStory(item, current_story) then
                        table.insert(exclude_list, item.name)
                    end
                end
            end
            if self.getDeletedNames then
                local category = is_terms and "terms" or "characters"
                for _, name in ipairs(self:getDeletedNames(category, current_story and current_story.story_id)) do
                    table.insert(exclude_list, name)
                end
            end

            local context = {
                reading_percent = reading_percent,
                spoiler_free = reading_percent < 100,
                filename = doc_file:match("([^/\\]+)$"), 
                series = props.series or props.Series, 
                book_text = book_text,
                exclude_characters = not is_terms and table.concat(exclude_list, ", ") or nil,
                exclude_terms = is_terms and table.concat(exclude_list, ", ") or nil,
                story_title = current_story and current_story.story_title or nil,
                story_id = current_story and current_story.story_id or nil,
            }
            
            local pid, res_file_or_err, err_msg = self.ai_helper:startAIRequest(title, author, context, section_name)
            if not pid then
                local err_code = res_file_or_err
                if wait_msg then
                    local dlg = wait_msg
                    wait_msg = nil
                    dlg.tap_close_callback = nil
                    UIManager:close(dlg)
                end
                if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
                if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end

                local friendly_title, friendly_text = utils:getFriendlyError(err_code, err_msg, self.loc)
                local display_msg = friendly_title or (self.loc:t("error") or "Error")
                if friendly_text and friendly_text ~= "" then
                    display_msg = display_msg .. "\n\n" .. friendly_text
                end
                local err_dlg
                err_dlg = ButtonDialog:new{
                    modal = true,
                    title = display_msg,
                    buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_dlg then UIManager:close(err_dlg) end end }}}
                }
                UIManager:show(err_dlg)
                return
            end
            request_pid = pid
            result_file = res_file_or_err

            local request_started_at = os.time()
            local request_timeout = 600
            local function poll()
                if is_cancelled then return end
                if self.destroyed or not self.ui or not self.ui.document then
                    cancelActiveRequest("Fetch stopped because plugin was destroyed or document closed")
                    return
                end
                if os.time() - request_started_at > request_timeout then
                    cancelActiveRequest("Fetch timed out")
                    local to_dlg
                    local to_title = self.loc:t("error") or "Error"
                    local to_text = self.loc:t("error_timeout") or "Request timed out"
                    to_dlg = ButtonDialog:new{
                        modal = true,
                        title = to_title .. "\n\n" .. to_text,
                        text = to_text,
                        buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if to_dlg then UIManager:close(to_dlg) end end }}}
                    }
                    UIManager:show(to_dlg)
                    return
                end
                local res, err_code, err_msg = self.ai_helper:checkAsyncResult(result_file, request_pid)
                if is_cancelled then return end
                if res == nil then
                    UIManager:scheduleIn(1, poll)
                else
                    if is_cancelled then return end
                    if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
                    if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end
                    if wait_msg then
                        local dlg = wait_msg
                        wait_msg = nil
                        dlg.tap_close_callback = nil
                        UIManager:close(dlg)
                    end
                    pcall(function() os.remove(result_file) end)

                    if is_cancelled then return end

                    if not res or type(res) ~= "table" then
                        if is_cancelled then return end
                        local utils = require(plugin_path .. "xray_utils")
                        local err_title, text = utils:getFriendlyError(err_code, err_msg, self.loc)
                        local display_msg = err_title or "Error"
                        if text and text ~= "" then
                            display_msg = display_msg .. "\n\n" .. text
                        end
                        local err_box
                        err_box = ButtonDialog:new{
                            modal = true,
                            title = display_msg,
                            buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                        }
                        UIManager:show(err_box)
                        return
                    end

                    local items = is_terms and (res.terms or (not res.terms and res[1] and res)) or (res.characters or (not res.characters and res[1] and res))
                    if not items then
                        if is_cancelled then return end
                        local utils = require(plugin_path .. "xray_utils")
                        local err_title, text = utils:getFriendlyError(err_code, err_msg, self.loc)
                        local display_msg = err_title or "Error"
                        if text and text ~= "" then
                            display_msg = display_msg .. "\n\n" .. text
                        end
                        local err_box
                        err_box = ButtonDialog:new{
                            modal = true,
                            title = display_msg,
                            buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                        }
                        UIManager:show(err_box)
                        return
                    end

                    local new_count = 0
                    local target_list = is_terms and (self.terms or {}) or (self.characters or {})
                    if self.filterDeletedItems then
                        items = self:filterDeletedItems(items, is_terms and "terms" or "characters",
                            current_story and current_story.story_id)
                    end
                    for _, new_item in ipairs(items) do
                        if new_item.name then
                            if is_anthology and current_story then
                                new_item.story_id = new_item.story_id or current_story.story_id
                                new_item.story_title = new_item.story_title or current_story.story_title
                            end
                            local found = false
                            for _, existing_item in ipairs(target_list) do
                                local name_match = (existing_item.name or ""):lower() == (new_item.name or ""):lower()
                                local story_match = true
                                if is_anthology and current_story then
                                    local ex_st = existing_item.story_id or (self.resolveEntityStory and self:resolveEntityStory(existing_item))
                                    story_match = (ex_st == (new_item.story_id or current_story.story_id))
                                end
                                if name_match and story_match then
                                    found = true
                                    break
                                end
                            end
                            if not found then
                                table.insert(target_list, new_item)
                                new_count = new_count + 1
                            end
                        end
                    end
                    target_list = self:deduplicateByName(target_list, "name")
                    if is_terms then self.terms = target_list else self.characters = target_list end

                    -- Re-sort by frequency based on the newly extracted samples
                    if book_text and #book_text > 0 then
                        if is_terms then
                            self:sortDataByFrequency(self.terms, book_text, "name")
                        else
                            self:sortDataByFrequency(self.characters, book_text, "name")
                        end
                    end

                    -- Save to cache
                    if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
                    if not self.book_data then
                        self.book_data = self.cache_manager:loadCache(doc_file) or {}
                    end
                    local updated_data = self.book_data
                    updated_data.book_title = title
                    updated_data.author = author
                    updated_data.characters = self.characters
                    updated_data.historical_figures = self.historical_figures
                    updated_data.locations = self.locations
                    updated_data.terms = self.terms or updated_data.terms
                    updated_data.book_type = self.book_type or updated_data.book_type
                    updated_data.timeline = self.timeline or updated_data.timeline
                    updated_data.author_info = self.author_info or updated_data.author_info
                    updated_data.images = (self.images and #self.images > 0 and self.images) or updated_data.images or (self.book_data and self.book_data.images)

                    self.cache_manager:asyncSaveCache(doc_file, updated_data)

                    if self.scanBookForEntities and self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.entity_footnotes_enabled == true then
                        UIManager:scheduleIn(1, function()
                            if not self.destroyed and self.scanBookForEntities then
                                self:scanBookForEntities()
                            end
                        end)
                    end

                    if not is_terms then
                        local cur_p = self.ui and self.ui.getCurrentPage and self.ui:getCurrentPage() or 1
                        local tot_p = self.ui and self.ui.document and self.ui.document.getPageCount and self.ui.document:getPageCount() or 1
                        local r_pct = tot_p and tot_p > 0 and math.floor((cur_p / tot_p) * 100) or 100
                        local sp_set = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
                        if sp_set == "full_book" then r_pct = 100 end

                        UIManager:scheduleIn(0.5, function()
                            if self.destroyed or not self.ui or not self.ui.document then return end
                            self:runPostFetchDuplicateCheck(title, author, r_pct, false)
                        end)
                    end

                    local added_msg = is_terms
                        and self.loc:t("msg_added_terms", new_count)
                        or  self.loc:t("msg_added_characters", new_count)
                    UIManager:show(InfoMessage:new{ text = added_msg, timeout = 3 })

                    if menu_to_close then
                        UIManager:close(menu_to_close)
                    end
                    if is_terms then
                        self.terms_menu = nil
                        self:showTerms()
                    else
                        self.char_menu = nil
                        self:showCharacters()
                    end
                end
            end
            UIManager:scheduleIn(1, poll)
        end)
    end)
end

function M:fetchMoreCharacters()
    return self:fetchMoreEntities("characters")
end

function M:fetchMoreTerms()
    return self:fetchMoreEntities("terms")
end

function M:fetchAuthorInfo()
    if self.destroyed or not self.ui or not self.ui.document then return end
    local doc_file = self.ui.document.file
    if not doc_file then return end

    if self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid) then
        self:cancelActiveAIRequest("Previous AI request replaced by author info fetch")
    end

    if not self.ai_helper then
        local AIHelper = require(plugin_path .. "xray_aihelper")
        self.ai_helper = AIHelper
        self.ai_helper:init(self.path)
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end
    if not self.ai_helper:hasApiKey() then
        local ButtonDialog = require("ui/widget/buttondialog")
        local key_dlg
        key_dlg = ButtonDialog:new{
            modal = true,
            title = self.loc:t("error_no_api_key") or "API Key Required",
            buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if key_dlg then UIManager:close(key_dlg) end end }}}
        }
        UIManager:show(key_dlg)
        return
    end

    local props = self.ui.document:getProps() or {}
    local title = sanitizeMetadata(props.title)
    local author = sanitizeMetadata(props.authors)
    local wait_msg
    local request_pid
    local result_file
    local is_cancelled = false
    local ButtonDialog = require("ui/widget/buttondialog")

    local function cancelActiveRequest(reason)
        if is_cancelled then return end
        is_cancelled = true
        if request_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
            self.ai_helper:cancelAsyncChild(request_pid)
        end
        if result_file then
            pcall(function() os.remove(result_file) end)
        end
        if wait_msg then
            local dlg = wait_msg
            wait_msg = nil
            dlg.tap_close_callback = nil
            UIManager:close(dlg)
        end
        if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
        if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end
        self:log("XRayPlugin: " .. (reason or "Author fetch cancelled"))
    end

    wait_msg = ButtonDialog:new{
        modal = true,
        title = (self.loc:t("fetching_author", "AI") or "Fetching Author...") .. "\n\n" .. title .. " - " .. author,
        tap_close_callback = function()
            cancelActiveRequest("Author fetch cancelled by user")
        end,
        buttons = {{{
            text = self.loc:t("cancel") or "Cancel",
            is_enter_default = true,
            callback = function()
                cancelActiveRequest("Author fetch cancelled by user")
            end
        }}}
    }
    self._active_ai_dialog = wait_msg
    self._active_ai_cancel = cancelActiveRequest
    UIManager:show(wait_msg)

    UIManager:scheduleIn(0.5, function()
        if is_cancelled or self.destroyed or not self.ui or not self.ui.document then
            cancelActiveRequest("Author fetch stopped because plugin was destroyed or document closed")
            return
        end
        
        if not self.chapter_analyzer then
            local ChapterAnalyzer = require(plugin_path .. "xray_chapteranalyzer")
            self.chapter_analyzer = ChapterAnalyzer:new()
        end
        local book_text = self.chapter_analyzer:getTextForAnalysis(self.ui, 1000, nil, self.ui:getCurrentPage())
        local context = { book_text = book_text }
        
        local pid, res_file_or_err, err_msg = self.ai_helper:startAIRequest(title, author, context, "author_only")
        if not pid then
            local err_code = res_file_or_err
            if wait_msg then
                local dlg = wait_msg
                wait_msg = nil
                dlg.tap_close_callback = nil
                UIManager:close(dlg)
            end
            if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
            if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end

            local friendly_title, friendly_text = utils:getFriendlyError(err_code, err_msg, self.loc)
            local display_msg = friendly_title or (self.loc:t("error") or "Error")
            if friendly_text and friendly_text ~= "" then
                display_msg = display_msg .. "\n\n" .. friendly_text
            end
            local err_dlg
            err_dlg = ButtonDialog:new{
                modal = true,
                title = display_msg,
                buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_dlg then UIManager:close(err_dlg) end end }}}
            }
            UIManager:show(err_dlg)
            return
        end
        request_pid = pid
        result_file = res_file_or_err

        local request_started_at = os.time()
        local request_timeout = 600
        local function poll()
            if is_cancelled then return end
            if self.destroyed or not self.ui or not self.ui.document then
                cancelActiveRequest("Author fetch stopped because plugin was destroyed or document closed")
                return
            end
            if os.time() - request_started_at > request_timeout then
                cancelActiveRequest("Author fetch timed out")
                local to_dlg
                local to_title = self.loc:t("error") or "Error"
                local to_text = self.loc:t("error_timeout") or "Request timed out"
                to_dlg = ButtonDialog:new{
                    modal = true,
                    title = to_title .. "\n\n" .. to_text,
                    text = to_text,
                    buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if to_dlg then UIManager:close(to_dlg) end end }}}
                }
                UIManager:show(to_dlg)
                return
            end
            local res, err_code, err_msg = self.ai_helper:checkAsyncResult(result_file, request_pid)
            if is_cancelled then return end
            if res == nil then
                UIManager:scheduleIn(1, poll)
            else
                if is_cancelled then return end
                if self._active_ai_dialog == wait_msg then self._active_ai_dialog = nil end
                if self._active_ai_cancel == cancelActiveRequest then self._active_ai_cancel = nil end
                if wait_msg then
                    local dlg = wait_msg
                    wait_msg = nil
                    dlg.tap_close_callback = nil
                    UIManager:close(dlg)
                end
                pcall(function() os.remove(result_file) end)

                if is_cancelled then return end

                local author_data = (type(res) == "table" and (res.author_info or res)) or nil
                if not author_data or not (author_data.author or author_data.name or author_data.author_bio or author_data.description) then
                    if is_cancelled then return end
                    local utils = require(plugin_path .. "xray_utils")
                    local err_title, text = utils:getFriendlyError(err_code, err_msg, self.loc)
                    local display_msg = err_title or "Error"
                    if text and text ~= "" then
                        display_msg = display_msg .. "\n\n" .. text
                    end
                    local err_box
                    err_box = ButtonDialog:new{
                        modal = true,
                        title = display_msg,
                        buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                    }
                    UIManager:show(err_box)
                    return
                end

                self.author_info = { 
                    name = sanitizeMetadata(author_data.author or author_data.name or author), 
                    description = sanitizeMetadata(author_data.author_bio or author_data.description or self.loc:t("msg_no_bio") or "No biography available."), 
                    birthDate = sanitizeMetadata(author_data.author_birth or author_data.birthDate or "---"), 
                    deathDate = sanitizeMetadata(author_data.author_death or author_data.deathDate or "---") 
                }
                if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
                if not self.book_data then
                    self.book_data = self.cache_manager:loadCache(doc_file) or {}
                end
                local cache = self.book_data
                cache.author_info = self.author_info
                cache.author = self.author_info.name
                cache.author_bio = self.author_info.description
                cache.author_birth = self.author_info.birthDate
                cache.author_death = self.author_info.deathDate
                
                -- Store book_type if AI detected it during author fetch
                if author_data.book_type then
                    cache.book_type = author_data.book_type
                    self.book_type = author_data.book_type
                end
                cache.images = (self.images and #self.images > 0 and self.images) or cache.images or (self.book_data and self.book_data.images)
                cache.timeline_event_len = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.timeline_event_len) or cache.timeline_event_len or 200
                cache.last_fetch_page = self.book_data and self.book_data.last_fetch_page
                cache.story_fetch_state = self.book_data and self.book_data.story_fetch_state
                
                self.cache_manager:asyncSaveCache(doc_file, cache)
                self:showAuthorInfo()
            end
        end
        UIManager:scheduleIn(1, poll)
    end)
end

function M:checkWeeklyUpdate(retry_count)
    if not self.ai_helper or not self.ai_helper.settings then return end
    if not require(plugin_path .. "xray_updater").OWN_RELEASES then return end

    local last_check = self.ai_helper.settings.last_update_check or 0
    local now = os.time()
    local week_seconds = 7 * 24 * 60 * 60

    if (now - last_check) > week_seconds then
        -- Busy check: defer if another AI request or unit scan is running
        local is_busy = self.bg_fetch_pending or self.bg_fetch_active or self._unit_scan_in_progress
            or self.is_sequential_scan_active
            or self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid)
        if is_busy then
            local current_retry = retry_count or 0
            if current_retry < 3 then
                self:log("XRayPlugin: Deferring weekly update check because background activity is active (attempt " .. tostring(current_retry + 1) .. "/3)")
                UIManager:scheduleIn(15, function()
                    if self.destroyed or not self.ui or not self.ui.document then return end
                    self:checkWeeklyUpdate(current_retry + 1)
                end)
                return
            end
        end

        local utils = require(plugin_path .. "xray_utils")
        if utils and utils.isSilentNetworkAvailable and utils:isSilentNetworkAvailable() then
            self:log("XRayPlugin: Triggering weekly silent update check")
            local document = self.ui and self.ui.document
            local updater = require(plugin_path .. "xray_updater")

            conductor.runSlot(self, {
                task = "weekly_update_check",
                priority = "idle_bg",
                min_free_kb = 25 * 1024,
                dedupe_key = "xray:weekly_update_check",
                subprocess = true,
                document = document,
                run = function(done)
                    updater.checkSilentForUpdates(self.loc, self.ai_helper.settings.beta_channel_enabled, {
                        should_show = function()
                            return not self.destroyed and self.ui and self.ui.document == document
                        end,
                        on_done = function(status, release)
                            done()
                            if self.destroyed then return end
                            local done_now = os.time()
                            if status == "shown" or status == "up_to_date" then
                                self:log("XRayPlugin: Weekly update check finished with status '" .. tostring(status) .. "', stamping 7-day interval")
                                self.ai_helper:saveSettings({ last_update_check = done_now })
                            elseif status == "error" then
                                self:log("XRayPlugin: Weekly update check failed with error, backing off for 24 hours")
                                -- Stamp 24 hours retry backoff (now - 6 days)
                                self.ai_helper:saveSettings({ last_update_check = done_now - week_seconds + (24 * 60 * 60) })
                            elseif status == "suppressed_update" then
                                self:log("XRayPlugin: Weekly update found but dialog suppressed (book closed/inactive), leaving timestamp unstamped")
                            end
                        end,
                    })
                end,
                on_rejected = function(reason)
                    self:log("XRayPlugin: Weekly update check deferred by Conductor (" .. tostring(reason) .. ")")
                end,
            })
        else
            self:log("XRayPlugin: Skipping weekly update check (offline)")
        end
    end
end

function M:mergeSeriesContext(cache_data, series_info, book_text, skip_save)
    if not cache_data or not series_info then return end

    self.characters = self.characters or {}
    self.locations = self.locations or {}
    self.terms = self.terms or {}
    self.timeline = self.timeline or {}

    local function filterPrior(tbl)
        local filtered = {}
        for _, item in ipairs(tbl or {}) do
            -- Untouched promoted copies are dropped too, so they are copied afresh below
            -- Entries the user edited are always kept
            if item and (item.user_edits or item.name_backup or (item.source ~= "series_prior"
                    and not (self.isUntouchedPriorCopy and self:isUntouchedPriorCopy(item)))) then
                table.insert(filtered, item)
            end
        end
        return filtered
    end

    self.characters = filterPrior(self.characters)
    self.locations = filterPrior(self.locations)
    self.terms = filterPrior(self.terms)
    self.timeline = filterPrior(self.timeline)

    local doc_file = self.ui and self.ui.document and self.ui.document.file
    local props = self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps() or {}
    local cur_title = props.title or (self.book_data and (self.book_data.book_title or self.book_data.title))

    local function buildSeriesPriorCopy(source_item, idx, desc_key)
        local copy = {}
        for k, v in pairs(source_item) do copy[k] = v end
        local final_state = type(source_item.states) == "table" and source_item.states[#source_item.states]
        if final_state then
            -- Every update path keeps the entry's own text and role current, while states can lag
            -- behind, so states only fill gaps. Status changes are recorded in states.
            local function fill(key, value)
                if (not copy[key] or copy[key] == "") and value and value ~= "" then
                    copy[key] = value
                end
            end
            fill(desc_key, copy.description)
            fill(desc_key, final_state[desc_key] or final_state.description)
            fill("role", final_state.role)
            if final_state.status and final_state.status ~= "" then
                copy.status = final_state.status
            end
        end
        -- Prior-book Horizon coordinates must not gate visibility in the current book
        copy.visible_from = nil
        copy.alias_visible_from = nil
        copy.states = nil
        copy.history = nil
        copy.source = "series_prior"
        copy.is_series = true
        copy.from_series = true
        copy.source_book = idx
        return copy
    end

    -- The library knows who is who, whatever name each volume uses: one person, one entry. The names of
    -- the earlier volume come along, so that they are still recognised in the text.
    local function sameEntity(existing, incoming)
        if not incoming.entity_id or existing.entity_id ~= incoming.entity_id then return false end
        if existing.source == "series_prior" then return true end
        local known = { [utils.nameKey(existing.name)] = true }
        for _, list in ipairs({ existing.aliases or {}, existing.rejected_aliases or {} }) do
            for _, alias in ipairs(list) do if type(alias) == "string" then known[utils.nameKey(alias)] = true end end
        end
        for _, name in ipairs({ incoming.name, unpack(incoming.aliases or {}) }) do
            if type(name) == "string" and not known[utils.nameKey(name)] then
                known[utils.nameKey(name)] = true
                existing.aliases = existing.aliases or {}
                table.insert(existing.aliases, name)
            end
        end
        return true
    end
    local function entityFirst(list, incoming)
        for _, existing in ipairs(incoming.entity_id and list or {}) do
            if existing and existing.name and sameEntity(existing, incoming) then return { existing } end
        end
        return list
    end

    local prior_indices = SeriesManager.priorIndicesIn(cache_data.books, series_info.index or 1)
    for _, idx in ipairs(prior_indices) do
        local book_path_for_idx = cache_data.book_paths and cache_data.book_paths[idx]
        local is_self = (doc_file and book_path_for_idx and doc_file == book_path_for_idx)
        local book_data = cache_data.books and cache_data.books[idx]
        if book_data and not is_self and (not cur_title or not book_data.title or book_data.title:lower() ~= cur_title:lower()) then
            local incoming_characters = book_data.characters or {}
            if self.filterSeriesItems then
                incoming_characters = self:filterSeriesItems(incoming_characters, "characters", cache_data, prior_indices, idx)
            end
            for _, new_char in ipairs(incoming_characters) do
                if new_char and new_char.name and new_char.name ~= "" then
                    local found = false
                    local lower_name = utils.nameKey(new_char.name)
                    for _, existing_char in ipairs(entityFirst(self.characters, new_char)) do
                        if existing_char and existing_char.name then
                            local matches = false
                            if utils.nameKey(existing_char.name) == lower_name
                                or (new_char.entity_id and existing_char.entity_id == new_char.entity_id) then
                                matches = true
                            else
                                for _, alias in ipairs(existing_char.aliases or {}) do
                                    if type(alias) == "string" and utils.nameKey(alias) == lower_name then
                                        matches = true
                                        break
                                    end
                                end
                            end
                            
                            if matches then
                                found = true
                                existing_char.is_series = true
                                existing_char.from_series = true
                                local prefix = string.format("[From Book %s] ", SeriesManager.formatIndex(idx))
                                local clean_desc = SeriesManager.currentBookText(new_char.description or "") or ""
                                clean_desc = clean_desc:gsub("^%[From Book [%d%.]+%]%s*", "")
                                if clean_desc ~= "" then
                                    local exist_desc = existing_char.description or ""
                                    if not exist_desc:find(prefix, 1, true)
                                        and not SeriesManager.descriptionContainsSection(exist_desc, clean_desc) then
                                        if exist_desc ~= "" then
                                            existing_char.description = exist_desc .. "\n\n" .. prefix .. clean_desc
                                        else
                                            existing_char.description = prefix .. clean_desc
                                        end
                                    end
                                    existing_char.description = SeriesManager.reorderSeriesDescription(existing_char.description)
                                end
                                break
                            end
                        end
                    end
                    
                    if not found then
                        local char_copy = buildSeriesPriorCopy(new_char, idx, "description")
                        char_copy.sort_order = 10000 + idx * 1000 + (tonumber(char_copy.sort_order) or #self.characters)
                        table.insert(self.characters, char_copy)
                    end
                end
            end

            local incoming_locations = book_data.locations or {}
            if self.filterSeriesItems then
                incoming_locations = self:filterSeriesItems(incoming_locations, "locations", cache_data, prior_indices, idx)
            end
            for _, new_loc in ipairs(incoming_locations) do
                if new_loc and new_loc.name and new_loc.name ~= "" then
                    local found = false
                    local lower_name = utils.nameKey(new_loc.name)
                    for _, existing_loc in ipairs(entityFirst(self.locations, new_loc)) do
                        if existing_loc and existing_loc.name then
                            if utils.nameKey(existing_loc.name) == lower_name
                                or (new_loc.entity_id and existing_loc.entity_id == new_loc.entity_id) then
                                found = true
                                existing_loc.is_series = true
                                existing_loc.from_series = true
                                local prefix = string.format("[From Book %s] ", SeriesManager.formatIndex(idx))
                                local clean_desc = SeriesManager.currentBookText(new_loc.description or "") or ""
                                clean_desc = clean_desc:gsub("^%[From Book [%d%.]+%]%s*", "")
                                if clean_desc ~= "" then
                                    local exist_desc = existing_loc.description or ""
                                    if not exist_desc:find(prefix, 1, true)
                                        and not SeriesManager.descriptionContainsSection(exist_desc, clean_desc) then
                                        if exist_desc ~= "" then
                                            existing_loc.description = exist_desc .. "\n\n" .. prefix .. clean_desc
                                        else
                                            existing_loc.description = prefix .. clean_desc
                                        end
                                    end
                                    existing_loc.description = SeriesManager.reorderSeriesDescription(existing_loc.description)
                                end
                                break
                            end
                        end
                    end
                    if not found then
                        local loc_copy = buildSeriesPriorCopy(new_loc, idx, "description")
                        table.insert(self.locations, loc_copy)
                    end
                end
            end

            local incoming_terms = book_data.terms or {}
            if self.filterSeriesItems then
                incoming_terms = self:filterSeriesItems(incoming_terms, "terms", cache_data, prior_indices, idx)
            end
            for _, new_term in ipairs(incoming_terms) do
                if new_term and new_term.name and new_term.name ~= "" then
                    local found = false
                    local lower_name = utils.nameKey(new_term.name)
                    for _, existing_term in ipairs(entityFirst(self.terms, new_term)) do
                        if existing_term and existing_term.name then
                            if utils.nameKey(existing_term.name) == lower_name
                                or (new_term.entity_id and existing_term.entity_id == new_term.entity_id) then
                                found = true
                                existing_term.is_series = true
                                existing_term.from_series = true
                                local prefix = string.format("[From Book %s] ", SeriesManager.formatIndex(idx))
                                local clean_def = SeriesManager.currentBookText(new_term.definition or new_term.description or "") or ""
                                clean_def = clean_def:gsub("^%[From Book [%d%.]+%]%s*", "")
                                if clean_def ~= "" then
                                    local exist_def = existing_term.definition or ""
                                    if not exist_def:find(prefix, 1, true)
                                        and not SeriesManager.descriptionContainsSection(exist_def, clean_def) then
                                        if exist_def ~= "" then
                                            existing_term.definition = exist_def .. "\n\n" .. prefix .. clean_def
                                        else
                                            existing_term.definition = prefix .. clean_def
                                        end
                                    end
                                    existing_term.definition = SeriesManager.reorderSeriesDescription(existing_term.definition)
                                end
                                break
                            end
                        end
                    end
                    if not found then
                        local term_copy = buildSeriesPriorCopy(new_term, idx, "definition")
                        table.insert(self.terms, term_copy)
                    end
                end
            end

            local events = {}
            for _, new_event in ipairs(book_data.timeline or {}) do
                if new_event and new_event.event and new_event.event ~= "" then
                    table.insert(events, new_event.event)
                end
            end
            if #events > 0 then
                local book_title = book_data.title or (cache_data.books and cache_data.books[idx] and cache_data.books[idx].title) or ""
                local label
                if book_title and book_title ~= "" then
                    label = string.format("[Book %s: %s]", SeriesManager.formatIndex(idx), book_title)
                else
                    label = string.format("[Book %s]", SeriesManager.formatIndex(idx))
                end
                local consolidated_event = table.concat(events, "\n\n")
                local ev_copy = {
                    chapter = label,
                    event = consolidated_event,
                    page = -1000 + idx,
                    source = "series_prior",
                    source_book = idx
                }
                table.insert(self.timeline, ev_copy)
            end
        end
    end

    local toc = self.ui and self.ui.document and self.ui.document.getToc and utils:flattenTOC(self.ui.document:getToc()) or {}
    self:assignTimelinePages(self.timeline, toc, true)
    if self.filterOrphanTimelineEvents then
        self.timeline = self:filterOrphanTimelineEvents(self.timeline, toc)
    end
    self:sortTimelineByTOC(self.timeline)
    if self.applyTimelineChoices then self:applyTimelineChoices() end

    local function dedupeSeriesText(item, key)
        if item and type(item[key]) == "string" then
            item[key] = SeriesManager.reorderSeriesDescription(item[key])
            if key ~= "description" and type(item.description) == "string" then
                item.description = SeriesManager.reorderSeriesDescription(item.description)
            end
        end
    end
    for _, item in ipairs(self.characters) do dedupeSeriesText(item, "description") end
    for _, item in ipairs(self.locations) do dedupeSeriesText(item, "description") end
    for _, item in ipairs(self.terms) do dedupeSeriesText(item, "definition") end

    -- The import has just brought back every entry the reader merged into another
    if self.applyEntityMerges then
        self:applyEntityMerges(self.inheritedMerges(cache_data, prior_indices))
    end

    -- Re-sort characters by frequency against current book text if provided
    local text_for_sort = book_text or self.book_text or ""
    if self.characters and #self.characters > 0 and text_for_sort ~= "" then
        self:sortDataByFrequency(self.characters, text_for_sort, "name")
    end

    self.series_context_loaded = true
    if not skip_save then
        if not self.cache_manager then
            self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
        end
        local book_path = self.ui and self.ui.document and self.ui.document.file
        if book_path then
            if not self.book_data then
                self.book_data = self.cache_manager:loadCache(book_path) or {}
            end
            local cache = self.book_data
            cache.series_context_loaded = true
            cache.series_slug = series_info.slug
            if series_info.index then
                cache.series_index = series_info.index
            end
            if series_info.name then
                cache.series = series_info.name
            end
            cache.characters = self.characters
            cache.locations = self.locations
            cache.terms = self.terms
            cache.timeline = self.timeline
            if self.seriesPriorCacheStamps then
                cache.series_prior_stamps = self:seriesPriorCacheStamps()
            end
            cache.images = (self.images and #self.images > 0 and self.images) or cache.images or (self.book_data and self.book_data.images)
            cache.timeline_event_len = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.timeline_event_len) or cache.timeline_event_len or 200
            cache.last_fetch_page = self.book_data and self.book_data.last_fetch_page
            cache.story_fetch_state = self.book_data and self.book_data.story_fetch_state
            self.cache_manager:asyncSaveCache(book_path, cache)
            self.book_data = cache
        end
    end
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if self.scanBookForEntities and settings.entity_footnotes_enabled == true then
        self:scanBookForEntities()
    end
end

function M:fetchSeriesContext(is_silent, init_wait_dialog, cancel_ref)
    if self.flushSeriesSync then
        self:flushSeriesSync()
    end

    local function closeInitWait()
        if init_wait_dialog then
            UIManager:close(init_wait_dialog)
            init_wait_dialog = nil
        end
    end

    if cancel_ref and cancel_ref.cancelled then
        self:log("XRayPlugin: Series: fetchSeriesContext early exit: cancel_ref is cancelled")
        closeInitWait()
        return
    end

    if not self.ui or not self.ui.document then
        self:log("XRayPlugin: Series: fetchSeriesContext called with no document/ui, aborting")
        closeInitWait()
        return
    end

    if not self.ai_helper or not self.ai_helper.settings or not self.ai_helper.settings.series_context_enabled then
        self:log("XRayPlugin: Series: fetchSeriesContext early exit: setting series_context_enabled is false or nil")
        closeInitWait()
        return
    end

    local props = self.ui.document:getProps() or {}
    local title = sanitizeMetadata(props.title)
    local author = sanitizeMetadata(props.authors)

    self:log("XRayPlugin: Series: fetchSeriesContext starting for: title=" .. tostring(title) .. ", author=" .. tostring(author))
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end

    if init_wait_dialog and self.ai_helper then self.ai_helper:setTrapWidget(init_wait_dialog) end
    local series_info = (self.series_manager and self.series_manager.getSeriesInfo and self.series_manager:getSeriesInfo(self.book_data, props, title, author, self.ai_helper))
        or (self.series_manager and self.series_manager.detectSeries and self.series_manager:detectSeries(props, title, author, self.ai_helper))
    if init_wait_dialog and self.ai_helper then self.ai_helper:resetTrapWidget() end
    if cancel_ref and cancel_ref.cancelled then
        self:log("XRayPlugin: Series: fetchSeriesContext cancelled after detectSeries")
        closeInitWait()
        return
    end

    if not series_info or not series_info.name or not series_info.index or series_info.index <= 1 then
        self:log("XRayPlugin: Series: No series detected or current book is the first one in the series. series_info=" .. (series_info and ("name=" .. tostring(series_info.name) .. ", index=" .. tostring(series_info.index)) or "nil"))
        closeInitWait()
        if not is_silent then
            UIManager:show(InfoMessage:new{
                text = self.loc:t("series_no_prior_detected") or "No prior books detected for this series.",
                timeout = 5
            })
        end
        return
    end

    local slug = series_info.slug
    self:log("XRayPlugin: Series: Detected series=" .. series_info.name .. ", index=" .. tostring(series_info.index) .. ", slug=" .. tostring(slug))

    local cache_data = self.series_manager:loadSeriesCache(slug) or { books = {} }
    cache_data.books = cache_data.books or {}

    if init_wait_dialog and self.ai_helper then self.ai_helper:setTrapWidget(init_wait_dialog) end
    local doc_file = self.ui and self.ui.document and self.ui.document.file
    local prior_books = self.series_manager:getPriorBookList(series_info, author, self.ai_helper, doc_file)
    if init_wait_dialog and self.ai_helper then self.ai_helper:resetTrapWidget() end
    if cancel_ref and cancel_ref.cancelled then
        self:log("XRayPlugin: Series: fetchSeriesContext cancelled after getPriorBookList")
        closeInitWait()
        return
    end

    if #prior_books == 0 then
        self:log("XRayPlugin: Series: getPriorBookList returned empty list, using generated placeholders")
        for _, i in ipairs(SeriesManager.wholeIndicesBefore(series_info.index)) do
            table.insert(prior_books, {
                index = i,
                title = string.format("%s (Book %d)", series_info.name, i),
                author = author or "Unknown Author"
            })
        end
    else
        self:log("XRayPlugin: Series: getPriorBookList returned " .. tostring(#prior_books) .. " prior books")
    end

    local missing_books = {}
    local books_needing_timeline_summary = {}

    for _, book in ipairs(prior_books) do
        local idx = book.index
        local cached_book = cache_data.books and cache_data.books[idx]

        -- Always re-read the book's own cache. The series cache can lag behind it.
        local has_entities = bookHasEntities(cached_book, self.series_manager)
        local check_path = book.path or (cache_data.book_paths and cache_data.book_paths[idx]) or doc_file
        local local_book = self.series_manager and self.series_manager.findLocalBookXRay and self.series_manager:findLocalBookXRay(series_info, idx, check_path, book.title, self.cache_manager, true)
        if bookHasEntities(local_book, self.series_manager) then
            cached_book = local_book
            cache_data.books[idx] = local_book
            has_entities = true
            self:log("XRayPlugin: Series: Found local X-Ray data on device for Book " .. tostring(idx) .. ": " .. tostring(book.title))
        end

        if cached_book and has_entities then
            self:log("XRayPlugin: Series: Cache HIT for book index " .. tostring(idx) .. " (" .. (cached_book.source or "cached") .. "): " .. tostring(book.title))
            if cached_book.source == "local_xray" and cached_book.timeline and #cached_book.timeline > 1 and not cached_book.timeline_summarized then
                table.insert(books_needing_timeline_summary, { index = idx, book = cached_book })
            end
        else
            self:log("XRayPlugin: Series: Cache MISS for book index " .. tostring(idx) .. ": " .. tostring(book.title))
            table.insert(missing_books, book)
        end
    end

    if #missing_books == 0 and #books_needing_timeline_summary == 0 then
        self:log("XRayPlugin: Series: All prior books are already cached. Merging context immediately.")
        closeInitWait()
        self:mergeSeriesContext(cache_data, series_info)
        if not is_silent then
            local count = #prior_books
            local loaded_msg = self.loc:t("series_context_loaded", count)
            UIManager:show(InfoMessage:new{
                text = loaded_msg,
                timeout = 5
            })
        end
        return
    end

    local NetworkMgr = require("ui/network/manager")
    local is_online = NetworkMgr and NetworkMgr.isOnline and NetworkMgr:isOnline()
    if #missing_books == 0 and not is_online then
        self:log("XRayPlugin: Series: Device offline. Merging local series context with raw chapter timeline events.")
        closeInitWait()
        self:mergeSeriesContext(cache_data, series_info)
        if not is_silent then
            local count = #prior_books
            local loaded_msg = self.loc:t("series_context_loaded", count)
            UIManager:show(InfoMessage:new{
                text = loaded_msg,
                timeout = 5
            })
        end
        return
    end

    local total_tasks = #books_needing_timeline_summary + #missing_books
    self:log("XRayPlugin: Series: Needs " .. tostring(#books_needing_timeline_summary) .. " timeline summaries and " .. tostring(#missing_books) .. " AI book fetches. Running when online.")

    NetworkMgr:runWhenOnline(function()
        closeInitWait()
        if cancel_ref and cancel_ref.cancelled then
            self:log("XRayPlugin: Series: runWhenOnline fired after user cancelled")
            return
        end
        local is_cancelled = cancel_ref and cancel_ref.cancelled or false
        local wait_msg

        local function showProgress(current_idx, total_count, book_title)
            if is_silent then return end
            closeInitWait()
            if wait_msg then UIManager:close(wait_msg) end

            local progress_text = self.loc:t("fetching_series_context", current_idx, total_count)
            wait_msg = ButtonDialog:new{
                modal = true,
                title = progress_text .. "\n\n" .. book_title .. "\n\n" .. (self.loc:t("fetching_wait") or "This may take a moment.\nTap Cancel to stop."),
                buttons = {{{
                    text = self.loc:t("cancel") or "Cancel",
                    callback = function()
                        is_cancelled = true
                        self:log("XRayPlugin: Series: User tapped Cancel on progress dialog.")
                        if wait_msg then
                            if wait_msg.dismiss_callback then
                                wait_msg.dismiss_callback()
                            end
                            UIManager:close(wait_msg)
                        end
                    end
                }}}
            }
            UIManager:show(wait_msg)
        end

        local function processNextTask(task_idx)
            if is_cancelled then
                self:log("XRayPlugin: Series: fetch series context cancelled by user.")
                return
            end

            if task_idx > total_tasks then
                self:log("XRayPlugin: Series: All series tasks completed. Saving series cache and merging context.")
                if wait_msg then UIManager:close(wait_msg) end
                self.series_manager:saveSeriesCache(slug, cache_data)
                self:mergeSeriesContext(cache_data, series_info)

                if not is_silent then
                    local count = #prior_books
                    local loaded_msg = self.loc:t("series_context_loaded", count)
                    UIManager:show(InfoMessage:new{
                        text = loaded_msg,
                        timeout = 5
                    })
                end
                return
            end

            -- Tasks 1..#books_needing_timeline_summary: summarize local timelines
            if task_idx <= #books_needing_timeline_summary then
                local item = books_needing_timeline_summary[task_idx]
                local current_book = item.book
                self:log("XRayPlugin: Series: Summarizing local chapter events for Book " .. tostring(item.index) .. " (" .. tostring(task_idx) .. "/" .. tostring(total_tasks) .. "): " .. tostring(current_book.title))
                showProgress(task_idx, total_tasks, current_book.title or ("Book " .. tostring(item.index)))

                UIManager:scheduleIn(0.5, function()
                    coroutine.wrap(function()
                        if is_cancelled or self.destroyed or not self.ui or not self.ui.document then return end

                        local event_lines = {}
                        for _, ev in ipairs(current_book.timeline or {}) do
                            if ev.event and ev.event ~= "" then
                                table.insert(event_lines, string.format("[%s] %s", ev.chapter or "Event", ev.event))
                            end
                        end
                        local events_text = table.concat(event_lines, "\n\n")

                        local context = {
                            series_name = series_info.name,
                            index = item.index,
                            events_text = events_text
                        }
                        local prompt = self.ai_helper:createPrompt(current_book.title, current_book.author or author, context, "local_timeline_summary")
                        self.ai_helper:setTrapWidget(wait_msg)
                        local result, err_code, err_msg = self.ai_helper:executeUnifiedRequest(prompt)
                        self.ai_helper:resetTrapWidget()

                        if is_cancelled then return end

                        if result and result.timeline and #result.timeline > 0 then
                            self:log("XRayPlugin: Series: Synthesized full book summary for local Book " .. tostring(item.index))
                            current_book.timeline = result.timeline
                            current_book.timeline_summarized = true
                            cache_data.books[item.index].timeline = result.timeline
                            cache_data.books[item.index].timeline_summarized = true
                            self.series_manager:saveSeriesCache(slug, cache_data)
                        else
                            self:log("XRayPlugin: Series: Local timeline summary AI call skipped/failed (err: " .. tostring(err_msg) .. "). Keeping raw chapter events.")
                        end

                        processNextTask(task_idx + 1)
                    end)()
                end)
                return
            end

            -- Remaining tasks: fetch missing books from AI via series_book_summary
            local missing_idx = task_idx - #books_needing_timeline_summary
            local current_book = missing_books[missing_idx]
            self:log("XRayPlugin: Series: Fetching AI context for book " .. tostring(current_book.index) .. " (" .. tostring(task_idx) .. "/" .. tostring(total_tasks) .. "): " .. tostring(current_book.title))
            showProgress(task_idx, total_tasks, current_book.title)

            UIManager:scheduleIn(0.5, function()
                coroutine.wrap(function()
                    if is_cancelled or self.destroyed or not self.ui or not self.ui.document then return end

                    local context = {
                        series_name = series_info.name,
                        index = current_book.index
                    }
                    local prompt = self.ai_helper:createPrompt(current_book.title, current_book.author or author, context, "series_book_summary")
                    
                    self.ai_helper:setTrapWidget(wait_msg)
                    local result, err_code, err_msg = self.ai_helper:executeUnifiedRequest(prompt)
                    self.ai_helper:resetTrapWidget()

                    if is_cancelled then return end

                    if not result then
                        self:log("XRayPlugin: Series: Failed fetching book summary for " .. tostring(current_book.title) .. ", err_code=" .. tostring(err_code) .. ", err_msg=" .. tostring(err_msg))
                        if wait_msg then UIManager:close(wait_msg) end
                        if not is_silent then
                            local ButtonDialog = require("ui/widget/buttondialog")
                            local err_title, err_text = utils:getFriendlyError(err_code, err_msg, self.loc)
                            local err_box
                            err_box = ButtonDialog:new{
                                modal = true,
                                title = err_title .. "\n\n" .. err_text,
                                text = err_text,
                                buttons = {{{ text = self.loc:t("ok") or "OK", callback = function() if err_box then UIManager:close(err_box) end end }}}
                            }
                            UIManager:show(err_box)
                        end
                        return
                    end

                    self:log("XRayPlugin: Series: Fetched context for " .. tostring(current_book.title) .. ". Characters=" .. tostring(#(result.characters or {})) .. ", locations=" .. tostring(#(result.locations or {})) .. ", terms=" .. tostring(#(result.terms or {})) .. ", timeline=" .. tostring(#(result.timeline or {})))

                    local existing_book = cache_data.books[current_book.index]
                    local book_path = current_book.path or (cache_data.book_paths and cache_data.book_paths[current_book.index]) or (existing_book and existing_book.path)
                    cache_data.books[current_book.index] = {
                        title = current_book.title,
                        author = current_book.author,
                        path = book_path,
                        characters = result.characters or {},
                        locations = result.locations or {},
                        terms = result.terms or {},
                        timeline = result.timeline or {},
                        source = "llm_summary"
                    }
                    if book_path then
                        cache_data.book_paths = cache_data.book_paths or {}
                        cache_data.book_paths[current_book.index] = book_path
                    end
                    -- Save after each book so a later failure or cancel doesn't
                    -- discard the books already fetched; a retry then only
                    -- fetches the ones still missing.
                    self.series_manager:saveSeriesCache(slug, cache_data)

                    processNextTask(task_idx + 1)
                end)()
            end)
        end

        processNextTask(1)
    end)
end

function M:checkpointHorizonScan()
    local doc_file = (self.ui and self.ui.document) and self.ui.document.file
    if not doc_file then return end
    if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
    if not self.book_data then self.book_data = {} end

    if self.sortTimelineByTOC and self.timeline and #self.timeline > 1 then
        self:sortTimelineByTOC(self.timeline)
    end

    local cache = self.book_data
    cache.characters = self.characters or {}
    cache.locations = self.locations or {}
    cache.terms = self.terms or {}
    cache.historical_figures = self.historical_figures or {}
    cache.timeline = self.timeline or {}
    cache.chapters_fetched = self.chapters_fetched or {}
    cache.chapters_enriched = self.chapters_enriched or cache.chapters_enriched
    cache.author_info = self.author_info or cache.author_info
    cache.book_title = cache.book_title or (self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps().title)
    cache.book_author = cache.book_author or (self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps().authors)
    cache.images = (self.images and #self.images > 0 and self.images) or cache.images or (self.book_data and self.book_data.images)
    cache.timeline_event_len = (self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.timeline_event_len) or cache.timeline_event_len or 200
    cache.last_fetch_page = self.book_data and self.book_data.last_fetch_page
    cache.story_fetch_state = self.book_data and self.book_data.story_fetch_state

    self.cache_manager:asyncSaveCache(doc_file, cache)
    self:log(string.format("XRayPlugin: Checkpoint saved - Cache totals: %d characters, %d locations, %d terms, %d timeline events.",
        #(self.characters or {}), #(self.locations or {}), #(self.terms or {}), #(self.timeline or {})))
end

local function story_entities(plugin, list, story_id)
    if not story_id then return list or {} end
    local filt = {}
    for _, entity in ipairs(list or {}) do
        local is_rec = entity.is_recurring or (plugin.isEntityRecurring and plugin:isEntityRecurring(entity))
        local st = entity.story_id or (plugin.resolveEntityStory and plugin:resolveEntityStory(entity))
        if is_rec or st == story_id then table.insert(filt, entity) end
    end
    return filt
end

local function alias_suffix(entity)
    if entity.aliases and #entity.aliases > 0 then
        return " (Aliases: " .. table.concat(entity.aliases, ", ") .. ")"
    end
    return ""
end

local function clip_text(text, limit)
    text = tostring(text or "")
    if #text > limit then
        -- Not in the middle of an accented letter
        while limit > 0 and (text:byte(limit + 1) or 0) >= 0x80 and (text:byte(limit + 1) or 0) < 0xC0 do limit = limit - 1 end
        return text:sub(1, limit) .. "..."
    end
    return text
end

local NAME_PARTICLES = { de = true, du = true, des = true, da = true, di = true, of = true, van = true, von = true, the = true, le = true, la = true, les = true }

-- The words of a name, and its given name: the first word that is not a title. "Count of X" has none.
local function name_parts(name)
    local words, given = {}, nil
    for word in utils.nameKey(tostring(name or "")):gsub("[%s%-]+", " "):gmatch("%S+") do table.insert(words, word) end
    for _, word in ipairs(words) do
        if NAME_PARTICLES[word] or word:find("^[dl]'") then break end
        if not utils:isGenericNameWord(word) then given = word; break end
    end
    return words, given
end

-- People somebody could take for another: same given name, a name or alias in common, or one
-- known by the bare family name of the other. Returns a set of entries.
function M.confusablePeople(characters)
    local owners, clash = {}, {}
    local function claim(kind, key, person)
        key = kind .. key
        local first = owners[key]
        if first and first ~= person then clash[first], clash[person] = true, true end
        owners[key] = first or person
    end
    local single = {}
    for _, person in ipairs(characters or {}) do
        local words, given = name_parts(person.name)
        if given and #given >= 4 then claim("given ", given, person) end
        local names = { person.name }
        for _, alias in ipairs(type(person.aliases) == "table" and person.aliases or {}) do table.insert(names, alias) end
        for _, name in ipairs(names) do
            if type(name) == "string" and not utils:isTitleAlone(name) then
                claim("name ", utils.nameKey(name), person)
                local parts = name_parts(name)
                if #parts == 1 and #parts[1] >= 4 then table.insert(single, { parts[1], person }) end
            end
        end
        if #words > 1 then owners["family " .. words[#words]] = owners["family " .. words[#words]] or {} table.insert(owners["family " .. words[#words]], person) end
    end
    for _, item in ipairs(single) do
        for _, other in ipairs(owners["family " .. item[1]] or {}) do
            if other ~= item[2] then clash[other], clash[item[2]] = true, true end
        end
    end
    return clash
end

-- Stable identity list: every known name and alias, without chapter descriptions.
-- Descriptions of people, places, and terms named in the current chapter are
-- sent separately so the shared prefix can be cached.
--
-- Character entries include age, birth date and role. Only people who can be taken for one
-- another also get the start of their description: sent for everybody, it was most of the list.
local function manifestCharSuffix(c, with_description)
    local parts = {}
    if c.age and tostring(c.age) ~= "" then table.insert(parts, "Age: " .. tostring(c.age)) end
    if c.birth_date and tostring(c.birth_date) ~= "" then table.insert(parts, "Born: " .. tostring(c.birth_date)) end
    if c.role and tostring(c.role) ~= "" then table.insert(parts, "Role: " .. tostring(c.role)) end
    if c.aliases and #c.aliases > 0 then table.insert(parts, "Aliases: " .. table.concat(c.aliases, ", ")) end
    local desc = tostring(c.description or "")
    if with_description and desc ~= "" then table.insert(parts, "Desc: " .. clip_text(desc, 160)) end
    if #parts > 0 then return " | " .. table.concat(parts, " | ") end
    return ""
end

local function manifestCharLine(c, with_description)
    return "- " .. (c.name or "?") .. manifestCharSuffix(c, with_description)
end

-- With `text`, the sheet line only of the entries it names, and the bare name of all the others: the
-- AI still knows who exists already.
function M:buildCompactEntityManifest(story_id, text)
    local lines = {}
    local names_it = text and require(plugin_path .. "xray_named_entries").namer(text)
    local function add(list, title, line_of, by_part)
        if #list == 0 then return end
        table.insert(lines, title)
        local others = {}
        for _, entry in ipairs(list) do
            if not names_it or names_it(entry, by_part) then
                table.insert(lines, line_of(entry))
            elseif entry.name then
                table.insert(others, entry.name)
            end
        end
        if #others > 0 then table.insert(lines, "- Also known, by name only: " .. table.concat(others, "; ")) end
    end
    local chars = story_entities(self, self.characters, story_id)
    local alike = #chars > 0 and M.confusablePeople(chars) or {}
    add(chars, "CHARACTERS:", function(c) return manifestCharLine(c, alike[c]) end, true)
    local function plain_line(entry) return "- " .. (entry.name or "?") .. alias_suffix(entry) end
    add(story_entities(self, self.locations, story_id), "\nLOCATIONS:", plain_line, true)
    add(story_entities(self, self.terms, story_id), "\nTERMS:", plain_line, false)
    local corrections = self.getReaderCorrections and self:getReaderCorrections(story_id) or ""
    if corrections ~= "" then table.insert(lines, "\n" .. corrections) end
    if #lines == 0 then return "None" end
    return table.concat(lines, "\n")
end

-- People who share a given name used in this chapter, with what tells them apart.
function M.sameGivenNameNote(characters, chapter_text)
    local text = " " .. utils.nameKey(chapter_text or ""):gsub("[%s%p]+", " ") .. " "
    local groups, order = {}, {}
    for _, c in ipairs(characters or {}) do
        local words = {}
        for word in utils.nameKey(c.name or ""):gmatch("%S+") do table.insert(words, word) end
        local given = (words[1] == "saint" or words[1] == "sainte") and words[2] or words[1]
        if given and #given >= 4 then
            if not groups[given] then
                groups[given] = {}
                table.insert(order, given)
            end
            table.insert(groups[given], c)
        end
    end
    local lines = {}
    for _, given in ipairs(order) do
        if #groups[given] > 1 and text:find(" " .. given .. " ", 1, true) then
            local people = {}
            for _, c in ipairs(groups[given]) do
                if #people < 14 then
                    local facts = {}
                    if type(c.birth_date) == "string" and c.birth_date ~= "" then table.insert(facts, "born " .. c.birth_date) end
                    if utils.statusKey(c.status) == "dead" then table.insert(facts, "dead") end
                    if type(c.role) == "string" and c.role ~= "" then table.insert(facts, clip_text(c.role, 60)) end
                    table.insert(people, c.name .. (#facts > 0 and " (" .. table.concat(facts, ", ") .. ")" or ""))
                end
            end
            table.insert(lines, "- " .. table.concat(people, " | "))
        end
    end
    if #lines == 0 then return "" end
    return "SAME GIVEN NAME, DIFFERENT PEOPLE (decide which one the sentence means; never mix their families):\n"
        .. table.concat(lines, "\n")
end

function M:buildChapterPresenceNotes(story_id, chapter_text)
    local RichFields = require(plugin_path .. "xray_rich_fields")
    local lines = { "PRESENT IN THIS CHAPTER:" }
    local chars = story_entities(self, self.characters, story_id)
    local named = RichFields.mentionFinder(chapter_text, chars)
    for _, c in ipairs(chars) do
        if named(c) then
            local role, status, desc
            if self.resolveEntityState then
                role, status, desc = self:resolveEntityState(c)
            else
                role, status, desc = c.role, c.status or "alive", c.description
            end
            table.insert(lines, string.format("- %s | Role: %s | Status: %s | %s",
                c.name or "?", role or "Unknown", status or "alive", clip_text(desc, 280)))
        end
    end
    local locs = story_entities(self, self.locations, story_id)
    named = RichFields.mentionFinder(chapter_text, locs)
    for _, l in ipairs(locs) do
        if named(l) then
            local desc = l.description
            if self.resolveEntityState then
                local _, _, resolved = self:resolveEntityState(l)
                desc = resolved or (self.readableText and (self:readableText(l) or "") or desc)
            end
            table.insert(lines, "- " .. (l.name or "?") .. " | " .. clip_text(desc, 150))
        end
    end
    local terms = story_entities(self, self.terms, story_id)
    named = RichFields.mentionFinder(chapter_text, terms)
    for _, t in ipairs(terms) do
        if named(t) then
            local desc = t.description or t.definition
            if self.resolveEntityState then
                local _, _, resolved = self:resolveEntityState(t)
                desc = resolved or (self.readableText and (self:readableText(t) or "") or desc)
            end
            table.insert(lines, "- " .. (t.name or "?") .. " | " .. clip_text(desc, 150))
        end
    end
    if #lines == 1 then table.insert(lines, "- None of the known entities are named in this text.") end
    local alike = M.sameGivenNameNote(chars, chapter_text)
    if alike ~= "" then table.insert(lines, "\n" .. alike) end
    table.insert(lines, "")
    table.insert(lines, RichFields.missingSheetFieldsNote(self, chapter_text))
    return table.concat(lines, "\n")
end

function M:mergeCompanionRepairDelta(delta_data, chapter, chapter_idx)
    if type(delta_data) ~= "table" then return end
    chapter = chapter or {}
    chapter_idx = chapter_idx or chapter.narrative_chapter or chapter.toc_index or 1
    self:log(string.format("[XRayTRACE] mergeCompanionRepairDelta ch='%s' idx=%s (COMPANION REPAIR RUN)", tostring(chapter.title), tostring(chapter_idx)))
    if self.mergeChapterRichFieldsFromDelta then
        self:mergeChapterRichFieldsFromDelta(delta_data, chapter, chapter_idx, {
            book_index = self.book_data and (self.book_data.series_index or self.book_data.book_index),
            reader_page = self.getReadingProgressPage and self:getReadingProgressPage() or nil,
            chapter_end_page = chapter.end_page,
        })
    end
    if self.applyChapterPlacesFromDelta then
        pcall(function() self:applyChapterPlacesFromDelta(delta_data) end)
    end
    self._companion_repair_attempted = self._companion_repair_attempted or {}
    self._companion_repair_attempted[tonumber(chapter_idx) or chapter_idx] = true
    self.book_data = self.book_data or {}
    self.book_data.companion_repair_attempted = self._companion_repair_attempted
    self:log(string.format("XRayPlugin: Companion repair merged for '%s' (Ch. %s).",
        tostring(chapter.title or "?"), tostring(chapter_idx)))
end

local function sortStates(states)
    if not states or #states <= 1 then return end
    table.sort(states, function(s1, s2)
        local ch1, ch2 = s1.chapter_index or 0, s2.chapter_index or 0
        if ch1 ~= ch2 then return ch1 < ch2 end
        local p1, p2 = s1.page_hint or 0, s2.page_hint or 0
        if p1 ~= p2 then return p1 < p2 end
        return (s1.chapter_pct or 0) < (s2.chapter_pct or 0)
    end)
end

local function sortAllEntityStates(self)
    for _, list in ipairs({ self.characters, self.locations, self.terms, self.historical_figures }) do
        if type(list) == "table" then
            for _, e in ipairs(list) do
                if e and e.states then sortStates(e.states) end
            end
        end
    end
end

-- Module-level name normalization shared by the entity index and merge logic.
local function norm(s)
    if not s then return "" end
    return utils.nameKey(tostring(s))
end

-- An entry's own name always leads to it, even when another entry has that name as an alias.
local function index_entity(index, entity, with_name, with_aliases)
    local key = norm(entity.name)
    if with_name and key ~= "" then
        local held = index[key]
        if not held or norm(held.name) ~= key then index[key] = entity end
    end
    if with_aliases and type(entity.aliases) == "table" then
        for _, alias in ipairs(entity.aliases) do
            local alias_key = norm(alias)
            if alias_key ~= "" and not index[alias_key] then index[alias_key] = entity end
        end
    end
end

-- Build a name->entity hash index for O(1) lookups during batch merges.
-- Rebuilt once at the start of each batch and kept in sync as new entities are added.
function M:rebuildEntityIndex()
    self._entity_index = {
        characters = {},
        locations  = {},
        terms      = {},
    }
    local function indexList(list, key)
        if type(list) ~= "table" then return end
        for _, e in ipairs(list) do index_entity(self._entity_index[key], e, true, false) end
        for _, e in ipairs(list) do index_entity(self._entity_index[key], e, false, true) end
    end
    indexList(self.characters, "characters")
    indexList(self.locations,  "locations")
    indexList(self.terms,      "terms")
end

-- O(1) same-story entity lookup using the hash index.
-- Falls back to nil; callers handle anthology cross-story via the original findEntity.
function M:findEntityFast(list_type, name, aliases)
    if not self._entity_index or not self._entity_index[list_type] then return nil end
    if not name or name == "" then return nil end
    local nk = norm(name)
    if nk ~= "" then
        local e = self._entity_index[list_type][nk]
        if e then return e end
    end
    if type(aliases) == "table" then
        for _, a in ipairs(aliases) do
            local ak = norm(a)
            if ak ~= "" then
                local e = self._entity_index[list_type][ak]
                if e then return e end
            end
        end
    end
    return nil
end

-- Add a newly created entity to the live index so later lookups in the same batch find it.
function M:indexNewEntity(list_type, entity)
    if not self._entity_index or not self._entity_index[list_type] then return end
    if not entity or not entity.name then return end
    index_entity(self._entity_index[list_type], entity, true, true)
end

function M:mergeSequentialChapterDelta(delta_data, chapter, chapter_idx, skip_checkpoint, defer_sort)
    ensure_entity_helpers(self)
    log(string.format("XRayFetch MERGE START self=%s M.index=%s self.index=%s",
        tostring(self), tostring(M.indexNewEntity ~= nil), tostring(self.indexNewEntity ~= nil)))
    if not delta_data or type(delta_data) ~= "table" then return end
    if type(chapter) == "number" then
        chapter = { toc_index = chapter, page = chapter_idx }
    else
        chapter = chapter or {}
    end
    chapter_idx = chapter_idx or chapter.toc_index or 1
    local toc_idx = tonumber(chapter.toc_index) or tonumber(chapter_idx)
    local narrative = chapter.narrative_chapter
    if narrative == nil and self.narrativeChapterForTocIndex and toc_idx then
        narrative = self:narrativeChapterForTocIndex(toc_idx)
    end
    if narrative ~= nil then chapter_idx = narrative end
    local ch_title = chapter.title or ("Chapter " .. tostring(chapter_idx))
    self:log(string.format("[XRayTRACE] mergeSequentialChapterDelta ch='%s' idx=%s (delta merge RUN)", tostring(chapter.title), tostring(chapter_idx)))
    local ch_page = tonumber(chapter.page)
    local ch_end_page = tonumber(chapter.end_page) or ch_page
    if ch_page and ch_end_page and ch_end_page < ch_page then
        ch_end_page = ch_page
    end
    local is_multi_page = (ch_page ~= nil and ch_end_page ~= nil and ch_end_page > ch_page)
    local ch_xp = chapter.xpointer

    -- A prefetch or forced scan of a later chapter must not rewrite the sheet
    -- the reader is looking at. New facts stay in gated states until that page.
    local reader_page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage())
        or (self.ui and self.ui.getCurrentPage and self.ui:getCurrentPage())
    local reader_chap = self.getCurrentChapterIndex and reader_page and self:getCurrentChapterIndex(reader_page)
    local merge_ahead = false
    if tonumber(chapter_idx) and tonumber(reader_chap) and tonumber(chapter_idx) > tonumber(reader_chap) then
        merge_ahead = true
    elseif ch_page and tonumber(reader_page) and ch_page > tonumber(reader_page) then
        merge_ahead = true
    end
    self._merge_ahead_of_reader = merge_ahead

    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local ch_story_id = chapter.story_id
    local ch_story_title = chapter.story_title
    if is_anthology and not ch_story_id then
        local st = nil
        if ch_page then
            st = self:getCurrentStory(ch_page)
        elseif toc_idx and self.chapter_analyzer and self.chapter_analyzer.getStoryForTocIndex then
            local custom_depth = self.book_data and self.book_data.story_toc_depth
            st = self.chapter_analyzer:getStoryForTocIndex(self.ui, toc_idx, custom_depth)
        end
        if st then
            ch_story_id = st.story_id
            ch_story_title = st.story_title
        end
    end

    self.characters = self.characters or {}
    self.locations = self.locations or {}
    self.terms = self.terms or {}
    self.timeline = self.timeline or {}

    if self.filterDeletedItems then
        for key, category in pairs({
            new_characters = "characters", character_state_updates = "characters",
            new_locations = "locations", location_state_updates = "locations",
            new_terms = "terms", term_state_updates = "terms",
        }) do
            if type(delta_data[key]) == "table" then
                delta_data[key] = self:filterDeletedItems(delta_data[key], category, ch_story_id)
            end
        end
    end

    -- Rebuild the entity name index once per batch merge so lookups are O(1) instead of O(n).
    local rebuild_fn = self.rebuildEntityIndex or M.rebuildEntityIndex
    if rebuild_fn then
        local ok_rebuild, err_rebuild = pcall(function() rebuild_fn(self) end)
        if not ok_rebuild then
            self:log("XRayPlugin: ENTITY INDEX REBUILD ERROR: " .. tostring(err_rebuild))
        end
    else
        self:log("XRayPlugin: ENTITY INDEX REBUILD MISSING (no method on self or M)")
    end

    local new_chars, updated_chars = 0, 0
    local new_locs, updated_locs = 0, 0
    local new_terms, updated_terms = 0, 0
    local new_events = 0

    local function norm(s)
        if not s then return "" end
        return tostring(s):lower():gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    end

    local function makeId(prefix, name)
        local clean = (name or ""):lower():gsub("%s+", "_"):gsub("[^%w_]", "")
        return prefix .. "_" .. (clean ~= "" and clean or tostring(os.time()))
    end

    local function isSpecificMultiWordName(n)
        if not n or type(n) ~= "string" then return false end
        local words = {}
        for w in n:gmatch("%S+") do table.insert(words, w) end
        return #words >= 2
    end

    local function resolveChapterGate(raw_page, default_to_end)
        if ch_page == nil then
            return tonumber(raw_page), nil
        end
        local p = tonumber(raw_page)
        if not p then
            p = (default_to_end and is_multi_page) and ch_end_page or ch_page
        else
            p = math.max(ch_page, math.min(ch_end_page, p))
        end
        local pct = 0.0
        if is_multi_page then
            pct = math.floor(((p - ch_page) / (ch_end_page - ch_page)) * 10000 + 0.5) / 10000
        end
        return p, pct
    end

    local function seedBaselineStateIfMissing(existing, is_term)
        if not existing or (existing.states and #existing.states > 0) or existing.source == "series_prior" then
            return
        end
        if existing.source_book and SeriesManager.hasPriorSection(existing.definition or existing.description) then
            return
        end
        local desc_field = is_term and (existing.definition or existing.description) or existing.description
        if desc_field and desc_field ~= "" then
            local b_chap = existing.visible_from and existing.visible_from.chapter_index
            local b_page = existing.visible_from and existing.visible_from.page_hint
            if not b_chap and existing.history and #existing.history > 0 then
                b_page = existing.history[1].page or 1
                b_chap = 1
            end
            b_chap = b_chap or 1
            b_page = b_page or 1
            existing.states = {
                {
                    chapter_index = b_chap,
                    chapter_title = (existing.visible_from and existing.visible_from.chapter_title) or "Initial",
                    page_hint = b_page,
                    chapter_pct = 0.0,
                    ch_start_page = b_page,
                    ch_end_page = b_page,
                    role = existing.role,
                    status = existing.status or "alive",
                    description = desc_field,
                    evidence = "Initial appearance"
                }
            }
        end
    end

    local function givenNameTakenByAnother(list, given, except)
        if not given or given == "" or given:find(" ", 1, true) then return false end
        for _, other in ipairs(list or {}) do
            if other ~= except then
                local other_name = norm(other.name)
                if other_name ~= given and other_name:sub(1, #given + 1) == given .. " " then
                    return true
                end
            end
        end
        return false
    end

    local function distinctFullNames(a, b)
        local na, nb = norm(a), norm(b)
        return na ~= "" and nb ~= "" and na ~= nb
            and na:find(" ", 1, true) and nb:find(" ", 1, true)
    end

    local function findEntity(list, name, aliases)
        local n_target = norm(name)
        if n_target == "" then return nil end
        -- Pass 1: exact match or canonical match in the same story
        for _, e in ipairs(list) do
            local story_match = not is_anthology or not ch_story_id or (e.story_id or (self.resolveEntityStory and self:resolveEntityStory(e))) == ch_story_id
            if story_match and norm(e.name) == n_target then return e end
        end
        for _, e in ipairs(list) do
            local story_match = not is_anthology or not ch_story_id or (e.story_id or (self.resolveEntityStory and self:resolveEntityStory(e))) == ch_story_id
            if story_match then
                local alias_hit = false
                if e.aliases then
                    for _, a in ipairs(e.aliases) do
                        if norm(a) == n_target then alias_hit = true; break end
                    end
                end
                if alias_hit and not givenNameTakenByAnother(list, n_target, e) then
                    return e
                end
                if aliases and not distinctFullNames(e.name, name) then
                    for _, a in ipairs(aliases) do
                        if norm(e.name) == norm(a) then return e end
                    end
                end
                if self.namesMatchCanonical and self:namesMatchCanonical(e.name, name)
                    and not distinctFullNames(e.name, name) then
                    return e
                end
            end
        end

        -- Pass 2: in anthology mode, link across stories for multi-word or recurring entities
        if is_anthology and ch_story_id then
            for _, e in ipairs(list) do
                local eligible = e.is_recurring or (self.isEntityRecurring and self:isEntityRecurring(e)) or isSpecificMultiWordName(e.name)
                if eligible then
                    local matched = (norm(e.name) == n_target)
                    if not matched and e.aliases and not givenNameTakenByAnother(list, n_target, e) then
                        for _, a in ipairs(e.aliases) do
                            if norm(a) == n_target then matched = true; break end
                        end
                    end
                    if not matched and aliases and not distinctFullNames(e.name, name) then
                        for _, a in ipairs(aliases) do
                            if norm(e.name) == norm(a) then matched = true; break end
                        end
                    end
                    if not matched and self.namesMatchCanonical and self:namesMatchCanonical(e.name, name)
                        and not distinctFullNames(e.name, name) then
                        matched = true
                    end
                    if matched then
                        e.is_recurring = true
                        local ex_st = e.story_id or (self.resolveEntityStory and self:resolveEntityStory(e))
                        if self.markStoryPresence then
                            if ex_st then self:markStoryPresence(e.name, ex_st) end
                            self:markStoryPresence(e.name, ch_story_id)
                        else
                            if self.book_data then
                                self.book_data.story_presence = self.book_data.story_presence or {}
                                self.book_data.story_presence[e.name] = self.book_data.story_presence[e.name] or {}
                                if ex_st then self.book_data.story_presence[e.name][ex_st] = true end
                                self.book_data.story_presence[e.name][ch_story_id] = true
                            end
                        end
                        return e
                    end
                end
            end
        end

        return nil
    end

    local function findEntitySafe(list_type, name, aliases)
        -- The index knows names, not stories: two stories can each have their own Watson
        if self.findEntityFast and not (is_anthology and ch_story_id) then
            return self:findEntityFast(list_type, name, aliases)
        end
        local list = self[list_type]
        if type(list) ~= "table" then return nil end
        return findEntity(list, name, aliases)
    end

    local function story_match_ok(e)
        if not is_anthology or not ch_story_id then return true end
        local ex_st = e.story_id or (self.resolveEntityStory and self:resolveEntityStory(e))
        return ex_st == ch_story_id
    end

    -- Cross-list dedup: check if a term name matches an existing character name or alias.
    -- Prevents character nicknames/aliases from being misclassified as standalone terms.
    local function findCharacterByNameOrAlias(name)
        local n_target = norm(name)
        if n_target == "" then return nil end
        if type(self.characters) ~= "table" then return nil end
        for _, c in ipairs(self.characters) do
            if story_match_ok(c) and norm(c.name) == n_target then return c end
            if c.aliases and type(c.aliases) == "table" then
                for _, a in ipairs(c.aliases) do
                    if story_match_ok(c) and norm(a) == n_target then return c end
                end
            end
        end
        return nil
    end

    local function promotePriorEntity(existing, first_page, first_pct)
        if self.adoptPriorEntity then self:adoptPriorEntity(existing) end
        if existing.source == "series_prior" then
            existing.source = nil
            existing.is_series = true
            existing.sort_order = nil
        end
        if not existing.visible_from then
            existing.visible_from = {
                chapter_index = chapter_idx,
                chapter_title = ch_title,
                page_hint = first_page or ch_page,
                chapter_pct = first_pct or 0.0,
                ch_start_page = ch_page,
                ch_end_page = ch_end_page,
                xpointer = ch_xp
            }
        end
    end

    local function updateEntityDescPreservingPrior(existing, new_desc, key)
        if self.updateEntityDescPreservingPrior then
            return self:updateEntityDescPreservingPrior(existing, new_desc, key)
        end
        return M.updateEntityDescPreservingPrior(self, existing, new_desc, key)
    end

    -- A chapter that is scanned again replaces what its earlier scan said about an entry.
    -- The first impression stays when the entry was introduced here.
    local replaced = {}
    local function forgetEarlierScan(existing)
        if not chapter.rescan or replaced[existing] or existing.source == "series_prior" then return end
        replaced[existing] = true
        local introduced = existing.visible_from and existing.visible_from.chapter_index == chapter_idx
        local kept = {}
        for _, state in ipairs(existing.states or {}) do
            local here = state.chapter_index == chapter_idx and state.evidence ~= "Initial appearance"
            if not here or introduced then table.insert(kept, state) end
            if here then introduced = false end
        end
        existing.states = kept
    end

    local function mergeAliases(existing, new_aliases, gate_info)
        if not new_aliases or type(new_aliases) ~= "table" then return end
        existing.aliases = existing.aliases or {}
        local seen_a = {}
        for _, a in ipairs(existing.aliases) do seen_a[a:lower()] = true end
        for _, a in ipairs(new_aliases) do
            local a_clean = type(a) == "string" and a:match("^%s*(.-)%s*$") or ""
            if a_clean ~= "" and not seen_a[a_clean:lower()] then
                table.insert(existing.aliases, a_clean)
                seen_a[a_clean:lower()] = true
                if gate_info then
                    existing.alias_visible_from = existing.alias_visible_from or {}
                    existing.alias_visible_from[a_clean:lower()] = gate_info
                end
            end
        end
    end

    local function buildDeltaEntityStates(item, first_p, first_pc, full_p, full_pc, def_role, def_status)
        local intro_desc = type(item.intro_description) == "string" and item.intro_description:match("^%s*(.-)%s*$") or ""
        local full_desc = item.description or item.definition or ""
        local states = {}

        local function makeState(p_hint, p_pct, role, status, desc)
            local s = {
                chapter_index = chapter_idx,
                chapter_title = ch_title,
                page_hint = p_hint,
                chapter_pct = p_pct,
                ch_start_page = ch_page,
                ch_end_page = ch_end_page,
                xpointer = ch_xp,
                description = desc or "",
                evidence = item.evidence or ""
            }
            if role or def_role then s.role = role or def_role end
            if status or def_status then s.status = status or def_status end
            return s
        end

        if is_multi_page and intro_desc ~= "" and intro_desc ~= full_desc and full_p and first_p and full_p > first_p then
            table.insert(states, makeState(first_p, first_pc, item.intro_role or item.role, item.intro_status or item.status, intro_desc))
            table.insert(states, makeState(full_p, full_pc, item.role, item.status, full_desc))
        elseif is_multi_page and intro_desc == "" and full_p and first_p and full_p > first_p then
            table.insert(states, makeState(full_p, full_pc, item.role, item.status, full_desc))
        else
            table.insert(states, makeState(first_p, first_pc, item.role, item.status, full_desc))
        end
        return states, full_desc
    end

    -- 1. Characters: new
    if delta_data.new_characters and type(delta_data.new_characters) == "table" then
        for _, c in ipairs(delta_data.new_characters) do
            if c.name and c.name ~= "" then
                local first_page, first_pct = resolveChapterGate(c.first_page, false)
                local full_page, full_pct = resolveChapterGate(c.page, true)
                if full_page and first_page and full_page < first_page then
                    full_page, full_pct = first_page, first_pct
                end

                local existing = findEntitySafe("characters", c.name, c.aliases)
                if not existing and is_anthology then
                    existing = findEntity(self.characters, c.name, c.aliases)
                end
                if existing then
                    if not (self.isExternalEntry and self:isExternalEntry(existing)) then
                    updated_chars = updated_chars + 1
                    promotePriorEntity(existing, first_page, first_pct)
                    seedBaselineStateIfMissing(existing, false)
                    forgetEarlierScan(existing)
                    local upd_gate = {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = full_page,
                        chapter_pct = full_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                    }
                    mergeAliases(existing, c.aliases, upd_gate)
                    existing.states = existing.states or {}
                    table.insert(existing.states, {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = full_page,
                        chapter_pct = full_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                        role = c.role or existing.role,
                        status = c.status or existing.status or "alive",
                        description = c.description or existing.description,
                        evidence = c.evidence or ""
                    })
                    
                    if not merge_ahead then
                        if c.role and c.role ~= "" then existing.role = c.role end
                        if c.status and c.status ~= "" then existing.status = c.status end
                        updateEntityDescPreservingPrior(existing, c.description)
                    end
                    end
                else
                    new_chars = new_chars + 1
                    local states, full_desc = buildDeltaEntityStates(c, first_page, first_pct, full_page, full_pct, "Character", "alive")

                    local new_char = {
                        id = c.id or makeId("char", c.name),
                        name = c.name,
                        aliases = c.aliases or {},
                        role = c.role or "Character",
                        status = c.status or "alive",
                        description = full_desc,
                        story_id = ch_story_id,
                        story_title = ch_story_title,
                        visible_from = {
                            chapter_index = chapter_idx,
                            chapter_title = ch_title,
                            page_hint = first_page,
                            chapter_pct = first_pct,
                            ch_start_page = ch_page,
                            ch_end_page = ch_end_page,
                            xpointer = ch_xp
                        },
                        states = states
                    }
                    table.insert(self.characters, new_char)
                    self:indexNewEntity("characters", new_char)
                end
            end
        end
    end

    -- 2. Characters: state updates
    if delta_data.character_state_updates and type(delta_data.character_state_updates) == "table" then
        for _, u in ipairs(delta_data.character_state_updates) do
            if u.name and u.name ~= "" then
                local upd_page, upd_pct = resolveChapterGate(u.page, true)
                local existing = findEntitySafe("characters", u.name, u.aliases)
                if not existing and is_anthology then
                    existing = findEntity(self.characters, u.name, u.aliases)
                end
                if existing then
                    if not (self.isExternalEntry and self:isExternalEntry(existing)) then
                    updated_chars = updated_chars + 1
                    promotePriorEntity(existing, upd_page, upd_pct)
                    seedBaselineStateIfMissing(existing, false)
                    forgetEarlierScan(existing)
                    local upd_gate = {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = upd_page,
                        chapter_pct = upd_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                    }
                    mergeAliases(existing, u.aliases, upd_gate)
                    existing.states = existing.states or {}
                    local already_has_chapter_state = false
                    for _, s in ipairs(existing.states) do
                        if s.chapter_index == chapter_idx and (s.page_hint == upd_page or not is_multi_page) then
                            already_has_chapter_state = true
                            if u.role and u.role ~= "" then s.role = u.role end
                            if u.status and u.status ~= "" then s.status = u.status end
                            if u.change and u.change ~= "" then s.change = u.change end
                            if u.description and u.description ~= "" then s.description = u.description end
                            if u.evidence and u.evidence ~= "" then s.evidence = u.evidence end
                            s.page_hint = upd_page
                            s.chapter_pct = upd_pct
                            s.ch_start_page = ch_page
                            s.ch_end_page = ch_end_page
                            break
                        end
                    end
                    if not already_has_chapter_state then
                        table.insert(existing.states, {
                            chapter_index = chapter_idx,
                            chapter_title = ch_title,
                            page_hint = upd_page,
                            chapter_pct = upd_pct,
                            ch_start_page = ch_page,
                            ch_end_page = ch_end_page,
                            xpointer = ch_xp,
                            role = u.role or existing.role,
                            status = u.status or existing.status or "alive",
                            change = u.change or "",
                            description = u.description or existing.description,
                            evidence = u.evidence or ""
                        })
                        
                    end
                    if not merge_ahead then
                        if u.role and u.role ~= "" then existing.role = u.role end
                        if u.status and u.status ~= "" then existing.status = u.status end
                        updateEntityDescPreservingPrior(existing, u.description)
                    end
                    end
                else
                    new_chars = new_chars + 1
                    table.insert(self.characters, {
                        id = u.id or makeId("char", u.name),
                        name = u.name,
                        aliases = u.aliases or {},
                        role = u.role or "Character",
                        status = u.status or "alive",
                        description = u.description or "",
                        story_id = ch_story_id,
                        story_title = ch_story_title,
                        visible_from = {
                            chapter_index = chapter_idx,
                            chapter_title = ch_title,
                            page_hint = upd_page,
                            chapter_pct = upd_pct,
                            ch_start_page = ch_page,
                            ch_end_page = ch_end_page,
                            xpointer = ch_xp
                        },
                        states = {
                            {
                                chapter_index = chapter_idx,
                                chapter_title = ch_title,
                                page_hint = upd_page,
                                chapter_pct = upd_pct,
                                ch_start_page = ch_page,
                                ch_end_page = ch_end_page,
                                xpointer = ch_xp,
                                role = u.role or "Character",
                                status = u.status or "alive",
                                change = u.change or "",
                                description = u.description or "",
                                evidence = u.evidence or ""
                            }
                        }
                    })
                    self:indexNewEntity("characters", self.characters[#self.characters])
                end
            end
        end
    end

    -- 3. Locations: new & updates
    if delta_data.new_locations and type(delta_data.new_locations) == "table" then
        for _, l in ipairs(delta_data.new_locations) do
            if l.name and l.name ~= "" then
                local first_page, first_pct = resolveChapterGate(l.first_page, false)
                local full_page, full_pct = resolveChapterGate(l.page, true)
                if full_page and first_page and full_page < first_page then
                    full_page, full_pct = first_page, first_pct
                end

                local existing = findEntitySafe("locations", l.name)
                if not existing and is_anthology then
                    existing = findEntity(self.locations, l.name)
                end
                if existing then
                    if not (self.isExternalEntry and self:isExternalEntry(existing)) then
                    updated_locs = updated_locs + 1
                    promotePriorEntity(existing, first_page, first_pct)
                    seedBaselineStateIfMissing(existing, false)
                    forgetEarlierScan(existing)
                    existing.states = existing.states or {}
                    table.insert(existing.states, {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = full_page,
                        chapter_pct = full_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                        description = l.description or existing.description,
                        evidence = l.evidence or ""
                    })
                    
                    if not merge_ahead then
                        updateEntityDescPreservingPrior(existing, l.description)
                    end
                    end
                else
                    new_locs = new_locs + 1
                    local states, full_desc = buildDeltaEntityStates(l, first_page, first_pct, full_page, full_pct)

                    table.insert(self.locations, {
                        id = l.id or makeId("loc", l.name),
                        name = l.name,
                        description = full_desc,
                        story_id = ch_story_id,
                        story_title = ch_story_title,
                        visible_from = {
                            chapter_index = chapter_idx,
                            chapter_title = ch_title,
                            page_hint = first_page,
                            chapter_pct = first_pct,
                            ch_start_page = ch_page,
                            ch_end_page = ch_end_page,
                            xpointer = ch_xp
                        },
                        states = states
                    })
                    self:indexNewEntity("locations", self.locations[#self.locations])
                end
            end
        end
    end
    if delta_data.location_state_updates and type(delta_data.location_state_updates) == "table" then
        for _, u in ipairs(delta_data.location_state_updates) do
            if u.name and u.name ~= "" then
                local upd_page, upd_pct = resolveChapterGate(u.page, true)
                local existing = findEntitySafe("locations", u.name)
                if not existing and is_anthology then
                    existing = findEntity(self.locations, u.name)
                end
                if existing then
                    if not (self.isExternalEntry and self:isExternalEntry(existing)) then
                    updated_locs = updated_locs + 1
                    promotePriorEntity(existing, upd_page, upd_pct)
                    seedBaselineStateIfMissing(existing, false)
                    forgetEarlierScan(existing)
                    existing.states = existing.states or {}
                    table.insert(existing.states, {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = upd_page,
                        chapter_pct = upd_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                        change = u.change or "",
                        description = u.description or existing.description,
                        evidence = u.evidence or ""
                    })
                    
                    if not merge_ahead then
                        updateEntityDescPreservingPrior(existing, u.description)
                    end
                    end
                else
                    new_locs = new_locs + 1
                    table.insert(self.locations, {
                        id = u.id or makeId("loc", u.name),
                        name = u.name,
                        description = u.description or "",
                        story_id = ch_story_id,
                        story_title = ch_story_title,
                        visible_from = {
                            chapter_index = chapter_idx,
                            chapter_title = ch_title,
                            page_hint = upd_page,
                            chapter_pct = upd_pct,
                            ch_start_page = ch_page,
                            ch_end_page = ch_end_page,
                            xpointer = ch_xp
                        },
                        states = {
                            {
                                chapter_index = chapter_idx,
                                chapter_title = ch_title,
                                page_hint = upd_page,
                                chapter_pct = upd_pct,
                                ch_start_page = ch_page,
                                ch_end_page = ch_end_page,
                                xpointer = ch_xp,
                                change = u.change or "",
                                description = u.description or "",
                                evidence = u.evidence or ""
                            }
                        }
                    })
                    self:indexNewEntity("locations", self.locations[#self.locations])
                end
            end
        end
    end

    -- 4. Terms: new & updates
    if delta_data.new_terms and type(delta_data.new_terms) == "table" then
        for _, t in ipairs(delta_data.new_terms) do
            if t.name and t.name ~= "" then
                local first_page, first_pct = resolveChapterGate(t.first_page, false)
                local full_page, full_pct = resolveChapterGate(t.page, true)
                if full_page and first_page and full_page < first_page then
                    full_page, full_pct = first_page, first_pct
                end

                local existing = findEntitySafe("terms", t.name)
                if not existing and is_anthology then
                    existing = findEntity(self.terms, t.name)
                end
                if existing then
                    if not (self.isExternalEntry and self:isExternalEntry(existing)) then
                    updated_terms = updated_terms + 1
                    promotePriorEntity(existing, first_page, first_pct)
                    seedBaselineStateIfMissing(existing, true)
                    forgetEarlierScan(existing)
                    existing.states = existing.states or {}
                    existing.category = existing.category or t.category
                    local desc = t.description or t.definition or existing.description or existing.definition
                    table.insert(existing.states, {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = full_page,
                        chapter_pct = full_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                        description = desc,
                        evidence = t.evidence or ""
                    })
                    
                    if not merge_ahead then
                        updateEntityDescPreservingPrior(existing, desc, "definition")
                    end
                    end
                else
                    -- Cross-list dedup: if this term name matches a character name or alias,
                    -- it's a character nickname/alias, not a standalone term. Add it as an alias.
                    local char_match = findCharacterByNameOrAlias(t.name)
                    if char_match then
                        if not char_match.aliases then char_match.aliases = {} end
                        local already_alias = false
                        for _, a in ipairs(char_match.aliases) do
                            if norm(a) == norm(t.name) then already_alias = true; break end
                        end
                        if not already_alias then
                            table.insert(char_match.aliases, t.name)
                            updated_terms = updated_terms + 1
                        end
                    else
                        new_terms = new_terms + 1
                        local states, full_desc = buildDeltaEntityStates(t, first_page, first_pct, full_page, full_pct)

                        table.insert(self.terms, {
                            id = t.id or makeId("term", t.name),
                            name = t.name,
                            category = type(t.category) == "string" and t.category ~= "" and t.category or nil,
                            definition = full_desc,
                            description = full_desc,
                            story_id = ch_story_id,
                            story_title = ch_story_title,
                            visible_from = {
                                chapter_index = chapter_idx,
                                chapter_title = ch_title,
                                page_hint = first_page,
                                chapter_pct = first_pct,
                                ch_start_page = ch_page,
                                ch_end_page = ch_end_page,
                                xpointer = ch_xp
                            },
                            states = states
                        })
                        self:indexNewEntity("terms", self.terms[#self.terms])
                    end
                end
            end
        end
    end
    if delta_data.term_state_updates and type(delta_data.term_state_updates) == "table" then
        for _, u in ipairs(delta_data.term_state_updates) do
            if u.name and u.name ~= "" then
                local upd_page, upd_pct = resolveChapterGate(u.page, true)
                local existing = findEntitySafe("terms", u.name)
                if not existing and is_anthology then
                    existing = findEntity(self.terms, u.name)
                end
                if existing then
                    if not (self.isExternalEntry and self:isExternalEntry(existing)) then
                    updated_terms = updated_terms + 1
                    promotePriorEntity(existing, upd_page, upd_pct)
                    seedBaselineStateIfMissing(existing, true)
                    forgetEarlierScan(existing)
                    existing.states = existing.states or {}
                    local desc = u.description or u.definition or existing.description or existing.definition
                    table.insert(existing.states, {
                        chapter_index = chapter_idx,
                        chapter_title = ch_title,
                        page_hint = upd_page,
                        chapter_pct = upd_pct,
                        ch_start_page = ch_page,
                        ch_end_page = ch_end_page,
                        xpointer = ch_xp,
                        change = u.change or "",
                        description = desc,
                        evidence = u.evidence or ""
                    })
                    
                    if not merge_ahead then
                        updateEntityDescPreservingPrior(existing, desc, "definition")
                    end
                    end
                else
                    new_terms = new_terms + 1
                    local desc = u.description or u.definition or ""
                    table.insert(self.terms, {
                        id = u.id or makeId("term", u.name),
                        name = u.name,
                        definition = desc,
                        description = desc,
                        story_id = ch_story_id,
                        story_title = ch_story_title,
                        visible_from = {
                            chapter_index = chapter_idx,
                            chapter_title = ch_title,
                            page_hint = upd_page,
                            chapter_pct = upd_pct,
                            ch_start_page = ch_page,
                            ch_end_page = ch_end_page,
                            xpointer = ch_xp
                        },
                        states = {
                            {
                                chapter_index = chapter_idx,
                                chapter_title = ch_title,
                                page_hint = upd_page,
                                chapter_pct = upd_pct,
                                ch_start_page = ch_page,
                                ch_end_page = ch_end_page,
                                xpointer = ch_xp,
                                change = u.change or "",
                                description = desc,
                                evidence = u.evidence or ""
                            }
                        }
                    })
                    self:indexNewEntity("terms", self.terms[#self.terms])
                end
            end
        end
    end

    -- 5. Timeline Event (accepts both string from batch scan and table from single chapter)
    local timeline_ev = delta_data.timeline_event
    local ev_text = nil
    local ev_title = ch_title

    if type(timeline_ev) == "string" then
        ev_text = timeline_ev
    elseif type(timeline_ev) == "table" then
        ev_text = timeline_ev.event or timeline_ev.summary or timeline_ev.description or timeline_ev.text
        if type(timeline_ev.chapter) == "string" and timeline_ev.chapter:match("%S") then
            ev_title = timeline_ev.chapter
        end
    end

    if type(ev_text) == "string" then
        ev_text = ev_text:gsub("^%s+", ""):gsub("%s+$", "")
    else
        ev_text = nil
    end

    if ev_text and ev_text ~= "" then
        if is_anthology and self.chapter_analyzer then
            local st = nil
            if ch_page then
                st = self.chapter_analyzer:getStoryForPage(self.ui, ch_page)
            end
            if not st and ev_title and self.normalizeChapterName then
                local n_ev = self:normalizeChapterName(ev_title)
                local sm = self.chapter_analyzer:getStoryMap(self.ui)
                if sm and sm.stories then
                    for _, s in ipairs(sm.stories) do
                        if self:normalizeChapterName(s.story_title) == n_ev then
                            st = s
                            break
                        end
                    end
                end
            end
            if not st and (chapter and chapter.toc_index or chapter_idx) then
                st = self.chapter_analyzer:getStoryForTocIndex(self.ui, (chapter and chapter.toc_index) or chapter_idx)
            end
            if st then
                ch_story_id = st.story_id
                ch_story_title = st.story_title
            end
        end

        local already_has_ev = false
        local norm_ev_title = self.normalizeChapterName and self:normalizeChapterName(ev_title) or ev_title:lower()
        local is_virtual_seg = chapter and (chapter.is_virtual or chapter.is_virtual_segment)
        for _, ev in ipairs(self.timeline) do
            local story_match = not is_anthology or not ch_story_id or (ev.story_id or (self.resolveEntityStory and self:resolveEntityStory(ev))) == ch_story_id
            local norm_existing = self.normalizeChapterName and self:normalizeChapterName(ev.chapter or "") or (ev.chapter or ""):lower()
            local same_chapter = (norm_existing ~= "" and norm_existing == norm_ev_title)
            local same_index = (ev.chapter_index and chapter_idx and ev.chapter_index == chapter_idx)
            local same_page = (ev.page and ch_page and tonumber(ev.page) == tonumber(ch_page))
            local page_mismatch = (ev.page and ch_page and tonumber(ev.page) ~= tonumber(ch_page))

            local is_distinct_virtual = is_virtual_seg or (page_mismatch and norm_existing ~= norm_ev_title)
            if story_match and not is_distinct_virtual and (same_index or (same_chapter and same_page) or (ev.chapter == ev_title and (same_page or same_index))) then
                already_has_ev = true
                ev.event = ev_text
                ev.chapter = ev_title
                if ch_page and not ev.page then ev.page = ch_page end
                if is_multi_page and ch_end_page and not ev.end_page then ev.end_page = ch_end_page end
                if is_multi_page and not ev.chapter_pct then ev.chapter_pct = 1.0 end
                if chapter_idx and not ev.chapter_index then ev.chapter_index = chapter_idx end
                break
            elseif story_match and same_chapter and same_page then
                already_has_ev = true
                ev.event = ev_text
                if is_multi_page and ch_end_page and not ev.end_page then ev.end_page = ch_end_page end
                if is_multi_page and not ev.chapter_pct then ev.chapter_pct = 1.0 end
                break
            end
        end
        if not already_has_ev then
            new_events = new_events + 1
            table.insert(self.timeline, {
                chapter = ev_title,
                event = ev_text,
                chapter_index = chapter_idx,
                page = ch_page,
                end_page = is_multi_page and ch_end_page or ch_page,
                chapter_pct = is_multi_page and 1.0 or 0.0,
                story_id = ch_story_id,
                story_title = ch_story_title,
            })
        end
    end

    if self.applyTimelineChoices then self:applyTimelineChoices() end

    if self.mergeChapterRichFieldsFromDelta then
        self:mergeChapterRichFieldsFromDelta(delta_data, chapter, chapter_idx, {
            book_index = self.book_data and (self.book_data.series_index or self.book_data.book_index),
            ahead = merge_ahead,
            reader_page = reader_page,
            chapter_end_page = ch_end_page,
        })
    end
    if self.applyChapterPlacesFromDelta then
        pcall(function() self:applyChapterPlacesFromDelta(delta_data) end)
    end
    if self.scheduleSilentPlaceLookup then
        pcall(function() self:scheduleSilentPlaceLookup() end)
    elseif self.locateRealPlaces then
        pcall(function() self:locateRealPlaces({ silent = true }) end)
    end
    if chapter_idx then
        self._companion_repair_attempted = self._companion_repair_attempted or {}
        self._companion_repair_attempted[tonumber(chapter_idx) or chapter_idx] = true
        self.book_data = self.book_data or {}
        self.book_data.companion_repair_attempted = self._companion_repair_attempted
    end
    if self.estimateMissingBirths then
        pcall(function() self:estimateMissingBirths({ silent = true }) end)
    end

if not defer_sort then sortAllEntityStates(self) end

    self:log(string.format("XRayPlugin: Merged delta for '%s' (Ch. %s) -> New: [%d chars, %d locs, %d terms], Updated states: [%d chars, %d locs, %d terms], Events: %d",
        ch_title, tostring(chapter_idx), new_chars, new_locs, new_terms, updated_chars, updated_locs, updated_terms, new_events))

    -- Mark chapter as fetched
    self.chapters_fetched = self.chapters_fetched or {}
    local unique_id = ch_title .. "_" .. tostring(ch_page)
    self.chapters_fetched[unique_id] = true

    local ch_end_page = tonumber(chapter and chapter.end_page) or ch_page
    local record_page = ch_end_page or ch_page

    self.book_data = self.book_data or {}
    -- Horizon prefetch analyzes the next chapter while the reader is still behind it.
    -- Advancing last_fetch_page past the current page would skip the unread rest of this chapter.
    local reader_page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage())
        or (self.ui and self.ui.getCurrentPage and self.ui:getCurrentPage())
    local horizon_ahead = self.is_sequential_scan_active and not self.active_sequential_is_manual
        and tonumber(reader_page) and record_page and record_page > tonumber(reader_page)
    if record_page and not horizon_ahead and (not self.book_data.last_fetch_page or record_page > self.book_data.last_fetch_page) then
        self.book_data.last_fetch_page = record_page
    end

    if is_anthology and ch_story_id then
        self.book_data.story_fetch_state = self.book_data.story_fetch_state or {}
        local st_state = self.book_data.story_fetch_state[ch_story_id] or {
            story_id = ch_story_id,
            story_title = ch_story_title,
        }
        st_state.story_id = ch_story_id
        st_state.story_title = ch_story_title or st_state.story_title
        if record_page and not horizon_ahead and (not st_state.last_fetch_page or record_page > st_state.last_fetch_page) then
            st_state.last_fetch_page = record_page
        end
        if chapter_idx and not horizon_ahead and (not st_state.last_fetch_chapter or chapter_idx > st_state.last_fetch_chapter) then
            st_state.last_fetch_chapter = chapter_idx
        end
        st_state.terms_fetched = true
        self.book_data.story_fetch_state[ch_story_id] = st_state
    end

    -- Checkpoint immediately (unless part of a multi-chapter batch)
    if not skip_checkpoint and self.checkpointHorizonScan then
        self:checkpointHorizonScan()
    end
end

-- What each scan choice covers in the AI's answer. Anything else in the answer is dropped.
local SCAN_SCOPE_FIELDS = {
    characters = { "new_characters", "character_state_updates", "relations", "corrections" },
    terms = { "new_terms", "term_state_updates" },
    places = { "new_locations", "location_state_updates" },
}

-- Keep only the chosen kinds (`only`) of one chapter's answer; nil keeps everything.
function M.scopeChapterDelta(delta, only)
    if not only or type(delta) ~= "table" then return delta end
    local scoped = { chapter_index = delta.chapter_index, chapter_title = delta.chapter_title }
    for kind, fields in pairs(SCAN_SCOPE_FIELDS) do
        if only[kind] then
            for _, field in ipairs(fields) do scoped[field] = delta[field] end
        end
    end
    return scoped
end

function M.scanScopeInstruction(only)
    if not only then return nil end
    local wanted, unwanted = {}, { "timeline_event" }
    for _, kind in ipairs({ "characters", "terms", "places" }) do
        for _, field in ipairs(SCAN_SCOPE_FIELDS[kind]) do
            table.insert(only[kind] and wanted or unwanted, field)
        end
    end
    return "SCOPE OF THIS REQUEST (overrides the instructions above):\n"
        .. "- Return ONLY these fields for each chapter, as completely as possible: " .. table.concat(wanted, ", ") .. ".\n"
        .. "- Leave out or return empty: " .. table.concat(unwanted, ", ") .. ", and any other field except chapter_index and chapter_title."
end

function M:queueSequentialChapterScan(target_chapter_indices, is_manual, on_progress, on_done, force_rescan, only)
    ensure_entity_helpers(self)
    if not target_chapter_indices or #target_chapter_indices == 0 then
        self._sequential_user_requested = nil
        if on_done then on_done(true, nil, 0) end
        return
    end

    if force_rescan then
        self.chapters_fetched = {}
    else
        self.chapters_fetched = self.chapters_fetched or {}
    end

    if is_manual and self._book_type_detecting and self.ai_helper and self.ai_helper.cancelAsyncChild then
        self:log("XRayPlugin: Pre-empting background book-type detection for manual pregeneration.")
        self.ai_helper:cancelAsyncChild()
        self._book_type_detecting = nil
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end
    if self.ui and self.ui.doc_settings and self.ui.doc_settings.flush then
        pcall(function() self.ui.doc_settings:flush() end)
    end

    -- Resolve raw TOC
    local raw_toc
    if self.ui and self.ui.document and self.ui.document.getToc then
        pcall(function() raw_toc = self.ui.document:getToc() end)
    end
    local toc = utils:flattenTOC(raw_toc) or {}

    -- Normalize target chapters into an array of chapter descriptors
    local queue = {}
    for _, item in ipairs(target_chapter_indices) do
        local ch = nil
        local idx = nil
        if type(item) == "table" then
            ch = item
            idx = item.toc_index
            if not idx then
                for ti, tc in ipairs(toc) do
                    if tc == item or (tc.title == item.title and tc.page == item.page) then
                        idx = ti
                        break
                    end
                end
            end
        elseif type(item) == "number" then
            idx = item
            ch = toc[item]
        end
        if ch then
            ch.toc_index = idx or ch.toc_index or 1
            if self.narrativeChapterForTocIndex then
                ch.narrative_chapter = self:narrativeChapterForTocIndex(ch.toc_index)
            end
            if self.isTocChapterContainer and self:isTocChapterContainer(ch, toc, ch.toc_index) then
                ch = nil
            end
        end
        if ch then
            if self.isAnthologyMode and self:isAnthologyMode() and self.chapter_analyzer then
                local st = self.chapter_analyzer:getStoryForTocIndex(self.ui, ch.toc_index)
                if st then
                    ch.story_id = st.story_id
                    ch.story_title = st.story_title
                end
            end
            table.insert(queue, ch)
        end
    end

    if #queue == 0 then
        self._sequential_user_requested = nil
        if on_done then on_done(true) end
        return
    end

    -- Build parent chapter mapping to distinguish actual TOC chapters from virtual segments
    local parent_chapter_map = {}
    local parent_order = {}
    for _, ch in ipairs(queue) do
        local pid = ch.parent_toc_index or ch.toc_index or ch.title
        if not parent_chapter_map[pid] then
            parent_chapter_map[pid] = {
                title = ch.parent_title or ch.title,
                total_parts = ch.total_parts or 1,
                parts_completed = 0,
                done = false,
            }
            table.insert(parent_order, pid)
        elseif ch.total_parts and ch.total_parts > parent_chapter_map[pid].total_parts then
            parent_chapter_map[pid].total_parts = ch.total_parts
        end
    end

    local function markChapterItemComplete(item)
        local pid = item.parent_toc_index or item.toc_index or item.title
        local p_info = parent_chapter_map[pid]
        if p_info then
            p_info.parts_completed = p_info.parts_completed + 1
            if not p_info.done and p_info.parts_completed >= p_info.total_parts then
                p_info.done = true
                self.active_sequential_completed_chapters = (self.active_sequential_completed_chapters or 0) + 1
            end
        end
    end

    self.active_sequential_queue = queue
    self.active_sequential_only = only
    self.active_sequential_is_manual = is_manual
    self.active_sequential_on_progress = on_progress
    self.active_sequential_on_done = on_done
    self.active_sequential_total = #queue
    self.active_sequential_completed = 0
    self.active_sequential_total_chapters = #parent_order
    self.active_sequential_completed_chapters = 0
    self.active_sequential_cancelled = false
    self.active_sequential_user_requested = self._sequential_user_requested and true or false
    self._sequential_user_requested = nil
    local resuming = self._sequential_resuming == true
    self._sequential_resuming = nil

    local function notifyProgress()
        if self.active_sequential_on_progress then
            self.active_sequential_on_progress(
                self.active_sequential_completed,
                self.active_sequential_total,
                self.active_sequential_completed_chapters,
                self.active_sequential_total_chapters
            )
        end
    end

    local scan_mode = is_manual and "Manual full-book pre-generation" or "Horizon prefetch"
    self:log(string.format("XRayPlugin: %s started - %d chapters (%d segments) queued.",
        scan_mode, self.active_sequential_total_chapters, self.active_sequential_total))
    if not is_manual and (resuming or not self.active_sequential_user_requested) and not self.is_sequential_scan_active
        and self.tellScanStarted then
        self:tellScanStarted(self:scanTitles(queue), resuming)
    end

    -- If a scan is already running, re-targeting the queue is sufficient;
    -- the running step will pick up from the new active_sequential_queue when finished.
    if self.is_sequential_scan_active then
        self:log("XRayPlugin: Re-targeted active sequential scan queue with " .. tostring(#queue) .. " chapters.")
        return
    end

    self.is_sequential_scan_active = true
    local batches_processed = 0
    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()

    local function releaseSequentialSlot()
        local done_cb = self._sequential_slot_done
        self._sequential_slot_done = nil
        if type(done_cb) == "function" then
            pcall(done_cb)
        end
    end

    -- Titles of what is being scanned, for the messages
    local current_titles = self.scanTitles and self:scanTitles(queue) or {}
    local function finishScan(success, err_msg, reason)
        releaseSequentialSlot()
        self.active_sequential_current_batch = nil
        self.active_sequential_batch_start_time = nil
        local auto_scan = not self.active_sequential_is_manual and not self.active_sequential_user_requested
        self.is_sequential_scan_active = false
        self.active_sequential_queue = nil
        local cb = self.active_sequential_on_done
        self.active_sequential_on_done = nil
        self.active_sequential_on_progress = nil
        if not success and not self.destroyed and self.noteScan and reason ~= "stopped" then -- told by the button
            reason = reason or "ai"
            self:noteScan(current_titles, false, reason)
            if auto_scan or resuming then self:tellScanStopped(current_titles, reason) end
        end
        if success then
            if self.sortTimelineByTOC and self.timeline and #self.timeline > 1 then
                self:sortTimelineByTOC(self.timeline)
            end
            self:log(string.format("XRayPlugin: Sequential chapter scan complete! Processed %d of %d chapters (%d segments). Final cache: %d chars, %d locs, %d terms, %d events.",
                self.active_sequential_completed_chapters or self.active_sequential_completed or 0,
                self.active_sequential_total_chapters or self.active_sequential_total or 0,
                self.active_sequential_completed or 0,
                #(self.characters or {}), #(self.locations or {}), #(self.terms or {}), #(self.timeline or {})))
        else
            self:log("XRayPlugin: Sequential chapter scan halted or cancelled" .. (err_msg and (": " .. tostring(err_msg)) or "."))
        end
        self.active_sequential_user_requested = false
        if cb then cb(success, err_msg, batches_processed) end
        if success and self.scheduleCompanionSync then
            pcall(function() self:scheduleCompanionSync() end)
        end
        if success and self.scheduleSilentPlaceLookup then
            pcall(function() self:scheduleSilentPlaceLookup() end)
        end
        if success and batches_processed > 0 and self.schedulePrefetchHorizon then
            pcall(function() self:schedulePrefetchHorizon(2) end)
        end
        if success then
            if batches_processed > 0 then
                pcall(function()
                    local cur_p = self.ui and self.ui.getCurrentPage and self.ui:getCurrentPage() or 1
                    local tot_p = self.ui and self.ui.document and self.ui.document.getPageCount and self.ui.document:getPageCount() or 1
                    local r_pct = tot_p and tot_p > 0 and math.floor((cur_p / tot_p) * 100) or 100
                    self:runPostFetchDuplicateCheck(nil, nil, r_pct, true)
                end)
                local settings = self.ai_helper and self.ai_helper.settings or {}
                if self.scanBookForEntities and settings.entity_footnotes_enabled == true then
                    UIManager:scheduleIn(0.5, function()
                        if not self.destroyed and self.scanBookForEntities then
                            self:scanBookForEntities()
                        end
                    end)
                end
            else
                self:log("XRayPlugin: Sequential scan completed with 0 new batches processed; skipping post-fetch duplicate check.")
            end
        end
    end

    local ChapterAnalyzer = require(plugin_path .. "xray_chapteranalyzer")
    local MAX_BATCH_CHAPTERS = 3
    local MAX_BATCH_CHARS = 45000
    -- Chapter text extraction yields between pages. The chapters already
    -- collected for the current batch must survive that pause.
    local batch_items = {}
    local total_batch_chars = 0
    local batch_failures, batch_left = {}, {}

    -- KOReader may lay the book out again while a scan waits, which moves every page.
    -- Page numbers taken before that would read another chapter's text.
    local function layoutPages()
        local ok, count = pcall(function() return self.ui.document:getPageCount() end)
        return ok and count or nil
    end
    local layout_pages = layoutPages()
    local function syncQueueLayout()
        local pages = layoutPages()
        if pages == layout_pages then return end
        layout_pages = pages
        local fresh_toc
        pcall(function() fresh_toc = utils:flattenTOC(self.ui.document:getToc()) end)
        if type(fresh_toc) ~= "table" or #fresh_toc == 0 then return end
        toc = fresh_toc
        local fresh = {}
        for _, ch in ipairs(ChapterAnalyzer:expandOversizedTocChapters(toc, pages or 0, 60)) do
            fresh[ch.toc_index .. ":" .. (ch.part_index or 1)] = ch
        end
        for _, item in ipairs(self.active_sequential_queue or {}) do
            local ch = fresh[tostring(item.toc_index) .. ":" .. (item.part_index or 1)]
            if ch then
                item.page, item.end_page, item.xpointer = ch.page, ch.end_page, ch.xpointer
            end
        end
        self:log("XRayPlugin: Page layout changed; chapter pages of the scan were updated.")
    end

    -- A failed chapter is not a scanned one: leave it alone until the book is opened
    -- again, so an error costs one AI request and not one per page turn.
    local function markScanFailed(item)
        local id = item.unique_id or (tostring(item.title) .. "_" .. tostring(item.page))
        if self.chapters_fetched then self.chapters_fetched[id] = nil end
        self._chapter_scan_failed = self._chapter_scan_failed or {}
        self._chapter_scan_failed[id] = true
    end

    local function resetBatch()
        batch_items = {}
        total_batch_chars = 0
    end

    local function processNext(busy_retries)
        if self.destroyed or not self.ui or not self.ui.document or self.active_sequential_cancelled then
            finishScan(false, "Scan cancelled or document closed", "paused")
            return
        end
        if self.holdScanWhileAsleep and self:holdScanWhileAsleep(function() processNext(busy_retries) end) then return end

        local utils = require(plugin_path .. "xray_utils")
        if not self.active_sequential_is_manual and not resuming and utils and utils.isSilentNetworkAvailable and not utils:isSilentNetworkAvailable() then
            self:log("XRayPlugin: Silent prefetch horizon paused because network route is unavailable.")
            finishScan(false, "Network route unavailable", "network")
            return
        end

        if utils and utils.isLowMemory and utils:isLowMemory() then
            collectgarbage("collect")
            if utils:isLowMemory() then
                self:log("XRayPlugin: Device memory critically low, pausing sequential chapter prefetch.")
                finishScan(false, "Device memory critically low", "memory")
                return
            end
        end

        local q = self.active_sequential_queue
        if (not q or #q == 0) and #batch_items == 0 then
            finishScan(true)
            return
        end
        q = q or {}

        local cur_page = self.getReadingProgressPage and self:getReadingProgressPage()
            or (self.getCurrentDocPage and self:getCurrentDocPage()) or nil

        syncQueueLayout()
        while not batch_items._prompt_ready and #q > 0 and #batch_items < MAX_BATCH_CHAPTERS do
            local candidate = q[1]
            local cand_idx = candidate.toc_index or 1
            local cand_id = (candidate.title or ("Chapter " .. tostring(cand_idx))) .. "_" .. tostring(candidate.page)

            -- Events are stored under the chapter's own number, not its place in the contents.
            local cand_number = candidate.narrative_chapter or cand_idx
            local cand_already_fetched = false
            if not force_rescan and not candidate.force_rescan then
                cand_already_fetched = self.chapters_fetched and self.chapters_fetched[cand_id]
                    or (self.isChapterScanned and self:isChapterScanned(candidate, cand_idx))
                if not cand_already_fetched and self.timeline then
                    for _, ev in ipairs(self.timeline) do
                        local story_match = not is_anthology or not candidate.story_id or (ev.story_id == candidate.story_id)
                        if story_match then
                            -- Virtual segments share their parent's toc_index, so only the page
                            -- tells them apart; an index match would skip every segment after the first.
                            local same_index = not candidate.is_virtual_segment
                                and ev.chapter_index and ev.chapter_index == cand_number
                            if same_index or
                               (ev.page and candidate.page and tonumber(ev.page) == tonumber(candidate.page)) then
                                cand_already_fetched = true
                                self.chapters_fetched[cand_id] = true
                                break
                            end
                        end
                    end
                end
            end

        self:log(string.format("[XRayTRACE] processNext cand='%s' p=%s idx=%s cand_force_rescan=%s queue_force_rescan=%s cand_already_fetched=%s",
            tostring(candidate.title), tostring(candidate.page), tostring(cand_idx), tostring(candidate.force_rescan), tostring(force_rescan), tostring(cand_already_fetched)))
        if cand_already_fetched then
            self:log(string.format("XRayPlugin: Skipping already-fetched chapter '%s' (p. %s).", tostring(candidate.title), tostring(candidate.page)))
                table.remove(q, 1)
                self.active_sequential_completed = self.active_sequential_completed + 1
                markChapterItemComplete(candidate)
                notifyProgress()
            else
                -- Find next chapter in TOC for bounding candidate
                local next_chapter = nil
                for ti = cand_idx + 1, #toc do
                    local tc = toc[ti]
                    if tc and not (self.isNonNarrativeChapter and self:isNonNarrativeChapter(tc.title or "")) then
                        next_chapter = tc
                        break
                    end
                end

                local doc_pages = (self.ui and self.ui.document and self.ui.document.getPageCount and self.ui.document:getPageCount())
                local cand_end_page = candidate.end_page or (next_chapter and next_chapter.page and (next_chapter.page - 1)) or doc_pages or candidate.page
                candidate.end_page = cand_end_page

                local ch_text
                if candidate._scan_text_ready then
                    ch_text = candidate._scan_text
                    candidate._scan_text = nil
                    candidate._scan_text_ready = nil
                elseif ChapterAnalyzer.extractChapterTextYielding then
                    local hold = candidate
                    local pages_before = layoutPages()
                    ChapterAnalyzer:extractChapterTextYielding(self.ui, candidate, next_chapter, 50000, function(text)
                        if layoutPages() == pages_before then
                            hold._scan_text = text or ""
                            hold._scan_text_ready = true
                        end -- otherwise the text is read again from the new pages
                        if self.destroyed or self.active_sequential_cancelled or not self.is_sequential_scan_active then
                            return
                        end
                        processNext(busy_retries)
                    end)
                    return
                else
                    ch_text = ChapterAnalyzer:getSingleChapterText(self.ui, candidate, next_chapter, nil, 50000)
                end
                if not ch_text or #ch_text < 100 then
                    self:log("XRayPlugin: Chapter text empty or too short (<100 chars), skipping: " .. tostring(candidate.title))
                    table.remove(q, 1)
                    self.chapters_fetched[cand_id] = true
                    self.active_sequential_completed = self.active_sequential_completed + 1
                    markChapterItemComplete(candidate)
                    notifyProgress()
                else
                    if #batch_items > 0 then
                        if (total_batch_chars + #ch_text) > MAX_BATCH_CHARS then
                            -- Reached character budget for this batch, process current batch first
                            break
                        end
                        if self.isAnthologyMode and self:isAnthologyMode() then
                            local b1_st = batch_items[1].story_id
                            local cand_st = candidate.story_id
                            if b1_st and cand_st and b1_st ~= cand_st then
                                -- Story boundary reached, split batch
                                break
                            end
                        end
                    end
                    if #ch_text > 0 and self.chapter_analyzer and self.chapter_analyzer.injectPageMarkers then
                        ch_text = self.chapter_analyzer:injectPageMarkers(ch_text, candidate.page, cand_end_page)
                    end
                    local repair_only = candidate.force_rescan
                        and not self.active_sequential_is_manual
                        and not self.active_sequential_user_requested
                    if #batch_items > 0 and (repair_only or batch_items[1].companion_repair) then
                        break
                    end
                    table.remove(q, 1)
                    local item_entry = {
                        companion_repair = repair_only or nil,
                        rescan = candidate.force_rescan or force_rescan or nil,
                        title = candidate.title,
                        parent_title = candidate.parent_title,
                        parent_toc_index = candidate.parent_toc_index,
                        part_index = candidate.part_index,
                        total_parts = candidate.total_parts,
                        is_virtual_segment = candidate.is_virtual_segment,
                        page = candidate.page,
                        end_page = cand_end_page,
                        xpointer = candidate.xpointer,
                        toc_index = candidate.toc_index or cand_idx,
                        narrative_chapter = candidate.narrative_chapter,
                        depth = candidate.depth,
                        unique_id = cand_id,
                        text = ch_text,
                        story_id = candidate.story_id,
                        story_title = candidate.story_title,
                    }
                    table.insert(batch_items, item_entry)
                    total_batch_chars = total_batch_chars + #ch_text
                end
            end
        end

        if #batch_items == 0 then
            if #q > 0 then
                UIManager:scheduleIn(0.1, processNext)
            else
                finishScan(true)
            end
            return
        end

        self:log(string.format("XRayPlugin: Assembling batch (%d items, %d characters total)...", #batch_items, total_batch_chars))
        for b_idx, bi in ipairs(batch_items) do
            self:log(string.format("XRayPlugin:   [%d/%d] '%s' (p. %s-%s, %d chars)",
                b_idx, #batch_items, bi.title, tostring(bi.page), tostring(bi.end_page or "?"), #(bi.text or "")))
        end

        -- Manifest and prompt construction walk every known entity. Yield first
        -- so the chapter change can finish painting before that work starts.
        if not batch_items._prompt_ready then
            batch_items._prompt_ready = true
            UIManager:scheduleIn(0, function()
                if self.destroyed or self.active_sequential_cancelled or not self.is_sequential_scan_active then
                    return
                end
                processNext(busy_retries)
            end)
            return
        end

        local props = (self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps()) or {}
        local title = props.title or "Book"
        local author = props.authors or props.author or "Author"
        local manifest_story_id = (self.isAnthologyMode and self:isAnthologyMode() and batch_items[1]) and batch_items[1].story_id or nil
        if not batch_items._notes then
            local batch_text = {}
            for _, bi in ipairs(batch_items) do table.insert(batch_text, bi.text or "") end
            batch_items._notes = self.buildChapterPresenceNotes and self:buildChapterPresenceNotes(manifest_story_id, table.concat(batch_text, "\n")) or ""
            batch_items._names = table.concat(batch_text, "\n")
            -- The rest of the request in another step, so that a page can be turned in between
            UIManager:scheduleIn(0, function()
                if self.destroyed or self.active_sequential_cancelled or not self.is_sequential_scan_active then return end
                processNext(busy_retries)
            end)
            return
        end
        if batch_items._names then
            batch_items._manifest, batch_items._names = self:buildCompactEntityManifest(manifest_story_id, batch_items._names), nil
            UIManager:scheduleIn(0, function()
                if self.destroyed or self.active_sequential_cancelled or not self.is_sequential_scan_active then return end
                processNext(busy_retries)
            end)
            return
        end
        local manifest = batch_items._manifest
        local chapter_context = batch_items._notes
        if self.knownLinksNote then
            local ok_links, links = pcall(function() return self:knownLinksNote(batch_items) end)
            if ok_links and links ~= "" then chapter_context = chapter_context .. "\n\n" .. links end
        end

        local prompt, err, parts
        if batch_items[1].companion_repair then
            local chapter_idx = batch_items[1].narrative_chapter or batch_items[1].toc_index
            local needs = {
                relations = not (self.chapterHasStoredRelations and self:chapterHasStoredRelations(chapter_idx)),
                frieze = not (self.chapterHasCompanionNarrative and self:chapterHasCompanionNarrative(chapter_idx)),
            }
            if not needs.relations and not needs.frieze then
                needs.relations, needs.frieze = true, true
            end
            prompt, err = self.ai_helper:buildCompanionRepairPrompt(title, author, batch_items[1].title, manifest .. "\n\n" .. chapter_context, batch_items[1].text, needs)
        elseif #batch_items == 1 and not (self.ai_helper.prompts and self.ai_helper.prompts.batch_chapter_delta) then
            prompt, err, parts = self.ai_helper:buildChapterDeltaPrompt(title, author, batch_items[1].title, manifest, batch_items[1].text, chapter_context)
        else
            prompt, err, parts = self.ai_helper:buildBatchChapterDeltaPrompt(title, author, batch_items, manifest, chapter_context)
            if not prompt then
                prompt, err, parts = self.ai_helper:buildChapterDeltaPrompt(title, author, batch_items[1].title, manifest, batch_items[1].text, chapter_context)
            end
        end

        -- Immediately free pinned raw chapter texts from batch items once prompt is built
        -- (their words are kept: the answer's quotes are looked up in them)
        for _, bi in ipairs(batch_items) do
            bi.evidence = Evidence.index(bi.text)
            bi.text = nil
        end

        if not prompt then
            self:log("XRayPlugin: Failed to build chapter delta prompt: " .. tostring(err))
            finishScan(false)
            return
        end

        -- The choice is read once here: a new scan may replace the queue while this one waits.
        local batch_only = not batch_items[1].companion_repair and self.active_sequential_only or nil
        if self.scanTitles then current_titles = self:scanTitles(batch_items) end
        local batch_key = self.scanRequestKey and self:scanRequestKey(batch_items, batch_only)
        if batch_key and batch_items[1].companion_repair then batch_key = "repair|" .. batch_key end
        local batch_meta
        if batch_key and not batch_items[1].companion_repair then
            batch_meta = { kind = "scan", book = self.ui.document.file, chapters = {}, titles = current_titles, only = batch_only,
                story = batch_items[1].story_id, user = (self.active_sequential_user_requested or self.active_sequential_is_manual) and true or nil }
            for _, bi in ipairs(batch_items) do table.insert(batch_meta.chapters, self.scanItemId(bi)) end
        end
        local function answerSaved()
            if batch_key and self.ai_helper.answerUsed then self.ai_helper:answerUsed(batch_key) end
        end
        local scope_text = M.scanScopeInstruction(batch_only)
        if scope_text then
            prompt = prompt .. "\n\n" .. scope_text
            if parts then parts.cache_variable = parts.cache_variable .. "\n\n" .. scope_text end
        end
        -- A partial scan leaves its chapters as they were: not fully scanned.
        local fetched_before = {}
        for _, bi in ipairs(batch_items) do
            fetched_before[bi.unique_id] = self.chapters_fetched[bi.unique_id] or false
        end
        local last_page_before = self.book_data and self.book_data.last_fetch_page
        local function restoreScanMarks()
            if not batch_only then return end
            for id, was in pairs(fetched_before) do self.chapters_fetched[id] = was or nil end
            if self.book_data then self.book_data.last_fetch_page = last_page_before end
        end

        local prompt_chars = #prompt
        local manifest_count = (self.characters and #self.characters or 0) + (self.locations and #self.locations or 0) + (self.terms and #self.terms or 0)

        local req_params, req_err = self.ai_helper:buildComprehensiveRequest(nil, nil, nil, prompt, {
            extraction = true,
            cache_prefix = parts and parts.cache_prefix,
            cache_variable = parts and parts.cache_variable,
        })
        if not req_params then
            self:log("XRayPlugin: Failed to build comprehensive request: " .. tostring(req_err))
            finishScan(false)
            return
        end

        self.active_sequential_current_batch = batch_items
        self.active_sequential_batch_start_time = os.time()
        self.active_sequential_status = "Waiting for AI response..."

        local first_idx = batch_items[1].toc_index or 1
        local DataStorage = require("datastorage")
        local settings_xray_dir = DataStorage:getSettingsDir() .. "/xray"
        local result_file = settings_xray_dir .. "/bg_delta_" .. tostring(os.time()) .. "_" .. tostring(first_idx) .. ".json"

        collectgarbage("step", 100)
        local doc = self.ui and self.ui.document
        conductor.runSlot(self, {
            task = (self.active_sequential_is_manual or self.active_sequential_user_requested) and "sequential_scan_manual" or "horizon_prefetch_batch",
            priority = (self.active_sequential_is_manual or self.active_sequential_user_requested) and "foreground" or "idle_bg",
            dedupe_key = (not self.active_sequential_is_manual and not self.active_sequential_user_requested) and "xray:horizon_prefetch_batch" or nil,
            lease_s = 120,
            subprocess = true,
            document = doc,
            run = function(slot_done)
                if self.destroyed or not self.ui or self.ui.document ~= doc or self.active_sequential_cancelled then
                    slot_done()
                    finishScan(false, "Scan cancelled or document closed", "paused")
                    return
                end
                self._sequential_slot_done = slot_done

                local pid, err_code, err_msg = self.ai_helper:makeRequestAsync(req_params, result_file,
                    { key = batch_key, meta = batch_meta, hold = batch_key ~= nil })
                self:log("XRayPlugin: fetch:5252 makeRequestAsync fired")
                if not pid then
                    releaseSequentialSlot()
                    if err_code == "error_busy" and (busy_retries or 0) < 15 then
                        self:log(string.format("XRayPlugin: AI engine busy (%s), retrying batch starting at chapter %s in 2s (attempt %d/15)...",
                            tostring(err_msg or err_code), tostring(first_idx), (busy_retries or 0) + 1))
                        pcall(function() os.remove(result_file) end)
                        for bi = #batch_items, 1, -1 do
                            table.insert(q, 1, batch_items[bi])
                        end
                        resetBatch()
                        UIManager:scheduleIn(2, function()
                            processNext((busy_retries or 0) + 1)
                        end)
                        return
                    end
                    self:log("XRayPlugin: Failed to start async AI request for batch starting at chapter " .. tostring(first_idx) .. ": " .. tostring(err_msg or err_code))
                    pcall(function() os.remove(result_file) end)
                    finishScan(false, err_msg or "Failed to start AI request")
                    return
                end

                self:log(string.format("XRayPlugin: Prompt generated (%d chars, manifest: %d entities). Dispatched async AI request (PID %s)...",
                    prompt_chars, manifest_count, tostring(pid)))
                self._active_sequential_pid = pid

                local start_t = os.time()
                -- Time spent asleep does not count: nothing can arrive then
                local waited, last_look = 0, start_t
                local last_logged_elapsed = 0
                local timeout = 300
                local function pollResult()
                    local look = os.time()
                    if self._device_asleep or look - last_look > 60 then
                        waited = waited + 2
                    else
                        waited = waited + math.max(0, look - last_look)
                    end
                    last_look = look
                    if self.destroyed or self.active_sequential_cancelled then
                        pcall(function() os.remove(result_file) end)
                        if pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                            self.ai_helper:cancelAsyncChild(pid)
                        end
                        self._active_sequential_pid = nil
                        finishScan(false, "Pre-generation cancelled", self._scan_stopped_by_reader and "stopped" or "paused")
                        return
                    end
                    local data, p_err = self.ai_helper:checkAsyncResult(result_file, pid)
                    if data == nil then
                        local elapsed = waited
                        if elapsed > 0 and (elapsed % 15 == 0) and elapsed ~= last_logged_elapsed then
                            last_logged_elapsed = elapsed
                            self:log(string.format("XRayPlugin: Waiting for AI response... (%ds elapsed)", elapsed))
                        end
                        if elapsed < timeout then
                            UIManager:scheduleIn(2, pollResult)
                        else
                            pcall(function() os.remove(result_file) end)
                            if pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                                self.ai_helper:cancelAsyncChild(pid)
                            end
                            self._active_sequential_pid = nil
                            self:log("XRayPlugin: Sequential chapter scan timed out for batch starting at: " .. tostring(batch_items[1].title))
                            finishScan(false, "AI request timed out")
                        end
                    else
                        pcall(function() os.remove(result_file) end)
                        self._active_sequential_pid = nil
                        local duration = math.max(0, os.time() - start_t)
                        if type(data) == "table" then
                            batches_processed = batches_processed + 1
                            self:log(string.format("XRayPlugin: AI response received in %ds. Merging delta data...", duration))
                            self.active_sequential_status = "Merging delta results..."
                            local pending_relations = {}
                            local function finish_merged_batch()
                                if self.destroyed or self.active_sequential_cancelled then
                                    releaseSequentialSlot()
                                    return
                                end
                                self:log("XRayPlugin: Batch finish start")
                                restoreScanMarks()
                                local ok_ckpt, err_ckpt = pcall(function() self:checkpointHorizonScan() end)
                                if not ok_ckpt then
                                    local tb_ckpt = "n/a"
                                    if debug and debug.traceback then tb_ckpt = debug.traceback(err_ckpt, 2) end
                                    self:log("XRayPlugin: CHECKPOINT ERROR: " .. tostring(err_ckpt))
                                    self:log("XRayPlugin: CHECKPOINT TRACEBACK:\n" .. tostring(tb_ckpt))
                                end
                                answerSaved()
                                self:log("XRayPlugin: Batch finish after checkpoint")
                                collectgarbage("step", 200)
                                self:log("XRayPlugin: Batch finish after gc")

                                for _, bi in ipairs(batch_items) do
                                    self.chapters_fetched[bi.unique_id] = true
                                    self.active_sequential_completed = self.active_sequential_completed + 1
                                    markChapterItemComplete(bi)
                                end
                                restoreScanMarks()
                                self.active_sequential_status = "Batch completed. Pacing..."
                                notifyProgress()
                                if self.noteScan then
                                    self:noteScan(current_titles, true)
                                    local total = self.active_sequential_total_chapters
                                    -- A single chapter the reader asked for has its own message
                                    if not self.active_sequential_on_done or (total or 0) > 1 then
                                        self:tellScanDone(current_titles, self.active_sequential_completed_chapters, total)
                                    end
                                end
                                self:log("XRayPlugin: Batch finish after notifyProgress")

                                self:log(string.format("XRayPlugin: Batch completed (%d/%d chapters, %d/%d segments). Pacing cooldown: waiting 3s before next batch...",
                                    self.active_sequential_completed_chapters or self.active_sequential_completed,
                                    self.active_sequential_total_chapters or self.active_sequential_total,
                                    self.active_sequential_completed,
                                    self.active_sequential_total))

                                releaseSequentialSlot()
                                resetBatch()
                                -- 3s pacing cooldown between batches to prevent rate limits (HTTP 429)
                                UIManager:scheduleIn(3, processNext)
                            end
                            local function merge_relations_then_finish()
                                if self.destroyed or self.active_sequential_cancelled then
                                    releaseSequentialSlot()
                                    return
                                end
                                -- Merging an empty list would replace the relations stored for the chapter.
                                if batch_only and not batch_only.characters then pending_relations = {} end
                                self:log("XRayPlugin: Relations merge starting for " .. tostring(#pending_relations) .. " pending deltas")
                                for _, item in ipairs(pending_relations) do
                                    if self.mergeChapterDeltaRelations then
                                        local ok_rel, err_rel = pcall(function()
                                            self:mergeChapterDeltaRelations(item.delta, {
                                                chapter_index = item.chapter_index,
                                                page_hint = item.page_hint,
                                                characters = self.characters,
                                            })
                                        end)
                                        if not ok_rel then
                                            local tb_rel = "n/a"
                                            if debug and debug.traceback then tb_rel = debug.traceback(err_rel, 2) end
                                            self:log("XRayPlugin: RELATIONS MERGE ERROR ch='" .. tostring(item.delta and item.delta.chapter_title) .. "': " .. tostring(err_rel))
                                            self:log("XRayPlugin: RELATIONS MERGE TRACEBACK:\n" .. tostring(tb_rel))
                                        end
                                    end
                                end
                                self:log("XRayPlugin: Relations merge done, scheduling batch finish")
                                UIManager:scheduleIn(0, finish_merged_batch)
                            end
                            -- Entity merge and relation merge each get their own tick
                            -- so a page turn is not stuck behind both at once.
                            UIManager:scheduleIn(0, function()
                                if self.destroyed or self.active_sequential_cancelled then
                                    releaseSequentialSlot()
                                    return
                                end
                                local function merge_or_abort(ch_delta, target_item, resolved_idx, defer_sort)
                                    local ok, err = pcall(function()
                                        if self.checkChapterEvidence then
                                            self:checkChapterEvidence(ch_delta, target_item.evidence, resolved_idx)
                                        end
                                        if target_item.companion_repair then
                                            self:mergeCompanionRepairDelta(ch_delta, target_item, resolved_idx)
                                        else
                                            self:mergeSequentialChapterDelta(ch_delta, target_item, resolved_idx, true, defer_sort)
                                        end
                                    end)
                                    if ok then return true end
                                    self:log(string.format("XRayPlugin: MERGE ERROR ch='%s' idx=%s: %s",
                                        tostring(target_item.title), tostring(resolved_idx), tostring(err)))
                                    local tb = "n/a"
                                    if debug and debug.traceback then tb = debug.traceback(err, 2) end
                                    self:log("XRayPlugin: MERGE TRACEBACK:\n" .. tostring(tb))
                                    -- Roll back to the last saved cache so a partial merge
                                    -- cannot leak into the on-disk book data.
                                    if self.autoLoadCache then pcall(function() self:autoLoadCache() end) end
                                    if self.rebuildEntityIndex then self:rebuildEntityIndex() end
                                    markScanFailed(target_item)
                                    answerSaved() -- it would fail again
                                    self.active_sequential_status = "Merge failed for '" .. tostring(target_item.title) .. "'. Manual rescan required."
                                    self:log("XRayPlugin: Merge failed; rolled back to last saved cache. Manual rescan required for this chapter.")
                                    resetBatch()
                                    -- Without this the scanner stays busy and no later chapter is scanned.
                                    finishScan(false, "Merge failed")
                                    return false
                                end
                                if batch_only then
                                    if type(data.chapters) == "table" then
                                        for i, ch_delta in ipairs(data.chapters) do
                                            data.chapters[i] = M.scopeChapterDelta(ch_delta, batch_only)
                                        end
                                    else
                                        data = M.scopeChapterDelta(data, batch_only)
                                    end
                                end
                                if data.chapters and type(data.chapters) == "table" then
                                    for _, ch_delta in ipairs(data.chapters) do
                                        local target_item = nil
                                        local target_idx = ch_delta.chapter_index
                                        if target_idx then
                                            -- The number the prompt gave comes first: another chapter
                                            -- of the batch may have it as its place in the contents.
                                            for _, bi in ipairs(batch_items) do
                                                if (bi.narrative_chapter or bi.toc_index or bi.chapter_index) == target_idx then
                                                    target_item = bi
                                                    break
                                                end
                                            end
                                            if not target_item then
                                                for _, bi in ipairs(batch_items) do
                                                    if bi.toc_index == target_idx then
                                                        target_item = bi
                                                        break
                                                    end
                                                end
                                            end
                                        end
                                        if not target_item and ch_delta.chapter_title then
                                            for _, bi in ipairs(batch_items) do
                                                if bi.title == ch_delta.chapter_title then
                                                    target_item = bi
                                                    break
                                                end
                                            end
                                        end
                                        target_item = target_item or batch_items[1]
                                        local resolved_idx = target_item.narrative_chapter or target_item.toc_index or target_idx or 1
                                        if not merge_or_abort(ch_delta, target_item, resolved_idx, true) then return end
                                        table.insert(pending_relations, {
                                            delta = ch_delta,
                                            chapter_index = resolved_idx,
                                            page_hint = target_item.page,
                                        })
                                    end
                                else
                                    local resolved_idx = batch_items[1].narrative_chapter or batch_items[1].toc_index or 1
                                    if not merge_or_abort(data, batch_items[1], resolved_idx, true) then return end
                                    table.insert(pending_relations, {
                                        delta = data,
                                        chapter_index = resolved_idx,
                                        page_hint = batch_items[1].page,
                                    })
                                end
                                sortAllEntityStates(self)
                                -- Rebuild index once more after the full batch so the next
                                -- batch (and later lookups) see every entity from this batch.
                                local rebuild_fn = self.rebuildEntityIndex or M.rebuildEntityIndex
                                if rebuild_fn then
                                    local ok_idx, err_idx = pcall(function() rebuild_fn(self) end)
                                    if ok_idx then
                                        self:log(string.format("XRayPlugin: BATCH REBUILD INDEX OK (chars=%d locations=%d terms=%d)",
                                            #(self.characters or {}), #(self.locations or {}), #(self.terms or {})))
                                        if self._rebuildEntityNameIndex then
                                            pcall(function() self:_rebuildEntityNameIndex() end)
                                        end
                                    else
                                        local tb_idx = "n/a"
                                        if debug and debug.traceback then tb_idx = debug.traceback(err_idx, 2) end
                                        self:log("XRayPlugin: BATCH REBUILD INDEX ERROR: " .. tostring(err_idx))
                                        self:log("XRayPlugin: BATCH REBUILD INDEX TRACEBACK:\n" .. tostring(tb_idx))
                                    end
                                else
                                    self:log("XRayPlugin: BATCH REBUILD INDEX MISSING (no method on self or M)")
                                end
                                self:log("XRayPlugin: Batch merge complete, scheduling relations finish")
                                UIManager:scheduleIn(0, merge_relations_then_finish)
                            end)
                        else
                            releaseSequentialSlot()
                            -- Counted apart from the batch, which is made anew for each try. A request
                            -- set aside for another one did not fail.
                            local count_id = tostring(batch_items[1].unique_id)
                            local left = p_err == "error_stale" and (batch_left[count_id] or 0) < 10
                            if left then batch_left[count_id] = (batch_left[count_id] or 0) + 1 end
                            local retry_count = batch_failures[count_id] or 0
                            if left or retry_count < 2 then
                                if not left then batch_failures[count_id] = retry_count + 1 end
                                self:log(string.format("XRayPlugin: Batch failed (%s). Re-queuing to retry in 5s (attempt %d/2)...", tostring(p_err), retry_count + 1))
                                self.active_sequential_status = string.format("Temporary error (%s). Retrying in 5s...", tostring(p_err))
                                for i = #batch_items, 1, -1 do
                                    table.insert(q, 1, batch_items[i])
                                end
                                resetBatch()
                                UIManager:scheduleIn(5, processNext)
                            else
                                self:log(string.format("XRayPlugin: Batch failed after %d retries (%s). Advancing queue.", retry_count, tostring(p_err)))
                                self.active_sequential_status = "Batch skipped after repeated errors. Advancing..."
                                for _, bi in ipairs(batch_items) do
                                    markScanFailed(bi)
                                    self.active_sequential_completed = self.active_sequential_completed + 1
                                    markChapterItemComplete(bi)
                                end
                                restoreScanMarks()
                                notifyProgress()
                                if self.noteScan then
                                    self:noteScan(current_titles, false, "ai")
                                    self:tellScanStopped(current_titles, "ai")
                                end
                                resetBatch()
                                UIManager:scheduleIn(3, processNext)
                            end
                        end
                    end
                end

                UIManager:scheduleIn(2, pollResult)
            end,
            cancel = function()
                if self.active_sequential_user_requested then
                    return
                end
                self:cancelSequentialChapterScan()
            end,
            on_rejected = function(reason)
                finishScan(false, "Conductor deferred: " .. tostring(reason))
            end,
        })
    end

    -- Yield before extracting chapter text so a page turn is not held by the scan.
    UIManager:scheduleIn(0, processNext)
end

-- `keep`: something else goes first. The answer is kept, and the scan is taken up again after.
function M:cancelSequentialChapterScan(keep)
    self.active_sequential_cancelled = true
    self._scan_stopped_by_reader = not keep
    self._scan_after_wake = nil
    local done_cb = self._sequential_slot_done
    self._sequential_slot_done = nil
    if type(done_cb) == "function" then
        pcall(done_cb)
    end
    if self._active_sequential_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
        local pid = self._active_sequential_pid
        if keep and self.ai_helper.keepAnswers then
            self.ai_helper:keepAnswers(function() self.ai_helper:cancelAsyncChild(pid) end)
        else
            self.ai_helper:cancelAsyncChild(pid)
        end
    end
    if keep and self.schedulePrefetchHorizon and not self.destroyed then
        pcall(function() self:schedulePrefetchHorizon(20) end)
    end
    self._active_sequential_pid = nil
    self.active_sequential_queue = nil
    self.active_sequential_current_batch = nil
    self.active_sequential_batch_start_time = nil
    self.active_sequential_status = nil
    self.active_sequential_user_requested = false
    self.is_sequential_scan_active = false
end

local function copy_scan_chapter(ch)
    local copy = {}
    for k, v in pairs(ch or {}) do copy[k] = v end
    copy.force_rescan = true
    return copy
end

function M:expandedScanToc()
    local toc = self._getFlatToc and self:_getFlatToc() or {}
    local ChapterAnalyzer = require(plugin_path .. "xray_chapteranalyzer")
    local total_pages = self.ui and self.ui.document and self.ui.document.getPageCount and self.ui.document:getPageCount() or 0
    if ChapterAnalyzer and ChapterAnalyzer.expandOversizedTocChapters then
        return ChapterAnalyzer:expandOversizedTocChapters(toc, total_pages, 60) or toc
    end
    return toc
end

function M:forcedScanChapterGroup(which)
    local toc = self:expandedScanToc()
    if not toc or #toc == 0 then return nil end
    local cur_page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage())
        or (self.ui and self.ui.getCurrentPage and self.ui:getCurrentPage()) or 1
    local cur_idx = 1
    for i, ch in ipairs(toc) do
        if ch.page and ch.page <= cur_page then
            cur_idx = i
        else
            break
        end
    end
    local function parent_key(ch, idx)
        return ch.parent_toc_index or ch.toc_index or idx
    end
    local current_key = parent_key(toc[cur_idx], cur_idx)
    local target_key = current_key
    if which == "next" then
        target_key = nil
        for i = cur_idx + 1, #toc do
            local ch = toc[i]
            local key = parent_key(ch, i)
            if key ~= current_key
                and not (self.isNonNarrativeChapter and self:isNonNarrativeChapter(ch.title or ch.parent_title or ""))
                and not (self.isTocChapterContainer and self:isTocChapterContainer(ch, toc, i)) then
                target_key = key
                break
            end
        end
        if not target_key then return nil end
    end
    local group = {}
    local story = self.isAnthologyMode and self:isAnthologyMode() and self.getCurrentStory and self:getCurrentStory(cur_page)
    for i, ch in ipairs(toc) do
        if parent_key(ch, i) == target_key then
            if story and ch.page and story.end_page and ch.page > story.end_page then
                break
            end
            local item = copy_scan_chapter(ch)
            item.toc_index = item.toc_index or i
            if story then
                item.story_id = item.story_id or story.story_id
                item.story_title = item.story_title or story.story_title
            end
            table.insert(group, item)
        end
    end
    if #group == 0 then return nil end
    return group
end

-- Chapters of one scan range: "current", "next", "new" (read since the last scan) or
-- "remaining" (never fully scanned). Returns copies, ready to be queued.
function M:scanRangeChapters(range)
    if range == "current" or range == "next" then return self:forcedScanChapterGroup(range) or {} end
    local toc = self:expandedScanToc() or {}
    local page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage()) or 1
    local since = tonumber(self.book_data and self.book_data.last_fetch_page) or 0
    local group, wanted = {}, nil
    for i, ch in ipairs(toc) do
        local start_page = tonumber(ch.page)
        local readable = start_page
            and not (self.isNonNarrativeChapter and self:isNonNarrativeChapter(ch.title or ch.parent_title or ""))
            and not (self.isTocChapterContainer and self:isTocChapterContainer(ch, toc, i))
        if readable then
            local take
            if range == "read" then
                take = start_page <= page
            elseif range == "new" then
                local next_page = toc[i + 1] and tonumber(toc[i + 1].page)
                take = start_page <= page and page > since and (not next_page or next_page > since + 1)
            elseif range == "unscanned" then
                -- The first one ahead, with all its parts when it is a long one
                local key = ch.parent_toc_index or ch.toc_index or i
                if not wanted and start_page > page and not self:isChapterScanned(ch, i) then wanted = key end
                take = wanted == key
            else
                take = not self:isChapterScanned(ch, i)
            end
            if take then
                local item = copy_scan_chapter(ch)
                item.toc_index = item.toc_index or i
                table.insert(group, item)
            end
        end
    end
    return group
end

-- Scan a range of chapters now. `only` limits it to some of characters, terms and places.
function M:forceScanChapterAndRelations(which, only)
    local function notify(text, timeout)
        if not text:find("^X%-Ray") then text = "X-Ray\n\n" .. text end
        UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 4 })
    end
    if self.is_sequential_scan_active or self.bg_fetch_active or self.bg_fetch_pending then
        notify(self.loc and self.loc:t("force_scan_busy") or "A scan is already running. Try again in a moment.")
        return
    end
    if not self.ai_helper or not self.ai_helper.hasApiKey or not self.ai_helper:hasApiKey() then
        notify(self.loc and self.loc:t("no_api_key") or "No API key set!")
        return
    end
    if utils.isSilentNetworkAvailable and not utils:isSilentNetworkAvailable() then
        notify(self.loc and self.loc:t("force_scan_offline") or "This scan needs a connection.")
        return
    end
    local group = self:scanRangeChapters(which)
    if #group == 0 then
        if which == "new" or which == "remaining" then
            notify(which == "new"
                and (self.loc and self.loc:t("force_scan_no_new") or "No new pages since the last scan.")
                or (self.loc and self.loc:t("pregeneration_already_up_to_date") or "All chapters are already up to date."))
            return
        end
        notify((which == "next" or which == "unscanned")
            and (self.loc and self.loc:t("force_scan_no_next") or "There is no next chapter to scan.")
            or (self.loc and self.loc:t("force_scan_no_current") or "The current chapter could not be found."))
        return
    end

    local function start()
        self._companion_repair_attempted = self._companion_repair_attempted or {}
        for _, chapter in ipairs(group) do
            local idx = tonumber(chapter.narrative_chapter or chapter.toc_index or chapter.chapter_index)
            if idx ~= nil then self._companion_repair_attempted[idx] = nil end
        end
        if self.book_data then
            self.book_data.companion_repair_attempted = self._companion_repair_attempted
        end
        local title = group[1].parent_title or group[1].title or "?"
        self:log("XRayPlugin: Forced chapter scan and relations for " .. tostring(which) .. " chapter '" .. tostring(title) .. "'.")
        local hidden = self.loc and self.loc:t("force_scan_started")
            or "Chapter scan started in the background. Unread pages stay hidden."
        notify(self.scanStartedText and (self:scanStartedText(self:scanTitles(group)) .. "\n\n" .. hidden) or hidden, 6)
        -- Keep the read cursor in place and later facts gated, but treat this
        -- as a scan the reader asked for so suspend does not cancel it.
        self._sequential_user_requested = true
        self._scan_corrections = 0
        self:queueSequentialChapterScan(group, false, nil, function(success)
            if self.destroyed then return end
            if not success then
                notify(self.loc and self.loc:t("force_scan_failed")
                    or "The chapter scan did not finish.")
                return
            end
            local function announce(published)
                local corrected = self._scan_corrections or 0
                if corrected > 0 then
                    notify((self.loc and self.loc:t("force_scan_corrected")
                        or "%d mistakes corrected. See Maintenance → Corrections made by the AI."):format(corrected), 10)
                end
                if which == "next" or which == "unscanned" then
                    notify(self.loc and self.loc:t("force_scan_done_next")
                        or "Next chapter scan finished. It stays hidden on the companion until you reach that chapter.", 8)
                elseif published then
                    notify(self.loc and self.loc:t("force_scan_done_companion")
                        or "Chapter scan finished. The companion has the new data.", 8)
                else
                    notify(self.loc and self.loc:t("force_scan_done_local")
                        or "Chapter scan finished and saved. The companion could not be updated.", 8)
                end
            end
            if self.publishCompanionAfterScan then
                self:publishCompanionAfterScan(function(published)
                    if self.destroyed then return end
                    announce(published)
                end)
            else
                if self.scheduleCompanionSync then
                    self:scheduleCompanionSync()
                end
                announce(false)
            end
        end, false, only)
    end

    start()
end

-- The place in the text says which words were meant. The page is only used without it: it
-- changes with the layout.
local function _sameOccurrence(entry, page, start_xp)
    if start_xp and start_xp ~= "" and entry.start_xp and entry.start_xp ~= "" then
        return entry.start_xp == start_xp
    end
    return tonumber(entry.page) == page
end

function M:saveMentionBinding(text, character, opts)
    if not text or text == "" or type(character) ~= "table" or not character.name then return end
    opts = opts or {}
    local page = tonumber(opts.page) or _getCurrentPage(self)
    local start_xp = opts.start_xp or opts.pos0
    self.book_data = self.book_data or {}
    self.book_data.mention_bindings = self.book_data.mention_bindings or {}
    local kept = {}
    local want = tostring(text):lower()
    for _, binding in ipairs(self.book_data.mention_bindings) do
        local same_text = binding and tostring(binding.text or ""):lower() == want
        if not (same_text and _sameOccurrence(binding, page, start_xp)) then
            table.insert(kept, binding)
        end
    end
    table.insert(kept, {
        text = text,
        page = page,
        start_xp = start_xp,
        end_xp = opts.end_xp or opts.pos1,
        chosen = character.name,
    })
    self.book_data.mention_bindings = kept
    if self._retargetEntityMentionOnPage then
        pcall(function()
            self:_retargetEntityMentionOnPage(text, character.name, page, { start_xp = start_xp }, "character")
        end)
    end
    self._entity_box_cache_sig = nil
    local doc_file = self.ui and self.ui.document and self.ui.document.file
    if doc_file then
        if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
        self.cache_manager:asyncSaveCache(doc_file, self.book_data)
    end
end

function M:mentionBindingFor(text, opts)
    opts = opts or {}
    local bindings = self.book_data and self.book_data.mention_bindings
    if type(bindings) ~= "table" or not text or text == "" then return nil end
    local page = tonumber(opts.page) or _getCurrentPage(self)
    local want = tostring(text):lower()
    local start_xp = opts.start_xp
    for i = #bindings, 1, -1 do
        local binding = bindings[i]
        if binding and tostring(binding.text or ""):lower() == want then
            if _sameOccurrence(binding, page, start_xp) then
                local kind = binding.category or "character"
                local list = kind == "location" and self.locations or kind == "term" and self.terms or self.characters
                for _, entry in ipairs(list or {}) do
                    if entry.name == binding.chosen then
                        return { item = entry, item_type = kind, score = 100 }
                    end
                end
            end
        end
    end
    return nil
end

local function _mentionGivenName(name)
    return tostring(name or ""):match("^(%S+)") or ""
end

-- A corrected bare name must not become a book-wide alias on someone else.
function M:mentionMayUseGlobalAlias(selected, host_name)
    selected = tostring(selected or "")
    host_name = tostring(host_name or "")
    if selected == "" or host_name == "" then return false end
    if selected:lower() == host_name:lower() then return false end
    if not selected:find("%s") and host_name:find("%s") then
        return _mentionGivenName(host_name):lower() == selected:lower()
    end
    return true
end

local function _mentionNameEqual(a, b)
    return tostring(a or ""):lower() == tostring(b or ""):lower()
end

function M:mentionBlockedNames(text, opts)
    opts = opts or {}
    local blocks = self.book_data and self.book_data.mention_blocks
    if type(blocks) ~= "table" or not text or text == "" then return {} end
    local page = tonumber(opts.page) or _getCurrentPage(self)
    local blocked = {}
    local want = tostring(text):lower()
    local start_xp = opts.start_xp
    for _, block in ipairs(blocks) do
        if block and tostring(block.text or ""):lower() == want then
            if _sameOccurrence(block, page, start_xp) then
                for _, name in ipairs(block.blocked or {}) do
                    blocked[tostring(name):lower()] = true
                end
            end
        end
    end
    return blocked
end

function M:breakWrongMentionLink(selected, rejected_names, opts)
    opts = opts or {}
    if selected == "" then return end
    local function is_rejected(name)
        for _, rejected in ipairs(rejected_names or {}) do
            if _mentionNameEqual(rejected, name) then return true end
        end
        return false
    end
    local page = tonumber(opts.page) or _getCurrentPage(self)
  self.characters = self.characters or {}
    for _, character in ipairs(self.characters) do
        if is_rejected(character.name) and type(character.aliases) == "table" then
            local kept = {}
            for _, alias in ipairs(character.aliases) do
                if not _mentionNameEqual(alias, selected) then
                    table.insert(kept, alias)
                end
            end
            character.aliases = kept
        end
    end
    self:stripHomonymAliasesFromCharacters()

    self.book_data = self.book_data or {}
    local bindings = self.book_data.mention_bindings
    if type(bindings) == "table" then
        local kept = {}
        for _, binding in ipairs(bindings) do
            local same_occ = _mentionNameEqual(binding.text, selected) and _sameOccurrence(binding, page, opts.start_xp)
            if same_occ and is_rejected(binding.chosen) then
            else
                table.insert(kept, binding)
            end
        end
        self.book_data.mention_bindings = kept
    end

    self.book_data.mention_blocks = self.book_data.mention_blocks or {}
    table.insert(self.book_data.mention_blocks, {
        text = selected,
        page = page,
        start_xp = opts.start_xp,
        blocked = rejected_names,
    })

    if self._clearWrongEntityMention then
        pcall(function() self:_clearWrongEntityMention(selected, rejected_names, page, opts) end)
    end

    self.book_data.characters = self.characters
    local doc_file = self.ui and self.ui.document and self.ui.document.file
    if doc_file then
        if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
        self.cache_manager:asyncSaveCache(doc_file, self.book_data)
    end
end

local function _nameWords(text)
    text = utils:utf8Lower(tostring(text or "")):gsub("’", "'"):gsub("[%s%-'%.,%(%)]+", " ")
    return " " .. text:gsub("^ ", ""):gsub(" $", "") .. " "
end

-- True when another person could also be called by this lone word: it is one of their
-- names, or a word of their name. "Madame de Clairval" does not claim "Clairval", as
-- someone known by a title is not called by the bare family name.
local function _aliasClaimedByAnother(lists, item, alias)
    local want = _nameWords(alias)
    local own_name = _nameWords(item.name)
    for _, list in ipairs(lists) do
        for _, other in ipairs(list or {}) do
            local other_name = _nameWords(other.name)
            if other ~= item and other_name ~= own_name then
                if other_name == want then return true end
                local title = other_name:match("^ (%S+)")
                if not utils.PERSON_HONORIFICS[title or ""] and other_name:find(want, 1, true) then return true end
                for _, other_alias in ipairs(type(other.aliases) == "table" and other.aliases or {}) do
                    if _nameWords(other_alias) == want then return true end
                end
            end
        end
    end
    return false
end

-- Drop one-word aliases that would send a shared name to the wrong person. Only from what is
-- shown: they are put aside, and a save keeps them (xray_library.lua, whole_names).
function M:stripHomonymAliasesFromCharacters()
    local lists = { self.characters or {}, self.historical_figures or {} }
    for _, list in ipairs(lists) do
        for _, item in ipairs(list or {}) do
            if item.aliases and type(item.aliases) == "table" then
                local kept, aside = {}, item._shared_aliases or {}
                for place, alias in ipairs(item.aliases) do
                    local same = tostring(alias):lower() == tostring(item.name or ""):lower()
                    if M.mentionMayUseGlobalAlias(self, alias, item.name)
                        or (alias ~= "" and not same and not _aliasClaimedByAnother(lists, item, alias)) then
                        table.insert(kept, alias)
                    elseif alias ~= "" and not same then
                        aside[#aside + 1] = { alias = alias, place = place }
                    end
                end
                item.aliases = kept
                item._shared_aliases = aside[1] and aside or nil
            end
        end
    end
end

function M:correctMentionIdentity(rejected, opts)
    opts = opts or {}
    local selected = opts.lookup_text or opts.original_text or ""
    if selected == "" and rejected and rejected.name then
        selected = rejected.name
    end
    if selected == "" then return end
    opts.lookup_text = selected
    opts.page = opts.page or _getCurrentPage(self)
    local rejected_names = {}
    local seen = {}
    local function add_rejected(name)
        if not name or name == "" or seen[tostring(name):lower()] then return end
        seen[tostring(name):lower()] = true
        table.insert(rejected_names, name)
    end
    for _, name in ipairs(opts.rejected_names or {}) do add_rejected(name) end
    if rejected and rejected.name then add_rejected(rejected.name) end

    -- The wrong link is only removed once an answer is accepted
    if not self.reviewNameCorrection then self:breakWrongMentionLink(selected, rejected_names, opts) end

    local hint_dialog
    hint_dialog = InputDialog:new{
        title = self.loc:t("mention_correction_hint_title") or "Who is this person?",
        input = opts.user_hint or "",
        input_hint = self.loc:t("mention_correction_hint_placeholder")
            or "e.g. Philip's daughter, under five years old",
        description = self.loc:t("mention_correction_hint_description")
            or "Optional hint for the AI. The wrong link is removed on this page.",
        buttons = {{
            {
                text = self.loc:t("cancel") or "Cancel",
                callback = function() UIManager:close(hint_dialog) end,
            },
            {
                text = self.loc:t("mention_correction_analyze") or "Analyze again",
                is_enter_default = true,
                callback = function()
                    opts.user_hint = hint_dialog:getInputText() or ""
                    UIManager:close(hint_dialog)
                    self:_runMentionCorrectionAI(selected, rejected_names, opts)
                end,
            },
        }},
    }
    UIManager:show(hint_dialog)
    hint_dialog:onShowKeyboard()
end

function M:_runMentionCorrectionAI(selected, rejected_names, opts)
    opts = opts or {}
    require("ui/network/manager"):runWhenOnline(function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        if self._active_ai_cancel or (self.ai_helper and self.ai_helper._async_child_pid) then
            self:cancelActiveAIRequest("Previous AI request replaced by mention correction")
        end

        local current_page = _getCurrentPage(self)
        local request_pid, result_file
        local is_cancelled = false
        local progress_msg
        local function cancelLookup(reason)
            if is_cancelled then return end
            is_cancelled = true
            if request_pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
                self.ai_helper:cancelAsyncChild(request_pid)
            end
            if result_file then pcall(function() os.remove(result_file) end) end
            if progress_msg then UIManager:close(progress_msg) end
            if self._active_ai_dialog == progress_msg then self._active_ai_dialog = nil end
            if self._active_ai_cancel == cancelLookup then self._active_ai_cancel = nil end
            self:log("XRayPlugin: " .. (reason or "Mention correction cancelled"))
        end

        progress_msg = ButtonDialog:new{
            modal = true,
            title = (self.loc:t("mention_correction_wait") or "Reading this passage again..."),
            buttons = {{{
                text = self.loc:t("cancel") or "Cancel",
                callback = function() cancelLookup("Mention correction cancelled by user") end,
            }}},
        }
        self._active_ai_dialog = progress_msg
        self._active_ai_cancel = cancelLookup
        UIManager:show(progress_msg)

        UIManager:scheduleIn(0.3, function()
            if is_cancelled or self.destroyed or not self.ui or not self.ui.document then return end
            if not self.chapter_analyzer then
                self.chapter_analyzer = require(plugin_path .. "xray_chapteranalyzer"):new()
            end
            local start_page = math.max(1, current_page - 1)
            local passage = self.chapter_analyzer:getTextFromPageRange(self.ui, start_page, current_page, 12000) or ""
            local known = {}
            for _, character in ipairs(self.characters or {}) do
                if character.name then table.insert(known, "- " .. character.name) end
                if #known >= 80 then break end
            end
            local rules
            if self.personLookupRules then
                passage = require(plugin_path .. "xray_person_lookup").clampPassage(passage, selected)
                local ok_rules, text_rules = pcall(self.personLookupRules, self, selected, passage, true)
                if ok_rules then rules = text_rules else self:log("XRayPlugin: person lookup rules failed: " .. tostring(text_rules)) end
            end
            opts.passage = passage
            local rejected_label = table.concat(rejected_names, " / ")
            local DataStorage = require("datastorage")
            result_file = DataStorage:getSettingsDir() .. "/xray/mention_fix_" .. tostring(os.time()) .. ".json"
            local pid, err_code, err_msg = self.ai_helper:mentionCorrectionAsync(
                selected, rejected_label, passage, rules and "Listed below" or table.concat(known, "\n"), result_file, opts.user_hint, rules)
            request_pid = pid
            if not request_pid then
                cancelLookup("Mention correction failed to start")
                UIManager:show(InfoMessage:new{
                    text = tostring(err_msg or err_code or "AI request failed"),
                    timeout = 5,
                })
                return
            end
            local started = os.time()
            local function poll()
                if is_cancelled then return end
                local data, p_err_code, p_err_msg = self.ai_helper:checkAsyncResult(result_file, request_pid)
                if data == nil then
                    if not self:isRequestTimedOut(started, 300) then
                        UIManager:scheduleIn(2, poll)
                    else
                        cancelLookup("Mention correction timed out")
                        UIManager:show(InfoMessage:new{ text = self.loc:t("error_timeout") or "Timed out", timeout = 5 })
                    end
                    return
                end
                if progress_msg then UIManager:close(progress_msg) end
                if self._active_ai_dialog == progress_msg then self._active_ai_dialog = nil end
                if self._active_ai_cancel == cancelLookup then self._active_ai_cancel = nil end
                if data == false then
                    UIManager:show(InfoMessage:new{ text = tostring(p_err_msg or p_err_code), timeout = 5 })
                    return
                end
                if self.reviewNameCorrection then
                    self:reviewNameCorrection(data, selected, rejected_names, current_page, opts)
                else
                    self:_applyMentionCorrection(data, selected, rejected_names, current_page, opts)
                end
            end
            UIManager:scheduleIn(2, poll)
        end)
    end)
end

function M:_applyMentionCorrection(result, selected, rejected_names, current_page, opts)
    if type(result) ~= "table" or type(result.item) ~= "table" or not result.item.name or result.item.name == "" then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("mention_correction_failed") or "The passage could not be reassigned.",
            timeout = 5,
        })
        return
    end
    local chosen = result.item
    local chosen_name = tostring(chosen.name)
    local function same_name(a, b)
        return tostring(a or ""):lower() == tostring(b or ""):lower()
    end
    local same = result.same_person == true or result.same_person == "true"
    if not same then
        for _, name in ipairs(rejected_names or {}) do
            if same_name(name, chosen_name) then same = true end
        end
    end
    if same then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("mention_correction_same") or "This passage still points to the same person.",
            timeout = 6,
        })
        return
    end
    local bare_selected = selected ~= "" and not selected:find("%s")
    if bare_selected and not (opts and opts.accepted) and not same_name(_mentionGivenName(chosen_name), selected) then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("mention_correction_failed") or "The passage could not be reassigned.",
            timeout = 6,
        })
        return
    end

    self.characters = self.characters or {}
    local PersonLookup = self.findLookedUpPerson and require(plugin_path .. "xray_person_lookup") or nil
    local here = self._buildGateForPage and self:_buildGateForPage(current_page)
        or { chapter_index = self.getCurrentChapterIndex and self:getCurrentChapterIndex(current_page) or 1,
            page_hint = current_page, chapter_pct = 0.0 }
    here.book_index = tonumber(self.book_data and (self.book_data.series_index or self.book_data.book_index))
    local held_death
    if PersonLookup then
        held_death = PersonLookup.tidyAnswer(chosen, opts and opts.passage, selected, PersonLookup.storyYear(self))
    end
    local existing
    if PersonLookup then
        existing = self:findLookedUpPerson(chosen, selected, rejected_names)
    else
        for _, character in ipairs(self.characters) do
            if same_name(character.name, chosen_name) then existing = character; break end
        end
    end
    if not existing then
        chosen.aliases = type(chosen.aliases) == "table" and chosen.aliases or {}
        local has_alias = false
        for _, alias in ipairs(chosen.aliases) do
            if same_name(alias, selected) then has_alias = true end
        end
        if selected ~= "" and not same_name(selected, chosen_name) and not has_alias
            and self:mentionMayUseGlobalAlias(selected, chosen_name) then
            table.insert(chosen.aliases, selected)
        end
        chosen.visible_from = chosen.visible_from or here
        table.insert(self.characters, chosen)
        existing = chosen
    else
        -- One sentence of the book says less than a sheet that is already filled
        for _, field in ipairs({ "description", "role" }) do
            if type(chosen[field]) == "string" and chosen[field] ~= "" and (not existing[field] or existing[field] == "") then
                existing[field] = chosen[field]
            end
        end
        if existing.visible_from and self.isPositionGateUnlocked
            and not self:isPositionGateUnlocked(existing.visible_from, here.chapter_index, current_page) then
            existing.visible_from = here
            if chosen.first_mention then existing.first_mention = chosen.first_mention end
        end
        existing.aliases = existing.aliases or {}
        local has_alias = same_name(existing.name, selected)
        for _, alias in ipairs(existing.aliases) do
            if same_name(alias, selected) then has_alias = true end
        end
        if selected ~= "" and not has_alias and self:mentionMayUseGlobalAlias(selected, existing.name) then
            table.insert(existing.aliases, selected)
        end
    end

    self:stripHomonymAliasesFromCharacters()

    self.book_data = self.book_data or {}
    self.book_data.mention_bindings = self.book_data.mention_bindings or {}
    table.insert(self.book_data.mention_bindings, {
        text = selected,
        page = current_page,
        start_xp = opts and opts.start_xp or nil,
        end_xp = opts and opts.end_xp or nil,
        chosen = existing.name,
        rejected = rejected_names,
    })
    self.book_data.characters = self.characters

    local RichFields = require(plugin_path .. "xray_rich_fields")
    RichFields.reconcileBirthAtStoryTime(
        existing,
        self,
        (opts.user_hint or "") .. " " .. tostring(chosen.description or "") .. " " .. tostring(chosen.age or "")
    )
    if PersonLookup then
        if existing ~= chosen then RichFields.mergeCharacterRichFields(existing, chosen, here) end
        self:holdDeath(existing, held_death, here)
        self:joinSamePerson(existing)
        self._visibility_cache = nil
        local ok_links, err_links = pcall(function()
            self:addLookupRelations(result.relations, existing, { chosen_name, selected }, here)
        end)
        if not ok_links then self:log("XRayPlugin: links of the corrected person not saved: " .. tostring(err_links)) end
        if self.addEntityToUnderlines then pcall(function() self:addEntityToUnderlines(existing, "character") end) end
    elseif self.mergeChapterRichFieldsFromDelta then
        pcall(function()
            self:mergeChapterRichFieldsFromDelta({
                new_characters = { existing },
                character_profiles = { chosen },
            }, { title = "", page = current_page }, self.getCurrentChapterIndex and self:getCurrentChapterIndex(current_page) or 1, {})
        end)
    end
    if not PersonLookup and type(result.relations) == "table" and self.mergeChapterDeltaRelations then
        pcall(function()
            self:mergeChapterDeltaRelations({
                relations = result.relations,
                new_characters = { existing },
            }, {
                chapter_index = self.getCurrentChapterIndex and self:getCurrentChapterIndex(current_page) or 1,
                page_hint = current_page,
                characters = self.characters,
            })
        end)
    end

    local doc_file = self.ui and self.ui.document and self.ui.document.file
    if self._retargetEntityMentionOnPage then
        pcall(function()
            self:_retargetEntityMentionOnPage(selected, existing.name, current_page, opts, "character")
        end)
    end

    local doc_file = self.ui and self.ui.document and self.ui.document.file
    if doc_file then
        if not self.cache_manager then self.cache_manager = require(plugin_path .. "xray_cachemanager"):new() end
        self.cache_manager:asyncSaveCache(doc_file, self.book_data)
    end
    if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
    if self.lookup_manager then
        self.lookup_manager:showResult(existing, "character", opts)
    end
end

return M
