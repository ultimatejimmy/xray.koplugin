--[[
    xray_graph_ui.lua
    Richer character sheet actions, relationship list, and GEDCOM export/open/share.
]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local logger = require("logger")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local SeriesGraph = require(plugin_path .. "xray_series_graph")
local Gedcom = require(plugin_path .. "xray_gedcom")
local RichFields = require(plugin_path .. "xray_rich_fields")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")
local utils = require(plugin_path .. "xray_utils")
local XRayLogger = require(plugin_path .. "xray_logger")

local M = {}

local function trace(msg)
    pcall(function()
        XRayLogger:log("xray: " .. tostring(msg))
        XRayLogger:flush()
    end)
end

local function t(self, key, fallback)
    if self.loc and self.loc.t then
        local val = self.loc:t(key)
        if val and val ~= "" and val ~= key then return val end
    end
    return fallback
end

local function present(val)
    return type(val) ~= "nil" and val ~= "" and val ~= false
end

local function graph_store()
    return SeriesGraph:new()
end

function M:getSeriesGraphStore()
    if not self._series_graph_store then
        self._series_graph_store = graph_store()
    end
    return self._series_graph_store
end

function M:resolveSeriesGraphIdentity()
    local info
    if self.getCurrentSeriesInfo then
        info = self:getCurrentSeriesInfo()
    end
    if (not info or not info.slug) and self.series_manager and self.book_data then
        local props = self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps() or {}
        local title = utils.sanitizeMetadata and utils:sanitizeMetadata(props.title) or props.title
        local author = utils.sanitizeMetadata and utils:sanitizeMetadata(props.authors) or props.authors
        info = self.series_manager:getSeriesInfo(self.book_data, props, title, author)
    end
    if info and info.slug and info.slug ~= "" and info.slug ~= "series" then
        local doc_file = self.ui and self.ui.document and self.ui.document.file
        local cached = tonumber(self.book_data and self.book_data.series_index)
        -- The series file is several megabytes. A known book index must not
        -- reparse it on every page turn or chapter change.
        local mapped = nil
        if not cached and self.series_manager and self.series_manager.seriesIndexForPath then
            mapped = self.series_manager:seriesIndexForPath(info.slug, doc_file)
        end
        local index = cached or mapped
        if not index and info.has_explicit_index then
            index = tonumber(info.index)
        end
        return info.slug, info.name or info.slug, index or tonumber(info.index) or 1
    end

    local title = (self.book_data and (self.book_data.series or self.book_data.title or self.book_data.book_title))
        or (self.ui and self.ui.document and self.ui.document.getProps and (self.ui.document:getProps() or {}).title)
        or "book"
    if type(title) == "table" then title = table.concat(title, " ") end
    local slug = SeriesManager:makeSlug(tostring(title or "book"))
    if slug == "" then slug = "book" end
    return slug, tostring(title), 1
end

function M:getSeriesGraphContext()
    local slug, name, index = self:resolveSeriesGraphIdentity()
    local page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage()) or 1
    local chapter = self.getCurrentChapterIndex and self:getCurrentChapterIndex(page) or 1
    local full_book = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book"
    local ctx = {
        slug = slug,
        series_name = name,
        book_index = index,
        chapter_index = chapter,
        page = page,
        full_book = full_book and true or false,
        language = self.loc and self.loc.getLanguage and self.loc:getLanguage() or nil,
    }
    if self.getChapterPageBounds then
        local start_page, end_page = self:getChapterPageBounds(chapter)
        ctx.ch_start_page = start_page
        ctx.ch_end_page = end_page
        if start_page and end_page and end_page > start_page and page then
            local pct = (tonumber(page) - start_page) / (end_page - start_page)
            if pct < 0 then pct = 0 end
            if pct > 1 then pct = 1 end
            ctx.chapter_pct = pct
        end
    end
    if self.isPositionGateUnlocked then
        ctx.is_gate_unlocked = function(gate)
            return self:isPositionGateUnlocked(gate, chapter, page, { is_state_update = false })
        end
    end
    return ctx
end

function M:seriesGraphViewKey(ctx)
    ctx = ctx or (self.getSeriesGraphContext and self:getSeriesGraphContext()) or {}
    return tostring(ctx.slug or "") .. ":" .. tostring(ctx.book_index or "") .. ":" .. tostring(ctx.chapter_index or "")
end

function M:noteSeriesGraphView(ctx)
    self._series_graph_view = self:seriesGraphViewKey(ctx)
end

-- Opening a sheet or a relations list must reuse the graph already built for this chapter.
-- A cache save can bump cached_at without changing relationships, so UI reuse follows
-- the chapter the graph was built for, not the companion stale check.
function M:seriesGraphIsReusable()
    local ctx = self:getSeriesGraphContext()
    local graph = self._series_graph
    if not graph or graph.series_slug ~= ctx.slug then
        local store = self:getSeriesGraphStore()
        graph = store:load(ctx.slug)
        if graph then self._series_graph = graph end
    end
    if not graph then return false end
    -- The series graph is per-series, not per-chapter. Reuse it across chapter
    -- navigation (and across books in the series); visible_from gates enforce
    -- spoiler protection at render time. Rebuilds only happen when caches
    -- change (companionGraphIsStale), never on page turns.
    if self.companionGraphIsStale and self:companionGraphIsStale() then
        return false
    end
    return true
end

function M:loadSeriesGraphForView()
    if self:seriesGraphIsReusable() then
        local graph, ctx, store = self:loadOrCreateSeriesGraph()
        if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx) end
        return graph, ctx, store
    end
    return self:syncSeriesGraphFromBook()
end

function M:loadOrCreateSeriesGraph()
    local store = self:getSeriesGraphStore()
    local ctx = self:getSeriesGraphContext()
    local graph = self._series_graph
    local from_disk = false
    if not graph or graph.series_slug ~= ctx.slug then
        graph = store:load(ctx.slug) or store:emptyGraph(ctx.slug, ctx.series_name)
        from_disk = true
        self._series_graph = graph
    end
    trace("loadOrCreateSeriesGraph slug=" .. tostring(ctx.slug) .. " from_memory=" .. tostring(not from_disk) .. " from_disk=" .. tostring(from_disk) .. " graph_present=" .. tostring(graph ~= nil))
    if self.migrateGraphChapterNumbering then
        pcall(function() self:migrateGraphChapterNumbering(graph, ctx.book_index) end)
    end
    graph.series_name = ctx.series_name or graph.series_name
    if ctx.language then
        graph.pair_language = ctx.language
    end
    self._series_graph_ctx = ctx
    return graph, ctx, store
end

function M:seriesBookCaches()
    local books = {}
    if self.listSeriesScanBooks then
        books = self:listSeriesScanBooks() or {}
    end
    if #books == 0 then
        local file = self.ui and self.ui.document and self.ui.document.file
        if file then
            local index = tonumber(self.book_data and self.book_data.series_index) or 1
            table.insert(books, { index = index, path = file, title = self.book_data and self.book_data.title })
        end
    end
    table.sort(books, function(a, b) return (tonumber(a.index) or 0) < (tonumber(b.index) or 0) end)
    return books
end

local function book_is_fully_readable(book_index, ctx)
    ctx = ctx or {}
    if ctx.full_book then return true end
    local current = tonumber(ctx.book_index)
    local index = tonumber(book_index)
    return index and current and index < current
end

-- Keep previous volumes complete, but never import unread current-book data.
function M:cacheSliceForSeriesGraph(cache, book_index, ctx, graph, store)
    cache = cache or {}
    ctx = ctx or {}
    store = store or self:getSeriesGraphStore()
    local previous = book_is_fully_readable(book_index, ctx)
    local current_chapter = tonumber(ctx.chapter_index) or 1
    local characters = {}
    for _, character in ipairs(cache.characters or {}) do
        if previous then
            table.insert(characters, character)
        else
            local gate = character.visible_from
            if type(gate) == "table" then
                local check = {
                    book_index = tonumber(gate.book_index) or tonumber(book_index),
                    chapter_index = gate.chapter_index,
                    page_hint = gate.page_hint or gate.page,
                    page = gate.page,
                }
                if store:isGateVisible(check, ctx) then
                    table.insert(characters, character)
                end
            elseif graph and store.findPersonForCharacter and store:findPersonForCharacter(graph, character) then
                -- Ungated current-book sheets stay only if the reader already knows the person.
                table.insert(characters, character)
            end
        end
    end

    local narratives = {}
    for key, narrative in pairs(cache.chapter_narratives or {}) do
        if type(narrative) == "table" then
            local chapter = tonumber(narrative.chapter_index)
            if previous or not chapter or chapter <= current_chapter then
                narratives[key] = narrative
            end
        end
    end

    local relations = {}
    for key, rels in pairs(cache.chapter_relations or {}) do
        local chapter = tonumber(tostring(key):match(":(%d+)$"))
        if previous or not chapter or chapter <= current_chapter then
            relations[key] = rels
        end
    end

    local timeline = {}
    for _, ev in ipairs(cache.timeline or {}) do
        local chapter = tonumber(ev and ev.chapter_index)
        if previous or not chapter or chapter <= current_chapter then
            table.insert(timeline, ev)
        end
    end

    return {
        characters = characters,
        chapter_narratives = narratives,
        chapter_relations = relations,
        timeline = timeline,
    }
end

function M:loadSeriesGraphCacheBook(book)
    if not self.cache_manager then
        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    end
    local cache = book and book.path and self.cache_manager:loadCache(book.path) or nil
    if type(cache) ~= "table" then
        if self.log then
            self:log("XRayPlugin: Series graph rebuild skipped unreadable cache for book " .. tostring(book and book.index))
        end
        return nil
    end
    return cache
end

function M:feedSeriesGraphFromCacheBook(graph, ctx, store, book)
    local cache = self:loadSeriesGraphCacheBook(book)
    if not cache then return false end
    return self:feedSeriesGraphLoadedBook(graph, ctx, store, book, cache)
end

function M:feedSeriesGraphPeople(graph, ctx, store, book, cache)
    if type(cache) ~= "table" then return nil end
    if RichFields.restoreNarrativeMoments then
        RichFields.restoreNarrativeMoments(cache)
    end
    local slice = self:cacheSliceForSeriesGraph(cache, book.index, ctx, graph, store)
    if store.splitStolenPrimaryAliases then
        store:splitStolenPrimaryAliases(graph, slice.characters or {})
    end
    store:feedFromBook(graph, { characters = slice.characters or {} }, {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = book.index,
    })
    if store.sanitizePersonAliases then
        store:sanitizePersonAliases(graph)
    end
    if store.feedChapterNarratives then
        store:feedChapterNarratives(graph, slice, { book_index = book.index })
    end
    return slice
end

function M:feedSeriesGraphRelations(graph, ctx, store, book, slice)
    slice = slice or {}
    trace("feedSeriesGraphRelations book=" .. tostring(book and book.index or "?") .. " chapter_relations=" .. tostring(#(slice.chapter_relations or {})))
    for _, relations in pairs(slice.chapter_relations or {}) do
        if type(relations) == "table" then
            store:mergeAnalyzedRelations(graph, { relations = relations }, {
                book_index = book.index,
                full_book = book_is_fully_readable(book.index, ctx),
                chapter_index = ctx.chapter_index,
                page = ctx.page,
                language = ctx.language,
            })
        end
    end

    if store.splitMergedGenerations then
        store:splitMergedGenerations(graph)
    end
    -- harvestCacheKinship removed: relationships now read from stored graph data via buildStoredRelationRows
    if store.cleanupImpossibleKinship then
        store:cleanupImpossibleKinship(graph)
    end
end

function M:feedSeriesGraphLoadedBook(graph, ctx, store, book, cache)
    local slice = self:feedSeriesGraphPeople(graph, ctx, store, book, cache)
    if not slice then return false end
    return self:feedSeriesGraphRelations(graph, ctx, store, book, slice)
end

function M:finishSeriesGraphRebuild(graph, ctx, store)
    -- Remove deleted/tombstoned characters from the graph
    if self.getDeletedEntries then
        local deleted = self:getDeletedEntries() or {}
        local deleted_names = {}
        for _, d in ipairs(deleted) do
            if type(d.name) == "string" then
                deleted_names[(d.name or ""):lower():gsub("%s+", " ")] = true
            end
            if type(d.aliases) == "table" then
                for _, a in ipairs(d.aliases) do
                    if type(a) == "string" then deleted_names[a:lower():gsub("%s+", " ")] = true end
                end
            end
        end
        for id, person in pairs(graph.people or {}) do
            local pname = (person.name or ""):lower():gsub("%s+", " ")
            if deleted_names[pname] then
                graph.people[id] = nil
            end
            if type(person.aliases) == "table" then
                for _, a in ipairs(person.aliases) do
                    if type(a) == "string" and deleted_names[a:lower():gsub("%s+", " ")] then
                        graph.people[id] = nil
                    end
                end
            end
        end
        -- Remove associations referencing removed people
        local filtered_assos = {}
        for _, a in ipairs(graph.associations or {}) do
            if graph.people[a.from] and graph.people[a.to] then
                table.insert(filtered_assos, a)
            end
        end
        graph.associations = filtered_assos
        -- Remove families referencing removed people
        local filtered_fams = {}
        for id, fam in pairs(graph.families or {}) do
            local ok = true
            if fam.husb and not graph.people[fam.husb] then ok = false end
            if fam.wife and not graph.people[fam.wife] then ok = false end
            for _, c in ipairs(fam.children or {}) do
                local cid = (type(c) == "table") and c.id or c
                if cid and not graph.people[cid] then ok = false end
            end
            if ok then filtered_fams[id] = fam end
        end
        graph.families = filtered_fams
    end
    if store.sanitizePersonAliases then
        store:sanitizePersonAliases(graph)
    end
    if store.cleanupImpossibleKinship then
        store:cleanupImpossibleKinship(graph)
    end
    if store.repairRelationBookGates then
        store:repairRelationBookGates(graph)
    end
    if store.relocalizeRelationLabels then
        local lang = (ctx and ctx.language) or (self.loc and self.loc.getLanguage and self.loc:getLanguage()) or "fr"
        store:relocalizeRelationLabels(graph, lang)
    end
    graph.built_book = ctx.book_index
    graph.built_chapter = ctx.chapter_index
    store:save(ctx.slug, graph)
    self._series_graph = graph
    self._series_graph_ctx = ctx
    if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx) end
    return graph, ctx, store
end

function M:rebuildSeriesGraphFromCaches()
    local graph, ctx, store = self:loadOrCreateSeriesGraph()
    local books = self:seriesBookCaches()
    for _, book in ipairs(books) do
        M.feedSeriesGraphFromCacheBook(self, graph, ctx, store, book)
    end
    return M.finishSeriesGraphRebuild(self, graph, ctx, store)
end

-- Page turns must not wait for every series cache. Feed one book, then yield.
function M:scheduleRebuildSeriesGraphFromCaches(on_done)
    if on_done then
        self._series_graph_rebuild_waiters = self._series_graph_rebuild_waiters or {}
        table.insert(self._series_graph_rebuild_waiters, on_done)
    end
    if self._series_graph_rebuild_running then
        return
    end
    self._series_graph_rebuild_running = true
    local graph, ctx, store = self:loadOrCreateSeriesGraph()
    local books = self:seriesBookCaches()
    local index = 1
    local gen = (self._series_graph_rebuild_gen or 0) + 1
    self._series_graph_rebuild_gen = gen

    local function finish()
        if self.destroyed or self._series_graph_rebuild_gen ~= gen then return end
        UIManager:scheduleIn(0, function()
            if self.destroyed or self._series_graph_rebuild_gen ~= gen then return end
            local finish_rebuild = self.finishSeriesGraphRebuild or M.finishSeriesGraphRebuild
            local built_graph, built_ctx, built_store = finish_rebuild(self, graph, ctx, store)
            self._series_graph_rebuild_running = false
            local waiters = self._series_graph_rebuild_waiters or {}
            self._series_graph_rebuild_waiters = nil
            for _, waiter in ipairs(waiters) do
                pcall(waiter, built_graph, built_ctx, built_store)
            end
        end)
    end

    local function step()
        if self.destroyed or self._series_graph_rebuild_gen ~= gen then return end
        if index > #books then
            finish()
            return
        end
        local book = books[index]
        index = index + 1
        local custom_feed = self.feedSeriesGraphFromCacheBook
        if custom_feed and custom_feed ~= M.feedSeriesGraphFromCacheBook then
            pcall(custom_feed, self, graph, ctx, store, book)
            UIManager:scheduleIn(0.05, step)
            return
        end
        -- Load, people, and relations each get their own tick. One series cache
        -- can take seconds to parse and feed, and that must not sit on a page turn.
        local cache
        pcall(function()
            local load_book = self.loadSeriesGraphCacheBook or M.loadSeriesGraphCacheBook
            cache = load_book(self, book)
        end)
        UIManager:scheduleIn(0, function()
            if self.destroyed or self._series_graph_rebuild_gen ~= gen then return end
            local slice
            if cache then
                pcall(function()
                    local feed_people = self.feedSeriesGraphPeople or M.feedSeriesGraphPeople
                    slice = feed_people(self, graph, ctx, store, book, cache)
                end)
            end
            UIManager:scheduleIn(0, function()
                if self.destroyed or self._series_graph_rebuild_gen ~= gen then return end
                if slice then
                    pcall(function()
                        local feed_relations = self.feedSeriesGraphRelations or M.feedSeriesGraphRelations
                        feed_relations(self, graph, ctx, store, book, slice)
                    end)
                end
                UIManager:scheduleIn(0.05, step)
            end)
        end)
    end

    UIManager:scheduleIn(0, step)
end

function M:refreshCompanionRelationsOnChapterChange(pageno)
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local chapter = tonumber(ctx.chapter_index)
        or (self.getCurrentChapterIndex and tonumber(self:getCurrentChapterIndex(pageno)))
        or 1
    local book = tonumber(ctx.book_index) or 1
    if self._relation_refresh_book == book and self._relation_refresh_chapter == chapter then
        return false
    end
    self._relation_refresh_book = book
    self._relation_refresh_chapter = chapter
    -- Stamp reads are cheap now. Skip the rebuild when the saved graph is current.
    if self.companionGraphIsStale and not self:companionGraphIsStale() then
        return false
    end
    local gen = (self._relation_refresh_gen or 0) + 1
    self._relation_refresh_gen = gen
    UIManager:scheduleIn(1, function()
        if self.destroyed or self._relation_refresh_gen ~= gen then return end
        if self.scheduleRebuildSeriesGraphFromCaches then
            self:scheduleRebuildSeriesGraphFromCaches()
        elseif self.rebuildSeriesGraphFromCaches then
            pcall(function() self:rebuildSeriesGraphFromCaches() end)
        elseif self.syncSeriesGraphFromBook then
            pcall(function() self:syncSeriesGraphFromBook() end)
        end
    end)
    return true
end

function M:resolvedCharacterForGraph(character)
    if not character then return nil end
    local copy = {
        name = (self.getDisplayName and self:getDisplayName(character)) or character.name,
        aliases = self.getUnlockedAliases and self:getUnlockedAliases(character) or character.aliases,
        role = character.role,
        status = character.status,
        gender = character.gender,
        occupation = character.occupation,
        description = character.description,
        visible_from = character.visible_from,
        states = character.states,
        graph_id = character.graph_id,
    }
    RichFields.copyPersonRichFields(copy, character)
    if self.resolveEntityState then
        local role, status, desc = self:resolveEntityState(character)
        copy.role = role or copy.role
        copy.status = status or copy.status
        copy.description = desc or copy.description
    end
    if self.resolveDescriptionForPage and (not copy.description or copy.description == "") then
        copy.description = self:resolveDescriptionForPage(character)
    end
    if self.resolveEntityDetail then
        copy.gender = self:resolveEntityDetail(character, "gender") or copy.gender
        copy.occupation = self:resolveEntityDetail(character, "occupation") or copy.occupation
    end
    return copy
end

function M:syncSeriesGraphFromBook()
    local ctx0 = self:getSeriesGraphContext()
    -- If graph already loaded for this series, avoid full synchronous rebuild.
    if self._series_graph and self._series_graph.series_slug == ctx0.slug then
        local g = self._series_graph
        g.built_book = ctx0.book_index
        g.built_chapter = ctx0.chapter_index
        self._series_graph_ctx = ctx0
        if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx0) end
        local store = self:getSeriesGraphStore()
        return g, ctx0, store
    end
    -- Try loading from disk before expensive rebuild
    local store = self:getSeriesGraphStore()
    local disk_graph = store:load(ctx0.slug)
    if disk_graph then
        disk_graph.built_book = ctx0.book_index
        disk_graph.built_chapter = ctx0.chapter_index
        self._series_graph = disk_graph
        self._series_graph_ctx = ctx0
        if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx0) end
        return disk_graph, ctx0, store
    end
    if self:seriesGraphIsReusable() then
        local graph, ctx, store = self:loadOrCreateSeriesGraph()
        if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx) end
        return graph, ctx, store
    end
    if self.rebuildSeriesGraphFromCaches and not self._rebuilding_series_graph then
        self._rebuilding_series_graph = true
        pcall(function() self:rebuildSeriesGraphFromCaches() end)
        self._rebuilding_series_graph = false
        if self._series_graph then
            return self:loadOrCreateSeriesGraph()
        end
    end
    local graph, ctx, store = self:loadOrCreateSeriesGraph()
    local book_data = self.book_data or { characters = self.characters }
    if self.characters and (not book_data.characters or #book_data.characters == 0) then
        book_data = { characters = self.characters }
    end

    local feed = { characters = {} }
    for _, character in ipairs((book_data and book_data.characters) or self.characters or {}) do
        local visible = true
        if self.isEntityVisibleAtCurrentPosition and not ctx.full_book then
            visible = self:isEntityVisibleAtCurrentPosition(character)
        end
        if visible then
            table.insert(feed.characters, self:resolvedCharacterForGraph(character))
        end
    end

    store:feedFromBook(graph, feed, ctx)
    if store.feedChapterNarratives then
        local narrative_cache = book_data
        if not ctx.full_book and self.cacheSliceForSeriesGraph then
            narrative_cache = self:cacheSliceForSeriesGraph(book_data, ctx.book_index, ctx, graph, store)
        end
        store:feedChapterNarratives(graph, narrative_cache, ctx)
    end
    graph.built_book = ctx.book_index
    graph.built_chapter = ctx.chapter_index
    store:save(ctx.slug, graph)
    self._series_graph = graph
    self._series_graph_ctx = ctx
    if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx) end
    return graph, ctx, store
end

-- Merge FAM/ASSO links extracted from one chapter_delta payload.
-- People must already be in the graph (or fed here); unknown names are skipped.
function M:mergeChapterDeltaRelations(delta, opts)
    opts = opts or {}
    local store = self:getSeriesGraphStore()
    local relations = store:relationsFromChapterDelta(delta)
    if #relations == 0 then
        relations = {}
    end

    local graph, ctx
    if self.loadOrCreateSeriesGraph then
        graph, ctx = self:loadOrCreateSeriesGraph()
    else
        ctx = opts.ctx or {}
        graph = store:load(ctx.slug) or store:emptyGraph(ctx.slug, ctx.series_name)
    end
    ctx = ctx or {}

    local book_index = tonumber(opts.book_index) or tonumber(ctx.book_index)
    local chapter_index = tonumber(opts.chapter_index) or tonumber(ctx.chapter_index)
    -- Feed and visibility use the reader's position, not the chapter being scanned.
    -- A next-chapter scan can name people and links that must stay hidden until then.
    local reader_page = self.getReadingProgressPage and self:getReadingProgressPage()
        or (self.getCurrentDocPage and self:getCurrentDocPage()) or ctx.page
    local reader_chapter = ctx.chapter_index
    if self.getCurrentChapterIndex and reader_page then
        reader_chapter = self:getCurrentChapterIndex(reader_page) or reader_chapter
    end
    local feed_ctx = {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = tonumber(ctx.book_index) or book_index,
        chapter_index = reader_chapter,
        page = reader_page or ctx.page,
        full_book = ctx.full_book,
    }
    local characters = opts.characters or self.characters
    if type(characters) == "table" then
        local visible_chars = {}
        for _, character in ipairs(characters) do
            local visible = true
            if self.isEntityVisibleAtCurrentPosition and not feed_ctx.full_book then
                visible = self:isEntityVisibleAtCurrentPosition(character, reader_chapter, reader_page)
            end
            if visible then
                local sheet = character
                if self.resolvedCharacterForGraph then
                    sheet = self:resolvedCharacterForGraph(character) or character
                end
                table.insert(visible_chars, sheet)
            end
        end
        store:feedFromBook(graph, { characters = visible_chars }, feed_ctx)
    end

    local gate = {
        book_index = book_index,
        chapter_index = chapter_index,
        page_hint = opts.page_hint,
    }
    local stamped = store:stampChapterRelationGates(relations, gate)
    local merge_ctx = {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = feed_ctx.book_index,
        chapter_index = feed_ctx.chapter_index,
        page = feed_ctx.page,
        require_visible = true,
        full_book = false,
        language = self.loc and self.loc.getLanguage and self.loc:getLanguage() or ctx.language,
    }
    local stats = store:mergeAnalyzedRelations(graph, { relations = stamped }, merge_ctx)
    UIManager:scheduleIn(0, function()
        pcall(function() store:save(ctx.slug, graph) end)
    end)
    self._series_graph = graph
    self._series_graph_ctx = ctx
    local cache = opts.cache or self.book_data
    if type(cache) == "table" then
        cache.chapter_relations = cache.chapter_relations or {}
        local key = tostring(book_index or 0) .. ":" .. tostring(chapter_index or 0)
        -- Keep the key even when the chapter has no new link, so prefetch does not rescan it.
        cache.chapter_relations[key] = stamped
        local path = opts.path or opts.book_path
        if path then
            if self.saveSeriesScanCache then
                pcall(function() self:saveSeriesScanCache(path, cache) end)
            elseif self.cache_manager and self.cache_manager.asyncSaveCache then
                pcall(function() self.cache_manager:asyncSaveCache(path, cache) end)
            elseif self.cache_manager and self.cache_manager.saveCache then
                pcall(function() self.cache_manager:saveCache(path, cache) end)
            end
        end
    end
    if self.log and stats and (stats.added or 0) > 0 then
        self:log(string.format(
            "XRayPlugin: Merged %d chapter relation(s) at book %s chapter %s.",
            stats.added, tostring(book_index), tostring(chapter_index)))
    end
    return stats
end

-- Rebuild per-book cache chapter_relations from the series graph file,
-- without any AI. Chapters already present in graph.families / graph.associations
-- are written back into cache.chapter_relations[book:chapter] and marked fetched,
-- so a deleted cache can be restored from the graph source of truth.
function M:rebuildCacheFromGraph()
    local ctx = self:getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local slug = ctx.slug
    local store = self:getSeriesGraphStore()
    if not slug or not store then return 0 end

    local graph = store:load(slug)
    if not graph then return 0 end

    local cache_relations = store:exportRelationsToCache(graph, ctx)
    local total = 0

    local books = self:seriesBookCaches and self:seriesBookCaches() or {}
    for _, book in ipairs(books) do
        local bi = tonumber(book.index)
        if bi then
            -- Load existing cache or create a minimal one
            local cache = self:loadSeriesGraphCacheBook(book)
            if type(cache) ~= "table" then
                cache = {
                    cache_version = "6.1",
                    series_slug = slug,
                    series_name = ctx.series_name or slug,
                    books = {},
                    characters = {},
                    locations = {},
                    terms = {},
                    timeline = {},
                    chapters_fetched = {},
                    chapter_relations = {},
                    chapter_narratives = {},
                }
            end

            cache.chapter_relations = cache.chapter_relations or {}
            cache.chapters_fetched = cache.chapters_fetched or {}

            local book_relations = {}
            for key, rels in pairs(cache_relations) do
                local kbi, kci = key:match("^(%d+):(%d+)$")
                if tonumber(kbi) == bi then
                    book_relations[key] = rels
                    cache.chapters_fetched[key] = true
                    total = total + #rels
                end
            end

            if next(book_relations) then
                for key, rels in pairs(book_relations) do
                    cache.chapter_relations[key] = rels
                end
            end

            -- Save cache back to disk
            local path = book.path
            if path then
                if self.saveSeriesScanCache then
                    pcall(function() self:saveSeriesScanCache(path, cache) end)
                elseif self.cache_manager and self.cache_manager.asyncSaveCache then
                    pcall(function() self.cache_manager:asyncSaveCache(path, cache) end)
                elseif self.cache_manager and self.cache_manager.saveCache then
                    pcall(function() self.cache_manager:saveCache(path, cache) end)
                end
            end
        end
    end

    -- Also populate top-level cache.characters from graph.people so underlining
    -- works for every series person (with aliases), not just current-book cache.
    if graph and store then
        local char_cache = cache or {}
        char_cache.characters = char_cache.characters or {}
        local added = 0
        for _, person in pairs(graph.people or {}) do
            if store:isPersonVisible(person, ctx) then
                local char = {
                    id = person.id,
                    name = person.name,
                    aliases = person.aliases or {},
                    role = person.role,
                    gender = person.gender,
                    sex = person.sex,
                    occupation = person.occupation,
                    description = person.description,
                    books = person.books or {},
                    visible_from = person.visible_from,
                }
                table.insert(char_cache.characters, char)
                added = added + 1
            end
        end
        table.sort(char_cache.characters, function(a, b)
            return tostring(a.name or ""):lower() < tostring(b.name or ""):lower()
        end)

        -- Also migrate per-book locations and terms to top-level cache if they
        -- only exist nested under books[bi] (the cache file structure stores them
        -- per-book, but loading reads top-level cache.locations / cache.terms).
        if cache and cache.books then
            for bi_str, book_data in pairs(cache.books) do
                local bi = tonumber(bi_str)
                if bi and bi == tonumber(ctx.book_index) then
                    if not cache.locations and book_data.locations then
                        cache.locations = book_data.locations
                    end
                    if not cache.terms and book_data.terms then
                        cache.terms = book_data.terms
                    end
                end
            end
        end

        if self.log then
            self:log(string.format("XRayPlugin: Synced %d people from graph into cache.characters.", added))
        end
    end

    -- Persist the updated cache (with characters/locations/terms) for every book path.
    for _, book in ipairs(books) do
        local path = book.path
        if path then
            if self.saveSeriesScanCache then
                pcall(function() self:saveSeriesScanCache(path, cache) end)
            elseif self.cache_manager and self.cache_manager.asyncSaveCache then
                pcall(function() self.cache_manager:asyncSaveCache(path, cache) end)
            elseif self.cache_manager and self.cache_manager.saveCache then
                pcall(function() self.cache_manager:saveCache(path, cache) end)
            end
        end
    end

    if self.log then
        self:log(string.format("XRayPlugin: Rebuilt cache relations from graph for %d relation entries across %d book(s).", total, #books))
    end
    return total
end

-- Series-wide character browser: reads from graph.people (cumulative, source of truth),
-- applies visible_from gates for spoiler protection, and lists everyone up to the
-- reader's current position. This is not limited to the current book's cache.
function M:showSeriesCharacterBrowser()
    local graph, ctx, store = self:loadSeriesGraphForView()
    if not graph then
        UIManager:show(InfoMessage:new{ text = t(self, "graph_no_person", "No series graph available yet."), timeout = 3 })
        return
    end

    local people = store:visiblePeople(graph, ctx)
    local Menu = require("ui/widget/menu")
    local items = {}
    local header = t(self, "graph_series_characters", "Series Characters — %s"):format(ctx.series_name or "")

    if #people == 0 then
        table.insert(items, {
            text = t(self, "graph_no_characters", "No characters visible at this point."),
            enabled = false,
            separator = true,
        })
    else
        for _, person in ipairs(people) do
            local rels = store:listRelations(graph, person.id, ctx)
            local bits = {}
            if person.occupation and person.occupation ~= "" then table.insert(bits, person.occupation) end
            if person.role and person.role ~= "" then table.insert(bits, person.role) end
            if person.sex and person.sex ~= "" then table.insert(bits, person.sex) end
            local rel_label = t(self, "graph_relations_count", "%d relationship(s)")
            table.insert(bits, rel_label:format(#rels))
            local subtitle = table.concat(bits, " | ")
            if subtitle ~= "" then subtitle = "  (" .. subtitle .. ")" end
            table.insert(items, {
                text = person.name .. subtitle,
                callback = function()
                    if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
                    self.active_graph_menu = nil
                    -- Build a minimal character wrapper so showCharacterRelationships works
                    local char = {
                        name = person.name,
                        id = person.id,
                        graph_id = person.id,
                        aliases = person.aliases,
                        role = person.role,
                        sex = person.sex,
                        gender = person.gender,
                        occupation = person.occupation,
                        description = person.description,
                        visible_from = person.visible_from,
                    }
                    self:showCharacterRelationships(char, {})
                end,
            })
            items[#items].separator = true
        end
    end

    table.insert(items, {
        text = t(self, "graph_rebuild_cache", "Rebuild cache from graph"),
        callback = function()
            if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
            self.active_graph_menu = nil
            local rebuilt = self:rebuildCacheFromGraph()
            UIManager:show(InfoMessage:new{
                text = t(self, "graph_cache_rebuilt", "Cache rebuilt from graph (%d relations)."):format(rebuilt or 0),
                timeout = 3,
            })
        end,
    })

    if self.active_graph_menu then
        pcall(UIManager.close, self.active_graph_menu)
        self.active_graph_menu = nil
    end
    self.active_graph_menu = Menu:new{
        title = header,
        item_table = items,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        close_callback = function() self.active_graph_menu = nil end,
    }
    UIManager:show(self.active_graph_menu)
end

function M:ensureSeriesGraphPerson(character)
    local graph, ctx, store = self:loadSeriesGraphForView()
    local resolved = self:resolvedCharacterForGraph(character)
    local person = store:findPersonForCharacter(graph, resolved or character)
    if not person and resolved then
        person = store:upsertCharacter(graph, resolved, ctx)
        store:save(ctx.slug, graph)
    end
    return person, graph, ctx, store
end

function M:characterGraphSummary(character)
    local ok, summary = pcall(function()
        local person, graph, ctx, store = self:ensureSeriesGraphPerson(character)
        if not person then return nil end
        local rels = store:listRelations(graph, person.id, ctx)
        local bits = {}
        if person.occupation and person.occupation ~= "" then table.insert(bits, person.occupation) end
        if person.gender and person.gender ~= "" then table.insert(bits, person.gender) end
        if person.role and person.role ~= "" then table.insert(bits, person.role) end
        local rel_label = t(self, "graph_relations_count", "%d relationship(s)")
        table.insert(bits, rel_label:format(#rels))
        return table.concat(bits, " | ")
    end)
    if ok then return summary end
    logger.warn("XRayPlugin: characterGraphSummary failed:", summary)
    return nil
end

function M:addCharacterGraphButtons(action_btns, character, opts)
    if not action_btns or not character then return end
    table.insert(action_btns, {
        text = t(self, "graph_relationships", "Relationships"),
        callback = function()
            if self.active_details_dialog then
                UIManager:close(self.active_details_dialog)
                self.active_details_dialog = nil
            end
            UIManager:nextTick(function()
                trace("showCharacterRelationships from=graph_button person_id=" .. tostring(character and character.id or "?"))
                self:showCharacterRelationships(character, opts)
            end)
        end,
    })
    table.insert(action_btns, {
        text = t(self, "graph_series", "Series Characters"),
        callback = function()
            if self.active_details_dialog then
                UIManager:close(self.active_details_dialog)
                self.active_details_dialog = nil
            end
            UIManager:nextTick(function()
                trace("showSeriesCharacterBrowser from=graph_button")
                self:showSeriesCharacterBrowser()
            end)
        end,
    })
end

local function person_sex(person)
    local raw = tostring(person and (person.sex or person.gender) or ""):lower()
    if raw == "m" or raw == "male" or raw == "homme" or raw:find("masc", 1, true) then
        return "m"
    end
    if raw == "f" or raw == "female" or raw == "femme" or raw:find("fém", 1, true) or raw:find("fem", 1, true) then
        return "f"
    end
    return nil
end

local function gendered_role(self, person, male_key, male_fallback, female_key, female_fallback, neutral_key, neutral_fallback)
    local sex = person_sex(person)
    if sex == "m" then return t(self, male_key, male_fallback) end
    if sex == "f" then return t(self, female_key, female_fallback) end
    return t(self, neutral_key, neutral_fallback)
end

local function plural_pair_aspect(aspect, lang)
    aspect = tostring(aspect or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if aspect == "" or aspect:lower():find(" et ", 1, true) or aspect:lower():find(" and ", 1, true) then
        return aspect
    end
    local words = {}
    for word in aspect:gmatch("%S+") do table.insert(words, word) end
    if #words == 0 then return aspect end
    local head = words[1]
    if head:lower():match("[sxz]$") then return aspect end
    if lang == "fr" and head:lower():match("al$") then
        words[1] = head:sub(1, -3) .. "aux"
    elseif lang == "fr" and head:lower():match("e[au]$") then
        words[1] = head .. "x"
    else
        words[1] = head .. "s"
    end
    if lang == "fr" then
        for index = 2, #words do
            local word = words[index]
            local folded = word:lower()
            if not folded:match("[sxz]$") and folded ~= "de" and folded ~= "du" and folded ~= "des" and folded ~= "d'" then
                words[index] = word .. "s"
            end
        end
    end
    return table.concat(words, " ")
end

local function plural_pair_label(label, plugin)
    local lang = plugin and plugin.loc and plugin.loc.getLanguage and plugin.loc:getLanguage() or "en"
    local parts = {}
    for part in tostring(label or ""):gmatch("[^/]+") do
        local text = plural_pair_aspect(part, lang)
        if text ~= "" then table.insert(parts, text) end
    end
    return table.concat(parts, " / ")
end

local function lower_role(role)
    role = tostring(role or "")
    if role == "" then return "?" end
    local first = role:sub(1, 1)
    if first:match("%a") then
        return first:lower() .. role:sub(2)
    end
    return role
end

local KINSHIP_RELAS = {
    spouse = true, parent = true, child = true, sibling = true,
    grandparent = true, grandchild = true, uncle = true, aunt = true,
    niece = true, nephew = true, cousin = true,
}

local function norm_rela(v)
    return tostring(v or ""):lower():gsub("%s+", "")
end

local function is_kinship_rela(rela)
    return KINSHIP_RELAS[norm_rela(rela)] == true
end

local function asso_links_pair(a, from_id, to_id)
    return (a.from == from_id and a.to == to_id)
        or (a.to == from_id and a.from == to_id)
end

local function asso_matches_row(a, row)
    if not row.role then return false end
    local role = norm_rela(row.role)
    if norm_rela(a.rela) == role then return true end
    if a.from_role and norm_rela(a.from_role) == role then return true end
    if a.to_role and norm_rela(a.to_role) == role then return true end
    return false
end

local function family_child_ids(fam)
    local ids = {}
    if type(fam.children) ~= "table" then return ids end
    for _, child in ipairs(fam.children) do
        local cid = (type(child) == "table") and child.id or child
        if cid then table.insert(ids, cid) end
    end
    return ids
end

local function family_has_child(fam, cid)
    if type(fam.children) ~= "table" then return false end
    for _, child in ipairs(fam.children) do
        local child_id = (type(child) == "table") and child.id or child
        if child_id == cid then return true end
    end
    return false
end

local function remove_child_from_family(fam, cid)
    if type(fam.children) ~= "table" then return false end
    local kept, removed = {}, false
    for _, child in ipairs(fam.children) do
        local child_id = (type(child) == "table") and child.id or child
        if child_id == cid then removed = true
        else table.insert(kept, child) end
    end
    fam.children = kept
    return removed
end

local function family_is_empty(fam)
    if fam.husb or fam.wife then return false end
    if type(fam.children) == "table" and #fam.children > 0 then return false end
    return true
end

local function prune_family(graph, fam_id, fam)
    if family_is_empty(fam) then graph.families[fam_id] = nil end
end

local function prune_couple_family(graph, fam_id, fam)
    local has_children = type(fam.children) == "table" and #fam.children > 0
    if not has_children and not (fam.husb and fam.wife) then
        graph.families[fam_id] = nil
    end
end

local function remove_family_relation(graph, pid, oid, role, fam_id)
    local removed = false
    if role == "spouse" then
        for fid, fam in pairs(graph.families) do
            if (fam.husb == pid and fam.wife == oid) or (fam.husb == oid and fam.wife == pid) then
                if fam.husb == pid then fam.husb = nil else fam.wife = nil end
                removed = true
                prune_couple_family(graph, fid, fam)
            end
        end
    elseif role == "child" then
        for fid, fam in pairs(graph.families) do
            if (fam.husb == pid or fam.wife == pid) and family_has_child(fam, oid) then
                remove_child_from_family(fam, oid)
                removed = true
                prune_family(graph, fid, fam)
            end
        end
    elseif role == "parent" then
        for fid, fam in pairs(graph.families) do
            if (fam.husb == oid or fam.wife == oid) and family_has_child(fam, pid) then
                remove_child_from_family(fam, pid)
                removed = true
                prune_family(graph, fid, fam)
            end
        end
    elseif role == "sibling" then
        -- Prefer the row's fam_id (always set for family-based sibling rows).
        if fam_id and graph.families[fam_id] then
            local fam = graph.families[fam_id]
            if family_has_child(fam, pid) and family_has_child(fam, oid) then
                remove_child_from_family(fam, pid)
                removed = true
                prune_family(graph, fam_id, fam)
            end
        else
            for fid, fam in pairs(graph.families) do
                if family_has_child(fam, pid) and family_has_child(fam, oid) then
                    local kids = family_child_ids(fam)
                    if #kids == 2 and not fam.husb and not fam.wife then
                        remove_child_from_family(fam, pid)
                        removed = true
                        prune_family(graph, fid, fam)
                    end
                end
            end
        end
    end
    return removed
end

local function remove_associations_for_pair(graph, pid, oid, row, is_blood)
    local removed = false
    local any_pair_asso = row.role == "spouse" or row.role == "child" or row.role == "parent"
    local function links(a)
        return asso_links_pair(a, pid, oid)
    end
    for i = #graph.associations, 1, -1 do
        local a = graph.associations[i]
        if links(a) then
            local hit
            if is_blood then
                if any_pair_asso then
                    hit = true
                elseif row.role == "sibling" then
                    hit = asso_matches_row(a, row) or (is_kinship_rela(a.rela) and norm_rela(a.rela) == "sibling")
                else
                    hit = is_kinship_rela(a.rela)
                end
            else
                hit = row.role and asso_matches_row(a, row) or true
            end
            if hit then
                table.remove(graph.associations, i)
                removed = true
            end
        end
    end
    if not removed and row.kind == "asso" and row.role and row.role ~= "sibling" then
        for i = #graph.associations, 1, -1 do
            if links(graph.associations[i]) then
                table.remove(graph.associations, i)
                removed = true
            end
        end
    end
    return removed
end

-- Remove the relationship represented by `row` from `graph`, across every
-- family/association that encodes that specific pair, so duplicate records do
-- not leave the relationship visible. Returns true when something was removed.
local function remove_relationship_row(graph, person, row)
    if not graph or not person or not row then return false end
    local pid, oid = person.id, row.other_id
    local role = row.role
    local concrete = (role == "spouse" or role == "child" or role == "parent" or role == "sibling")
    local is_blood = (row.kind ~= "asso")
    local removed = false

    graph.families = graph.families or {}
    graph.associations = graph.associations or {}

    local fam_debug = {}
    for fid, fam in pairs(graph.families) do
        local mh, mw = (fam.husb == pid), (fam.wife == pid)
        local ch = family_has_child(fam, oid)
        local cp = family_has_child(fam, pid)
        if mh or mw or ch or cp then
            table.insert(fam_debug, string.format("fam[id=%s husb=%s wife=%s children=%s match_pid=%s match_oid_child=%s match_oid_parent=%s]",
                tostring(fid), tostring(fam.husb), tostring(fam.wife),
                table.concat(family_child_ids(fam), ","), tostring(mh or mw), tostring(ch), tostring(cp)))
        end
    end
    local asso_debug = {}
    for _, a in ipairs(graph.associations) do
        if asso_links_pair(a, pid, oid) then
            table.insert(asso_debug, string.format("asso[from=%s to=%s rela=%s from_role=%s to_role=%s]",
                tostring(a.from), tostring(a.to), tostring(a.rela), tostring(a.from_role), tostring(a.to_role)))
        end
    end
    trace("remove rel pid=" .. tostring(pid) .. " oid=" .. tostring(oid) .. " role=" .. tostring(role)
        .. " kind=" .. tostring(row.kind) .. " fam_id=" .. tostring(row.fam_id)
        .. " concrete=" .. tostring(concrete) .. " blood=" .. tostring(is_blood)
        .. " fam_cands=" .. table.concat(fam_debug, "; ")
        .. " asso_cands=" .. table.concat(asso_debug, "; "))

    if concrete then
        removed = remove_family_relation(graph, pid, oid, role, row.fam_id) or removed
    end
    removed = remove_associations_for_pair(graph, pid, oid, row, is_blood) or removed

    trace("remove rel result=" .. tostring(removed))
    return removed
end

function M.relationSentence(self, person, other, row)
    local person_name = person and person.name or "?"
    local other_name = other and other.name or (row and row.other_id) or "?"
    local sentence = t(self, "graph_rel_sentence", "%s is %s of %s")
    if row and row.kind == "asso" then
        -- Prefer explicit from_role/to_role/between_label over legacy role/pair_label
        if present(row.between_label) then
            local pair = t(self, "graph_rel_pair", "%s and %s are %s")
            return pair:format(person_name, other_name, row.between_label)
        end
        if row.outgoing then
            local role = row.from_role or row.role
            return sentence:format(person_name, lower_role(role), other_name)
        end
        local role = row.to_role or row.role
        return sentence:format(other_name, lower_role(role), person_name)
    end
    local role
    if row and row.role == "spouse" then
        role = gendered_role(self, person, "graph_role_spouse_m", "husband", "graph_role_spouse_f", "wife", "graph_role_spouse_n", "spouse")
    elseif row and row.role == "parent" then
        -- The other person is the parent, so the sheet character is the child.
        role = gendered_role(self, person, "graph_role_child_m", "son", "graph_role_child_f", "daughter", "graph_role_child_n", "child")
    elseif row and row.role == "child" then
        role = gendered_role(self, person, "graph_role_parent_m", "father", "graph_role_parent_f", "mother", "graph_role_parent_n", "parent")
    elseif row and row.role == "sibling" then
        role = gendered_role(self, person, "graph_role_sibling_m", "brother", "graph_role_sibling_f", "sister", "graph_role_sibling_n", "sibling")
    elseif row and row.role == "grandparent" then
        -- The other person is the grandparent, so the sheet character is the grandchild.
        role = gendered_role(self, person, "graph_role_grandchild_m", "grandson", "graph_role_grandchild_f", "granddaughter", "graph_role_grandchild_n", "grandchild")
    elseif row and row.role == "grandchild" then
        role = gendered_role(self, person, "graph_role_grandparent_m", "grandfather", "graph_role_grandparent_f", "grandmother", "graph_role_grandparent_n", "grandparent")
    elseif row and row.role == "uncle" then
        role = gendered_role(self, person, "graph_role_niece_m", "nephew", "graph_role_niece_f", "niece", "graph_role_niece_n", "niece or nephew")
    elseif row and row.role == "niece" then
        role = gendered_role(self, other, "graph_role_uncle_m", "uncle", "graph_role_uncle_f", "aunt", "graph_role_uncle_n", "uncle or aunt")
    elseif row and row.role == "cousin" then
        role = gendered_role(self, person, "graph_role_cousin_m", "cousin", "graph_role_cousin_f", "cousin", "graph_role_cousin_n", "cousin")
    else
        role = lower_role(row and row.role)
    end
    return sentence:format(person_name, role, other_name)
end

function M:showCharacterRelationships(character, opts)
    local person, graph, ctx, store = self:ensureSeriesGraphPerson(character)
    if not person then
        UIManager:show(InfoMessage:new{ text = t(self, "graph_no_person", "This character is not in the series graph yet."), timeout = 3 })
        return
    end

    local rels = store:listRelations(graph, person.id, ctx)
    local rel_debug = {}
    for _, row in ipairs(rels) do
        table.insert(rel_debug, string.format(
            "rel[kind=%s role=%s other_id=%s fam_id=%s outgoing=%s name=%s]",
            tostring(row.kind), tostring(row.role), tostring(row.other_id),
            tostring(row.fam_id), tostring(row.outgoing), tostring(row.name)))
    end
    trace("showCharacterRelationships entry person_id=" .. tostring(person.id) .. " n=" .. #rels .. " " .. table.concat(rel_debug, " | "))
    local Menu = require("ui/widget/menu")
    local items = {}
    local header = (t(self, "graph_sheet_header", "%s — %s")):format(person.name or "?", ctx.series_name or "")

    if #rels == 0 then
        table.insert(items, {
            text = t(self, "graph_no_relations", "No relationships recorded at this point."),
            enabled = false,
            separator = true,
        })
    else
        for _, row in ipairs(rels) do
            local other = graph.people[row.other_id]
            local other_name = other and other.name or row.other_id
            table.insert(items, {
                text = M.relationSentence(self, person, other, row),
                callback = function()
                    local target_char = self:findBookCharacterForPerson(other)
                    if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
                    self.active_graph_menu = nil
                    if target_char and self.showCharacterDetails then
                        self:showCharacterDetails(target_char, opts)
                    else
                        UIManager:show(InfoMessage:new{
                            text = t(self, "graph_person_not_in_book", "%s is in the series graph but not in this book's X-Ray list."):format(other_name),
                            timeout = 3,
                        })
                    end
                end,
hold_callback = function()
                    local ButtonDialog = require("ui/widget/buttondialog")
                    trace("relationship hold open")
                    local menu = self.active_graph_menu
                    local function close_menu()
                        if self.active_graph_menu == menu then
                            pcall(UIManager.close, menu)
                            self.active_graph_menu = nil
                        end
                    end
                    local function open_dialog()
                        self.relationship_dialog_seq = (self.relationship_dialog_seq or 0) + 1
                        local seq = self.relationship_dialog_seq
                        local dlg
                        local function close_dialog()
                            trace("hold close_dialog person_id=" .. tostring(person.id) .. " other=" .. tostring(row.other_id))
                            if self.relationship_dialog == dlg then
                                pcall(UIManager.close, dlg)
                                self.relationship_dialog = nil
                            end
                        end
                        local buttons = {}
                        table.insert(buttons, {{
                            text = t(self, "graph_fix_relation", "Fix with AI"),
                            callback = function()
                                close_dialog()
                                UIManager:nextTick(function()
                                    if self.relationship_dialog_seq ~= seq then return end
                                    if self.active_graph_menu ~= menu then return end
                                    close_menu()
                                    self:_fixRelationshipWithAI(character, other_name, row, person, other, graph, ctx, store, opts)
                                end)
                            end,
                        }})
                        table.insert(buttons, {{
                            text = t(self, "graph_edit_relation", "Edit relation"),
                            callback = function()
                                close_dialog()
                                UIManager:nextTick(function()
                                    if self.relationship_dialog_seq ~= seq then return end
                                    if self.active_graph_menu ~= menu then return end
                                    close_menu()
                                    self:editRelationDialog(character, other, row, person, graph, ctx, store, opts)
                                end)
                            end,
                        }})
                        table.insert(buttons, {{
                            text = t(self, "graph_remove_relation", "Remove"),
                            callback = function()
                                trace("hold remove pressed person_id=" .. tostring(person.id) .. " other=" .. tostring(row.other_id))
                                close_dialog()
                                UIManager:nextTick(function()
                                    if self.relationship_dialog_seq ~= seq then return end
                                    trace("remove relationship start (other=" .. tostring(row.other_id) .. ")")
                                    local ok, result = pcall(function()
                                        local removed = remove_relationship_row(graph, person, row)
                                        local saved = store:save(ctx.slug, graph)
                                        if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                                        return removed, saved
                                    end)
                                    trace("remove relationship " .. (ok and (result and "removed" or "NOTHING MATCHED") or ("FAILED: " .. tostring(result))))
                                    if ok and saved == false and self.log then
                                        self:log("xray: relationship removed in memory but SAVE TO DISK FAILED")
                                    end
                                    if not ok and self.log then
                                        self:log("xray: relationship remove failed: " .. tostring(result))
                                    end
                                    if self.active_graph_menu == menu then
                                        trace("showCharacterRelationships from=remove person_id=" .. tostring(character and character.id or "?"))
                                        self:showCharacterRelationships(character, opts)
                                    end
                                    trace("remove relationship finished")
                                end)
                            end,
                        }})
                        table.insert(buttons, {{
                            text = t(self, "close", "Close"),
                            callback = function()
                                close_dialog()
                            end,
                        }})
                        dlg = ButtonDialog:new{
                            title = M.relationSentence(self, person, other, row),
                            buttons = buttons,
                        }
                        self.relationship_dialog = dlg
                        UIManager:show(dlg)
                        trace("hold open_dialog person_id=" .. tostring(person.id) .. " other=" .. tostring(row.other_id))
                    end
                    local stale = self.relationship_dialog
                    if stale then
                        UIManager:nextTick(function()
                            if self.active_graph_menu ~= menu then return end
                            if self.relationship_dialog == stale then
                                trace("hold stale close person_id=" .. tostring(person.id))
                                pcall(UIManager.close, stale)
                                self.relationship_dialog = nil
                            end
                            if not self.relationship_dialog and self.active_graph_menu == menu then
                                open_dialog()
                            end
                        end)
                    else
                        open_dialog()
                    end
                end,
            })
        end
        items[#items].separator = true
    end

    table.insert(items, {
        text = t(self, "graph_add_relation", "Add relationship…"),
        callback = function()
            if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
            self.active_graph_menu = nil
            self:showAddRelationshipDialog(character, person, graph, ctx, store, opts)
        end,
    })
    table.insert(items, {
        text = t(self, "graph_analyze", "Catch up missing relationships"),
        callback = function()
            if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
            self.active_graph_menu = nil
            if self.confirmGraphAnalyze then
                self:confirmGraphAnalyze(character, opts)
            end
        end,
    })
    table.insert(items, {
        text = t(self, "graph_export_map", "See full chronological tree"),
        callback = function()
            if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
            self.active_graph_menu = nil
            self:exportAndOpenCharacterMap()
        end,
    })

    -- Never leave a stale popup/menu behind when showing the relationship list,
    -- otherwise closing the list can reveal an orphaned remove dialog.
    if self.relationship_dialog then
        pcall(UIManager.close, self.relationship_dialog)
        self.relationship_dialog = nil
    end
    if self.active_graph_menu then
        pcall(UIManager.close, self.active_graph_menu)
        self.active_graph_menu = nil
    end
    self.active_graph_menu = Menu:new{
        title = header,
        item_table = items,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        onMenuHold = function(_, item)
            if item and item.hold_callback then item.hold_callback() end
        end,
        close_callback = function()
            trace("menu close_callback person_id=" .. tostring(person.id))
            if self.relationship_dialog then
                pcall(UIManager.close, self.relationship_dialog)
                self.relationship_dialog = nil
            end
            self.active_graph_menu = nil
        end,
    }
    UIManager:show(self.active_graph_menu)
    trace("showCharacterRelationships menu shown person_id=" .. tostring(person.id))
end

function M:findBookCharacterForPerson(person)
    if not person then return nil end
    local lists = { self.characters, self.book_data and self.book_data.characters }
    local names = {}
    names[tostring(person.name or ""):lower()] = true
    for _, alias in ipairs(person.aliases or {}) do
        names[tostring(alias):lower()] = true
    end
    for _, list in ipairs(lists) do
        for _, character in ipairs(list or {}) do
            if character.graph_id and character.graph_id == person.id then return character end
            if names[tostring(character.name or ""):lower()] then return character end
            for _, alias in ipairs(character.aliases or {}) do
                if names[tostring(alias):lower()] then return character end
            end
        end
    end
    return nil
end

function M:_fixRelationshipWithAI(character, other_name, row, person, other, graph, ctx, store, opts)
    opts = opts or {}
    local dialog
    dialog = InputDialog:new{
        title = t(self, "graph_fix_relation", "Fix this relationship"),
        input = "",
        input_hint = "What is wrong? e.g. should be 'sibling' not 'spouse'",
        description = t(self, "graph_fix_relation_desc", "The AI will correct the relationship from the passage and your note."),
        buttons = {{
            {
                text = t(self, "cancel", "Cancel"),
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = t(self, "graph_fix_relation_analyze", "Fix"),
                is_enter_default = true,
                callback = function()
                    local note = dialog:getInputText() or ""
                    UIManager:close(dialog)
                    self:_runRelationshipFixAI(character, other_name, row, person, other, graph, ctx, store, opts, note)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function M:_runRelationshipFixAI(character, other_name, row, person, other, graph, ctx, store, opts, note)
    require("ui/network/manager"):runWhenOnline(function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        local RichFields = require(plugin_path .. "xray_rich_fields")
        local nctx = RichFields.narrativeContextForPlugin(self)
        local current_page = _getCurrentPage(self)
        if not self.chapter_analyzer then
            self.chapter_analyzer = require(plugin_path .. "xray_chapteranalyzer"):new()
        end
        local passage = self.chapter_analyzer:getTextFromPageRange(
            self.ui, math.max(1, current_page - 1), current_page, 12000) or ""
        local DataStorage = require("datastorage")
        local result_file = DataStorage:getSettingsDir() .. "/xray/rel_fix_" .. tostring(os.time()) .. ".json"
        local progress = ButtonDialog:new{
            modal = true,
            title = t(self, "mention_correction_wait", "Reading this passage again..."),
            buttons = {{{ text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(progress) end }}},
        }
        UIManager:show(progress)
        local sheet_a = ""
        if self._characterSheetSummary then sheet_a = self:_characterSheetSummary(character) or "" end
        local other_char = self:findBookCharacterForPerson(other)
        local sheet_b = ""
        if other_char and self._characterSheetSummary then sheet_b = self:_characterSheetSummary(other_char) or "" end
        local pid = self.ai_helper:relationCorrectionAsync(
            character.name, other_name, row.role or row.type or "",
            note, passage, sheet_a, sheet_b, result_file)
        if not pid then
            UIManager:close(progress)
            return
        end
        local started = os.time()
        local function poll()
            local data = self.ai_helper:checkAsyncResult(result_file, pid)
            if data == nil then
                if not self:isRequestTimedOut(started, 300) then
                    UIManager:scheduleIn(2, poll)
                else
                    UIManager:close(progress)
                end
                return
            end
            UIManager:close(progress)
            if data == false or type(data) ~= "table" or type(data.item) ~= "table" then
                if type(data) == "table" and type(data.relations) == "table" and #data.relations > 0 then
                    -- AI returned relations at top level
                    self:mergeChapterDeltaRelations(data, {})
                    UIManager:show(InfoMessage:new{ text = t(self, "graph_fix_relation_done", "Relationship updated."), timeout = 3 })
                    if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
                    self.active_graph_menu = nil
                    trace("showCharacterRelationships from=ai_fix_top person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                    return
                end
                UIManager:show(InfoMessage:new{ text = t(self, "character_correction_failed", "Could not correct the relationship."), timeout = 5 })
                return
            end
            if type(data.item.relations) == "table" and #data.item.relations > 0 then
                self:mergeChapterDeltaRelations({ relations = data.item.relations }, {})
            end
            UIManager:show(InfoMessage:new{ text = t(self, "graph_fix_relation_done", "Relationship updated."), timeout = 3 })
            if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
            self.active_graph_menu = nil
            trace("showCharacterRelationships from=ai_fix_item person_id=" .. tostring(character and character.id or "?"))
            self:showCharacterRelationships(character, opts)
        end
        UIManager:scheduleIn(2, poll)
    end)
end

function M:editRelationDialog(character, other, row, person, graph, ctx, store, opts)
    local Menu = require("ui/widget/menu")
    local InputDialog = require("ui/widget/inputdialog")
    -- Find the actual association object to edit
    local asso = nil
    if graph and graph.associations then
        -- First try exact role match
        for _, a in ipairs(graph.associations) do
            if row.outgoing then
                if a.from == person.id and a.to == row.other_id and (a.rela == row.role or a.label == row.role) then asso = a; break end
            else
                if a.to == person.id and a.from == row.other_id and (a.rela == row.role or a.label == row.role) then asso = a; break end
            end
        end
        -- Fallback: any association between these two people
    -- Fallback: find family relation
    if not asso then
        local fam = nil
        if store.findFamilyForCouple then
            fam = store:findFamilyForCouple(graph, person.id, row.other_id)
        end
        if fam then
            asso = fam
            asso._is_family = true
        end
    end
    if not asso then
            for _, a in ipairs(graph.associations) do
                if row.outgoing then
                    if a.from == person.id and a.to == row.other_id then asso = a; break end
                else
                    if a.to == person.id and a.from == row.other_id then asso = a; break end
                end
            end
        end
    end
    if not asso then
        UIManager:show(InfoMessage:new{ text = t(self, "graph_edit_no_relation", "No relation found to edit."), timeout = 3 })
        return
    end
    asso._original_kind = asso.kind or (asso._is_family and "fam" or "asso")

    local function openField(field, label, hint)
        local dlg
        dlg = InputDialog:new{
            title = label,
            input = tostring(asso[field] or ""),
            input_hint = hint,
            buttons = {{
                { text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(dlg) end },
                { text = t(self, "save", "Save"), is_enter_default = true, callback = function()
                    local v = dlg:getInputText()
                    UIManager:close(dlg)
                    if v ~= nil then
                        if v == "" then asso[field] = nil else asso[field] = v end
                    end
                    self:editRelationDialog(character, other, row, person, graph, ctx, store, opts)
                end },
            }},
        }
        UIManager:show(dlg)
        if dlg.onShowKeyboard then dlg:onShowKeyboard() end
    end

    local items = {}
    table.insert(items, { text = t(self, "graph_edit_kind", "Kind: %s"):format(asso.kind or "asso"), callback = function()
        local d
        d = ButtonDialog:new{ title = t(self, "graph_edit_kind", "Kind"),
            buttons = {
                {{ text = "asso", callback = function() UIManager:close(d); asso.kind = "asso"; self:editRelationDialog(character, other, row, person, graph, ctx, store, opts) end }},
                {{ text = "fam", callback = function() UIManager:close(d); asso.kind = "fam"; self:editRelationDialog(character, other, row, person, graph, ctx, store, opts) end }},
                {{ text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(d) end }},
            } }
        UIManager:show(d)
    end })
    table.insert(items, { text = t(self, "graph_edit_rela", "Relation: %s"):format(asso.rela or ""), callback = function() openField("rela", t(self, "graph_edit_rela", "Relation"), "spouse, parent, child, sibling…") end })
    table.insert(items, { text = t(self, "graph_edit_from_role", "From role: %s"):format(asso.from_role or ""), callback = function() openField("from_role", t(self, "graph_edit_from_role", "From role"), "wife, son, daughter…") end })
    table.insert(items, { text = t(self, "graph_edit_to_role", "To role: %s"):format(asso.to_role or ""), callback = function() openField("to_role", t(self, "graph_edit_to_role", "To role"), "husband, mother…") end })
    table.insert(items, { text = t(self, "graph_edit_between", "Between label: %s"):format(asso.between_label or ""), callback = function() openField("between_label", t(self, "graph_edit_between", "Between label"), "siblings, cousins…") end })
    table.insert(items, { text = t(self, "graph_edit_note", "Note: %s"):format(asso.note or ""), callback = function() openField("note", t(self, "graph_edit_note", "Note"), "optional note") end })
    table.insert(items, { text = t(self, "graph_edit_quote", "Quote: %s"):format(asso.quote or ""), callback = function() openField("quote", t(self, "graph_edit_quote", "Quote"), "source quote") end })
    table.insert(items, { text = t(self, "save", "Save"), callback = function()
        -- Handle kind conversion between asso and fam per .ged spec
        local original_kind = asso._original_kind or asso.kind or "asso"
        local new_kind = asso.kind or "asso"
        if original_kind ~= new_kind then
            local from_id, to_id
            if asso._is_family then
                -- Family record: convert to association
                from_id = asso.husb or asso.wife or person.id
                to_id = asso.wife or asso.husb or row.other_id
                -- Determine who is parent/child if it's a parent-child fam
                local is_parent_child = false
                if asso.husb == person.id or asso.wife == person.id then
                    -- person is a parent, other is child (or vice versa)
                    local parent_id = (asso.husb == person.id) and asso.husb or asso.wife
                    local child_id = row.other_id
                    if parent_id == person.id then
                        from_id, to_id = person.id, row.other_id
                    else
                        from_id, to_id = row.other_id, person.id
                    end
                    is_parent_child = true
                end
                -- Remove family from graph
                graph.families[asso.id or row.fam_id] = nil
                if store.dedupeFamilyChildren then store:dedupeFamilyChildren(graph) end
                if is_parent_child then
                    local rela = (from_id == person.id) and "parent" or "child"
                    store:addAssociation(graph, from_id, to_id, rela, asso.note, ctx)
                else
                    store:addAssociation(graph, from_id, to_id, asso.rela or "spouse", asso.note, ctx)
                end
            else
                -- Association record: convert to family
                from_id = asso.from
                to_id = asso.to
                -- Remove association
                for i = #graph.associations, 1, -1 do
                    local a = graph.associations[i]
                    if (a.from == from_id and a.to == to_id) or (a.from == to_id and a.to == from_id) then
                        table.remove(graph.associations, i)
                        break
                    end
                end
                local rela = asso.rela or "spouse"
                if rela == "spouse" then
                    store:addSpouse(graph, from_id, to_id, ctx)
                elseif rela == "parent" then
                    store:addParentChild(graph, from_id, to_id, ctx)
                elseif rela == "child" then
                    store:addParentChild(graph, to_id, from_id, ctx)
                elseif rela == "sibling" then
                    store:addSibling(graph, from_id, to_id, ctx)
                else
                    -- Keep as association for non-FEM types
                    store:addAssociation(graph, from_id, to_id, rela, asso.note, ctx)
                end
                if store.dedupeFamilyChildren then store:dedupeFamilyChildren(graph) end
            end
        end
        store:save(ctx.slug, graph)
        if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
        trace("showCharacterRelationships from=edit_save person_id=" .. tostring(character and character.id or "?"))
        self:showCharacterRelationships(character, opts)
    end })
    table.insert(items, { text = t(self, "close", "Close"), callback = function()
        trace("showCharacterRelationships from=edit_close person_id=" .. tostring(character and character.id or "?"))
        self:showCharacterRelationships(character, opts)
    end })

    if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
    self.active_graph_menu = nil
    local menu = Menu:new{
        title = t(self, "graph_edit_title", "Edit relation: %s"):format(other and other.name or ""),
        item_table = items,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        close_callback = function() self.active_graph_menu = nil end,
    }
    self.active_graph_menu = menu
    UIManager:show(menu)
end

function M:showAddRelationshipDialog(character, person, graph, ctx, store, opts)
    local others = {}
    for _, other in ipairs(store:visiblePeople(graph, ctx)) do
        if other.id ~= person.id then table.insert(others, other) end
    end
    if #others == 0 then
        UIManager:show(InfoMessage:new{ text = t(self, "graph_need_other_person", "Add another visible character before creating a relationship."), timeout = 3 })
        return
    end

    local Menu = require("ui/widget/menu")
    local items = {}
    for _, other in ipairs(others) do
        table.insert(items, {
            text = other.name,
            callback = function()
                if self.active_graph_pick then UIManager:close(self.active_graph_pick) end
                self.active_graph_pick = nil
                self:showRelationshipTypeDialog(character, person, other, graph, ctx, store, opts)
            end,
        })
    end
    self.active_graph_pick = Menu:new{
        title = t(self, "graph_pick_person", "Related character"),
        item_table = items,
        is_borderless = true,
        title_bar_fm_style = true,
        close_callback = function() self.active_graph_pick = nil end,
    }
    UIManager:show(self.active_graph_pick)
end

function M:showRelationshipTypeDialog(character, person, other, graph, ctx, store, opts)
    local dialog
    dialog = ButtonDialog:new{
        title = (t(self, "graph_pick_type", "How is %s related to %s?")):format(person.name, other.name),
        buttons = {
            {{
                text = t(self, "graph_role_spouse", "Spouse"),
                callback = function()
                    UIManager:close(dialog)
                    store:addSpouse(graph, person.id, other.id, ctx)
                    store:save(ctx.slug, graph)
                    if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                    trace("showCharacterRelationships from=add_spouse person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                end,
            }},
            {{
                text = t(self, "graph_add_as_parent", "Other is parent"),
                callback = function()
                    UIManager:close(dialog)
                    store:addParentChild(graph, other.id, person.id, ctx)
                    store:save(ctx.slug, graph)
                    if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                    trace("showCharacterRelationships from=add_parent person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                end,
            }},
            {{
                text = t(self, "graph_add_as_child", "Other is child"),
                callback = function()
                    UIManager:close(dialog)
                    store:addParentChild(graph, person.id, other.id, ctx)
                    store:save(ctx.slug, graph)
                    if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                    trace("showCharacterRelationships from=add_child person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                end,
            }},
            {{
                text = t(self, "graph_add_asso", "Other link (ally, rival…)"),
                callback = function()
                    UIManager:close(dialog)
                    self:promptAssociationLabel(character, person, other, graph, ctx, store, opts)
                end,
            }},
            {{
                text = t(self, "graph_determine_ai", "Determine the link with AI"),
                callback = function()
                    UIManager:close(dialog)
                    if self.determineRelationWithAI then
                        self:determineRelationWithAI(character, person, other, opts)
                    end
                end,
            }},
            {{
                text = t(self, "cancel", "Cancel"),
                callback = function()
                    UIManager:close(dialog)
                    trace("showCharacterRelationships from=pick_type_cancel person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                end,
            }},
        },
    }
    UIManager:show(dialog)
end

function M:promptAssociationLabel(character, person, other, graph, ctx, store, opts)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = (t(self, "graph_asso_prompt", "%s is … of %s")):format(person.name, other.name),
        input = "",
        input_hint = t(self, "graph_asso_hint", "Ally, Rival, Mentor…"),
        buttons = {{
            {
                text = t(self, "cancel", "Cancel"),
                callback = function()
                    UIManager:close(dialog)
                    trace("showCharacterRelationships from=prompt_asso_cancel person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                end,
            },
            {
                text = t(self, "save", "Save"),
                is_enter_default = true,
                callback = function()
                    local rela = dialog:getInputText()
                    UIManager:close(dialog)
                    if rela and rela ~= "" then
                        store:addAssociation(graph, person.id, other.id, rela, nil, ctx)
                        store:save(ctx.slug, graph)
                        if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                    end
                    trace("showCharacterRelationships from=prompt_asso_save person_id=" .. tostring(character and character.id or "?"))
                    self:showCharacterRelationships(character, opts)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    if dialog.onShowKeyboard then dialog:onShowKeyboard() end
end

function M:sharePathHint(path)
    local extra = {}
    local candidates = {
        "/sdcard/Download",
        "/sdcard/downloads",
        "/storage/emulated/0/Download",
    }
    for _, dir in ipairs(candidates) do
        local attr_ok = false
        local f = io.open(dir .. "/.", "r")
        if f then f:close(); attr_ok = true end
        if not attr_ok then
            local probe = io.open(dir, "r")
            if probe then probe:close(); attr_ok = true end
        end
        -- Directory existence: try creating a file listing via opening a dummy write is too invasive.
        local listed = io.popen and io.popen('test -d "' .. dir .. '" && echo yes')
        if listed then
            local ans = listed:read("*l")
            listed:close()
            if ans == "yes" then
                local dest = dir .. "/" .. (path:match("([^/]+)$") or "xray-series.ged")
                local src = io.open(path, "r")
                if src then
                    local data = src:read("*a")
                    src:close()
                    local out = io.open(dest, "w")
                    if out then
                        out:write(data)
                        out:close()
                        table.insert(extra, dest)
                    end
                end
                break
            end
        end
    end
    return extra[1]
end

function M:exportSeriesGedcom()
    if self.rebuildSeriesGraphFromCaches then
        pcall(function() self:rebuildSeriesGraphFromCaches() end)
    end
    local graph, ctx, store = self:syncSeriesGraphFromBook()
    local lang = self.loc and self.loc.getLanguage and self.loc:getLanguage() or "en"
    ctx.language = lang
    local snap = store:snapshotAt(graph, ctx)
    local path = store:getExportPath(ctx.slug)
    store:ensureDirectory(path)
    local mention = (lang == "fr") and "Première mention" or "First mention"
    local note = string.format("X-Ray snapshot at book %s, chapter %s. Spoiler-gated facts after this point are omitted.",
        tostring(ctx.book_index or 1), tostring(ctx.chapter_index or 1))
    local ok, err = Gedcom.writeFile(path, snap, {
        source = ctx.series_name or ctx.slug,
        first_mention_type = mention,
        note = note,
    })
    if not ok then
        return nil, err or "write failed"
    end
    local sidecar_path = RichFields.sidecarPathForGedcom(path)
    if sidecar_path then
        if self.collectCompanionPlaces then
            ctx.places = self:collectCompanionPlaces(ctx)
        end
        RichFields.writeSidecar(sidecar_path, RichFields.buildSidecar(snap, ctx))
        self:sharePathHint(sidecar_path)
    end
    local shared = self:sharePathHint(path)
    return path, nil, shared, ctx
end

function M:canOpenCharacterMapSite()
    local ok, Device = pcall(require, "device")
    if ok and Device and Device.canOpenLink and Device:canOpenLink() then
        return true, Device
    end
    return false, ok and Device or nil
end

function M:exportAndOpenCharacterMap()
    local zip_path, err, ctx
    if self.exportCompanionZip then
        zip_path, err, ctx = self:exportCompanionZip()
    else
        local ged_path, ged_err, shared
        ged_path, ged_err, shared, ctx = self:exportSeriesGedcom()
        zip_path, err = ged_path, ged_err
        if shared then zip_path = shared end
    end
    if not zip_path then
        UIManager:show(InfoMessage:new{
            text = (t(self, "graph_export_failed", "Could not export the GEDCOM file: %s")):format(tostring(err)),
            timeout = 4,
        })
        return
    end

    local can_open, Device = self:canOpenCharacterMapSite()
    local live_url = self.companionLiveUrl and self:companionLiveUrl() or nil
    local site = live_url or (self.companionPublicUrl and self:companionPublicUrl(ctx)) or SeriesGraph.SITE_URL
    if live_url and self.syncCompanionNow then
        pcall(function() self:syncCompanionNow({ force = true }) end)
    end

    local instructions
    if can_open and live_url then
        instructions = t(self, "companion_open_live",
            "Open the live companion on this device, or on a phone/computer with the same token URL.\n\nZip saved to:\n%s")
        instructions = instructions:format(zip_path)
    elseif can_open then
        instructions = t(self, "companion_open_zip",
            "A companion zip was saved to:\n%s\n\nOpen the site, then choose that zip or the KOReader series folder. The timeline will open at your current chapter.")
        instructions = instructions:format(zip_path)
    else
        instructions = t(self, "companion_share_zip",
            "This device cannot open a browser from KOReader.\n\nCopy this zip to a phone or computer:\n%s\n\nThen open:\n%s\nand load the zip.")
        instructions = instructions:format(zip_path, site)
    end

    local dialog
    local buttons = {}
    if can_open then
        table.insert(buttons, {{
            text = live_url
                and t(self, "companion_open_live_btn", "Open live companion")
                or t(self, "graph_open_site", "Open character map site"),
            callback = function()
                UIManager:close(dialog)
                pcall(function() Device:openLink(site) end)
            end,
        }})
    end
    table.insert(buttons, {{
        text = t(self, "companion_export_zip", "Export companion zip"),
        callback = function()
            UIManager:close(dialog)
            UIManager:show(InfoMessage:new{
                text = (t(self, "companion_zip_saved", "Companion zip saved to:\n%s")):format(zip_path),
                timeout = 5,
            })
        end,
    }})
    table.insert(buttons, {{
        text = t(self, "close", "Close"),
        callback = function() UIManager:close(dialog) end,
    }})

    dialog = ButtonDialog:new{
        title = instructions,
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function M:gedcomSearchPaths()
    local DataStorage = require("datastorage")
    local settings = DataStorage:getSettingsDir()
    local slug = select(1, self:resolveSeriesGraphIdentity())
    local paths = {
        settings .. "/xray/series",
        settings .. "/xray",
        "/sdcard/Download",
        "/sdcard/downloads",
        "/storage/emulated/0/Download",
    }
    if slug and slug ~= "" then
        table.insert(paths, 1, settings .. "/xray/series/" .. slug)
    end
    return paths
end

function M:findDefaultGedcomFile()
    local preferred = {}
    for _, dir in ipairs(self:gedcomSearchPaths()) do
        local listed = io.popen and io.popen('ls -1 "' .. dir .. '" 2>/dev/null')
        if listed then
            for name in listed:lines() do
                if tostring(name):lower():match("%.ged$") then
                    table.insert(preferred, dir .. "/" .. name)
                end
            end
            listed:close()
        end
    end
    table.sort(preferred, function(a, b)
        local ca = Gedcom.chapterFromPath(a) or 0
        local cb = Gedcom.chapterFromPath(b) or 0
        if ca ~= cb then return ca > cb end
        return a > b
    end)
    return preferred[1], preferred
end

function M:applyImportedGraphToBookCache(graph, store)
    local changed = false
    local lists = { self.characters, self.book_data and self.book_data.characters }
    for _, list in ipairs(lists) do
        for _, character in ipairs(list or {}) do
            local person = store:findPersonForCharacter(graph, character)
            if person then
                if character.graph_id ~= person.id then
                    character.graph_id = person.id
                    changed = true
                end
                if (not character.occupation or character.occupation == "" or character.occupation == "---")
                    and person.occupation and person.occupation ~= "" then
                    character.occupation = person.occupation
                    changed = true
                end
                if (not character.gender or character.gender == "" or character.gender == "---")
                    and person.gender and person.gender ~= "" then
                    character.gender = person.gender
                    changed = true
                end
                if (not character.description or character.description == "" or character.description == "---")
                    and person.description and person.description ~= "" then
                    character.description = person.description
                    changed = true
                end
            end
        end
    end
    if changed and self.saveCurrentBookCache and self.book_data then
        self:saveCurrentBookCache(self.book_data)
    end
    return changed
end

function M:importGedcomFile(path, opts)
    opts = opts or {}
    if not path or path == "" then return nil, "missing path" end
    local snapshots = Gedcom.listChapterSnapshots(path)
    local parsed_list = {}
    local latest
    for _, snap_path in ipairs(snapshots) do
        local parsed, err = Gedcom.parseFile(snap_path)
        if not parsed then return nil, err or ("cannot parse " .. snap_path) end
        parsed.chapter_index = parsed.chapter_index or Gedcom.chapterFromPath(snap_path)
        table.insert(parsed_list, parsed)
        latest = parsed
    end
    if not latest then
        latest = select(1, Gedcom.parseFile(path))
        if not latest then return nil, "cannot parse GEDCOM" end
        parsed_list = { latest }
    end

    local graph, ctx, store = self:syncSeriesGraphFromBook()
    local book_index = tonumber(opts.book_index) or 1
    local first_seen = store:firstSeenFromSnapshots(parsed_list)
    local import_ctx = {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = book_index,
        import_chapter = latest.chapter_index or Gedcom.chapterFromPath(path) or 1,
        first_seen = first_seen,
    }
    local stats
    graph, stats = store:importParsedGedcom(graph, latest, import_ctx)
    graph.gedcom_coverage = {
        book_index = book_index,
        through_chapter = import_ctx.import_chapter,
        path = path,
    }
    store:save(ctx.slug, graph)
    self._series_graph = graph
    self._series_graph_ctx = ctx
    self:applyImportedGraphToBookCache(graph, store)
    stats = stats or {}
    stats.path = path
    stats.people = 0
    for _ in pairs(latest.people or {}) do stats.people = stats.people + 1 end
    stats.family_count = 0
    for _ in pairs(latest.families or {}) do stats.family_count = stats.family_count + 1 end
    stats.association_count = #(latest.associations or {})
    return stats
end

function M:finishGedcomImport(path)
    local _, _, current_index = self:resolveSeriesGraphIdentity()
    local book_index = tonumber(current_index) or 1
    local stats, err = self:importGedcomFile(path, { book_index = book_index })
    if not stats then
        UIManager:show(InfoMessage:new{
            text = (t(self, "graph_import_failed", "Could not import the GEDCOM file: %s")):format(tostring(err)),
            timeout = 4,
        })
        return
    end
    UIManager:show(InfoMessage:new{
        text = (t(self, "graph_import_done", "Imported %d people, %d families, %d associations.")):format(
            stats.people or 0, stats.family_count or 0, stats.association_count or 0),
        timeout = 5,
    })
end

function M:importCharacterMapGedcom()
    local default_path, found = self:findDefaultGedcomFile()
    local PathChooser = nil
    local ok_pc, pc = pcall(require, "ui/widget/pathchooser")
    if ok_pc then PathChooser = pc end

    local function choose_file()
        if not PathChooser then
            if default_path then
                self:finishGedcomImport(default_path)
            else
                UIManager:show(InfoMessage:new{
                    text = t(self, "graph_import_none", "No GEDCOM file found. Copy a .ged file to the device and try again."),
                    timeout = 4,
                })
            end
            return
        end
        local start_dir = default_path and default_path:match("^(.*)/[^/]+$") or (self:gedcomSearchPaths()[1])
        UIManager:show(PathChooser:new{
            title = t(self, "graph_import_pick", "Choose a GEDCOM file"),
            path = start_dir,
            select_directory = false,
            file_filter = function(filename)
                return tostring(filename or ""):lower():match("%.ged$") ~= nil
            end,
            onConfirm = function(chosen)
                self:finishGedcomImport(chosen)
            end,
        })
    end

    if default_path and found and #found > 0 then
        local dialog
        dialog = ButtonDialog:new{
            title = t(self, "graph_import_map", "Import character map / GEDCOM"),
            buttons = {
                {{
                    text = (t(self, "graph_import_found", "Import %s")):format(default_path:match("([^/]+)$") or default_path),
                    callback = function()
                        UIManager:close(dialog)
                        self:finishGedcomImport(default_path)
                    end,
                }},
                {{
                    text = t(self, "graph_import_pick", "Choose a GEDCOM file"),
                    callback = function()
                        UIManager:close(dialog)
                        choose_file()
                    end,
                }},
                {{
                    text = t(self, "cancel", "Cancel"),
                    callback = function() UIManager:close(dialog) end,
                }},
            },
        }
        UIManager:show(dialog)
        return
    end
    choose_file()
end

function M:clearSeriesGraphCache()
    self._series_graph = nil
    self._series_graph_ctx = nil
end

return M
