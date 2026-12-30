--[[
    xray_graph_analyze.lua
    Catch-up AI analysis of FAM/ASSO links among characters already in the
    X-Ray cache / series graph. Chapter extraction now proposes relations as
    books are scanned; this pass rereads cached sheets in batches and fills
    still-missing links. Jobs persist so KOReader close/sleep can resume.
]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local SeriesGraph = require(plugin_path .. "xray_series_graph")
local Evidence = require(plugin_path .. "xray_evidence")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")
local utils = require(plugin_path .. "xray_utils")

local M = {}

local REQUEST_TIMEOUT = 180
local POLL_INTERVAL = 2
local PACING_SECONDS = 3
local MAX_PEOPLE = 80
local MAX_BATCH_PEOPLE = 16
local BATCH_OVERLAP = 4
local MAX_DESC = 700
local MAX_NOTES = 8000
local CHAPTER_TOAST_TIMEOUT = 8

local function t(self, key, fallback)
    if self.loc and self.loc.t then
        local val = self.loc:t(key)
        if val and val ~= "" and val ~= key then return val end
    end
    return fallback
end

local function notify(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 8 })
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

local function clip(s, n)
    s = trim(s):gsub("%s+", " ")
    if #s <= n then return s end
    return s:sub(1, n - 1) .. "…"
end

local function serialize_lua(obj)
    local chunks = {}
    local function serialize(value, indent, seen)
        seen = seen or {}
        local kind = type(value)
        if kind == "table" then
            if seen[value] then
                table.insert(chunks, "{}")
                return
            end
            seen[value] = true
            table.insert(chunks, "{\n")
            local child = indent .. "  "
            for k, v in pairs(value) do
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
            table.insert(chunks, string.format("%q", value))
        elseif kind == "number" or kind == "boolean" then
            table.insert(chunks, tostring(value))
        else
            table.insert(chunks, "nil")
        end
    end
    serialize(obj, "")
    return table.concat(chunks)
end

function M:getGraphAnalyzeJobPath(slug)
    if not slug or slug == "" then return nil end
    return DataStorage:getSettingsDir() .. "/xray/series/" .. slug .. ".analyze.lua"
end

function M:loadGraphAnalyzeJob(slug)
    local path = self:getGraphAnalyzeJobPath(slug)
    if not path then return nil end
    local data = utils.loadLuaTableFile and utils.loadLuaTableFile(path) or nil
    if type(data) == "table" then return data end
    return nil
end

local function slim_analyze_job(job)
    local batches = {}
    for i, batch in ipairs(job.batches or {}) do
        batches[i] = {
            book_index = batch.book_index,
            chapter_index = batch.chapter_index,
            title = batch.title,
            names = batch.names,
        }
    end
    return {
        slug = job.slug,
        series_name = job.series_name,
        book_index = job.book_index,
        chapter_index = job.chapter_index,
        page = job.page,
        full_book = job.full_book,
        batches = batches,
        batch_i = job.batch_i,
        added = job.added,
        paused = job.paused,
        running = job.running,
        pause_reason = job.pause_reason,
        character_name = job.character_name,
        updated_at = os.time(),
    }
end

function M:saveGraphAnalyzeJob(job)
    if type(job) ~= "table" or not job.slug then return false end
    local path = self:getGraphAnalyzeJobPath(job.slug)
    if not path then return false end
    if SeriesManager.ensureDirectory then
        SeriesManager:ensureDirectory(path)
    end
    job = slim_analyze_job(job)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    f:write("-- X-Ray relationship catch-up job\nreturn ")
    f:write(serialize_lua(job))
    f:write("\n")
    f:close()
    os.remove(path)
    return os.rename(tmp, path) and true or false
end

function M:clearGraphAnalyzeJob(slug)
    local path = self:getGraphAnalyzeJobPath(slug)
    if path then pcall(os.remove, path) end
end

function M:isGraphAnalyzeActive()
    local job = self._graph_analyze_job
    return job ~= nil and job.running == true and job.paused ~= true
end

function M:getGraphAnalyzeProgressText()
    local job = self._graph_analyze_job
    if not job then
        local slug = self._graph_analyze_slug
        if not slug and self.getCurrentSeriesInfo then
            local info = self:getCurrentSeriesInfo()
            slug = info and info.slug
        end
        job = slug and self:loadGraphAnalyzeJob(slug) or nil
    end
    if not job then
        return t(self, "graph_analyze", "Catch up missing relationships")
    end
    if job.paused then
        return t(self, "graph_analyze_paused_menu", "Relationship analysis paused")
    end
    local fmt = t(self, "graph_analyze_progress_batch", "X-Ray - Relationships: batch %s/%s")
    return fmt:format(tostring(job.batch_i or 1), tostring(job.batches and #job.batches or 0))
end

function M:cancelGraphAnalyze()
    local job = self._graph_analyze_job
    self._graph_analyze_job = nil
    if not job then return end
    job.cancelled = true
    job.running = false
    if job.timer then UIManager:unschedule(job.timer) end
    if job.pid and self.ai_helper and self.ai_helper.cancelAsyncChild then
        self.ai_helper:cancelAsyncChild(job.pid)
    end
    if job.result_file then pcall(os.remove, job.result_file) end
    if job.message then UIManager:close(job.message) end
    if job.slug then self:clearGraphAnalyzeJob(job.slug) end
end

function M:pauseGraphAnalyze(reason)
    local job = self._graph_analyze_job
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
    if job.message then
        UIManager:close(job.message)
        job.message = nil
    end
    self:saveGraphAnalyzeJob(job)
    if self.log then
        self:log("XRayPlugin: Relationship analysis paused" .. (reason and (": " .. tostring(reason)) or "."))
    end
end

function M:collectGraphAnalyzePeople(graph, ctx, store)
    store = store or SeriesGraph:new()
    ctx = ctx or {}
    local people = store:visiblePeople(graph, ctx)
    if #people > MAX_PEOPLE then
        local trimmed = {}
        for i = 1, MAX_PEOPLE do trimmed[i] = people[i] end
        people = trimmed
    end
    return people
end

function M:buildGraphAnalyzeManifest(people)
    local lines = {}
    for _, person in ipairs(people or {}) do
        local aliases = {}
        for _, alias in ipairs(person.aliases or {}) do
            if type(alias) == "string" and alias ~= "" then table.insert(aliases, alias) end
        end
        local bits = {
            person.id or "?",
            person.name or "?",
        }
        if #aliases > 0 then table.insert(bits, "aka " .. table.concat(aliases, ", ")) end
        if person.role and person.role ~= "" then table.insert(bits, person.role) end
        if person.occupation and person.occupation ~= "" then table.insert(bits, person.occupation) end
        if person.gender and person.gender ~= "" then table.insert(bits, person.gender) end
        local desc = person.description
        if type(desc) == "string" and desc ~= "" and desc ~= "---" then
            table.insert(bits, clip(desc, MAX_DESC))
        end
        table.insert(lines, "- " .. table.concat(bits, " | "))
    end
    return table.concat(lines, "\n")
end

function M:collectGraphAnalyzeBookText(ctx)
    -- Catch-up rereads cached sheets. Book text is optional context only.
    ctx = ctx or {}
    if not self.ui or not self.ui.document or not self.chapter_analyzer then return "" end
    return ""
end

local function character_chapter_index(character)
    local gate = character and character.visible_from
    return tonumber(gate and gate.chapter_index) or 1
end

function M:loadGraphAnalyzeBookCache(book, ctx)
    ctx = ctx or {}
    local current_file = self.ui and self.ui.document and self.ui.document.file
    if book and book.path and current_file and book.path == current_file then
        local live = self.book_data or {}
        return {
            characters = self.characters or live.characters or {},
            timeline = self.timeline or live.timeline or {},
            chapters_fetched = self.chapters_fetched or live.chapters_fetched or {},
            chapter_narratives = live.chapter_narratives or {},
            chapter_relations = live.chapter_relations or {},
        }
    end
    if book and book.path then
        if not self.cache_manager then
            local ok, CacheManager = pcall(require, plugin_path .. "xray_cachemanager")
            if ok and CacheManager then self.cache_manager = CacheManager:new() end
        end
        if self.cache_manager and self.cache_manager.loadCache then
            local ok, cache = pcall(function() return self.cache_manager:loadCache(book.path) end)
            if ok and type(cache) == "table" then return cache end
        end
    end
    if ctx.slug and self.series_manager and self.series_manager.loadSeriesCache then
        local series = self.series_manager:loadSeriesCache(ctx.slug)
        local stored = series and series.books and series.books[book and book.index]
        if type(stored) == "table" then return stored end
    end
    return { characters = {}, timeline = {} }
end

function M:listGraphAnalyzeChapters(cache, book_index, ctx)
    ctx = ctx or {}
    local chapters, seen = {}, {}
    local max_chapter = 9999
    if not ctx.full_book and tonumber(book_index) == tonumber(ctx.book_index) then
        max_chapter = tonumber(ctx.chapter_index) or 1
    end
    for _, ev in ipairs((cache and cache.timeline) or {}) do
        local title = ev and ev.chapter
        if type(title) == "string" and not title:find("^%[Book ") and not title:find("^%[Livre ") then
            local idx = tonumber(ev.chapter_index) or (#chapters + 1)
            if idx <= max_chapter and not seen[idx] then
                seen[idx] = true
                table.insert(chapters, {
                    chapter_index = idx,
                    title = title,
                    page = tonumber(ev.page),
                })
            end
        end
    end
    table.sort(chapters, function(a, b) return (a.chapter_index or 0) < (b.chapter_index or 0) end)
    local previous = tonumber(book_index) and tonumber(ctx.book_index) and tonumber(book_index) < tonumber(ctx.book_index)
    if previous then
        -- A finished volume is caught up once, at the last chapter where a
        -- character was actually introduced.
        local highest = 1
        for _, character in ipairs((cache and cache.characters) or {}) do
            local idx = tonumber(character.visible_from and character.visible_from.chapter_index)
            if idx and idx > highest then highest = idx end
        end
        local title = "Book " .. tostring(book_index or 1)
        for _, chapter in ipairs(chapters) do
            if (tonumber(chapter.chapter_index) or 0) <= highest then
                title = chapter.title or title
            end
        end
        return {{ chapter_index = highest, title = title }}
    end
    if #chapters == 0 then
        local highest = 1
        for _, character in ipairs((cache and cache.characters) or {}) do
            local idx = character_chapter_index(character)
            if idx > highest then highest = idx end
        end
        if highest > max_chapter then highest = max_chapter end
        table.insert(chapters, { chapter_index = highest, title = "Book " .. tostring(book_index or 1) })
    end
    return chapters
end

local function names_of(people)
    local names = {}
    for _, person in ipairs(people or {}) do
        if person and person.name then table.insert(names, person.name) end
    end
    return names
end

function M:peopleVisibleForAnalyzeChapter(graph, cache, book_index, chapter_index, ctx, store)
    store = store or SeriesGraph:new()
    ctx = ctx or {}
    local previous = tonumber(book_index) and tonumber(ctx.book_index) and tonumber(book_index) < tonumber(ctx.book_index)
    -- Previous volumes are fully read, but each chapter batch must stay limited
    -- to people already introduced by that chapter. full_book would pull the
    -- whole series cast into every earlier chapter.
    local gate_ctx = {
        book_index = book_index,
        chapter_index = chapter_index,
        full_book = false,
        page = (not previous) and ctx.page or nil,
    }
    local by_name = {}
    local people = {}
    local function add_person(person)
        if not person or not person.name then return end
        local key = person.name:lower()
        if by_name[key] then return end
        by_name[key] = true
        table.insert(people, person)
    end
    local function cache_sheet(character)
        return {
            name = character.name,
            aliases = character.aliases,
            role = character.role,
            occupation = character.occupation,
            gender = character.gender,
            description = character.description,
            visible_from = character.visible_from,
        }
    end
    -- Only people from this book's cache. Pulling the whole series graph into
    -- every chapter would recreate hundreds of overlapping AI batches.
    for _, character in ipairs((cache and cache.characters) or {}) do
        if character and character.name then
            local include = false
            if previous then
                include = character_chapter_index(character) <= (tonumber(chapter_index) or 1)
            elseif ctx.full_book then
                include = true
            elseif type(character.visible_from) == "table" then
                include = store:isGateVisible({
                    book_index = tonumber(character.visible_from.book_index) or tonumber(book_index),
                    chapter_index = character.visible_from.chapter_index,
                    page_hint = character.visible_from.page_hint or character.visible_from.page,
                }, gate_ctx)
            else
                -- Ungated current-book sheets are skipped: they are either already
                -- covered by previous volumes, or not yet safely introduced.
                include = false
            end
            if include then
                local resolved = store:findPersonForCharacter(graph, character)
                if resolved then
                    add_person(store:resolvePersonAt(resolved, gate_ctx) or resolved)
                else
                    add_person(cache_sheet(character))
                end
            end
        end
    end
    table.sort(people, function(a, b) return tostring(a.name or "") < tostring(b.name or "") end)
    return people
end

function M:splitGraphAnalyzePeople(people)
    people = people or {}
    if #people <= MAX_BATCH_PEOPLE then
        return { people }
    end
    local windows = {}
    local stride = math.max(1, MAX_BATCH_PEOPLE - BATCH_OVERLAP)
    local i = 1
    while i <= #people do
        local window = {}
        for j = i, math.min(#people, i + MAX_BATCH_PEOPLE - 1) do
            table.insert(window, people[j])
        end
        table.insert(windows, window)
        if i + MAX_BATCH_PEOPLE - 1 >= #people then break end
        i = i + stride
    end
    return windows
end

function M:buildGraphAnalyzeBatches(graph, ctx, store)
    store = store or SeriesGraph:new()
    ctx = ctx or {}
    local books = {}
    if self.listSeriesScanBooks then
        books = self:listSeriesScanBooks() or {}
    end
    if #books == 0 then
        table.insert(books, {
            index = tonumber(ctx.book_index) or 1,
            title = ctx.series_name,
            path = self.ui and self.ui.document and self.ui.document.file,
        })
    end
    local current_book = tonumber(ctx.book_index) or 1
    local batches = {}
    for _, book in ipairs(books) do
        local book_index = tonumber(book.index)
        if book_index and book_index <= current_book then
            local cache = self:loadGraphAnalyzeBookCache(book, ctx)
            local chapters = self:listGraphAnalyzeChapters(cache, book_index, ctx)
            for _, chapter in ipairs(chapters) do
                local people = self:peopleVisibleForAnalyzeChapter(
                    graph, cache, book_index, chapter.chapter_index, ctx, store)
                if #people >= 2 then
                    for _, window in ipairs(self:splitGraphAnalyzePeople(people)) do
                        if #window >= 2 then
                            table.insert(batches, {
                                book_index = book_index,
                                chapter_index = chapter.chapter_index,
                                title = chapter.title,
                                names = names_of(window),
                            })
                        end
                    end
                end
            end
        end
    end
    if #batches == 0 then
        local people = store:visiblePeople(graph, ctx)
        for _, window in ipairs(self:splitGraphAnalyzePeople(people)) do
            if #window >= 2 then
                table.insert(batches, {
                    book_index = current_book,
                    chapter_index = tonumber(ctx.chapter_index) or 1,
                    title = "Visible characters",
                    names = names_of(window),
                })
            end
        end
    end
    return batches
end

function M:resolveGraphAnalyzeBatchPeople(batch, graph, ctx, store)
    store = store or SeriesGraph:new()
    local people = {}
    for _, name in ipairs((batch and batch.names) or {}) do
        local person = store:resolvePersonRef(graph, name)
        if person then
            table.insert(people, store:resolvePersonAt(person, {
                book_index = batch.book_index or (ctx and ctx.book_index),
                chapter_index = batch.chapter_index or (ctx and ctx.chapter_index),
                full_book = ctx and ctx.full_book,
            }))
        else
            table.insert(people, { name = name })
        end
    end
    return people
end

function M:collectGraphAnalyzeCacheNotes(ctx, people)
    ctx = ctx or {}
    local notes = {}
    local wanted = {}
    for _, person in ipairs(people or {}) do
        if person and person.name then wanted[person.name:lower()] = true end
        for _, alias in ipairs(person.aliases or {}) do
            if type(alias) == "string" then wanted[alias:lower()] = true end
        end
    end
    local function consider(character, prefix)
        local name = character and character.name
        if type(name) ~= "string" then return end
        if next(wanted) and not wanted[name:lower()] then
            local hit = false
            for _, alias in ipairs(character.aliases or {}) do
                if type(alias) == "string" and wanted[alias:lower()] then hit = true; break end
            end
            if not hit then return end
        end
        local desc = character.description
        if self.resolveDescriptionForPage and not prefix then
            desc = self:resolveDescriptionForPage(character) or desc
        end
        if type(desc) == "string" and desc ~= "" and desc ~= "---" then
            table.insert(notes, "- " .. (prefix or "") .. name .. ": " .. clip(desc, MAX_DESC))
        end
    end

    for _, character in ipairs(self.characters or (self.book_data and self.book_data.characters) or {}) do
        local visible = true
        if self.isEntityVisibleAtCurrentPosition and not ctx.full_book then
            visible = self:isEntityVisibleAtCurrentPosition(character)
        end
        if visible then consider(character) end
    end

    if ctx.slug and self.series_manager and self.series_manager.loadSeriesCache then
        local cache = self.series_manager:loadSeriesCache(ctx.slug)
        local books = cache and cache.books
        local current = tonumber(ctx.book_index) or 1
        if type(books) == "table" then
            for idx, book in pairs(books) do
                local n = tonumber(idx)
                if n and n <= current and type(book) == "table" then
                    if n < current or ctx.full_book then
                        for _, character in ipairs(book.characters or {}) do
                            consider(character, string.format("[Book %s] ", tostring(n)))
                        end
                    end
                end
            end
        end
    end
    local joined = table.concat(notes, "\n")
    if #joined > MAX_NOTES then
        joined = joined:sub(1, MAX_NOTES)
    end
    return joined
end

function M:collectGraphAnalyzeExistingRelations(graph, people, ctx, store)
    store = store or SeriesGraph:new()
    local ids = {}
    for _, person in ipairs(people or {}) do
        if person.id then ids[person.id] = person.name or person.id end
    end
    local lines = {}
    for id, name in pairs(ids) do
        for _, row in ipairs(store:listRelations(graph, id, ctx) or {}) do
            -- Deduced degrees follow from the parent links and would only bloat the prompt.
            local stated = not row.derived or row.role == "sibling" or row.role == "half_sibling"
                or row.role == "grandparent" or row.role == "grandchild"
            if ids[row.other_id] and stated then
                local role = tostring(row.pair_label or row.role or row.kind)
                local lang = ctx and ctx.language
                if lang and store.relationLanguage then
                    lang = store:relationLanguage(graph, ctx)
                end
                local flag = ""
                if lang and role ~= "" then
                    local RelationLabels = require(plugin_path .. "xray_relation_labels")
                    if RelationLabels.needsLanguage(role, lang) then
                        flag = " [label is not in the output language; rewrite it]"
                    end
                end
                table.insert(lines, string.format("- %s — %s — %s%s", name, role, ids[row.other_id], flag))
            end
        end
    end
    if #lines == 0 then return "(none yet)" end
    table.sort(lines)
    return table.concat(lines, "\n")
end

function M:buildGraphAnalyzePrompt(people, ctx, book_text, cache_notes, extra)
    ctx = ctx or {}
    extra = extra or {}
    local helper = self.ai_helper
    local title = (self.book_data and (self.book_data.title or self.book_data.book_title)) or ctx.series_name or "Book"
    local series = ctx.series_name or ""
    local spoiler_line
    if ctx.full_book then
        spoiler_line = "Spoiler mode: full book. You may use the supplied notes through the end of this volume."
    else
        spoiler_line = string.format(
            "Spoiler-free mode: use ONLY facts visible at book %s, chapter %s, page %s. Ignore later events.",
            tostring(extra.book_index or ctx.book_index or 1),
            tostring(extra.chapter_index or ctx.chapter_index or 1),
            tostring(ctx.page or 1))
    end

    local prompt = table.concat({
        "You extract relationships for a series character graph.",
        "This is a CATCH-UP pass: propose still-missing links, and rewrite stored labels that are not in the output language.",
        "Book: " .. tostring(title),
        "Series: " .. tostring(series),
        extra.title and ("Chapter batch: " .. tostring(extra.title)) or "",
        spoiler_line,
        "",
        "KNOWN PEOPLE (use these exact names or ids; do NOT invent new people):",
        self:buildGraphAnalyzeManifest(people),
        "",
        "ALREADY KNOWN RELATIONSHIPS (do not repeat these, except to rewrite a label that is not in the output language):",
        extra.existing_relations or "(none yet)",
        "",
        "CACHE NOTES / CHARACTER SHEETS:",
        (cache_notes and cache_notes ~= "") and cache_notes or "(none)",
        "",
        "BOOK TEXT:",
        (book_text and book_text ~= "") and book_text or "(no book text; use cached character sheets only)",
        "",
        "RULES:",
        "- Return relationships ONLY among the known people listed above.",
        "- Propose only links that are still missing from ALREADY KNOWN RELATIONSHIPS.",
        "- If a known pair has no pair label, or a directed pair is missing the reverse role, return that missing label or reciprocal for the existing pair. Do not invent a new relationship.",
        "- If a known role, reciprocal, or pair label is not written in the output language, return that same pair again with rela, reciprocal, and label rewritten in the output language. Keep the meaning. Do not invent a new relationship.",
        "- Return every blood and family link the cached sheets state in so many words. Never deduce one.",
        "- Distinguish blood/family (kind=FAM) from other links (kind=ASSO).",
        "- FAM type must be one of: spouse, parent, child, sibling, grandparent, grandchild, uncle, aunt, niece, nephew, cousin.",
        "- For parent, `from` is the parent and `to` is the child.",
        "- For child, `from` is the child and `to` is the parent.",
        "- For grandparent, `from` is the grandparent and `to` is the grandchild.",
        "- For uncle or aunt, `from` is the uncle or aunt and `to` is the niece or nephew.",
        "- ASSO needs a short rela: the role of `from` toward `to`, a few words, written in the output language, plus a note or quote that makes the link concrete. Name roles such as ally, rival, mentor, or servant in that language, never as English words unless the output language is English.",
        "- If `to` has a different role toward `from`, put that other role in `reciprocal`. Leave reciprocal empty when both directions use the same name, including gendered pairs such as amant/amante.",
        "- Write one relation object per pair. Never join the two directions into one rela. Use \" / \" only for several aspects of the same pair, for example \"amis / amants\".",
        "- Every relation needs a `label`: one short undirected phrase for the pair, in the output language, when the pair is named the same both ways.",
        "- For a directed pair whose two roles differ, label may stay empty.",
        "- The label and the roles must match the supplied notes. Do not invent an aspect, and do not write two directional sentences.",
        "- Attach visible_from.book_index and visible_from.chapter_index when you can.",
        "- Every new link needs a `quote`: 5 to 30 consecutive words copied exactly from the notes or the book text above. A program looks it up and throws the link away when it is not there.",
        "- Skip uncertain guesses. Other links are welcome only when they are real and evidenced.",
        "",
        "Return ONLY JSON of this shape:",
        '{"relations":[{"kind":"ASSO","type":"asso","from":"Name A","to":"Name B","rela":"role in the output language","reciprocal":"","label":"pair phrase in the output language","note":"","quote":"","visible_from":{"book_index":1,"chapter_index":1}},{"kind":"FAM","type":"sibling","from":"Name A","to":"Name B","rela":"","reciprocal":"","label":"pair phrase in the output language","note":"","quote":"","visible_from":{"book_index":1,"chapter_index":1}}]}',
    }, "\n")

    if helper and helper.relationLanguageInstruction then
        prompt = prompt .. "\n\n" .. helper:relationLanguageInstruction()
    end
    if helper and helper.getTargetLanguageMandate then
        prompt = prompt .. "\n\n" .. helper:getTargetLanguageMandate()
    end
    if helper and helper.sanitize_utf8 then
        prompt = helper:sanitize_utf8(prompt)
    end
    return prompt
end

function M:parseGraphAnalyzePayload(data)
    if type(data) ~= "table" then return nil end
    if type(data.relations) == "table" then return data end
    if type(data.families) == "table" or type(data.associations) == "table" then return data end
    return nil
end

-- Without a passage of the notes that says so, a new link is a guess. Pairs already linked may
-- come back to have their label rewritten.
function M:keepProvenRelations(payload, graph, store, index)
    if type(payload) ~= "table" or type(payload.relations) ~= "table" or not index then return end
    local kept = {}
    for _, item in ipairs(payload.relations) do
        if type(item) == "table" then
            local a = store:resolvePersonRef(graph, item.from_id or item.from)
            local b = store:resolvePersonRef(graph, item.to_id or item.to)
            local known = a and b and a ~= b and #store:linksBetween(graph, a.id, b.id) > 0
            if known or Evidence.hasQuote(index, item.quote) then
                table.insert(kept, item)
            elseif self.log then
                self:log("XRayPlugin: Not kept, no proof in the notes: " .. tostring(item.from) .. " — " .. tostring(item.to))
            end
        end
    end
    payload.relations = kept
end

function M:applyGraphAnalyzeResult(data, character, opts)
    local payload = self:parseGraphAnalyzePayload(data)
    if not payload then
        notify(t(self, "graph_analyze_failed", "The relationship analysis could not be read."))
        return false
    end
    local graph, ctx, store = self:syncSeriesGraphFromBook()
    local stats = store:mergeAnalyzedRelations(graph, payload, ctx)
    store:save(ctx.slug, graph)
    self._series_graph = graph
    self._series_graph_ctx = ctx

    local added = tonumber(stats.added) or 0
    if added == 0 then
        notify(t(self, "graph_analyze_none", "No new relationships were found among the known characters."))
    else
        notify((t(self, "graph_analyze_done", "Added %d relationship(s) to the series graph.")):format(added))
    end
    if character and self.showCharacterRelationships then
        UIManager:nextTick(function()
            self:showCharacterRelationships(character, opts)
        end)
    end
    return true, stats
end

function M:_graphAnalyzeBusy()
    if self.isSeriesScanActive and self:isSeriesScanActive() then return true end
    if self.is_sequential_scan_active then return true end
    if self.bg_fetch_active then return true end
    return false
end

function M:_graphAnalyzeFinish(job, success, err)
    job.running = false
    if success then
        self:clearGraphAnalyzeJob(job.slug)
        self._graph_analyze_job = nil
        local added = tonumber(job.added) or 0
        if added == 0 then
            notify(t(self, "graph_analyze_none", "No new relationships were found among the known characters."))
        else
            notify((t(self, "graph_analyze_done", "Added %d relationship(s) to the series graph.")):format(added))
        end
        if job.character and self.showCharacterRelationships then
            UIManager:nextTick(function()
                self:showCharacterRelationships(job.character, job.opts)
            end)
        end
    else
        job.paused = true
        self:saveGraphAnalyzeJob(job)
        notify((t(self, "graph_analyze_error", "Relationship analysis failed: %s")):format(tostring(err or "error")))
    end
end

function M:_graphAnalyzeProcess(job)
    if self.destroyed or not job or job.paused or not job.running then return end
    if utils.isLowMemory and utils:isLowMemory() then
        collectgarbage("collect")
        if utils:isLowMemory() then
            self:pauseGraphAnalyze("low memory")
            self:showGraphAnalyzePausedDialog("low memory")
            return
        end
    end
    if self:_graphAnalyzeBusy() then
        job.timer = UIManager:scheduleIn(3, function() self:_graphAnalyzeProcess(job) end)
        return
    end

    local batch = job.batches and job.batches[job.batch_i or 1]
    if not batch then
        self:_graphAnalyzeFinish(job, true)
        return
    end

    discreet(self:getGraphAnalyzeProgressText())
    local graph, ctx, store = self:loadOrCreateSeriesGraph()
    local lang = (self.loc and self.loc.getLanguage and self.loc:getLanguage())
        or (self.ai_helper and self.ai_helper.getEffectiveOutputLanguage and self.ai_helper:getEffectiveOutputLanguage())
        or "fr"
    ctx.language = lang
    if store.relocalizeRelationLabels then
        local rewritten = store:relocalizeRelationLabels(graph, lang)
        if rewritten and rewritten > 0 then
            store:save(ctx.slug, graph)
            self._series_graph = graph
        end
    end
    local people = self:resolveGraphAnalyzeBatchPeople(batch, graph, ctx, store)
    if #people < 2 then
        job.batch_i = (job.batch_i or 1) + 1
        self:saveGraphAnalyzeJob(job)
        job.timer = UIManager:scheduleIn(0.1, function() self:_graphAnalyzeProcess(job) end)
        return
    end

    local batch_ctx = {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = batch.book_index,
        chapter_index = batch.chapter_index,
        page = ctx.page,
        language = lang,
        full_book = ctx.full_book and tonumber(batch.book_index) < tonumber(ctx.book_index),
    }
    if not ctx.full_book and tonumber(batch.book_index) == tonumber(ctx.book_index) then
        batch_ctx.full_book = false
    elseif tonumber(batch.book_index) < tonumber(ctx.book_index) then
        batch_ctx.full_book = true
    end

    local cache_notes = self:collectGraphAnalyzeCacheNotes(batch_ctx, people)
    local existing = self:collectGraphAnalyzeExistingRelations(graph, people, batch_ctx, store)
    job.notes_index = Evidence.index(cache_notes)
    local prompt = self:buildGraphAnalyzePrompt(people, batch_ctx, "", cache_notes, {
        title = batch.title,
        book_index = batch.book_index,
        chapter_index = batch.chapter_index,
        existing_relations = existing,
    })
    local helper = self.ai_helper
    local request = helper and helper.buildComprehensiveRequest and helper:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not request then
        self:_graphAnalyzeFinish(job, false, "could not build AI request")
        return
    end

    local result_file = DataStorage:getSettingsDir() .. "/xray/graph_analyze_" .. tostring(os.time()) .. ".json"
    local pid, err_code, err_msg = helper:makeRequestAsync(request, result_file)
    if not pid then
        if err_code == "error_busy" then
            job.timer = UIManager:scheduleIn(2, function() self:_graphAnalyzeProcess(job) end)
            return
        end
        self:_graphAnalyzeFinish(job, false, err_msg or err_code or "AI request failed")
        return
    end

    job.pid = pid
    job.result_file = result_file
    local start_t = os.time()

    local function poll()
        if self.destroyed or not job.running or job.paused then return end
        local data, p_err = helper:checkAsyncResult(result_file, pid)
        if data == nil then
            if os.time() - start_t < REQUEST_TIMEOUT then
                job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll)
            else
                pcall(os.remove, result_file)
                if helper.cancelAsyncChild then helper:cancelAsyncChild(pid) end
                job.pid = nil
                self:_graphAnalyzeFinish(job, false, "AI request timed out")
            end
            return
        end
        pcall(os.remove, result_file)
        job.pid = nil
        job.result_file = nil
        if type(data) ~= "table" then
            job.retries = (job.retries or 0) + 1
            if job.retries <= 2 then
                job.timer = UIManager:scheduleIn(5, function() self:_graphAnalyzeProcess(job) end)
            else
                job.retries = 0
                job.batch_i = (job.batch_i or 1) + 1
                self:saveGraphAnalyzeJob(job)
                job.timer = UIManager:scheduleIn(PACING_SECONDS, function() self:_graphAnalyzeProcess(job) end)
            end
            if self.log then
                self:log("XRayPlugin: Relationship catch-up batch failed: " .. tostring(p_err))
            end
            return
        end

        job.retries = 0
        local payload = self:parseGraphAnalyzePayload(data) or { relations = {} }
        self:keepProvenRelations(payload, graph, store, job.notes_index)
        local stamped = store:stampChapterRelationGates(payload.relations or {}, {
            book_index = batch.book_index,
            chapter_index = batch.chapter_index,
        })
        local previous = tonumber(batch.book_index) and tonumber(ctx.book_index) and tonumber(batch.book_index) < tonumber(ctx.book_index)
        store:feedFromBook(graph, { characters = people }, {
            slug = ctx.slug,
            series_name = ctx.series_name,
            book_index = batch.book_index,
            chapter_index = batch.chapter_index,
        })
        local merge_ctx = {
            book_index = batch.book_index,
            chapter_index = batch.chapter_index,
            language = lang,
            require_visible = not previous,
            full_book = previous and true or false,
        }
        local stats = store:mergeAnalyzedRelations(graph, { relations = stamped }, merge_ctx)
        store:save(ctx.slug, graph)
        self._series_graph = graph
        if self.listSeriesScanBooks then
            for _, book in ipairs(self:listSeriesScanBooks() or {}) do
                if tonumber(book.index) == tonumber(batch.book_index) and book.path then
                    local current_file = self.ui and self.ui.document and self.ui.document.file
                    local cache
                    if current_file and book.path == current_file and type(self.book_data) == "table" then
                        cache = self.book_data
                    else
                        if not self.cache_manager then
                            local ok, CacheManager = pcall(require, plugin_path .. "xray_cachemanager")
                            if ok and CacheManager then self.cache_manager = CacheManager:new() end
                        end
                        if self.cache_manager and self.cache_manager.loadCache then
                            cache = self.cache_manager:loadCache(book.path)
                        end
                    end
                    if type(cache) == "table" then
                        cache.chapter_relations = cache.chapter_relations or {}
                        local key = tostring(batch.book_index or 0) .. ":" .. tostring(batch.chapter_index or 0)
                        cache.chapter_relations[key] = stamped
                        if self.saveSeriesScanCache then
                            self:saveSeriesScanCache(book.path, cache)
                        elseif self.cache_manager and self.cache_manager.saveCache then
                            self.cache_manager:saveCache(book.path, cache)
                        end
                    end
                    break
                end
            end
        end
        job.added = (job.added or 0) + (tonumber(stats.added) or 0)
        job.batch_i = (job.batch_i or 1) + 1
        self:saveGraphAnalyzeJob(job)
        job.timer = UIManager:scheduleIn(PACING_SECONDS, function() self:_graphAnalyzeProcess(job) end)
    end

    job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll)
end

function M:startGraphAnalyze(character, opts)
    local helper = self.ai_helper
    if not helper then return false end
    if (helper.hasApiKey and not helper:hasApiKey()) or not utils:isSilentNetworkAvailable() then
        notify(t(self, "graph_analyze_offline", "Relationship analysis needs a connection and an API key."))
        return false
    end
    if self:isGraphAnalyzeActive() then
        notify(t(self, "graph_analyze_busy", "Relationship analysis is already running."))
        return false
    end
    if self.isSeriesScanActive and self:isSeriesScanActive() then
        notify(t(self, "graph_analyze_busy", "X-Ray is busy with another request. Try again shortly."))
        return false
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end

    local graph, ctx, store = self:syncSeriesGraphFromBook()
    local people = store:visiblePeople(graph, ctx)
    if #people < 2 then
        notify(t(self, "graph_analyze_no_people", "Need at least two visible characters before analyzing relationships."))
        return false
    end
    if self.stopBackgroundAIForManualRequest and not self:stopBackgroundAIForManualRequest() then
        notify(t(self, "graph_analyze_busy", "X-Ray is busy with another request. Try again shortly."))
        return false
    end

    local job = self._graph_analyze_job
    if not job or not job.batches or #job.batches == 0 or job.slug ~= ctx.slug then
        local batches = self:buildGraphAnalyzeBatches(graph, ctx, store)
        if #batches == 0 then
            notify(t(self, "graph_analyze_no_people", "Need at least two visible characters before analyzing relationships."))
            return false
        end
        job = {
            slug = ctx.slug,
            series_name = ctx.series_name,
            book_index = ctx.book_index,
            chapter_index = ctx.chapter_index,
            page = ctx.page,
            full_book = ctx.full_book,
            batches = batches,
            batch_i = 1,
            added = 0,
        }
    end
    job.running = true
    job.paused = false
    job.character = character
    job.opts = opts
    job.character_name = character and character.name or job.character_name
    self._graph_analyze_job = job
    self._graph_analyze_slug = job.slug
    self:saveGraphAnalyzeJob(job)
    notify(t(self, "graph_analyze_started", "X-Ray - Relationship catch-up started in the background."))
    UIManager:scheduleIn(0.1, function() self:_graphAnalyzeProcess(job) end)
    return true
end

function M:resumeGraphAnalyze()
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo()
    local slug = (info and info.slug) or self._graph_analyze_slug
    local job = self._graph_analyze_job or (slug and self:loadGraphAnalyzeJob(slug))
    if not job then
        notify(t(self, "graph_analyze_nothing_to_resume", "No paused relationship analysis to resume."))
        return false
    end
    job.paused = false
    self._graph_analyze_job = job
    return self:startGraphAnalyze(job.character, job.opts)
end

function M:getGraphAnalyzePausedInstructions()
    local fmt = t(self, "graph_analyze_paused_dialog",
        "You can resume the analysis now, or later as follows:\n1. Tap the top of the screen to open the KOReader menu.\n2. Tap the tools tab (wrench icon).\n3. Tap %s.\n4. Tap %s.\n5. Tap %s.\n6. Tap %s.")
    return fmt:format(
        t(self, "menu_xray", "X-Ray"),
        t(self, "menu_series", "Series"),
        t(self, "graph_analyze", "Catch up missing relationships"),
        t(self, "graph_analyze_resume", "Resume")
    )
end

function M:showGraphAnalyzePausedDialog(reason)
    if self._graph_analyze_paused_dialog then
        UIManager:close(self._graph_analyze_paused_dialog)
        self._graph_analyze_paused_dialog = nil
    end
    local title
    if reason == "low memory" or reason == "critical memory reclaim" then
        title = t(self, "graph_analyze_low_memory", "X-Ray - Relationship analysis paused: device memory is low.")
    else
        title = t(self, "graph_analyze_paused", "X-Ray - Relationship analysis paused")
    end
    local dialog
    dialog = ButtonDialog:new{
        title = title .. "\n\n" .. self:getGraphAnalyzePausedInstructions(),
        buttons = {
            {
                {
                    text = t(self, "graph_analyze_resume_now", "Resume analysis"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(dialog)
                        self._graph_analyze_paused_dialog = nil
                        self:resumeGraphAnalyze()
                    end,
                },
                {
                    text = t(self, "close", "Close"),
                    callback = function()
                        UIManager:close(dialog)
                        self._graph_analyze_paused_dialog = nil
                    end,
                },
            },
        },
    }
    self._graph_analyze_paused_dialog = dialog
    UIManager:show(dialog)
end

function M:showGraphAnalyzeStatus()
    local job = self._graph_analyze_job
    local progress = self:getGraphAnalyzeProgressText()
    local dialog
    local buttons = {}
    if job and job.running and not job.paused then
        table.insert(buttons, {{
            text = t(self, "graph_analyze_pause", "Pause"),
            callback = function()
                UIManager:close(dialog)
                self:pauseGraphAnalyze("user")
                self:showGraphAnalyzePausedDialog("user")
            end,
        }})
    else
        table.insert(buttons, {{
            text = t(self, "graph_analyze_resume", "Resume"),
            callback = function()
                UIManager:close(dialog)
                self:resumeGraphAnalyze()
            end,
        }})
    end
    table.insert(buttons, {{
        text = t(self, "graph_analyze_cancel", "Cancel analysis"),
        callback = function()
            UIManager:close(dialog)
            self:cancelGraphAnalyze()
            notify(t(self, "graph_analyze_cancelled", "X-Ray - Relationship analysis cancelled."))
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

function M:confirmGraphAnalyze(character, opts)
    if self:isGraphAnalyzeActive() or (self._graph_analyze_job and self._graph_analyze_job.paused) then
        self:showGraphAnalyzeStatus()
        return
    end
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo()
    if info and info.slug then
        local saved = self:loadGraphAnalyzeJob(info.slug)
        if saved and saved.batches and #saved.batches > 0 then
            self._graph_analyze_job = saved
            self._graph_analyze_slug = info.slug
            self:showGraphAnalyzeStatus()
            return
        end
    end

    local ConfirmBox = require("ui/widget/confirmbox")
    local graph, ctx, store = self:syncSeriesGraphFromBook()
    local people = store:visiblePeople(graph, ctx)
    local batches = self:buildGraphAnalyzeBatches(graph, ctx, store)
    UIManager:show(ConfirmBox:new{
        text = (t(self, "graph_analyze_confirm",
            "Catch up missing relationships among %d known characters by rereading cached sheets in %d batch(es), up to your reading position?")):format(#people, #batches),
        ok_text = t(self, "graph_analyze", "Catch up missing relationships"),
        ok_callback = function()
            self:startGraphAnalyze(character, opts)
        end,
    })
end

local function pair_sheet(person)
    if not person then return "" end
    local bits = { person.name or "?" }
    if person.role and person.role ~= "" then table.insert(bits, "role: " .. person.role) end
    if person.occupation and person.occupation ~= "" then table.insert(bits, "occupation: " .. person.occupation) end
    local aliases = {}
    for _, alias in ipairs(person.aliases or {}) do
        if type(alias) == "string" and alias ~= "" then table.insert(aliases, alias) end
    end
    if #aliases > 0 then table.insert(bits, "aka " .. table.concat(aliases, ", ")) end
    if person.description and person.description ~= "" and person.description ~= "---" then
        table.insert(bits, clip(person.description, 1200))
    end
    return table.concat(bits, " | ")
end

function M:collectPairCacheNotes(person, other, ctx)
    ctx = ctx or {}
    local notes = {
        "PERSON A: " .. pair_sheet(person),
        "PERSON B: " .. pair_sheet(other),
    }
    local names = {
        norm_name = {},
    }
    local function remember(p)
        if p and p.name then names.norm_name[tostring(p.name):lower()] = true end
        for _, alias in ipairs((p and p.aliases) or {}) do
            if type(alias) == "string" then names.norm_name[alias:lower()] = true end
        end
    end
    remember(person)
    remember(other)
    local function mentions_pair(text)
        text = tostring(text or ""):lower()
        local hit_a, hit_b = false, false
        if person and person.name and text:find(person.name:lower(), 1, true) then hit_a = true end
        if other and other.name and text:find(other.name:lower(), 1, true) then hit_b = true end
        return hit_a or hit_b
    end
    local cache = self.book_data or {}
    for _, ev in ipairs(cache.timeline or self.timeline or {}) do
        if type(ev) == "table" and mentions_pair((ev.event or "") .. " " .. (ev.chapter or "")) then
            table.insert(notes, "- Timeline: " .. clip(ev.event or "", 400))
        end
    end
    for _, narrative in pairs(cache.chapter_narratives or {}) do
        if type(narrative) == "table" then
            for _, moment in ipairs(narrative.moments or {}) do
                local blob = table.concat({ moment.label or "", moment.summary or "", table.concat(moment.characters or {}, ", ") }, " ")
                if mentions_pair(blob) then
                    table.insert(notes, "- Scene: " .. clip(blob, 400))
                end
            end
        end
    end
    return table.concat(notes, "\n")
end

function M:buildPairRelationPrompt(person, other, ctx, notes)
    ctx = ctx or {}
    local helper = self.ai_helper
    local prompt = table.concat({
        "You determine the relationship between two known characters.",
        "Use ONLY the cached notes below. Do not use outside knowledge.",
        "Do not use unread book text. These notes come from the X-Ray cache up to the current reading position.",
        "Series: " .. tostring(ctx.series_name or ""),
        string.format("Reading position: book %s, chapter %s, page %s.",
            tostring(ctx.book_index or 1), tostring(ctx.chapter_index or 1), tostring(ctx.page or 1)),
        "",
        "CACHED NOTES:",
        notes or "(none)",
        "",
        "RULES:",
        "- Return a relationship ONLY between these two people: " .. tostring(person and person.name) .. " and " .. tostring(other and other.name) .. ".",
        "- If the notes establish a blood or family link, return it. FAM type must be one of: spouse, parent, child, sibling, grandparent, grandchild, uncle, aunt, niece, nephew, cousin.",
        "- For parent, `from` is the parent and `to` is the child.",
        "- For grandparent, `from` is the grandparent and `to` is the grandchild.",
        "- For uncle or aunt, `from` is the uncle or aunt and `to` is the niece or nephew.",
        "- Other links use kind=ASSO and a short rela: the role of `from` toward `to`, plus a note or quote that makes the link concrete.",
        "- If the other person has a different role in return, put that role in `reciprocal`. Leave reciprocal empty when both directions use the same name.",
        "- Write one relation object per pair. Never join the two directions into one rela. Use \" / \" only for several aspects of the same pair.",
        "- Every relation needs a `label`: one short undirected phrase for the pair, in the output language, when the pair is named the same both ways.",
        "- Write rela, reciprocal, and label in the output language. Do not use English role words unless the output language is English.",
        "- For a directed pair whose two roles differ, label may stay empty.",
        "- If the pair has more than one real aspect, join them with \" / \".",
        "- Every link needs a `quote`: 5 to 30 consecutive words copied exactly from the notes above. A program looks it up and throws the link away when it is not there.",
        "- If the notes do not establish a real link, return {\"relations\":[]}.",
        "- Do NOT invent a link.",
        "",
        "Return ONLY JSON of this shape:",
        '{"relations":[{"kind":"FAM","type":"grandparent","from":"Name A","to":"Name B","rela":"","reciprocal":"","label":"pair phrase in the output language","note":"","quote":""},{"kind":"ASSO","type":"asso","from":"Name A","to":"Name B","rela":"role in the output language","reciprocal":"","label":"","note":"","quote":""}]}',
    }, "\n")
    if helper and helper.relationLanguageInstruction then
        prompt = prompt .. "\n\n" .. helper:relationLanguageInstruction()
    end
    if helper and helper.getTargetLanguageMandate then
        prompt = prompt .. "\n\n" .. helper:getTargetLanguageMandate()
    end
    if helper and helper.sanitize_utf8 then
        prompt = helper:sanitize_utf8(prompt)
    end
    return prompt
end

function M:determineRelationWithAI(character, person, other, opts)
    local helper = self.ai_helper
    if not helper then return false end
    if (helper.hasApiKey and not helper:hasApiKey()) or not utils:isSilentNetworkAvailable() then
        notify(t(self, "graph_analyze_offline", "Relationship analysis needs a connection and an API key."))
        return false
    end
    if self._graph_analyze_busy and self:_graphAnalyzeBusy() then
        notify(t(self, "graph_analyze_busy", "X-Ray is busy with another request. Try again shortly."))
        return false
    end
    if self.isSeriesScanActive and self:isSeriesScanActive() then
        notify(t(self, "graph_analyze_busy", "X-Ray is busy with another request. Try again shortly."))
        return false
    end
    if self.applyLanguageLogic then pcall(function() self:applyLanguageLogic() end) end

    local graph, ctx, store = self:syncSeriesGraphFromBook()
    person = store:resolvePersonAt(person, ctx) or person
    other = store:resolvePersonAt(other, ctx) or other
    local notes = self:collectPairCacheNotes(person, other, ctx)
    local prompt = self:buildPairRelationPrompt(person, other, ctx, notes)
    local request = helper.buildComprehensiveRequest and helper:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not request then
        notify(t(self, "graph_determine_ai_failed", "The link could not be determined."))
        return false
    end

    notify(t(self, "graph_determine_ai_progress", "AI is reading the cached sheets for this link…"), 4)
    local result_file = DataStorage:getSettingsDir() .. "/xray/graph_pair_" .. tostring(os.time()) .. ".json"
    local pid, err_code, err_msg = helper:makeRequestAsync(request, result_file, { wait = true })
    if not pid then
        notify(t(self, "graph_determine_ai_failed", "The link could not be determined.") .. " " .. tostring(err_msg or err_code or ""))
        return false
    end

    local start_t = os.time()
    local function poll()
        if self.destroyed then return end
        local data, p_err = helper:checkAsyncResult(result_file, pid)
        if data == nil then
            if os.time() - start_t < REQUEST_TIMEOUT then
                UIManager:scheduleIn(POLL_INTERVAL, poll)
            else
                pcall(os.remove, result_file)
                if helper.cancelAsyncChild then helper:cancelAsyncChild(pid) end
                notify(t(self, "graph_determine_ai_failed", "The link could not be determined."))
            end
            return
        end
        pcall(os.remove, result_file)
        local payload = self:parseGraphAnalyzePayload(data)
        if payload then self:keepProvenRelations(payload, graph, store, Evidence.index(notes)) end
        local relations = payload and (payload.relations or {}) or {}
        if type(data) ~= "table" or not payload then
            notify(t(self, "graph_determine_ai_failed", "The link could not be determined."))
            return
        end
        if #relations == 0 then
            notify(t(self, "graph_determine_ai_none", "The cache does not establish a real link between these two characters."))
            if self.showCharacterRelationships then self:showCharacterRelationships(character, opts) end
            return
        end
        store:forgetRemovals(graph, person.id, other.id)
        ctx.reader_request = true
        local stats = store:mergeAnalyzedRelations(graph, { relations = relations }, ctx)
        ctx.reader_request = nil
        store:save(ctx.slug, graph)
        self._series_graph = graph
        if (tonumber(stats.added) or 0) == 0 and (tonumber(stats.duplicates) or 0) == 0 then
            notify(t(self, "graph_determine_ai_none", "The cache does not establish a real link between these two characters."))
        else
            notify(t(self, "graph_determine_ai_done", "Link added from the cached sheets."))
        end
        if self.showCharacterRelationships then
            UIManager:nextTick(function()
                self:showCharacterRelationships(character, opts)
            end)
        end
    end
    UIManager:scheduleIn(POLL_INTERVAL, poll)
    return true
end

function M:onGraphAnalyzeReaderReady()
    local info = self.getCurrentSeriesInfo and self:getCurrentSeriesInfo()
    if not info or not info.slug then return end
    self._graph_analyze_slug = info.slug
    local job = self:loadGraphAnalyzeJob(info.slug)
    if job and job.batches and #job.batches > 0 then
        job.running = false
        job.paused = true
        self._graph_analyze_job = job
        UIManager:scheduleIn(0.8, function()
            if self.destroyed then return end
            if self._graph_analyze_job and self._graph_analyze_job.paused then
                self:showGraphAnalyzePausedDialog(job.pause_reason)
            end
        end)
    end
end

return M
