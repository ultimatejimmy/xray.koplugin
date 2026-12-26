-- Rebuilds one entry's later history after the user corrects it.
--
-- entity.pending_rebuild = { chapter_index, page_hint }  saved with the cache until the rebuild succeeds
-- Records it writes carry rebuilt = true, so undo can remove them again.

local UIManager = require("ui/uimanager")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local CATEGORIES = { "characters", "historical_figures", "locations", "terms" }
local KINDS = {
    characters = "character", historical_figures = "historical figure",
    locations = "location", terms = "term",
}
local WINDOW_PAGES = 20      -- longest run of pages read as one section
local SECTION_CHARS = 8000
local BATCH_CHARS = 24000    -- kept small for 256MB devices
local REQUEST_TIMEOUT = 300
local BUSY_RETRY = 30

local function descriptionKey(item)
    return (item.biography and "biography") or (item.definition and "definition") or "description"
end

-- Called after a change that makes the entry's later AI history suspect
function M:onEntryContentEdited(item)
    local position = self:getCurrentPosition()
    local previous = item.pending_rebuild
    if previous and not self:isPositionAfter(previous, position) then
        position = previous
    end
    -- Always a new table, so a rebuild already running knows its input is out of date
    item.pending_rebuild = { chapter_index = position.chapter_index, page_hint = position.page_hint }
    self:cancelEntityRebuild()
    if self.saveCurrentBookCache then self:saveCurrentBookCache(self.book_data) end
end

local function findPending(self)
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(self[category] or {}) do
            if item.pending_rebuild then return item, category end
        end
    end
    return nil
end

local function chapterList(self)
    local doc = self.ui and self.ui.document
    local toc = doc and doc.getToc and utils:flattenTOC(doc:getToc()) or {}
    local pages = {}
    for _, entry in ipairs(toc) do
        if tonumber(entry.page) then table.insert(pages, { page = tonumber(entry.page), title = entry.title }) end
    end
    return pages
end

local function pageCount(self)
    local doc = self.ui and self.ui.document
    return (doc and doc.getPageCount and doc:getPageCount()) or 1
end

-- The last page X-Ray has already generated data for. Nothing beyond it is read.
function M:getGeneratedBound(item)
    local bound = tonumber(self.book_data and self.book_data.last_fetch_page) or 0
    local function consider(page)
        page = tonumber(page)
        if page and page > bound then bound = page end
    end

    local chapters = chapterList(self)
    for i, chapter in ipairs(chapters) do
        local id = tostring(chapter.title or ("Chapter " .. i)) .. "_" .. tostring(chapter.page)
        if self.chapters_fetched and self.chapters_fetched[id] then
            consider(chapters[i + 1] and (chapters[i + 1].page - 1) or pageCount(self))
        end
    end
    for _, source in ipairs({ item, item.ai_hidden or {} }) do
        for _, s in ipairs(source.states or {}) do consider(s.page_hint) end
        for _, h in ipairs(source.history or {}) do consider(h.page) end
    end

    if self.isAnthologyMode and self:isAnthologyMode() and self.getCurrentStory then
        local story = self:getCurrentStory(item.pending_rebuild and item.pending_rebuild.page_hint)
        if story and story.end_page then bound = math.min(bound, story.end_page) end
    end
    return math.min(bound, pageCount(self))
end

-- Page runs after `from_page` up to `bound`, split by chapter
function M:getRebuildSections(from_page, bound)
    local chapters = chapterList(self)
    if #chapters == 0 then chapters = { { page = 1, title = "" } } end
    local sections = {}
    for i, chapter in ipairs(chapters) do
        local last = chapters[i + 1] and (chapters[i + 1].page - 1) or pageCount(self)
        local start = math.max(chapter.page, from_page + 1)
        local stop = math.min(last, bound)
        while start <= stop do
            table.insert(sections, {
                chapter_index = i,
                chapter_title = chapter.title or "",
                start_page = start,
                end_page = math.min(stop, start + WINDOW_PAGES - 1),
                ch_start_page = chapter.page,
                ch_end_page = last,
            })
            start = start + WINDOW_PAGES
        end
    end
    return sections
end

local function mentionsEntry(item, text)
    local low = text:lower()
    local names = { item.name }
    for _, a in ipairs(item.aliases or {}) do table.insert(names, a) end
    for _, name in ipairs(names) do
        if type(name) == "string" and name ~= "" then
            if low:find(name:lower(), 1, true) then return true end
            -- A first name or surname is often all a chapter uses
            for word in name:lower():gmatch("%S+") do
                if #word > 3 and low:find(word, 1, true) then return true end
            end
        end
    end
    return false
end

-- The text of `field` as it stood at `page`: the latest of the reader's edits and the history
local function textAsOf(self, item, field, page)
    local best, best_page = nil, -1
    local function consider(value, at, wins_ties)
        at = tonumber(at) or 0
        if value and value ~= "" and at <= page and (at > best_page or (wins_ties and at == best_page)) then
            best, best_page = value, at
        end
    end
    for _, s in ipairs(item.states or {}) do
        if not s.stale then consider(s[field], s.page_hint) end
    end
    if field == "description" then
        local key = descriptionKey(item)
        for _, h in ipairs(item.history or {}) do
            if not h.stale then consider(h[key] or h.description, h.page) end
        end
    end
    for _, e in ipairs(item.user_edits or {}) do consider(e.fields[field], e.page_hint, true) end
    if best then return best end
    if field == "description" then return item[descriptionKey(item)] or "" end
    return item[field] or ""
end

function M:buildRebuildPrompt(item, category, sections, current)
    local helper = self.ai_helper
    if not helper.prompts and helper.loadLanguage then helper:loadLanguage() end
    local template = helper.prompts and helper.prompts.entity_rebuild
    if not template then
        local english = require(plugin_path .. "prompts/en")
        template = english and english.entity_rebuild
    end
    if not template then return nil end

    local first, last = sections[1].start_page, sections[#sections].end_page
    local known = {}
    for _, field in ipairs({ "description", "role", "status", "gender", "occupation" }) do
        local value = current[field] or textAsOf(self, item, field, first)
        if value ~= "" then table.insert(known, field .. ": " .. value) end
    end

    local corrections = {}
    for _, e in ipairs(item.user_edits or {}) do
        if (e.page_hint or 0) <= last then
            for field, value in pairs(e.fields) do
                table.insert(corrections, string.format("- From page %d, %s is: %s", e.page_hint or 1, field, value))
            end
        end
    end
    for _, alias in ipairs(item.rejected_aliases or {}) do
        table.insert(corrections, "- This entry is NOT known as \"" .. alias .. "\". That name belongs to someone or something else.")
    end

    local aliases = table.concat(item.aliases or {}, ", ")
    local blocks = {}
    for i, section in ipairs(sections) do
        table.insert(blocks, string.format("[SECTION %d | %s | pages %d-%d]\n%s",
            i, section.chapter_title, section.start_page, section.end_page, section.text))
    end

    local props = self.ui.document.getProps and self.ui.document:getProps() or {}
    local ok, prompt = pcall(string.format, template,
        props.title or "Unknown",
        KINDS[category] or "entry",
        item.name .. (aliases ~= "" and (" (also known as: " .. aliases .. ")") or ""),
        table.concat(known, "\n"),
        #corrections > 0 and table.concat(corrections, "\n") or "- None",
        table.concat(blocks, "\n\n"))
    if not ok then return nil end
    if helper.getTargetLanguageMandate then prompt = prompt .. "\n\n" .. helper:getTargetLanguageMandate() end
    if helper.sanitize_utf8 then prompt = helper:sanitize_utf8(prompt) end
    return prompt
end

-- Turn the reply for one batch into history records, carrying the latest values forward
local function readUpdates(data, sections, current, records)
    local updates = type(data) == "table" and data.updates
    if type(updates) ~= "table" then return false end
    for _, update in ipairs(updates) do
        local section = type(update) == "table" and sections[tonumber(update.section) or 0]
        if section and type(update.description) == "string" and update.description ~= "" then
            local page = tonumber(update.page) or section.end_page
            page = math.max(section.start_page, math.min(section.end_page, page))
            local span = section.ch_end_page - section.ch_start_page
            local record = {
                chapter_index = section.chapter_index,
                chapter_title = section.chapter_title,
                page_hint = page,
                chapter_pct = span > 0 and (page - section.ch_start_page) / span or 0,
                ch_start_page = section.ch_start_page,
                ch_end_page = section.ch_end_page,
                evidence = type(update.evidence) == "string" and update.evidence or "",
                rebuilt = true,
            }
            for _, field in ipairs({ "description", "role", "status" }) do
                if type(update[field]) == "string" and update[field] ~= "" then
                    record[field] = update[field]
                    current[field] = update[field]
                end
            end
            table.insert(records, record)
        end
    end
    return true
end

-- Swap the old history after the edit for the rebuilt records. The old records are kept
-- hidden so that "Reset to AI version" can bring them back.
function M:applyRebuild(item, category, position, records)
    local has_states = item.states and #item.states > 0
    local has_history = item.history and #item.history > 0
    for _, key in ipairs({ "states", "history" }) do
        local kept = {}
        for i, record in ipairs(item[key] or {}) do
            local at = key == "history" and { page = record.page } or record
            if i > 1 and self:isPositionAfter(at, position) then
                if not record.rebuilt then
                    item.ai_hidden = item.ai_hidden or {}
                    item.ai_hidden[key] = item.ai_hidden[key] or {}
                    table.insert(item.ai_hidden[key], record)
                end
            else
                table.insert(kept, record)
            end
        end
        if item[key] then item[key] = kept end
    end
    if #records == 0 then return end

    local desc_key = descriptionKey(item)
    if has_states or not has_history then
        item.states = item.states or {}
        if #item.states == 0 and item[desc_key] then
            -- Without a baseline, earlier pages would show nothing
            table.insert(item.states, { chapter_index = 1, page_hint = 1, description = item[desc_key] })
        end
        for _, record in ipairs(records) do table.insert(item.states, record) end
        table.sort(item.states, function(a, b) return self:isPositionAfter(b, a) end)
    else
        for _, record in ipairs(records) do
            local entry = { page = record.page_hint, chapter = record.chapter_title, rebuilt = true,
                role = record.role, status = record.status }
            entry[desc_key] = record.description
            table.insert(item.history, entry)
        end
        table.sort(item.history, function(a, b) return (a.page or 0) < (b.page or 0) end)
    end
end

function M:cancelEntityRebuild()
    if self._rebuild_timer then
        UIManager:unschedule(self._rebuild_timer)
        self._rebuild_timer = nil
    end
    local job = self._rebuild_job
    self._rebuild_job = nil
    if job then
        job.cancelled = true
        if job.pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
            self.ai_helper:cancelAsyncChild(job.pid)
        end
        if job.result_file then os.remove(job.result_file) end
    end
end

local function later(self, delay, fn)
    self._rebuild_timer = UIManager:scheduleIn(delay, fn) or fn
end

local function stillListed(self, job)
    if job.item.pending_rebuild ~= job.position then return false end
    for _, item in ipairs(self[job.category] or {}) do
        if item == job.item then return true end
    end
    return false
end

local function finish(self, job)
    self._rebuild_job = nil
    if not stillListed(self, job) then return end
    self:applyRebuild(job.item, job.category, job.position, job.records)
    job.item.pending_rebuild = nil
    self:afterEntriesChanged(job.category, true)
    local Notification = require("ui/widget/notification")
    local name = (self.getDisplayName and self:getDisplayName(job.item)) or job.item.name
    UIManager:show(Notification:new{
        text = self.loc:t("rebuild_done", name) or "Updated the later history of %s.",
    })
    later(self, 1, function() self:runPendingRebuilds() end)
end

-- Read the next sections that mention the entry, up to one request's worth
local function nextBatch(self, job)
    local batch, size = {}, 0
    while job.next_section <= #job.sections and size < BATCH_CHARS do
        local section = job.sections[job.next_section]
        job.next_section = job.next_section + 1
        local text = self.chapter_analyzer:getTextFromPageRange(self.ui, section.start_page, section.end_page, SECTION_CHARS)
        if text and text ~= "" and mentionsEntry(job.item, text) then
            section.text = text
            table.insert(batch, section)
            size = size + #text
        end
    end
    return batch
end

local function step(self, job)
    if job.cancelled or self.destroyed or not self.ui or not self.ui.document then return end
    local batch = nextBatch(self, job)
    if #batch == 0 then return finish(self, job) end

    local prompt = self:buildRebuildPrompt(job.item, job.category, batch, job.current)
    for _, section in ipairs(batch) do section.text = nil end
    local request = prompt and self.ai_helper:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not request then
        self._rebuild_job = nil
        return
    end

    local DataStorage = require("datastorage")
    job.result_file = DataStorage:getSettingsDir() .. "/xray/rebuild_" .. tostring(os.time()) .. "_" .. job.next_section .. ".json"
    job.pid = self.ai_helper:makeRequestAsync(request, job.result_file)
    if not job.pid then
        -- Usually busy with another request: start this entry again later
        self._rebuild_job = nil
        later(self, BUSY_RETRY, function() self:runPendingRebuilds() end)
        return
    end

    local started = os.time()
    local function poll()
        if job.cancelled or self.destroyed then return end
        local data, code, message = self.ai_helper:checkAsyncResult(job.result_file, job.pid)
        if data == nil then
            if os.difftime(os.time(), started) < REQUEST_TIMEOUT then return later(self, 2, poll) end
            self:log("XRayPlugin: entry rebuild timed out")
            return self:cancelEntityRebuild()
        end
        job.pid, job.result_file = nil, nil
        if data == false or not readUpdates(data, batch, job.current, job.records) then
            -- The entry stays pending and is tried again the next time
            self:log("XRayPlugin: entry rebuild failed: " .. tostring(message or code))
            self._rebuild_job = nil
            return
        end
        later(self, 1, function() step(self, job) end)
    end
    later(self, 2, poll)
end

-- Rebuild entries waiting for it, one at a time, when nothing else is using the AI
function M:runPendingRebuilds()
    if self.destroyed or self._rebuild_job or not self.ui or not self.ui.document then return end
    local item, category = findPending(self)
    if not item then return end
    local helper = self.ai_helper
    if not helper or (helper.hasApiKey and not helper:hasApiKey()) then return end
    if not self.chapter_analyzer or not utils:isSilentNetworkAvailable() then return end
    if self.is_sequential_scan_active or self._active_ai_cancel or helper._async_child_pid then
        later(self, BUSY_RETRY, function() self:runPendingRebuilds() end)
        return
    end

    local position = item.pending_rebuild
    local sections = self:getRebuildSections(position.page_hint or 1, self:getGeneratedBound(item))
    if #sections == 0 then
        -- Nothing generated beyond the edit: future scans start from it anyway
        item.pending_rebuild = nil
        if self.saveCurrentBookCache then self:saveCurrentBookCache(self.book_data) end
        return self:runPendingRebuilds()
    end

    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end
    local job = {
        item = item, category = category, position = position,
        sections = sections, next_section = 1, records = {}, current = {},
    }
    self._rebuild_job = job
    step(self, job)
end

return M
