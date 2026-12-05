-- Editing, deleting and regenerating timeline events
--
-- book_data.timeline_choices = { { chapter, chapter_index, page, story_id, source_book,
--                                  text = "..." | deleted = true, event = <saved event> } }
-- The choices are reapplied after every merge, so AI updates cannot undo them.

local UIManager = require("ui/uimanager")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local SECTION_CHARS = 20000
local REQUEST_TIMEOUT = 180

local function chapterKey(self, name)
    name = tostring(name or "")
    if self.normalizeChapterName then return self:normalizeChapterName(name) end
    return name:lower()
end

-- Same chapter, and no sign that it is a different part of the book
local function sameEvent(self, record, event)
    if record.story_id and event.story_id and record.story_id ~= event.story_id then return false end
    if record.source_book ~= event.source_book then return false end
    if chapterKey(self, record.chapter) ~= chapterKey(self, event.chapter) then return false end
    local page, other = tonumber(record.page), tonumber(event.page)
    local index, other_index = tonumber(record.chapter_index), tonumber(event.chapter_index)
    if index and other_index then return index == other_index or (page ~= nil and page == other) end
    if page and other then return page == other end
    return true
end

local function copyOf(t)
    local copy = {}
    for k, v in pairs(t) do copy[k] = v end
    return copy
end

local function ensureBookData(self)
    if not self.book_data then
        local doc_file = self.ui and self.ui.document and self.ui.document.file
        self.book_data = (doc_file and self.cache_manager and self.cache_manager:loadCache(doc_file)) or {}
    end
    return self.book_data
end

local function findChoice(self, event)
    for i, record in ipairs(ensureBookData(self).timeline_choices or {}) do
        if sameEvent(self, record, event) then return record, i end
    end
    return nil
end

local function removeChoice(self, index)
    table.remove(self.book_data.timeline_choices, index)
    if #self.book_data.timeline_choices == 0 then self.book_data.timeline_choices = nil end
end

local function addChoice(self, event)
    local record = {
        chapter = event.chapter,
        chapter_index = event.chapter_index,
        page = event.page,
        story_id = event.story_id,
        source_book = event.source_book,
    }
    local data = ensureBookData(self)
    data.timeline_choices = data.timeline_choices or {}
    table.insert(data.timeline_choices, record)
    return record
end

-- Drop deleted events and put the reader's wording back after a merge or fetch
function M:applyTimelineChoices()
    local data = self.book_data
    local choices = data and data.timeline_choices
    if not choices or not self.timeline then return end
    local kept, matched = {}, {}
    for _, event in ipairs(self.timeline) do
        local record = findChoice(self, event)
        if record then matched[record] = true end
        if not record or not record.deleted then
            if record and record.text and event.event ~= record.text then
                event.ai_event, event.event = event.event, record.text
            end
            table.insert(kept, event)
        end
    end
    -- A full fetch may leave out an event the reader wrote
    for _, record in ipairs(choices) do
        if record.text and not matched[record] and record.event then
            local event = copyOf(record.event)
            event.event = record.text
            table.insert(kept, event)
        end
    end
    -- Keep the same table: open lists hold a reference to it
    for i = #self.timeline, 1, -1 do self.timeline[i] = nil end
    for i, event in ipairs(kept) do self.timeline[i] = event end
    if #kept > 1 and self.sortTimelineByTOC then self:sortTimelineByTOC(self.timeline) end
end

local function afterTimelineChange(self)
    local data = ensureBookData(self)
    data.timeline = self.timeline
    if self.saveCurrentBookCache then self:saveCurrentBookCache(data) end
    local menu = self.timeline_menu
    if menu and menu.prepareItems then
        menu.raw_items = self.timeline
        menu:prepareItems()
        menu:buildUI()
        UIManager:setDirty(menu, "ui")
    end
end

local function findEvent(self, event)
    for i, current in ipairs(self.timeline or {}) do
        if current == event then return current, i end
    end
    for i, current in ipairs(self.timeline or {}) do
        if sameEvent(self, event, current) then return current, i end
    end
    return nil
end

function M:editTimelineEvent(event, text)
    if not self:canDeleteEntries() then return false end
    local current = findEvent(self, event)
    text = type(text) == "string" and text:match("^%s*(.-)%s*$") or ""
    if not current or text == "" or text == current.event then return false end
    local record = findChoice(self, current) or addChoice(self, current)
    if current.ai_event == nil then current.ai_event = current.event end
    current.event = text
    record.text, record.deleted = text, nil
    record.event = copyOf(current)
    afterTimelineChange(self)
    return true
end

function M:resetTimelineEvent(event)
    local current = findEvent(self, event)
    if not current then return false end
    local record, index = findChoice(self, current)
    if not record then return false end
    if current.ai_event then current.event, current.ai_event = current.ai_event, nil end
    removeChoice(self, index)
    afterTimelineChange(self)
    return true
end

function M:deleteTimelineEvent(event)
    if not self:canDeleteEntries() then return false end
    local current, position = findEvent(self, event)
    if not current then return false end
    table.remove(self.timeline, position)
    local record = findChoice(self, current) or addChoice(self, current)
    record.deleted, record.text = true, nil
    record.event = copyOf(current)
    afterTimelineChange(self)
    return true
end

function M:getDeletedTimelineChoices()
    local result = {}
    for _, record in ipairs(ensureBookData(self).timeline_choices or {}) do
        if record.deleted then table.insert(result, record) end
    end
    return result
end

function M:restoreTimelineEvent(record)
    for i, current in ipairs(ensureBookData(self).timeline_choices or {}) do
        if current == record then
            removeChoice(self, i)
            self.timeline = self.timeline or {}
            if record.event and not findEvent(self, record.event) then
                table.insert(self.timeline, record.event)
                if self.sortTimelineByTOC then self:sortTimelineByTOC(self.timeline) end
            end
            afterTimelineChange(self)
            return true
        end
    end
    return false
end

-- ── Regeneration ────────────────────────────────────────────────────────────

-- Pages to summarise: the event's chapter, no further than the reader has got
function M:getTimelineEventPages(event)
    local doc = self.ui and self.ui.document
    local total = (doc and doc.getPageCount and doc:getPageCount()) or 1
    local start = tonumber(event.page)
    if not start then return nil end
    local stop = tonumber(event.end_page)
    if not stop or stop <= start then
        local toc = doc and doc.getToc and utils:flattenTOC(doc:getToc()) or {}
        stop = total
        for _, entry in ipairs(toc) do
            local page = tonumber(entry.page)
            if page and page > start then
                stop = page - 1
                break
            end
        end
    end
    local full_book = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book"
    local reading = tonumber(self:getCurrentDocPage())
    if not full_book and reading and reading >= start and reading < stop then stop = reading end
    return start, math.max(start, stop)
end

function M:cancelTimelineRegeneration()
    local job = self._timeline_job
    self._timeline_job = nil
    if not job then return end
    job.cancelled = true
    if job.timer then UIManager:unschedule(job.timer) end
    if job.pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
        self.ai_helper:cancelAsyncChild(job.pid)
    end
    if job.result_file then os.remove(job.result_file) end
    if job.message then UIManager:close(job.message) end
end

local function notify(text)
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{ text = text, timeout = 4 })
end

function M:regenerateTimelineEvent(event, on_done)
    if not self:canDeleteEntries() then return false end
    local helper = self.ai_helper
    local current = findEvent(self, event)
    if not current or not helper or not self.chapter_analyzer then return false end
    if self._timeline_job or helper._async_child_pid then
        notify(self.loc:t("regenerate_busy") or "X-Ray is busy with another request. Try again shortly.")
        return false
    end
    if (helper.hasApiKey and not helper:hasApiKey()) or not utils:isSilentNetworkAvailable() then
        notify(self.loc:t("regenerate_offline") or "Regenerating needs a connection and an API key.")
        return false
    end

    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end
    local start, stop = self:getTimelineEventPages(current)
    local text = start and self.chapter_analyzer:getTextFromPageRange(self.ui, start, stop, SECTION_CHARS)
    if not helper.prompts and helper.loadLanguage then helper:loadLanguage() end
    local template = (helper.prompts and helper.prompts.timeline_event_rebuild)
        or require(plugin_path .. "prompts/en").timeline_event_rebuild
    if not text or text == "" or not template then
        notify(self.loc:t("regenerate_no_text") or "The text for this event could not be read.")
        return false
    end

    local props = self.ui.document.getProps and self.ui.document:getProps() or {}
    local length = helper.settings and helper.settings.timeline_event_len or 200
    local prompt = string.format(template, props.title or "Unknown", current.chapter or "", length, text)
    if helper.getTargetLanguageMandate then prompt = prompt .. "\n\n" .. helper:getTargetLanguageMandate() end
    if helper.sanitize_utf8 then prompt = helper:sanitize_utf8(prompt) end
    local request = helper:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not request then return false end

    local InfoMessage = require("ui/widget/infomessage")
    local job = {}
    job.result_file = require("datastorage"):getSettingsDir() .. "/xray/event_" .. tostring(os.time()) .. ".json"
    job.pid = helper:makeRequestAsync(request, job.result_file)
    if not job.pid then
        notify(self.loc:t("regenerate_busy") or "X-Ray is busy with another request. Try again shortly.")
        return false
    end
    self._timeline_job = job
    job.message = InfoMessage:new{ text = self.loc:t("regenerating_event") or "Rewriting the event..." }
    UIManager:show(job.message)

    local started = os.time()
    local function poll()
        if job.cancelled or self.destroyed then return end
        local data = helper:checkAsyncResult(job.result_file, job.pid)
        if data == nil and os.difftime(os.time(), started) < REQUEST_TIMEOUT then
            job.timer = UIManager:scheduleIn(2, poll) or poll
            return
        end
        local result = type(data) == "table" and type(data.event) == "string" and data.event:match("^%s*(.-)%s*$")
        if data ~= nil then job.pid, job.result_file = nil, nil end
        self:cancelTimelineRegeneration()
        local target = findEvent(self, current)
        if not result or result == "" or not target then
            notify(self.loc:t("regenerate_failed") or "The event could not be rewritten.")
            return
        end
        -- Fresh AI text replaces any wording the reader had given it
        local _, index = findChoice(self, target)
        if index then removeChoice(self, index) end
        target.event, target.ai_event = result, nil
        afterTimelineChange(self)
        if on_done then on_done() end
    end
    job.timer = UIManager:scheduleIn(2, poll) or poll
    return true
end

-- ── Screens ─────────────────────────────────────────────────────────────────

local function closeDetails(self)
    if self.active_details_dialog then
        UIManager:close(self.active_details_dialog)
        self.active_details_dialog = nil
    end
end

function M:showTimelineEditor(event, opts)
    local current = findEvent(self, event)
    if not current then return end
    local page
    local function refresh() page.refresh() end
    local function askText()
        local InputDialog = require("ui/widget/inputdialog")
        local dialog
        dialog = InputDialog:new{
            modal = true,
            title = current.chapter or "",
            input = current.event or "",
            fullscreen = true,
            condensed = true,
            allow_newline = true,
            cursor_at_end = false,
            buttons = {{
                {
                    text = self.loc:t("cancel") or "Cancel",
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = self.loc:t("edit_save") or "Save",
                    callback = function()
                        local value = dialog:getInputText()
                        UIManager:close(dialog)
                        self:editTimelineEvent(current, value)
                        refresh()
                    end,
                },
            }},
        }
        UIManager:show(dialog)
        if dialog.onShowKeyboard then dialog:onShowKeyboard() end
    end

    page = self:showEditPage{
        title = current.chapter or "",
        rtl = self.isRTL and self:isRTL(),
        content = function()
            local description = {
                label = self.loc:t("edit_field_event") or "Event",
                value = current.event or "",
                button = self.loc:t("edit_description_button") or "Edit description",
                callback = askText,
                extra = {
                    text = self.loc:t("regenerate_button") or "Regenerate",
                    callback = function() self:regenerateTimelineEvent(current, refresh) end,
                },
            }
            local changed = findChoice(self, current) ~= nil
            return {}, description, changed and function()
                self:resetTimelineEvent(current)
                refresh()
            end or nil
        end,
        on_back = function() self:showTimelineEventDetails(current, opts) end,
    }
    return page
end

function M:confirmDeleteTimelineEvent(event)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    dialog = ButtonDialog:new{
        modal = true,
        title = self.loc:t("delete_entry_confirm", event.chapter or "") or "Delete %s?",
        buttons = {{
            { text = self.loc:t("cancel") or "Cancel", callback = function() UIManager:close(dialog) end },
            {
                text = self.loc:t("delete_entry") or "Delete",
                callback = function()
                    UIManager:close(dialog)
                    closeDetails(self)
                    self:deleteTimelineEvent(event)
                end,
            },
        }},
    }
    UIManager:show(dialog)
end

-- Edit and Delete icons for the event card and list popup, or an empty list
function M:getTimelineButtons(event, opts)
    if not self:canDeleteEntries() or not findEvent(self, event) then return {} end
    return {
        {
            text = "\239\129\132",
            label = self.loc:t("edit_entry") or "Edit",
            callback = function()
                closeDetails(self)
                self:showTimelineEditor(event, opts)
            end,
        },
        {
            text = "\239\135\184",
            label = self.loc:t("delete_entry") or "Delete",
            callback = function() self:confirmDeleteTimelineEvent(event) end,
        },
    }
end

function M:addTimelineButtons(rows, event, opts)
    local last = rows[#rows]
    if not last then return end
    local at = #last
    for _, button in ipairs(self:getTimelineButtons(event, opts)) do
        table.insert(last, at, button)
        at = at + 1
    end
end

return M
