--[[
    xray_series_scan.lua
    Background multi-book series scan. Opens other EPUBs through a second
    DocumentRegistry instance so the reader can stay in the current book.
    Results go to each book's sidecar cache and the series character graph.
]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local logger = require("logger")
local DataStorage = require("datastorage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local SeriesManager = require(plugin_path .. "xray_seriesmanager")
local SeriesGraph = require(plugin_path .. "xray_series_graph")
local Gedcom = require(plugin_path .. "xray_gedcom")
local RichFields = require(plugin_path .. "xray_rich_fields")
local utils = require(plugin_path .. "xray_utils")
local Evidence = require(plugin_path .. "xray_evidence")
local Horizon = require(plugin_path .. "xray_horizon")

local M = {}

local POLL_INTERVAL = 2
local REQUEST_TIMEOUT = 300
local PACING_SECONDS = 3
local MIN_CHAPTER_CHARS = 100
local MAX_CHAPTER_CHARS = 50000
-- KOReader Notification defaults to 2s, which is too short to read scan progress.
local CHAPTER_TOAST_TIMEOUT = 8
local SCAN_MESSAGE_TIMEOUT = 8

M.CHAPTER_TOAST_TIMEOUT = CHAPTER_TOAST_TIMEOUT
M.SCAN_MESSAGE_TIMEOUT = SCAN_MESSAGE_TIMEOUT

local function t(self, key, fallback)
    if self.loc and self.loc.t then
        local val = self.loc:t(key)
        if val and val ~= "" and val ~= key then return val end
    end
    return fallback
end

local function notify(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or SCAN_MESSAGE_TIMEOUT })
end

local function discreet(text, timeout)
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification then
        UIManager:show(Notification:new{ text = text, timeout = timeout or CHAPTER_TOAST_TIMEOUT })
    else
        notify(text, timeout or CHAPTER_TOAST_TIMEOUT)
    end
end

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function norm_title(s)
    s = trim(s):lower()
    s = s:gsub("’", "'"):gsub("%s+", " ")
    return s
end

local ROMAN = {
    i = 1, ii = 2, iii = 3, iv = 4, v = 5, vi = 6, vii = 7, viii = 8, ix = 9, x = 10,
    xi = 11, xii = 12, xiii = 13, xiv = 14, xv = 15, xvi = 16, xvii = 17, xviii = 18,
    xix = 19, xx = 20, xxi = 21, xxii = 22, xxiii = 23, xxiv = 24, xxv = 25,
}

local function roman_prefix(title)
    local token = trim(title):match("^([IVXLCDMivxlcdm]+)%f[%A]")
    if not token then return nil end
    return ROMAN[token:lower()]
end

local function is_part_header(title)
    local lower = norm_title(title)
    return lower:find("partie", 1, true) ~= nil
        or lower:match("^part%s+") ~= nil
        or lower:match("^book%s+") ~= nil
end

local function is_back_matter(title)
    local lower = norm_title(title)
    if lower:find("répertoire", 1, true) or lower:find("repertoire", 1, true) then return true end
    if lower:find("académie", 1, true) or lower:find("academie", 1, true) then return true end
    if lower:find("biograph", 1, true) then return true end
    return false
end

local function chapter_id(chapter)
    return tostring(chapter.title or ("Chapter " .. tostring(chapter.toc_index or 1)))
        .. "_" .. tostring(chapter.page or chapter.toc_index or 0)
end

local function is_foreign_timeline_chapter(title, ev)
    if type(title) ~= "string" then return true end
    if title:find("^%[Book ") or title:find("^%[Livre ") then return true end
    if ev and ev.source == "series_prior" then return true end
    return false
end

-- Reader last_fetch_page uses the open book's pagination. A background CRE
-- TOC often reports a much smaller page scale, which would otherwise make
-- every later-book chapter look already fetched.
local function timeline_page_for_chapter(cache, title)
    if type(cache) ~= "table" or type(title) ~= "string" then return nil end
    local want = norm_title(title)
    local found
    for _, ev in ipairs(cache.timeline or {}) do
        local ev_title = ev and ev.chapter
        local page = ev and tonumber(ev.page)
        if type(ev_title) == "string" and page and page > 0
            and not is_foreign_timeline_chapter(ev_title, ev)
            and norm_title(ev_title) == want then
            if not found or page < found then found = page end
        end
    end
    return found
end

local function cache_has_timeline_after(cache, last_page)
    last_page = tonumber(last_page)
    if not last_page then return false end
    for _, ev in ipairs((cache and cache.timeline) or {}) do
        local title = ev and ev.chapter
        local page = ev and tonumber(ev.page)
        if page and page > last_page and not is_foreign_timeline_chapter(title, ev) then
            return true
        end
    end
    return false
end

local function same_book_path(a, b)
    if not a or not b then return false end
    if a == b then return true end
    local function canon(path)
        path = tostring(path):gsub("\\", "/")
        path = path:gsub("^/sdcard/", "/storage/emulated/0/")
        return path
    end
    return canon(a) == canon(b)
end

function M:getSeriesScanJobPath(slug)
    if not slug or slug == "" then return nil end
    return DataStorage:getSettingsDir() .. "/xray/series/" .. slug .. ".scan.lua"
end

function M:loadSeriesScanJob(slug)
    local path = self:getSeriesScanJobPath(slug)
    if not path then return nil end
    local data = utils.loadLuaTableFile and utils.loadLuaTableFile(path) or nil
    if type(data) == "table" then return data end
    return nil
end

local function slim_job(job)
    local books = {}
    for i, book in ipairs(job.books or {}) do
        books[i] = {
            index = book.index,
            title = book.title,
            path = book.path,
            start_index = book.start_index,
            end_index = book.end_index,
        }
    end
    return {
        slug = job.slug,
        series_name = job.series_name,
        books = books,
        book_i = job.book_i,
        chapter_i = job.chapter_i,
        chapter_total = job.chapter_total,
        processed = job.processed,
        skipped = job.skipped,
        paused = job.paused,
        running = job.running,
        pause_reason = job.pause_reason,
        enrich = job.enrich ~= false,
        force = job.force == true or nil,
        then_analyze = job.then_analyze == true,
        updated_at = os.time(),
    }
end

function M:saveSeriesScanJob(job)
    if type(job) ~= "table" or not job.slug then return false end
    local path = self:getSeriesScanJobPath(job.slug)
    if not path then return false end
    if SeriesManager.ensureDirectory then
        SeriesManager:ensureDirectory(path)
    end
    if (not job.books or #job.books == 0) then
        local existing = self:loadSeriesScanJob(job.slug)
        if existing and existing.books and #existing.books > 0 then
            job.books = existing.books
            job.book_i = job.book_i or existing.book_i
            job.chapter_i = job.chapter_i or existing.chapter_i
        end
    end
    job = slim_job(job)
    local chunks = { "-- X-Ray series scan job\nreturn " }
    local function serialize(obj, indent, seen)
        seen = seen or {}
        local kind = type(obj)
        if kind == "table" then
            if seen[obj] then
                table.insert(chunks, "{}")
                return
            end
            seen[obj] = true
            table.insert(chunks, "{\n")
            local child = indent .. "  "
            for k, v in pairs(obj) do
                if type(v) ~= "function" and type(v) ~= "userdata" then
                    table.insert(chunks, child)
                    if type(k) == "number" then
                        table.insert(chunks, "[" .. tostring(k) .. "]")
                    elseif type(k) == "string" and utils.isSafeLuaKey(k) then
                        table.insert(chunks, k)
                    else
                        table.insert(chunks, "[" .. string.format("%q", tostring(k)) .. "]")
                    end
                    table.insert(chunks, " = ")
                    serialize(v, child, seen)
                    table.insert(chunks, ",\n")
                end
            end
            table.insert(chunks, indent .. "}")
        elseif kind == "string" then
            table.insert(chunks, string.format("%q", obj))
        elseif kind == "number" or kind == "boolean" then
            table.insert(chunks, tostring(obj))
        else
            table.insert(chunks, "nil")
        end
    end
    serialize(job, "")
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    f:write(table.concat(chunks))
    f:write("\n")
    f:close()
    os.remove(path)
    local ok = os.rename(tmp, path)
    return ok and true or false
end

function M:clearSeriesScanJob(slug)
    local path = self:getSeriesScanJobPath(slug)
    if path then pcall(os.remove, path) end
end

function M:isSeriesScanActive()
    local job = self._series_scan_job
    return job ~= nil and job.running == true and job.paused ~= true
end

function M:getSeriesScanProgressText()
    local job = self._series_scan_job or (self._series_scan_slug and self:loadSeriesScanJob(self._series_scan_slug))
    if not job then
        return t(self, "series_scan_menu", "Scan the other books of the series")
    end
    if job.paused then
        return t(self, "series_scan_paused_menu", "Series scan paused")
    end
    local book = job.books and job.books[job.book_i or 1]
    local ch = job.chapter_i or 0
    local total = job.chapter_total or 0
    local idx = book and book.index or "?"
    local fmt = t(self, "series_scan_progress", "X-Ray - Series scan: tome %s, chapter %s/%s")
    return fmt:format(tostring(idx), tostring(ch), tostring(total))
end

function M:gedcomCoverageForBook(graph, book_index)
    book_index = tonumber(book_index)
    if type(graph) ~= "table" or not book_index then return nil end
    -- The mark of an imported tree stands for chapters nobody read on this device. Once this book is
    -- analysed here, its own record says what is done: the mark would hide chapters whose data was lost.
    for _, narrative in pairs(graph.chapter_narratives or {}) do
        if tonumber(narrative.book_index) == book_index then return nil end
    end
    local cov = graph.gedcom_coverage
    if type(cov) == "table" and tonumber(cov.book_index) == book_index then
        return tonumber(cov.through_chapter)
    end
    if book_index == 1 and type(graph.imported_gedcom) == "string" then
        return Gedcom.chapterFromPath(graph.imported_gedcom)
    end
    return nil
end

function M:buildSeriesScanChapters(toc, is_non_narrative)
    local chapters = {}
    local numbered = 0
    local narrative = Horizon.buildNarrativeChapterMap(toc, is_non_narrative)
    for i, entry in ipairs(toc or {}) do
        local title = entry.title or ""
        local skip = false
        if is_non_narrative and is_non_narrative(title) then skip = true end
        if is_part_header(title) or is_back_matter(title) then skip = true end
        if not skip then
            local roman = roman_prefix(title)
            if roman then numbered = numbered + 1 end
            local narrative_chapter = narrative.by_toc[entry.toc_index or i]
            table.insert(chapters, {
                title = title,
                page = entry.page,
                xpointer = entry.xpointer,
                toc_index = entry.toc_index or i,
                depth = entry.depth,
                numbered_index = roman and numbered or (narrative_chapter == 0 and 0 or nil),
                narrative_chapter = narrative_chapter,
                scan_index = #chapters + 1,
            })
        end
    end
    for i, ch in ipairs(chapters) do
        ch.scan_index = i
        local nxt = chapters[i + 1]
        if nxt and nxt.page and ch.page then
            ch.end_page = math.max(ch.page, nxt.page - 1)
        end
    end
    return chapters
end

function M:fillSeriesScanChapterPages(chapters, cache)
    local pages = {}
    for _, ev in ipairs((cache and cache.timeline) or {}) do
        local title = ev and ev.chapter
        local page = ev and tonumber(ev.page)
        if type(title) == "string" and page and page > 0 and not is_foreign_timeline_chapter(title, ev) then
            local key = norm_title(title)
            if not pages[key] or page < pages[key] then
                pages[key] = page
            end
        end
    end
    for _, ch in ipairs(chapters or {}) do
        local timeline_page = pages[norm_title(ch.title or "")]
        if timeline_page then
            -- Prefer this book's cached reader pages over background TOC pages.
            ch.page = timeline_page
        else
            local page = tonumber(ch.page)
            if not page or page <= 0 then
                ch.page = timeline_page
            end
        end
    end
    for i, ch in ipairs(chapters or {}) do
        local nxt = chapters[i + 1]
        if nxt and nxt.page and ch.page then
            ch.end_page = math.max(ch.page, nxt.page - 1)
        end
    end
    return chapters
end

function M:isSeriesScanChapterEnriched(chapter, cache)
    return not RichFields.chapterNeedsEnrichment(chapter, cache)
end

-- Return true if the series graph already stores any family or association
-- relation whose visible_from gate points at book_index:chapter_index. This
-- lets the scan skip chapters that were already extracted into the graph
-- (from a previous AI run or a cache rebuild from graph), so they are not
-- re-prompted to AI unless the user explicitly requests a rescan.
local function graphHasRelationsForChapter(graph, book_index, chapter_index)
    if not graph or not book_index or not chapter_index then return false end
    local bi = tonumber(book_index)
    local ci = tonumber(chapter_index)
    if not bi or not ci then return false end
    for _, fam in pairs(graph.families or {}) do
        local gate = fam.visible_from
        if gate and tonumber(gate.book_index) == bi and tonumber(gate.chapter_index) == ci then
            return true
        end
        for _, child in ipairs(fam.children or {}) do
            local cgate = type(child) == "table" and child.visible_from or fam.visible_from
            if cgate and tonumber(cgate.book_index) == bi and tonumber(cgate.chapter_index) == ci then
                return true
            end
        end
    end
    for _, asso in ipairs(graph.associations or {}) do
        local gate = asso.visible_from
        if gate and tonumber(gate.book_index) == bi and tonumber(gate.chapter_index) == ci then
            return true
        end
    end
    return false
end

function M:isSeriesScanChapterComplete(chapter, cache, opts)
    if not chapter or type(cache) ~= "table" then return false end
    opts = opts or {}
    if opts.force then return false end
    -- Enrich mode re-reads chapters fetched by older code so relations and
    -- website fields can be merged without wiping the existing cache.
    if opts.enrich then
        return self:isSeriesScanChapterEnriched(chapter, cache)
    end
    -- If the graph already has relations for this book:chapter, the chapter
    -- has already been extracted. Skip AI unless the user forces a rescan.
    if opts.book_index then
        local ci = tonumber(chapter and (
            chapter.chapter_index
            or chapter.numbered_index
            or chapter.scan_index
            or chapter.toc_index
        ))
        if ci then
            local graph = opts.graph
            if not graph then
                local ok_graph, g = pcall(function()
                    local store = self.getSeriesGraphStore and self:getSeriesGraphStore()
                    local gctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
                    if store and gctx.slug then
                        return store:load(gctx.slug)
                    end
                end)
                if ok_graph then graph = g end
            end
            if graph and graphHasRelationsForChapter(graph, opts.book_index, ci) then
                return true
            end
        end
    end
    local title = chapter.title or ""
    local cid = chapter_id(chapter)
    local fetched = cache.chapters_fetched
    if type(fetched) == "table" then
        if fetched[cid] then return true end
        for key, val in pairs(fetched) do
            if val and type(key) == "string" then
                local key_title = key:match("^(.-)_%-?%d+$") or key
                if norm_title(key_title) == norm_title(title) then
                    return true
                end
            end
        end
    end

    -- After a GEDCOM import, later chapters stay pending unless this scan
    -- already marked them fetched. A full-book last_fetch_page must not skip them.
    local coverage = tonumber(opts.gedcom_coverage)
    if coverage and chapter.numbered_index then
        return chapter.numbered_index <= coverage
    end

    local last_page = tonumber(cache.last_fetch_page)
    local timeline_page = timeline_page_for_chapter(cache, title)
    if timeline_page then
        return last_page ~= nil and timeline_page <= last_page
    end
    -- If this cache still has later reader pages, TOC pagination is untrusted.
    if cache_has_timeline_after(cache, last_page) then
        return false
    end
    local ch_page = tonumber(chapter.page)
    if last_page and ch_page and ch_page > 0 and ch_page <= last_page then
        return true
    end
    return false
end

function M:defaultSeriesScanStart(book, chapters, cache, graph, opts)
    chapters = chapters or {}
    cache = cache or {}
    opts = opts or {}
    if opts.force then return 1 end
    if opts.enrich then
        for _, ch in ipairs(chapters) do
            if not self:isSeriesScanChapterComplete(ch, cache, { enrich = true, book_index = tonumber(book and book.index), graph = graph }) then
                return ch.scan_index
            end
        end
        return (#chapters > 0) and 1 or 1
    end
    local coverage = self:gedcomCoverageForBook(graph, book and book.index)
    if coverage and coverage > 0 then
        for _, ch in ipairs(chapters) do
            if ch.numbered_index and ch.numbered_index > coverage then
                if not self:isSeriesScanChapterComplete(ch, cache, { gedcom_coverage = coverage, book_index = tonumber(book and book.index), graph = graph }) then
                    return ch.scan_index
                end
            end
        end
        return (#chapters > 0) and (#chapters + 1) or 1
    end
    local bi = tonumber(book and book.index)
    for _, ch in ipairs(chapters) do
        if not self:isSeriesScanChapterComplete(ch, cache, { book_index = bi, graph = graph }) then
            return ch.scan_index
        end
    end
    return 1
end

function M:listSeriesScanBooks()
    if self._series_scan_books then
        return self._series_scan_books, self._series_scan_books_info
    end
    if not self.series_manager then
        self.series_manager = SeriesManager:new()
    end
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo() or nil
    local doc_file = self.ui and self.ui.document and self.ui.document.file
    local books, seen = {}, {}

    local function prefer(existing, candidate)
        if not existing then return candidate end
        local function cache_exists(path)
            if not path then return false end
            local cache_path
            local ok, DocSettings = pcall(require, "docsettings")
            if ok and DocSettings and DocSettings.getSidecarDir then
                cache_path = DocSettings:getSidecarDir(path) .. "/xray_cache.lua"
            else
                cache_path = path .. ".sdr/xray_cache.lua"
            end
            local fh = cache_path and io.open(cache_path, "r")
            if not fh then return false end
            fh:close()
            return true
        end
        local function score(b)
            local n = 0
            -- Existence is enough to prefer a volume. Loading every cache here
            -- froze page turns when the companion asked for the series book list.
            if cache_exists(b.path) then n = n + 2 end
            if b.path and doc_file and b.path == doc_file then n = n + 1 end
            return n
        end
        if score(candidate) > score(existing) then return candidate end
        return existing
    end

    local function add(book)
        if not book or not book.path or book.path == "" then return end
        local idx = tonumber(book.index)
        if not idx then return end
        local item = {
            index = idx,
            title = book.title or ("Book " .. tostring(idx)),
            author = book.author,
            path = book.path,
            is_current = doc_file ~= nil and same_book_path(book.path, doc_file),
        }
        local key = tostring(idx)
        seen[key] = prefer(seen[key], item)
    end

    if doc_file then
        local scanned = self.series_manager:scanFolderForEpubs(doc_file)
        local slug = info and info.slug
        local series_name = info and info.name
        for _, meta in ipairs(scanned or {}) do
            local matches = false
            if slug and meta.series and SeriesManager:makeSlug(meta.series) == slug then
                matches = true
            elseif series_name and meta.series and SeriesManager:makeSlug(meta.series) == SeriesManager:makeSlug(series_name) then
                matches = true
            end
            if matches then
                add({
                    index = meta.series_index,
                    title = meta.title,
                    author = meta.author,
                    path = meta.path,
                })
            end
        end
    end

    if info and info.slug and self.series_manager.loadSeriesCache then
        local cache = self.series_manager:loadSeriesCache(info.slug)
        if cache and cache.books then
            for idx, b in pairs(cache.books) do
                local path = (cache.book_paths and cache.book_paths[tonumber(idx)]) or (b and b.path)
                if path then
                    add({
                        index = tonumber(idx),
                        title = b.title,
                        author = b.author,
                        path = path,
                    })
                end
            end
        end
    end

    if info and doc_file then
        local mapped = info.slug and self.series_manager.seriesIndexForPath
            and self.series_manager:seriesIndexForPath(info.slug, doc_file)
        local cached = tonumber(self.book_data and self.book_data.series_index)
        local index = mapped or cached
        if not index and info.has_explicit_index then
            index = tonumber(info.index)
        end
        -- A missing series_index defaults to 1. Do not let the open volume
        -- replace tome 1 unless this file really is tome 1.
        if index then
            add({
                index = index,
                title = (self.book_data and (self.book_data.book_title or self.book_data.title)) or info.name,
                path = doc_file,
            })
        end
    end

    for _, item in pairs(seen) do
        table.insert(books, item)
    end
    table.sort(books, function(a, b) return (a.index or 0) < (b.index or 0) end)
    self._series_scan_books = books
    self._series_scan_books_info = info
    return books, info
end

function M:openSeriesScanDocument(path)
    if not path or path == "" then return nil, "missing path" end
    local current = self.ui and self.ui.document
    if current and same_book_path(current.file, path) then
        return { ui = self.ui, document = current, owned = false }
    end
    if self._series_scan_open_document then
        return self._series_scan_open_document(path)
    end
    local ok_reg, DocumentRegistry = pcall(require, "document/documentregistry")
    if not ok_reg or not DocumentRegistry or not DocumentRegistry.openDocument then
        return nil, "DocumentRegistry unavailable"
    end
    local ok, doc = pcall(function()
        return DocumentRegistry:openDocument(path)
    end)
    if not ok or not doc then
        return nil, tostring(doc or "open failed")
    end
    if doc.loadDocument then
        pcall(function() doc:loadDocument() end)
    end
    -- Do not render a second CRE document. These EPUBs are large, and a second
    -- layout pass can exhaust RAM while the current book is still open.
    return { ui = { document = doc }, document = doc, owned = true }
end

function M:extractSeriesScanChapterText(handle, chapter, next_chapter)
    if not handle or not handle.document or not chapter then return "" end
    local doc = handle.document
    local ChapterAnalyzer = require(plugin_path .. "xray_chapteranalyzer")
    local utf8_sub = ChapterAnalyzer.utf8_sub or function(s) return s end

    -- Background CRE instances have no reader rolling view. The shared chapter
    -- analyzer then treats them as PDF and calls getPageText(), which can crash.
    if handle.owned then
        if doc.getTextFromXPointers and chapter.xpointer then
            local end_xp = next_chapter and next_chapter.xpointer
            if not end_xp and doc.getEndXPointer then
                local ok_end, xp = pcall(function() return doc:getEndXPointer() end)
                if ok_end then end_xp = xp end
            end
            if end_xp then
                local ok, txt = pcall(function()
                    return doc:getTextFromXPointers(chapter.xpointer, end_xp)
                end)
                if ok and type(txt) == "string" and #txt > 0 then
                    if #txt > MAX_CHAPTER_CHARS then return utf8_sub(txt, 1, MAX_CHAPTER_CHARS) end
                    return txt
                end
            end
        end
        if doc.getTextFromXPointer and chapter.xpointer then
            local ok, txt = pcall(function() return doc:getTextFromXPointer(chapter.xpointer) end)
            if ok and type(txt) == "string" then
                if #txt > MAX_CHAPTER_CHARS then return utf8_sub(txt, 1, MAX_CHAPTER_CHARS) end
                return txt
            end
        end
        return ""
    end

    return ChapterAnalyzer:getSingleChapterText(handle.ui, chapter, next_chapter, nil, MAX_CHAPTER_CHARS) or ""
end

function M:closeSeriesScanDocument(handle)
    if not handle or not handle.owned or not handle.document then return end
    pcall(function()
        if handle.document.close then handle.document:close() end
    end)
    handle.document = nil
    collectgarbage("collect")
end

function M:loadSeriesScanCache(path)
    if not self.cache_manager then
        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    end
    local current_file = self.ui and self.ui.document and self.ui.document.file
    local cache
    -- The open book already lives in memory. A second disk copy would miss
    -- chapter merges and then be overwritten by the next reader save.
    if path and current_file and same_book_path(path, current_file) and type(self.book_data) == "table" then
        cache = self.book_data
    else
        cache = path and self.cache_manager:loadCache(path) or nil
    end
    if type(cache) ~= "table" then
        cache = {
            cache_version = "6.1",
            characters = {},
            locations = {},
            terms = {},
            timeline = {},
            historical_figures = {},
            chapters_fetched = {},
            chapters_enriched = {},
            chapter_narratives = {},
        }
    end
    cache.characters = cache.characters or {}
    cache.locations = cache.locations or {}
    cache.terms = cache.terms or {}
    cache.timeline = cache.timeline or {}
    cache.chapters_fetched = cache.chapters_fetched or {}
    cache.chapters_enriched = cache.chapters_enriched or {}
    cache.chapter_narratives = cache.chapter_narratives or {}
    return cache
end

function M:rememberSeriesScanEnrichment(book, cache)
    if type(cache) ~= "table" then return end
    local current_file = self.ui and self.ui.document and self.ui.document.file
    if not (book and book.path and current_file and same_book_path(book.path, current_file)) then
        return
    end
    self.chapters_enriched = cache.chapters_enriched
    if type(self.book_data) == "table" then
        self.book_data.chapters_enriched = cache.chapters_enriched
        self.book_data.enrichment_version = cache.enrichment_version
    end
end

function M:saveSeriesScanCache(path, cache)
    if not path or type(cache) ~= "table" then return false end
    if not self.cache_manager then
        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    end
    cache.cached_at = os.time()
    cache.cache_version = cache.cache_version or "6.1"
    -- Relation merges run while the reader is turning pages. A synchronous
    -- rewrite of the whole book cache freezes KOReader for many seconds.
    if self.cache_manager.asyncSaveCache then
        return self.cache_manager:asyncSaveCache(path, cache)
    end
    return self.cache_manager:saveCache(path, cache)
end

local function snapshot_plugin_book(plugin)
    return {
        characters = plugin.characters,
        locations = plugin.locations,
        terms = plugin.terms,
        timeline = plugin.timeline,
        historical_figures = plugin.historical_figures,
        chapters_fetched = plugin.chapters_fetched,
        chapters_enriched = plugin.chapters_enriched,
        book_data = plugin.book_data,
        ui = plugin.ui,
    }
end

local function restore_plugin_book(plugin, snap)
    plugin.characters = snap.characters
    plugin.locations = snap.locations
    plugin.terms = snap.terms
    plugin.timeline = snap.timeline
    plugin.historical_figures = snap.historical_figures
    plugin.chapters_fetched = snap.chapters_fetched
    plugin.chapters_enriched = snap.chapters_enriched
    plugin.book_data = snap.book_data
    plugin.ui = snap.ui
end

function M:withSeriesScanBookState(book, cache, handle, fn)
    local current_file = self.ui and self.ui.document and self.ui.document.file
    local is_current = book and book.path and current_file and same_book_path(book.path, current_file)
    if is_current then
        return fn()
    end
    local snap = snapshot_plugin_book(self)
    self.characters = cache.characters
    self.locations = cache.locations
    self.terms = cache.terms
    self.timeline = cache.timeline
    self.historical_figures = cache.historical_figures or {}
    self.chapters_fetched = cache.chapters_fetched
    self.chapters_enriched = cache.chapters_enriched
    self.book_data = cache
    if handle and handle.ui then
        self.ui = handle.ui
    end
    local ok, a, b, c = pcall(fn)
    cache.characters = self.characters
    cache.locations = self.locations
    cache.terms = self.terms
    cache.timeline = self.timeline
    cache.historical_figures = self.historical_figures
    cache.chapters_fetched = self.chapters_fetched
    cache.chapters_enriched = self.chapters_enriched
    cache.chapter_narratives = (self.book_data and self.book_data.chapter_narratives) or cache.chapter_narratives
    restore_plugin_book(self, snap)
    if not ok then error(a) end
    return a, b, c
end

function M:feedSeriesGraphFromScan(book, cache)
    local graph, ctx, store
    if self.loadOrCreateSeriesGraph then
        graph, ctx, store = self:loadOrCreateSeriesGraph()
    else
        store = SeriesGraph:new()
        local slug = (book and book.slug) or "series"
        graph = store:load(slug) or store:emptyGraph(slug, slug)
        ctx = { slug = slug, book_index = book and book.index }
    end
    local current_index = ctx and tonumber(ctx.book_index)
    local scan_index = book and tonumber(book.index)
    if scan_index and current_index and scan_index == current_index and self.syncSeriesGraphFromBook then
        self:syncSeriesGraphFromBook()
        return
    end
    store:feedFromBook(graph, { characters = cache.characters or {} }, {
        slug = ctx and ctx.slug,
        series_name = ctx and ctx.series_name,
        book_index = scan_index,
    })
    if store.feedChapterNarratives then
        store:feedChapterNarratives(graph, cache, { book_index = scan_index })
    end
    for _, relations in pairs(cache.chapter_relations or {}) do
        if type(relations) == "table" then
            store:mergeAnalyzedRelations(graph, { relations = relations }, {
                book_index = scan_index,
                full_book = true,
            })
        end
    end
    store:save(ctx.slug, graph)
    self._series_graph = graph
end

function M:pauseSeriesScan(reason)
    local job = self._series_scan_job
    if not job then return end
    job.paused = true
    job.running = false
    job.pause_reason = reason
    if job.timer then
        UIManager:unschedule(job.timer)
        job.timer = nil
    end
    if job.pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
        self.ai_helper:cancelAsyncChild(job.pid)
        job.pid = nil
    end
    if job.result_file then
        pcall(os.remove, job.result_file)
        job.result_file = nil
    end
    self:saveSeriesScanJob(job)
    self:closeSeriesScanDocument(job.handle)
    job.handle = nil
    if self.log then
        self:log("XRayPlugin: Series scan paused" .. (reason and (": " .. tostring(reason)) or "."))
    end
end

function M:cancelSeriesScan()
    local job = self._series_scan_job
    self:pauseSeriesScan("cancelled")
    if job and job.slug then
        self:clearSeriesScanJob(job.slug)
    end
    self._series_scan_job = nil
end

function M:_seriesScanBusy()
    if self.is_sequential_scan_active then return true end
    if self.isGraphAnalyzeActive and self:isGraphAnalyzeActive() then return true end
    if self._graph_analyze_job and self._graph_analyze_job.running then return true end
    if self.bg_fetch_active then return true end
    return false
end

function M:_seriesScanNextChapter(job)
    local book = job.books[job.book_i]
    if not book then return nil end
    local chapters = book.chapters or {}
    while job.chapter_i <= #chapters do
        local ch = chapters[job.chapter_i]
        if job.chapter_i >= (book.start_index or 1)
            and (not book.end_index or job.chapter_i <= book.end_index) then
            local complete_opts = {
                gedcom_coverage = book.gedcom_coverage,
                enrich = job.enrich ~= false,
                force = job.force,
                book_index = tonumber(book.index),
            }
            if not self:isSeriesScanChapterComplete(ch, book.cache, complete_opts) then
                return ch
            end
        end
        if book.end_index and job.chapter_i >= book.end_index then
            return nil
        end
        job.chapter_i = job.chapter_i + 1
        job.skipped = (job.skipped or 0) + 1
    end
    return nil
end

function M:_seriesScanFinishBook(job)
    local book = job.books[job.book_i]
    if book then
        if book.cache and book.path then
            self:saveSeriesScanCache(book.path, book.cache)
            self:feedSeriesGraphFromScan(book, book.cache)
        end
        book.cache = nil
        book.chapters = nil
    end
    self:closeSeriesScanDocument(job.handle)
    job.handle = nil
    job.book_i = (job.book_i or 1) + 1
    job.chapter_i = 1
    job.chapter_total = 0
end

function M:_seriesScanHasRemainingBooks(job)
    if not job or type(job.books) ~= "table" then return false end
    local idx = tonumber(job.book_i) or 1
    return job.books[idx] ~= nil
end

function M:_seriesScanDone(job, success, err)
    job.running = false
    self:closeSeriesScanDocument(job.handle)
    job.handle = nil
    if success and self:_seriesScanHasRemainingBooks(job) then
        success = false
        err = err or "remaining books were not scanned"
    end
    job.paused = not success
    if success then
        self:clearSeriesScanJob(job.slug)
        self._series_scan_job = nil
        if self.rebuildSeriesGraphFromCaches then
            local ok, err = pcall(function() self:rebuildSeriesGraphFromCaches() end)
            if not ok and self.log then
                self:log("XRayPlugin: Series graph rebuild after scan failed: " .. tostring(err))
            end
        end
        if self.refreshSeriesContextFromLocalPriors then
            local ok, err = pcall(function() self:refreshSeriesContextFromLocalPriors() end)
            if not ok and self.log then
                self:log("XRayPlugin: Series sheet refresh after scan failed: " .. tostring(err))
            end
        end
        notify(t(self, "series_scan_done", "X-Ray - Series scan finished."), SCAN_MESSAGE_TIMEOUT)
        if job.then_analyze then
            self:startSeriesScanAnalyze()
        else
            self:offerSeriesScanAnalyze()
        end
    else
        self:saveSeriesScanJob(job)
        notify((t(self, "series_scan_error", "X-Ray - Series scan stopped: %s")):format(tostring(err or "error")), SCAN_MESSAGE_TIMEOUT)
    end
end

function M:_seriesScanPrepareBook(job)
    local book = job.books[job.book_i]
    if not book then
        self:_seriesScanDone(job, true)
        return false
    end
    local handle, err = self:openSeriesScanDocument(book.path)
    if not handle then
        self:_seriesScanDone(job, false, err or "could not open book")
        return false
    end
    job.handle = handle
    local raw_toc
    pcall(function()
        if handle.document.getToc then raw_toc = handle.document:getToc() end
    end)
    local toc = utils:flattenTOC(raw_toc) or {}
    local chapters = self:buildSeriesScanChapters(toc, function(title)
        return self.isNonNarrativeChapter and self:isNonNarrativeChapter(title)
    end)
    if #chapters == 0 then
        self:_seriesScanDone(job, false, "no chapters in " .. tostring(book.title))
        return false
    end
    book.cache = self:loadSeriesScanCache(book.path)
    self:fillSeriesScanChapterPages(chapters, book.cache)
    book.chapters = chapters
    local graph
    if self.loadOrCreateSeriesGraph then
        graph = select(1, self:loadOrCreateSeriesGraph())
    end
    book.gedcom_coverage = self:gedcomCoverageForBook(graph, book.index)
    book.start_index = book.start_index or 1
    book.end_index = book.end_index or self:seriesScanHorizonIndex(book, chapters)
    job.chapter_i = math.max(job.chapter_i or 1, book.start_index or 1)
    job.chapter_total = book.end_index or #chapters
    return true
end

-- The open book stays spoiler-free: scan only through the chapter being read.
function M:seriesScanHorizonIndex(book, chapters)
    local current_file = self.ui and self.ui.document and self.ui.document.file
    local is_current = book and book.path and current_file and same_book_path(book.path, current_file)
    if not is_current then return nil end
    local full_book = self.ai_helper and self.ai_helper.settings
        and self.ai_helper.settings.spoiler_setting == "full_book"
    if full_book then return nil end
    local page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage()) or nil
    local toc_chapter = self.getCurrentTocIndex and self:getCurrentTocIndex(page)
        or (self.getCurrentChapterIndex and self:getCurrentChapterIndex(page)) or nil
    if toc_chapter == nil then return nil end
    local last = nil
    for _, chapter in ipairs(chapters or {}) do
        if (tonumber(chapter.toc_index) or 0) <= tonumber(toc_chapter) then
            last = chapter.scan_index
        end
    end
    return last
end

function M:_seriesScanProcess(job)
    if self.destroyed or not job or job.paused or not job.running then return end
    if utils.isLowMemory and utils:isLowMemory() then
        collectgarbage("collect")
        if utils:isLowMemory() then
            self:pauseSeriesScan("low memory")
            self:showSeriesScanPausedDialog("low memory")
            return
        end
    end
    if self:_seriesScanBusy() then
        job.timer = UIManager:scheduleIn(3, function() self:_seriesScanProcess(job) end)
        return
    end

    local book = job.books[job.book_i]
    if not book then
        self:_seriesScanDone(job, true)
        return
    end
    if not job.handle then
        if not self:_seriesScanPrepareBook(job) then return end
        book = job.books[job.book_i]
    end

    local chapter = self:_seriesScanNextChapter(job)
    if not chapter then
        self:_seriesScanFinishBook(job)
        job.timer = UIManager:scheduleIn(0.2, function() self:_seriesScanProcess(job) end)
        return
    end

    local progress = self:getSeriesScanProgressText()
    discreet(progress)
    if self.log then self:log("XRayPlugin: " .. progress .. " — " .. tostring(chapter.title)) end

    local ChapterAnalyzer = require(plugin_path .. "xray_chapteranalyzer")
    local next_chapter = book.chapters[chapter.scan_index + 1]
    local text = ""
    local held = job._series_batch and job._series_batch[1]
    if held and held.chapter == chapter and held.text and held.text ~= "" then
        text = held.text
    -- The open book can yield between pages. A single getTextFromXPointers call
    -- on a long chapter froze the reader for the whole scan step.
    elseif job.handle and not job.handle.owned and not chapter._scan_text_ready
        and ChapterAnalyzer.extractChapterTextYielding then
        local hold = chapter
        ChapterAnalyzer:extractChapterTextYielding(job.handle.ui, chapter, next_chapter, MAX_CHAPTER_CHARS, function(extracted)
            hold._scan_text = extracted or ""
            hold._scan_text_ready = true
            if self.destroyed or not self:isSeriesScanActive() then return end
            self:_seriesScanProcess(job)
        end)
        return
    elseif chapter._scan_text_ready then
        text = chapter._scan_text or ""
        chapter._scan_text = nil
        chapter._scan_text_ready = nil
    elseif not (held and held.chapter == chapter and held.text and held.text ~= "") then
        self:withSeriesScanBookState(book, book.cache, job.handle, function()
            text = self:extractSeriesScanChapterText(job.handle, chapter, next_chapter) or ""
        end)
    end
    if not text or #text < MIN_CHAPTER_CHARS then
        book.cache.chapters_fetched[chapter_id(chapter)] = true
        RichFields.markChapterEnriched(book.cache, chapter, chapter.narrative_chapter or chapter.toc_index or chapter.scan_index)
        self:rememberSeriesScanEnrichment(book, book.cache)
        job.chapter_i = job.chapter_i + 1
        self:saveSeriesScanCache(book.path, book.cache)
        self:saveSeriesScanJob(job)
        job.timer = UIManager:scheduleIn(0.1, function() self:_seriesScanProcess(job) end)
        return
    end

    if ChapterAnalyzer.injectPageMarkers and chapter.page then
        text = ChapterAnalyzer:injectPageMarkers(text, chapter.page, chapter.end_page or chapter.page)
    end

    -- Pay the manifest once for two or three chapters when the scan is moving ahead.
    local batch = job._series_batch
    if not batch or batch[1].chapter ~= chapter then
        batch = {{
            chapter = chapter,
            title = chapter.title,
            text = text,
            toc_index = chapter.toc_index,
            narrative_chapter = chapter.narrative_chapter,
            page = chapter.page,
        }}
        job._series_batch = batch
    end
    local batch_chars = 0
    for _, item in ipairs(batch) do batch_chars = batch_chars + #(item.text or "") end
    local complete_opts = { gedcom_coverage = book.gedcom_coverage, enrich = job.enrich ~= false, force = job.force, book_index = tonumber(book.index) }
    local cursor = (chapter.scan_index or job.chapter_i) 
    while #batch < 3 and batch_chars < 45000 do
        cursor = cursor + 1
        local nxt = book.chapters[cursor]
        if not nxt then break end
        if book.end_index and cursor > book.end_index then break end
        if self:isSeriesScanChapterComplete(nxt, book.cache, complete_opts) then
            -- Already done chapters stay out of the batch; keep looking ahead.
        else
            local nxt_next = book.chapters[cursor + 1]
            local nxt_text
            if job.handle and not job.handle.owned and not nxt._scan_text_ready
                and ChapterAnalyzer.extractChapterTextYielding then
                local hold = nxt
                ChapterAnalyzer:extractChapterTextYielding(job.handle.ui, nxt, nxt_next, MAX_CHAPTER_CHARS, function(extracted)
                    hold._scan_text = extracted or ""
                    hold._scan_text_ready = true
                    if self.destroyed or not self:isSeriesScanActive() then return end
                    self:_seriesScanProcess(job)
                end)
                return
            end
            if nxt._scan_text_ready then
                nxt_text = nxt._scan_text or ""
                nxt._scan_text = nil
                nxt._scan_text_ready = nil
            else
                self:withSeriesScanBookState(book, book.cache, job.handle, function()
                    nxt_text = self:extractSeriesScanChapterText(job.handle, nxt, nxt_next) or ""
                end)
            end
            if nxt_text and #nxt_text >= MIN_CHAPTER_CHARS and (batch_chars + #nxt_text) <= 45000 then
                if ChapterAnalyzer.injectPageMarkers and nxt.page then
                    nxt_text = ChapterAnalyzer:injectPageMarkers(nxt_text, nxt.page, nxt.end_page or nxt.page)
                end
                table.insert(batch, {
                    chapter = nxt,
                    title = nxt.title,
                    text = nxt_text,
                    toc_index = nxt.toc_index,
                    narrative_chapter = nxt.narrative_chapter,
                    page = nxt.page,
                })
                batch_chars = batch_chars + #nxt_text
            else
                break
            end
        end
    end

    local prompt, req_params, parts
    self:withSeriesScanBookState(book, book.cache, job.handle, function()
        local props = (job.handle.document.getProps and job.handle.document:getProps()) or {}
        local title = props.title or book.title or "Book"
        local author = props.authors or props.author or book.author or "Author"
        local texts = {}
        for _, item in ipairs(batch) do table.insert(texts, item.text or "") end
        local manifest = self.buildCompactEntityManifest and self:buildCompactEntityManifest(nil, table.concat(texts, "\n")) or ""
        local context = self.buildChapterPresenceNotes and self:buildChapterPresenceNotes(nil, table.concat(texts, "\n")) or ""
        if self.knownLinksNote then
            local ok_links, links = pcall(function() return self:knownLinksNote(batch, book.index) end)
            if ok_links and links ~= "" then context = context .. "\n\n" .. links end
        end
        if #batch == 1 then
            prompt, _, parts = self.ai_helper:buildChapterDeltaPrompt(title, author, batch[1].title, manifest, batch[1].text, context)
        else
            prompt, _, parts = self.ai_helper:buildBatchChapterDeltaPrompt(title, author, batch, manifest, context)
        end
        if prompt then
            req_params = self.ai_helper:buildComprehensiveRequest(nil, nil, nil, prompt, {
                extraction = true,
                cache_prefix = parts and parts.cache_prefix,
                cache_variable = parts and parts.cache_variable,
            })
        end
    end)
    text = nil
    collectgarbage("step", 100)

    if not prompt or not req_params then
        self:_seriesScanDone(job, false, "could not build AI request")
        return
    end

    local result_file = DataStorage:getSettingsDir() .. "/xray/bg_series_scan_" .. tostring(os.time()) .. ".json"
    -- Paused by a closed book or by sleep: the same chapters find the answer they were waiting for
    local ids = { "series", tostring(book.path) }
    for _, item in ipairs(batch) do
        table.insert(ids, tostring(item.toc_index) .. ":" .. tostring(item.chapter and item.chapter.part_index or 1) .. ":" .. tostring(item.title))
    end
    local pid, err_code, err_msg = self.ai_helper:makeRequestAsync(req_params, result_file, { key = table.concat(ids, "|") })
    self:log("XRayPlugin: series_scan makeRequestAsync fired")
    if not pid then
        if err_code == "error_busy" then
            job.timer = UIManager:scheduleIn(2, function() self:_seriesScanProcess(job) end)
            return
        end
        self:_seriesScanDone(job, false, err_msg or err_code or "AI request failed")
        return
    end

    job.pid = pid
    job.result_file = result_file
    job.current_chapter = chapter
    local start_t = os.time()

    local function poll()
        if self.destroyed or not job.running or job.paused then
            return
        end
        local data, p_err = self.ai_helper:checkAsyncResult(result_file, pid)
        if data == nil then
            if os.time() - start_t < REQUEST_TIMEOUT then
                job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll)
            else
                pcall(os.remove, result_file)
                if self.ai_helper.cancelAsyncChild then self.ai_helper:cancelAsyncChild(pid) end
                job.pid = nil
                self:_seriesScanDone(job, false, "AI request timed out")
            end
            return
        end
        pcall(os.remove, result_file)
        job.pid = nil
        job.result_file = nil
        local batch = job._series_batch or {{ chapter = chapter }}
        if type(data) ~= "table" then
            job.retries = (job.retries or 0) + 1
            if job.retries <= 2 then
                job.timer = UIManager:scheduleIn(5, function() self:_seriesScanProcess(job) end)
            else
                job.retries = 0
                for _, item in ipairs(batch) do
                    local failed = item.chapter or chapter
                    book.cache.chapters_fetched[chapter_id(failed)] = true
                    job.chapter_i = math.max(job.chapter_i, (failed.scan_index or job.chapter_i) + 1)
                end
                job._series_batch = nil
                self:saveSeriesScanJob(job)
                job.timer = UIManager:scheduleIn(PACING_SECONDS, function() self:_seriesScanProcess(job) end)
            end
            if self.log then
                self:log("XRayPlugin: Series scan chapter failed: " .. tostring(p_err))
            end
            return
        end

        job.retries = 0
        local deltas = {}
        if data.chapters and type(data.chapters) == "table" then
            deltas = data.chapters
        else
            deltas = { data }
        end
        for index, item in ipairs(batch) do
            local scanned = item.chapter or chapter
            local delta = deltas[index] or (index == 1 and data) or nil
            if type(delta) == "table" and delta.chapter_index then
                for _, candidate in ipairs(deltas) do
                    if tonumber(candidate.chapter_index) == tonumber(scanned.narrative_chapter or scanned.toc_index or scanned.scan_index) then
                        delta = candidate
                        break
                    end
                end
            end
            if type(delta) == "table" then
                self:withSeriesScanBookState(book, book.cache, job.handle, function()
                    if self.checkChapterEvidence and item.text then
                        local checked, why = pcall(function()
                            self:checkChapterEvidence(delta, Evidence.index(item.text),
                                scanned.narrative_chapter or scanned.toc_index or scanned.scan_index, book.index)
                        end)
                        if not checked then -- unchecked links must not get in
                            delta.relations, delta.corrections = {}, {}
                            self:log("XRayPlugin: EVIDENCE CHECK ERROR: " .. tostring(why))
                        end
                    end
                    scanned.rescan = job.force or nil
                    if self.mergeSequentialChapterDelta then
                        self:mergeSequentialChapterDelta(delta, scanned, scanned.narrative_chapter or scanned.toc_index or scanned.scan_index, true)
                    end
                    local stored_chapter = scanned.narrative_chapter or scanned.toc_index or scanned.scan_index
                    if self.mergeChapterRichFieldsFromDelta then
                        self:mergeChapterRichFieldsFromDelta(delta, scanned, stored_chapter, {
                            book_index = book.index,
                        })
                    else
                        RichFields.mergeChapterRichFields(self, delta, scanned, stored_chapter, {
                            book_index = book.index,
                        })
                    end
                    if self.applyChapterPlacesFromDelta then
                        pcall(function() self:applyChapterPlacesFromDelta(delta) end)
                    end
                    if self.mergeChapterDeltaRelations then
                        local current_file = self.ui and self.ui.document and self.ui.document.file
                        local feed_chars = book.cache.characters
                        if book.path and current_file and same_book_path(book.path, current_file) then
                            feed_chars = self.characters or feed_chars
                        end
                        pcall(function()
                            self:mergeChapterDeltaRelations(delta, {
                                book_index = book.index,
                                chapter_index = stored_chapter or scanned.numbered_index,
                                page_hint = scanned.page,
                                characters = feed_chars,
                                cache = book.cache,
                                path = book.path,
                            })
                        end)
                    end
                end)
            end
            book.cache.chapters_fetched[chapter_id(scanned)] = true
            RichFields.markChapterEnriched(book.cache, scanned, scanned.narrative_chapter or scanned.toc_index or scanned.scan_index)
            job.chapter_i = math.max(job.chapter_i, (scanned.scan_index or job.chapter_i) + 1)
            job.processed = (job.processed or 0) + 1
        end
        self:withSeriesScanBookState(book, book.cache, job.handle, function()
            if self.locateRealPlaces then
                pcall(function() self:locateRealPlaces({ silent = true }) end)
            end
            if self.estimateMissingBirths then
                pcall(function() self:estimateMissingBirths({ silent = true }) end)
            end
        end)
        self:rememberSeriesScanEnrichment(book, book.cache)
        self:saveSeriesScanCache(book.path, book.cache)
        self:feedSeriesGraphFromScan(book, book.cache)
        job._series_batch = nil
        self:saveSeriesScanJob(job)
        job.timer = UIManager:scheduleIn(PACING_SECONDS, function() self:_seriesScanProcess(job) end)
    end

    job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll)
end

function M:startSeriesScan(job)
    if not job or not job.books or #job.books == 0 then
        notify(t(self, "series_scan_no_books", "No series books selected."))
        return false
    end
    if self.ai_helper and self.ai_helper.hasApiKey and not self.ai_helper:hasApiKey() then
        if self.showWelcomeCard then self:showWelcomeCard() end
        return false
    end
    if self:isSeriesScanActive() then
        self:showSeriesScanStatus()
        return false
    end
    job.running = true
    job.paused = false
    if job.enrich == nil then job.enrich = true end
    if job.then_analyze == nil then
        job.then_analyze = job.enrich ~= false
    else
        job.then_analyze = job.then_analyze == true
    end
    job.book_i = job.book_i or 1
    job.chapter_i = job.chapter_i or 1
    job.processed = job.processed or 0
    self._series_scan_job = job
    self._series_scan_slug = job.slug
    self:saveSeriesScanJob(job)
    notify(t(self, "series_scan_started", "X-Ray - Series scan started in the background."), SCAN_MESSAGE_TIMEOUT)
    UIManager:scheduleIn(0.1, function() self:_seriesScanProcess(job) end)
    return true
end

function M:resumeSeriesScan()
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo()
    local slug = (info and info.slug) or self._series_scan_slug
    local job = self._series_scan_job or (slug and self:loadSeriesScanJob(slug))
    if (not job or not job.books or #job.books == 0) and slug then
        job = self:loadSeriesScanJob(slug) or job
    end
    if not job then
        notify(t(self, "series_scan_nothing_to_resume", "No paused series scan to resume."))
        return false
    end
    job.paused = false
    return self:startSeriesScan(job)
end

function M:getSeriesScanPausedInstructions()
    local resume_item = t(self, "series_scan_paused_menu", "Series scan paused")
    local fmt = t(self, "series_scan_paused_dialog",
        "You can resume the scan now, or later as follows:\n1. Tap the top of the screen to open the KOReader menu.\n2. Tap the tools tab (wrench icon).\n3. Tap %s.\n4. Tap %s.\n5. Tap %s.\n6. Tap %s.")
    return fmt:format(
        t(self, "menu_xray", "X-Ray"),
        t(self, "menu_series", "Series"),
        resume_item,
        t(self, "series_scan_resume", "Resume")
    )
end

function M:showSeriesScanPausedDialog(reason)
    if self._series_scan_paused_dialog then
        UIManager:close(self._series_scan_paused_dialog)
        self._series_scan_paused_dialog = nil
    end
    local title
    if reason == "low memory" or reason == "critical memory reclaim" then
        title = t(self, "series_scan_low_memory", "X-Ray - Series scan paused: device memory is low.")
    else
        title = t(self, "series_scan_paused", "X-Ray - Series scan paused")
    end
    local dialog
    dialog = ButtonDialog:new{
        title = title .. "\n\n" .. self:getSeriesScanPausedInstructions(),
        buttons = {
            {
                {
                    text = t(self, "series_scan_resume_scan", "Resume scan"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dialog)
                        self._series_scan_paused_dialog = nil
                        self:resumeSeriesScan()
                    end,
                },
                {
                    text = t(self, "close", "Close"),
                    callback = function()
                        UIManager:close(dialog)
                        self._series_scan_paused_dialog = nil
                    end,
                },
            },
        },
    }
    self._series_scan_paused_dialog = dialog
    UIManager:show(dialog)
end

function M:startSeriesScanAnalyze()
    notify(t(self, "series_scan_analyze_chained",
        "X-Ray - Series scan finished. Catching up missing relationships in the background."), SCAN_MESSAGE_TIMEOUT)
    UIManager:scheduleIn(1, function()
        local started = false
        if self.startGraphAnalyze then
            started = self:startGraphAnalyze()
        end
        if not started then
            self:offerSeriesScanAnalyze()
        end
    end)
end

function M:offerSeriesScanAnalyze()
    local dialog
    dialog = ButtonDialog:new{
        title = t(self, "series_scan_analyze_offer", "Scan finished. Catch up missing relationships among known characters now?"),
        buttons = {
            {
                {
                    text = t(self, "series_scan_analyze_now", "Catch up missing relationships"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dialog)
                        if self.confirmGraphAnalyze then self:confirmGraphAnalyze() end
                    end,
                },
                {
                    text = t(self, "series_scan_later", "Later"),
                    callback = function() UIManager:close(dialog) end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function M:showSeriesScanStatus()
    local job = self._series_scan_job
    local progress = self:getSeriesScanProgressText()
    local dialog
    local buttons = {}
    if job and job.running and not job.paused then
        table.insert(buttons, {{
            text = t(self, "series_scan_pause", "Pause"),
            callback = function()
                UIManager:close(dialog)
                self:pauseSeriesScan("user")
                self:showSeriesScanPausedDialog("user")
            end,
        }})
    else
        table.insert(buttons, {{
            text = t(self, "series_scan_resume", "Resume"),
            callback = function()
                UIManager:close(dialog)
                self:resumeSeriesScan()
            end,
        }})
    end
    table.insert(buttons, {{
        text = t(self, "series_scan_cancel", "Cancel scan"),
        callback = function()
            UIManager:close(dialog)
            self:cancelSeriesScan()
            notify(t(self, "series_scan_cancelled", "X-Ray - Series scan cancelled."), SCAN_MESSAGE_TIMEOUT)
        end,
    }})
    table.insert(buttons, {{
        text = t(self, "close", "Close"),
        callback = function() UIManager:close(dialog) end,
    }})
    dialog = ButtonDialog:new{
        title = progress,
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function M:_pickSeriesScanStart(book, chapters, default_index, on_done)
    local Menu = require("ui/widget/menu")
    local items = {}
    for _, ch in ipairs(chapters) do
        local label = ch.title or ("Chapter " .. tostring(ch.scan_index))
        if ch.numbered_index then
            label = string.format("%d. %s", ch.numbered_index, ch.title)
        else
            label = string.format("%d. %s", ch.scan_index, ch.title)
        end
        if ch.scan_index == default_index then
            label = "● " .. label
        end
        table.insert(items, {
            text = label,
            callback = function()
                if self._series_scan_chapter_menu then
                    UIManager:close(self._series_scan_chapter_menu)
                    self._series_scan_chapter_menu = nil
                end
                on_done(ch.scan_index)
            end,
        })
    end
    local menu = Menu:new{
        title = (t(self, "series_scan_pick_start", "Start chapter for %s")):format(book.title or ""),
        item_table = items,
    }
    self._series_scan_chapter_menu = menu
    UIManager:show(menu)
end

function M:_reviewSeriesScanSelection(selected, info, enrich, then_analyze)
    if enrich == nil then enrich = true end
    if then_analyze == nil then then_analyze = enrich == true end
    then_analyze = then_analyze == true
    local graph
    if self.loadOrCreateSeriesGraph then
        graph = select(1, self:loadOrCreateSeriesGraph())
    end
    local prepared = {}
    local function prepare_next(i)
        local book = selected[i]
        if not book then
            self:_showSeriesScanReview(prepared, info, enrich, then_analyze)
            return
        end

        local handle, err = self:openSeriesScanDocument(book.path)
        if not handle then
            notify((t(self, "series_scan_open_failed", "Could not open %s: %s")):format(book.title or book.path, tostring(err)), 5)
            return
        end
        local raw_toc
        pcall(function()
            if handle.document.getToc then raw_toc = handle.document:getToc() end
        end)
        local toc = utils:flattenTOC(raw_toc) or {}
        local chapters = self:buildSeriesScanChapters(toc, function(title)
            return self.isNonNarrativeChapter and self:isNonNarrativeChapter(title)
        end)
        self:closeSeriesScanDocument(handle)
        local cache = self:loadSeriesScanCache(book.path)
        self:fillSeriesScanChapterPages(chapters, cache)
        local default_index = self:defaultSeriesScanStart(book, chapters, cache, graph, { enrich = enrich, force = enrich == "fix" })
        if default_index > #chapters then default_index = #chapters end
        if default_index < 1 then default_index = 1 end

        local dialog
        local start_ch = chapters[default_index]
        local start_title = enrich
            and t(self, "series_scan_book_start_enrich", "%s\nEnrich from: %s")
            or t(self, "series_scan_book_start", "%s\nStart at: %s")
        dialog = ButtonDialog:new{
            title = start_title:format(
                book.title or "", start_ch and start_ch.title or tostring(default_index)),
            buttons = {
                {{
                    text = t(self, "series_scan_use_default", "Use this start chapter"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dialog)
                        book.chapters = chapters
                        book.start_index = default_index
                        table.insert(prepared, book)
                        prepare_next(i + 1)
                    end,
                }},
                {{
                    text = t(self, "series_scan_change_start", "Choose another chapter"),
                    callback = function()
                        UIManager:close(dialog)
                        self:_pickSeriesScanStart(book, chapters, default_index, function(idx)
                            book.chapters = chapters
                            book.start_index = idx
                            table.insert(prepared, book)
                            prepare_next(i + 1)
                        end)
                    end,
                }},
                {{
                    text = t(self, "cancel", "Cancel"),
                    callback = function() UIManager:close(dialog) end,
                }},
            },
        }
        UIManager:show(dialog)
    end
    prepare_next(1)
end

function M:seriesScanReviewTitle(prepared, enrich, then_analyze)
    local mode_line = enrich == "fix" and t(self, "series_scan_mode_fix", "Read everything again and fix mistakes")
        or enrich
        and t(self, "series_scan_mode_enrich", "Enrich already cached chapters")
        or t(self, "series_scan_mode_skip", "Skip already complete chapters")
    local lines = {
        t(self, "series_scan_review", "Scan these books in the background?"),
        mode_line,
    }
    if then_analyze then
        table.insert(lines, t(self, "series_scan_review_then_analyze",
            "When the scan finishes, missing relationships will be caught up in the background."))
    end
    for _, item in ipairs(prepared or {}) do
        local start_ch = item.chapters and item.chapters[item.start_index]
        local start_label = start_ch and (start_ch.title or tostring(item.start_index)) or tostring(item.start_index)
        table.insert(lines, string.format("• %s — %s %s",
            tostring(item.index), item.title or "", start_label))
    end
    return table.concat(lines, "\n")
end

function M:_showSeriesScanReview(prepared, info, enrich, then_analyze)
    local analyze_mark = then_analyze and "☑ " or "☐ "
    local dialog
    dialog = ButtonDialog:new{
        title = self:seriesScanReviewTitle(prepared, enrich, then_analyze),
        buttons = {
            {{
                text = analyze_mark .. t(self, "series_scan_then_analyze_checkbox",
                    "Catch up missing relationships when the scan finishes"),
                callback = function()
                    UIManager:close(dialog)
                    self:_showSeriesScanReview(prepared, info, enrich, not then_analyze)
                end,
            }},
            {
                {
                    text = t(self, "cancel", "Cancel"),
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = t(self, "series_scan_start", "Start scan"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dialog)
                        local job_books = {}
                        for _, item in ipairs(prepared or {}) do
                            table.insert(job_books, {
                                index = item.index,
                                title = item.title,
                                path = item.path,
                                start_index = item.start_index,
                            })
                        end
                        self:startSeriesScan({
                            slug = info and info.slug,
                            series_name = info and info.name,
                            books = job_books,
                            book_i = 1,
                            chapter_i = 1,
                            enrich = enrich and true or false,
                            force = enrich == "fix" or nil,
                            then_analyze = then_analyze,
                        })
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

function M:_chooseSeriesScanMode(selected, info)
    local dialog
    dialog = ButtonDialog:new{
        title = t(self, "series_scan_mode_title",
            "How should already scanned chapters be handled?\n\nEnrich (recommended): re-read cached chapters in the background, keep existing characters, and add missing relations plus richer fields.\nSkip: leave already complete chapters unchanged."),
        buttons = {
            {{
                text = t(self, "series_scan_mode_enrich", "Enrich already cached chapters"),
                is_enter_default = true,
                callback = function()
                    UIManager:close(dialog)
                    self:_reviewSeriesScanSelection(selected, info, true)
                end,
            }},
            {{
                text = t(self, "series_scan_mode_fix", "Read everything again and fix mistakes"),
                callback = function()
                    UIManager:close(dialog)
                    self:_reviewSeriesScanSelection(selected, info, "fix", false)
                end,
            }},
            {{
                text = t(self, "series_scan_mode_skip", "Skip already complete chapters"),
                callback = function()
                    UIManager:close(dialog)
                    self:_reviewSeriesScanSelection(selected, info, false, false)
                end,
            }},
            {{
                text = t(self, "cancel", "Cancel"),
                callback = function() UIManager:close(dialog) end,
            }},
        },
    }
    UIManager:show(dialog)
end

function M:showSeriesScanDialog()
    if self:isSeriesScanActive() or (self._series_scan_job and self._series_scan_job.paused) then
        self:showSeriesScanStatus()
        return
    end
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo()
    if info and info.slug then
        local saved = self:loadSeriesScanJob(info.slug)
        if saved and saved.books and #saved.books > 0 then
            self._series_scan_job = saved
            self._series_scan_slug = info.slug
            self:showSeriesScanStatus()
            return
        end
    end

    local books, series_info = self:listSeriesScanBooks()
    if not books or #books == 0 then
        notify(t(self, "series_scan_none_found", "No series books were found on this device."))
        return
    end

    local selected = {}
    local Menu = require("ui/widget/menu")
    local menu
    local function rebuild()
        local items = {}
        for _, book in ipairs(books) do
            local mark = selected[book.path] and "☑ " or "☐ "
            local current = book.is_current and (" " .. t(self, "series_scan_current", "(current)")) or ""
            table.insert(items, {
                text = string.format("%s%s. %s%s", mark, tostring(book.index), book.title or "", current),
                callback = function()
                    selected[book.path] = not selected[book.path]
                    local items = rebuild()
                    if menu.updateItems then
                        menu.item_table = items
                        menu:updateItems()
                    else
                        UIManager:close(menu)
                        menu.item_table = items
                        UIManager:show(menu)
                    end
                end,
            })
        end
        table.insert(items, {
            text = t(self, "series_scan_continue", "Continue with selected books"),
            callback = function()
                UIManager:close(menu)
                local chosen = {}
                for _, book in ipairs(books) do
                    if selected[book.path] then table.insert(chosen, book) end
                end
                if #chosen == 0 then
                    notify(t(self, "series_scan_no_books", "No series books selected."))
                    return
                end
                self:_chooseSeriesScanMode(chosen, series_info)
            end,
        })
        if menu then
            menu.item_table = items
        end
        return items
    end

    menu = Menu:new{
        title = t(self, "series_scan_pick_books", "Select series books to scan"),
        item_table = rebuild(),
    }
    UIManager:show(menu)
end

function M:onSeriesScanReaderReady()
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo()
    if not info or not info.slug then return end
    self._series_scan_slug = info.slug
    local job = self:loadSeriesScanJob(info.slug)
    if job and job.books and #job.books > 0 then
        job.running = false
        job.paused = true
        self._series_scan_job = job
        UIManager:scheduleIn(0.6, function()
            if self.destroyed then return end
            if self._series_scan_job and self._series_scan_job.paused then
                self:showSeriesScanPausedDialog(job.pause_reason)
            end
        end)
    end
end

return M
