-- What the chapter scan is doing: its messages, its line in the X-Ray menu, the window behind
-- that line, and the answers that came while the book was closed.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")

local json_ok, json = pcall(require, "json")
if not json_ok then json = select(2, pcall(require, "rapidjson")) end

local M = {}

local LOG_SIZE = 12
local NAMES_SHOWN = 3

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    return text and text ~= "" and text ~= key and text or fallback
end

local function tell(text, timeout)
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification then UIManager:show(Notification:new{ text = text, timeout = timeout or 5 }) end
end

-- Each chapter once: a long one is read in several parts
function M:scanTitles(items)
    local out, seen = {}, {}
    for _, item in ipairs(items or {}) do
        local title = type(item) == "table" and (item.parent_title or item.title) or item
        if type(title) == "string" and title ~= "" and not seen[title] then
            seen[title] = true
            table.insert(out, title)
        end
    end
    return out
end

function M:scanNames(titles)
    local shown = {}
    for i = 1, math.min(#titles, NAMES_SHOWN) do shown[i] = "« " .. titles[i] .. " »" end
    local text = table.concat(shown, ", ")
    if #titles > NAMES_SHOWN then text = text .. " " .. t(self, "scan_and_more", "and %d more"):format(#titles - NAMES_SHOWN) end
    return text
end

-- ── what happened, kept between sessions ─────────────────────────────────────

local function log_path()
    return require("datastorage"):getSettingsDir() .. "/xray/scan_log.json"
end

local function book_file(self)
    return self.ui and self.ui.document and self.ui.document.file
end

function M:scanLog()
    local file = io.open(log_path(), "r")
    if not file then return {} end
    local ok, list = pcall(json.decode, file:read("*a"))
    file:close()
    local out = {}
    for _, entry in ipairs(ok and type(list) == "table" and list or {}) do
        if type(entry) == "table" and type(entry.titles) == "table" then table.insert(out, entry) end
    end
    return out
end

function M:noteScan(titles, ok, reason)
    if #titles == 0 then return end
    local list = self:scanLog()
    table.insert(list, 1, { book = book_file(self), titles = titles, ok = ok == true, reason = reason, at = os.time() })
    while #list > LOG_SIZE do table.remove(list) end
    pcall(function()
        local file = io.open(log_path(), "w")
        if file then
            file:write(json.encode(list))
            file:close()
        end
    end)
end

local REASONS = {
    network = "no connection: it goes on when there is one",
    paused = "set aside for another request; the answer is kept",
    memory = "the device is short of memory",
    stopped = "stopped",
    ai = "the AI did not answer: next try when the book is opened again",
}
local function reason_text(self, reason)
    return t(self, "scan_reason_" .. tostring(reason), REASONS[reason] or REASONS.ai)
end

-- ── messages ─────────────────────────────────────────────────────────────────

function M:scanStartedText(titles, resumed)
    return (resumed and t(self, "scan_msg_resumed", "X-Ray: picking up the interrupted scan of %s")
        or t(self, "scan_msg_started", "X-Ray: scanning %s in the background")):format(self:scanNames(titles))
end

function M:tellScanStarted(titles, resumed)
    if #titles > 0 then tell(self:scanStartedText(titles, resumed)) end
end

function M:tellScanDone(titles, done, total)
    if #titles == 0 then return end
    local text = t(self, "scan_msg_done", "X-Ray: %s scanned"):format(self:scanNames(titles))
    if total and total > 1 then text = text .. " (" .. tostring(done) .. "/" .. tostring(total) .. ")" end
    tell(text)
end

function M:tellScanStopped(titles, reason)
    if #titles == 0 then return end
    tell(t(self, "scan_msg_stopped", "X-Ray: %s not scanned (%s)"):format(self:scanNames(titles), reason_text(self, reason)), 6)
end

-- ── answers that came while nobody was there ─────────────────────────────────

function M.scanItemId(item)
    return tostring(item.toc_index) .. ":" .. tostring(item.part_index or 1) .. ":" .. tostring(item.title)
end

-- Names the question, not its words: the list of known people changes from one opening to the next
function M:scanRequestKey(items, only)
    local ids, scope = {}, {}
    for _, item in ipairs(items) do table.insert(ids, M.scanItemId(item)) end
    for kind in pairs(only or {}) do table.insert(scope, kind) end
    table.sort(scope)
    return table.concat({ "scan", tostring(book_file(self)), tostring(items[1] and items[1].story_id),
        table.concat(scope, "+"), table.concat(ids, "|") }, "|")
end

function M:keptScans()
    local file, out = book_file(self), {}
    local helper = self.ai_helper
    for _, entry in ipairs(file and helper and helper.keptAnswers and helper:keptAnswers() or {}) do
        local meta = entry.meta
        if type(meta) == "table" and meta.kind == "scan" and meta.book == file and type(meta.chapters) == "table" then
            table.insert(out, entry)
        end
    end
    return out
end

-- Finish a scan whose request was sent before the book was closed. True when one was started.
function M:resumeKeptScan()
    if self.is_sequential_scan_active or not self.expandedScanToc then return false end
    self._kept_scan_tries = self._kept_scan_tries or {}
    for _, entry in ipairs(self:keptScans()) do
        local meta, by_id, chapters = entry.meta, {}, {}
        for i, ch in ipairs(self:expandedScanToc() or {}) do
            local copy = {}
            for k, v in pairs(ch) do copy[k] = v end
            copy.toc_index = copy.toc_index or i
            by_id[M.scanItemId(copy)] = copy
        end
        local complete, scanned = true, true
        for _, id in ipairs(meta.chapters) do
            local ch = by_id[id]
            if ch then
                ch.story_id, ch.force_rescan = meta.story, meta.user and true or nil
                scanned = scanned and self:isChapterScanned(ch, ch.toc_index) and true or false
                table.insert(chapters, ch)
            else
                complete = false
            end
        end
        local tries = self._kept_scan_tries[entry.key] or 0
        if not complete or #chapters == 0 or (scanned and not meta.user) then
            self.ai_helper:answerUsed(entry.key) -- the contents changed, or it was scanned since
        elseif tries < 2 then
            self._kept_scan_tries[entry.key] = tries + 1
            if self.log then self:log("XRayPlugin: Resuming the scan of " .. #chapters .. " chapters; answer " .. tostring(entry.state)) end
            self._sequential_user_requested = meta.user or nil
            self._sequential_resuming = true
            self:queueSequentialChapterScan(chapters, false, nil, nil, false, meta.only)
            return self.is_sequential_scan_active == true
        end
    end
    return false
end

-- ── asleep ───────────────────────────────────────────────────────────────────

-- The running request goes on while the device sleeps; the next one waits for it to wake up.
function M:holdScanWhileAsleep(continue)
    if not self._device_asleep then return false end
    self._scan_after_wake = continue
    return true
end

function M:wakeScan()
    self._device_asleep = nil
    local continue = self._scan_after_wake
    self._scan_after_wake = nil
    if continue then UIManager:scheduleIn(3, continue) end
end

-- ── the menu line and its window ─────────────────────────────────────────────

local function duration(seconds)
    seconds = math.max(0, math.floor(seconds))
    if seconds < 60 then return seconds .. " s" end
    return math.floor(seconds / 60) .. " min " .. string.format("%02d", seconds % 60) .. " s"
end

local function when(at)
    at = tonumber(at) or 0
    return os.date(os.date("%Y%m%d", at) == os.date("%Y%m%d") and "%H:%M" or "%d/%m %H:%M", at)
end

local function running_titles(self)
    local batch = self.active_sequential_current_batch
    if type(batch) == "table" and #batch > 0 then return self:scanTitles(batch) end
    return self:scanTitles(self.active_sequential_queue)
end

local function since(self)
    return self.active_sequential_batch_start_time and duration(os.time() - self.active_sequential_batch_start_time) or nil
end

local function last_scan(self)
    local file = book_file(self)
    for _, entry in ipairs(self:scanLog()) do if entry.book == file then return entry end end
end

local function result_line(self, entry)
    return when(entry.at) .. "  " .. self:scanNames(self:scanTitles(entry.titles)) .. " — "
        .. (entry.ok and t(self, "scan_ok", "done") or reason_text(self, entry.reason))
end

function M:getScanStatusText()
    if self.is_sequential_scan_active then
        local elapsed = since(self)
        return t(self, "scan_line_running", "Scan running: %s"):format(self:scanNames(running_titles(self)))
            .. (elapsed and " (" .. elapsed .. ")" or "")
    end
    if self.bg_fetch_active then return t(self, "scan_line_fetch", "Scan running: pages just read") end
    local kept = self:keptScans()[1]
    if kept then return t(self, "scan_line_kept", "Scan to finish: %s"):format(self:scanNames(self:scanTitles(kept.meta.titles))) end
    local last = last_scan(self)
    if last then
        return t(self, "scan_line_last", "No scan running. Last one: %s"):format(
            when(last.at) .. (last.ok and "" or " (" .. t(self, "scan_not_done", "not done") .. ")"))
    end
    return t(self, "scan_line_none", "No scan running")
end

function M:scanStatusLines()
    local lines = {}
    local function add(text) table.insert(lines, text) end
    if self.is_sequential_scan_active then
        add(t(self, "scan_line_running", "Scan running: %s"):format(self:scanNames(running_titles(self))))
        local elapsed = since(self)
        if self._device_asleep then
            add(t(self, "scan_step_asleep", "Waiting for the device to wake up"))
        elseif self._active_sequential_pid then
            add(t(self, "scan_step_ai", "Waiting for the AI's answer") .. (elapsed and " (" .. elapsed .. ")" or ""))
        else
            add(t(self, "scan_step_work", "Reading the text or saving the results"))
        end
        local total = self.active_sequential_total_chapters or 0
        if total > 1 then
            add(t(self, "scan_step_count", "%d of %d chapters done"):format(self.active_sequential_completed_chapters or 0, total))
        end
    elseif self.bg_fetch_active then
        add(t(self, "scan_line_fetch", "Scan running: pages just read"))
    else
        add(t(self, "scan_line_none", "No scan running"))
    end
    for _, entry in ipairs(self.is_sequential_scan_active and {} or self:keptScans()) do
        add(t(self, "scan_line_kept", "Scan to finish: %s"):format(self:scanNames(self:scanTitles(entry.meta.titles)))
            .. " — " .. (entry.state == "ready" and t(self, "scan_kept_ready", "the answer has arrived") or t(self, "scan_kept_running", "the AI is still answering")))
    end
    local file, count = book_file(self), 0
    for _, entry in ipairs(self:scanLog()) do
        if entry.book == file and count < 6 then
            if count == 0 then add("\n" .. t(self, "scan_last_ones", "Last scans:")) end
            count = count + 1
            add(result_line(self, entry))
        end
    end
    return lines
end

function M:showScanStatus()
    local dialog
    local row = {}
    if self.is_sequential_scan_active then
        table.insert(row, { text = t(self, "scan_stop", "Stop the scan"), callback = function()
            UIManager:close(dialog)
            local titles = running_titles(self)
            self:cancelSequentialChapterScan()
            self:noteScan(titles, false, "stopped")
            self:tellScanStopped(titles, "stopped")
        end })
    end
    table.insert(row, { text = t(self, "refresh", "Refresh"), callback = function()
        UIManager:close(dialog)
        self:showScanStatus()
    end })
    table.insert(row, { text = t(self, "close", "Close"), is_enter_default = true, callback = function() UIManager:close(dialog) end })
    dialog = require("ui/widget/buttondialog"):new{ modal = true,
        title = "X-Ray\n\n" .. table.concat(self:scanStatusLines(), "\n"),
        buttons = { row },
    }
    UIManager:show(dialog)
end

return M
