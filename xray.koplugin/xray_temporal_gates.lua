-- X-Ray first-appearance gates (visible_from) for newly fetched entities
--
-- The merge never searches the book: findAllText covers the whole document and froze
-- e-ink Kindles for tens of seconds. Known entities reuse their gate, new ones get a
-- provisional gate at the fetch window start, and a forked child refines it later.

local UIManager = require("ui/uimanager")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local conductor = require(plugin_path .. "xray_conductor")

local REFINE_DELAY = 3
local REFINE_RETRY_DELAY = 5
local REFINE_MAX_RETRIES = 60
local REFINE_POLL_INTERVAL = 1
local REFINE_TIMEOUT = 180

local STOP_WORDS = {
    ["the"] = true, ["of"] = true, ["and"] = true, ["spirit"] = true, ["ghost"] = true,
    ["present"] = true, ["past"] = true, ["future"] = true, ["man"] = true, ["woman"] = true,
    ["mr"] = true, ["mrs"] = true, ["ms"] = true, ["miss"] = true, ["dr"] = true,
    ["sir"] = true, ["lord"] = true, ["lady"] = true, ["master"] = true, ["king"] = true,
}

local ENTITY_LISTS = {
    { key = "characters", is_term = false, desc_key = "description", match_aliases = true },
    { key = "historical_figures", is_term = false, desc_key = "biography" },
    { key = "locations", is_term = false, desc_key = "description" },
    { key = "terms", is_term = true, desc_key = "definition" },
}

local function _getFFIUtil()
    if _G.XRAY_DISABLE_GATE_SUBPROCESS then return nil end
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or type(ffiutil) ~= "table" then return nil end
    if type(ffiutil.runInSubProcess) ~= "function"
        or type(ffiutil.isSubProcessDone) ~= "function"
        or type(ffiutil.terminateSubProcess) ~= "function"
        or type(ffiutil.readAllFromFD) ~= "function"
        or type(ffiutil.writeToFD) ~= "function" then
        return nil
    end
    return ffiutil
end

local function _normalizeTerm(t)
    return (t:match("^%s*(.-)%s*$"):gsub("%s+", " "))
end

local function _lower(s)
    return type(s) == "string" and s:lower() or ""
end

local function _hasAlias(entity, name_low)
    if name_low == "" or type(entity.aliases) ~= "table" then return false end
    for _, a in ipairs(entity.aliases) do
        if _lower(a) == name_low then return true end
    end
    return false
end

local function _searchTerms(entity)
    local terms, seen = {}, {}
    local function add(t)
        if #t >= 3 and not seen[t] then
            seen[t] = true
            table.insert(terms, t)
        end
    end
    if type(entity.name) == "string" then add(_normalizeTerm(entity.name)) end
    if type(entity.aliases) == "table" then
        for _, a in ipairs(entity.aliases) do
            if type(a) == "string" then
                local clean = _normalizeTerm(a)
                if clean:find(" ", 1, true) or not STOP_WORDS[clean:lower()] then
                    add(clean)
                end
            end
        end
    end
    return terms
end

local M = {}

function M:_getFirstNarrativePage()
    local doc = self.ui and self.ui.document
    if doc and doc.getToc then
        local ok_toc, raw_toc = pcall(doc.getToc, doc)
        if ok_toc and raw_toc then
            for _, ch in ipairs(utils:flattenTOC(raw_toc) or {}) do
                if ch.page and (not self.isNonNarrativeChapter or not self:isNonNarrativeChapter(ch.title or "")) then
                    return math.max(1, tonumber(ch.page) or 1)
                end
            end
        end
    end
    return 1
end

function M:_buildGateForPage(p)
    local ch_idx = (self.getCurrentChapterIndex and self:getCurrentChapterIndex(p)) or 1
    local ch_start, ch_end = nil, nil
    if self.getChapterPageBounds then
        ch_start, ch_end = self:getChapterPageBounds(ch_idx)
    end
    local pct = 0.0
    if ch_start and ch_end and ch_end > ch_start then
        pct = math.max(0, math.min(1, math.floor(((p - ch_start) / (ch_end - ch_start)) * 10000 + 0.5) / 10000))
    end
    return {
        chapter_index = ch_idx,
        page_hint = p,
        chapter_pct = pct,
        ch_start_page = ch_start or p,
        ch_end_page = ch_end or p,
    }
end

-- Give incoming entities the gate of the existing entity they will be merged into
function M:seedGatesFromExisting(final_book_data, current_story)
    if type(final_book_data) ~= "table" then return end
    local is_anthology = current_story and self.isAnthologyMode and self:isAnthologyMode()

    local function sameStory(existing, incoming)
        if not is_anthology then return true end
        local ex_st = existing.story_id or (self.resolveEntityStory and self:resolveEntityStory(existing))
        return ex_st == (incoming.story_id or current_story.story_id)
    end

    local function findMatch(list, incoming, match_aliases)
        local name = _lower(incoming.name)
        for _, existing in ipairs(list) do
            local ex_name = _lower(existing.name)
            local matched = name ~= "" and ex_name == name
            if not matched and match_aliases then
                matched = _hasAlias(existing, name) or _hasAlias(incoming, ex_name)
            end
            if matched and sameStory(existing, incoming) then return existing end
        end
    end

    for _, grp in ipairs(ENTITY_LISTS) do
        for _, incoming in ipairs(final_book_data[grp.key] or {}) do
            local existing = not incoming.visible_from
                and findMatch(self[grp.key] or {}, incoming, grp.match_aliases)
            -- A prior-book entry holds no position in this book yet
            if existing and existing.source ~= "series_prior"
                and not (self.isUntouchedPriorCopy and self:isUntouchedPriorCopy(existing)) then
                if existing.visible_from then
                    local copy = {}
                    for k, v in pairs(existing.visible_from) do copy[k] = v end
                    incoming.visible_from = copy
                else
                    local first_page
                    for _, h in ipairs(existing.history or {}) do
                        local p = tonumber(h.page)
                        if p and (not first_page or p < first_page) then first_page = p end
                    end
                    if first_page then
                        incoming.visible_from = self:_buildGateForPage(first_page)
                    end
                end
            end
        end
    end
end

function M:populateBatchTemporalGates(final_book_data, current_page, window_start_page)
    if not final_book_data or type(final_book_data) ~= "table" then return end
    local cur_p = tonumber(current_page) or 1
    local win_start = math.max(1, tonumber(window_start_page) or 1)
    win_start = math.min(cur_p, math.max(win_start, self:_getFirstNarrativePage()))

    for _, grp in ipairs(ENTITY_LISTS) do
        for _, e in ipairs(final_book_data[grp.key] or {}) do
            if not e.visible_from then
                local gate = self:_buildGateForPage(win_start)
                gate.provisional = true
                gate.window_start = win_start
                gate.window_end = cur_p
                e.visible_from = gate
            end
            if not grp.is_term and (not e.states or #e.states == 0) then
                local desc_val = e[grp.desc_key] or e.description or ""
                if desc_val ~= "" then
                    local gate = e.visible_from
                    e.states = {
                        {
                            chapter_index = gate.chapter_index,
                            chapter_title = "",
                            page_hint = gate.page_hint,
                            chapter_pct = gate.chapter_pct,
                            ch_start_page = gate.ch_start_page,
                            ch_end_page = gate.ch_end_page,
                            role = e.role,
                            status = e.status or "alive",
                            description = desc_val,
                            evidence = "First appearance",
                        }
                    }
                end
            end
        end
    end
end

function M:_collectProvisionalEntities()
    local targets = {}
    for _, grp in ipairs(ENTITY_LISTS) do
        for _, e in ipairs(self[grp.key] or {}) do
            if e.visible_from and e.visible_from.provisional then
                table.insert(targets, { entity = e, terms = _searchTerms(e) })
            end
        end
    end
    return targets
end

-- Whole-book search: slow on e-ink, so only ever call this from the refinement child.
-- Returns { [target index] = first page }, or nil if any part of the search failed.
function M:_computeGatePages(targets)
    local doc = self.ui and self.ui.document
    if not doc or type(doc.findAllText) ~= "function" or type(doc.getPageFromXPointer) ~= "function" then
        return nil
    end

    local term_to_targets, all_terms, seen = {}, {}, {}
    for i, target in ipairs(targets) do
        for _, raw_term in ipairs(target.terms) do
            local t = utils.foldApostrophes(raw_term)
            local low = t:lower()
            term_to_targets[low] = term_to_targets[low] or {}
            table.insert(term_to_targets[low], i)
            if not seen[t] then
                seen[t] = true
                table.insert(all_terms, t)
            end
        end
    end

    table.sort(all_terms, function(a, b) return #a > #b end)
    local chunks, cur_chunk, cur_len = {}, {}, 0
    local function closeChunk()
        if #cur_chunk > 0 then
            table.insert(chunks, "\\b(?:" .. table.concat(cur_chunk, "|") .. ")\\b")
            cur_chunk, cur_len = {}, 0
        end
    end
    for _, t in ipairs(all_terms) do
        local esc = t:gsub("([%^%$%.%*%+%?%(%)%[%]%{%}|\\])", "\\%1"):gsub("%s+", "\\s+"):gsub("'", "(?:'|\226\128\153)")
        if cur_len + #esc + 1 > 2200 then closeChunk() end
        table.insert(cur_chunk, esc)
        cur_len = cur_len + #esc + 1
    end
    closeChunk()

    local first_narrative_page = self:_getFirstNarrativePage()
    local earliest_in_win, earliest_any = {}, {}
    for _, pat in ipairs(chunks) do
        local ok, hits = pcall(doc.findAllText, doc, pat, false, 0, 50000, true)
        if not ok then return nil end
        for _, h in ipairs(type(hits) == "table" and hits or {}) do
            local raw = h.matched_text or h.text
            local xp = h.start or h.start0
            local matched = raw and xp and term_to_targets[utils.foldApostrophes(_normalizeTerm(raw)):lower()]
            if matched then
                local ok_p, pg = pcall(doc.getPageFromXPointer, doc, xp)
                pg = ok_p and tonumber(pg) or nil
                if pg and pg >= first_narrative_page then
                    for _, i in ipairs(matched) do
                        local gate = targets[i].entity.visible_from
                        if pg <= gate.window_end then
                            if not earliest_any[i] or pg < earliest_any[i] then
                                earliest_any[i] = pg
                            end
                            if pg >= gate.window_start and (not earliest_in_win[i] or pg < earliest_in_win[i]) then
                                earliest_in_win[i] = pg
                            end
                        end
                    end
                end
            end
        end
    end

    local pages = {}
    for i, target in ipairs(targets) do
        pages[i] = earliest_in_win[i] or earliest_any[i] or target.entity.visible_from.window_start
    end
    return pages
end

function M:applyGateRefinement(targets, pages)
    local changed = 0
    for i, target in ipairs(targets or {}) do
        local e = target.entity
        local old = e.visible_from
        local page = pages and pages[i]
        if page and old and old.provisional then
            local gate = self:_buildGateForPage(page)
            e.visible_from = gate
            local first = e.states and e.states[1]
            if first and first.page_hint == old.page_hint
                and (first.evidence == "First appearance" or first.evidence == "Initial appearance") then
                for k, v in pairs(gate) do first[k] = v end
            end
            changed = changed + 1
        end
    end
    if changed > 0 then
        self._entity_box_cache_sig = nil
        if self.saveCurrentBookCache then self:saveCurrentBookCache(self.book_data) end
        local view = self.ui and self.ui.view
        if view and view.dialog then UIManager:setDirty(view.dialog, "ui") end
    end
    return changed
end

local function _releaseRefineSlot(self)
    local done = self._gate_refine_slot_done
    self._gate_refine_slot_done = nil
    if done then pcall(done) end
end

function M:_isGateRefinementBlocked()
    local ai_pid = self.ai_helper and self.ai_helper._async_child_pid
    return (ai_pid and ai_pid > 0) or self.is_sequential_scan_active
        or self._entity_scan_in_progress or self._entity_scan_pid
        or self._unit_scan_in_progress or self._unit_scan_pid
        or self._mention_scan_pid
end

function M:scheduleGateRefinement(retries)
    retries = retries or 0
    if self.destroyed or self._gate_refine_pid or not _getFFIUtil() then return end
    if self._gate_refine_retry_fn then
        UIManager:unschedule(self._gate_refine_retry_fn)
    end
    if #self:_collectProvisionalEntities() == 0 then return end

    local doc = self.ui and self.ui.document
    local function start()
        self._gate_refine_retry_fn = nil
        if self.destroyed or not self.ui or self.ui.document ~= doc then return end
        -- One heavy child at a time on 256MB devices
        if self:_isGateRefinementBlocked() then
            if retries < REFINE_MAX_RETRIES then self:scheduleGateRefinement(retries + 1) end
            return
        end
        if utils:isLowMemory() then
            self:log("XRayPlugin: Gate refinement skipped (low memory)")
            return
        end
        conductor.runSlot(self, {
            task = "gate_refine",
            priority = "idle_bg",
            subprocess = true,
            document = doc,
            dedupe_key = "xray_gate_refine",
            run = function(done)
                self._gate_refine_slot_done = done
                self:_startGateRefinementChild()
            end,
            cancel = function()
                self:_cancelGateRefinement("conductor cancelled")
            end,
        })
    end
    self._gate_refine_retry_fn = start
    UIManager:scheduleIn(retries == 0 and REFINE_DELAY or REFINE_RETRY_DELAY, start)
end

function M:_startGateRefinementChild()
    local ffiutil = _getFFIUtil()
    local targets = self:_collectProvisionalEntities()
    if not ffiutil or #targets == 0 then
        _releaseRefineSlot(self)
        return
    end

    local doc = self.ui.document
    local plugin = self
    local pid, read_fd = ffiutil.runInSubProcess(function(_child_pid, write_fd)
        pcall(function()
            if doc.setCallback then doc:setCallback() end
        end)
        -- One short line per entity, so the pipe never fills before the parent reads it
        local lines = {}
        local ok, pages = pcall(plugin._computeGatePages, plugin, targets)
        if ok and pages then
            for i, page in pairs(pages) do
                table.insert(lines, string.format("%d:%d", i, page))
            end
        end
        if write_fd then
            ffiutil.writeToFD(write_fd, table.concat(lines, "\n") .. "\n", true)
        end
    end, true)

    if not pid then
        self:log("XRayPlugin: Gate refinement fork failed: " .. tostring(read_fd))
        _releaseRefineSlot(self)
        return
    end

    self._gate_refine_pid = pid
    self._gate_refine_read_fd = read_fd
    local started_at = os.time()
    local output = ""
    self:log(string.format("XRayPlugin: Refining %d first-appearance gate(s) in background", #targets))

    local function poll()
        self._gate_refine_poll_fn = nil
        if self.destroyed or not self.ui or self.ui.document ~= doc then
            self:_cancelGateRefinement("document closed")
            return
        end
        if os.time() - started_at > REFINE_TIMEOUT then
            self:_cancelGateRefinement("timeout")
            return
        end
        if read_fd and ffiutil.getNonBlockingReadSize and ffiutil.readFromFD then
            local size = ffiutil.getNonBlockingReadSize(read_fd)
            if size and size > 0 then
                output = output .. (ffiutil.readFromFD(read_fd, size) or "")
            end
        end
        local ok_done, done = pcall(ffiutil.isSubProcessDone, pid)
        if ok_done and not done then
            self._gate_refine_poll_fn = poll
            UIManager:scheduleIn(REFINE_POLL_INTERVAL, poll)
            return
        end

        local ok_read, rest = pcall(ffiutil.readAllFromFD, read_fd)
        if ok_read and type(rest) == "string" then output = output .. rest end
        self._gate_refine_pid, self._gate_refine_read_fd = nil, nil

        local pages = {}
        for i, page in output:gmatch("(%d+):(%d+)\n") do
            pages[tonumber(i)] = tonumber(page)
        end
        local changed = self:applyGateRefinement(targets, pages)
        self:log(string.format("XRayPlugin: Gate refinement finished, %d updated in %ds", changed, os.time() - started_at))
        _releaseRefineSlot(self)
        -- Pick up entities fetched while this child was running (never retries a failed search)
        if changed > 0 then
            self:scheduleGateRefinement()
            -- Entity lists changed: refresh the entity cache in the background so
            -- the next startup does not invalidate it and run a full re-scan.
            if self.scanBookForEntities then
                self:log(string.format("XRayPlugin: Scheduling background entity cache refresh after %d gate update(s)", changed))
                self:scanBookForEntities(false)
            end
        end
    end

    self._gate_refine_poll_fn = poll
    UIManager:scheduleIn(REFINE_POLL_INTERVAL, poll)
end

function M:_cancelGateRefinement(reason)
    if self._gate_refine_retry_fn then
        UIManager:unschedule(self._gate_refine_retry_fn)
        self._gate_refine_retry_fn = nil
    end
    if self._gate_refine_poll_fn then
        UIManager:unschedule(self._gate_refine_poll_fn)
        self._gate_refine_poll_fn = nil
    end
    local pid, fd = self._gate_refine_pid, self._gate_refine_read_fd
    self._gate_refine_pid, self._gate_refine_read_fd = nil, nil
    _releaseRefineSlot(self)
    if not pid then return end

    local ffiutil = _getFFIUtil()
    if ffiutil then
        pcall(ffiutil.terminateSubProcess, pid)
        local function reap()
            local ok, done = pcall(ffiutil.isSubProcessDone, pid)
            if not ok or done then
                if fd then pcall(ffiutil.readAllFromFD, fd) end
            else
                UIManager:scheduleIn(5, reap)
            end
        end
        UIManager:scheduleIn(1, reap)
    end
    self:log("XRayPlugin: Gate refinement cancelled: " .. tostring(reason))
end

return M
