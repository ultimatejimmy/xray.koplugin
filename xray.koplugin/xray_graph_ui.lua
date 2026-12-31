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
local PersonDates = require(plugin_path .. "xray_person_dates")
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
    if self.repairGraphChapterGates then
        pcall(function() self:repairGraphChapterGates(graph, ctx.book_index) end)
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
                    chapter_pct = gate.chapter_pct,
                    ch_start_page = gate.ch_start_page,
                    ch_end_page = gate.ch_end_page,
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
    for key, narrative in utils.sortedPairs(cache.chapter_narratives or {}) do
        if type(narrative) == "table" then
            local chapter = tonumber(narrative.chapter_index)
            if previous or not chapter or chapter <= current_chapter then
                narratives[key] = narrative
            end
        end
    end

    local relations = {}
    for key, rels in utils.sortedPairs(cache.chapter_relations or {}) do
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
    -- The open volume may hold chapters scanned ahead: the tree gets each person as known here
    local originals
    if not book_is_fully_readable(book.index, ctx) and tonumber(book.index) == tonumber(ctx.book_index) and self.hideUnreached then
        originals = slice.characters
        slice.characters = {}
        for i, character in ipairs(originals) do
            local known = self:resolvedCharacterForGraph(character)
            known.source, known.id = character.source, character.id
            slice.characters[i] = known
        end
    end
    if store.splitStolenPrimaryAliases then
        store:splitStolenPrimaryAliases(graph, slice.characters or {})
    end
    store:feedFromBook(graph, { characters = slice.characters or {} }, {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = book.index,
    })
    for i, character in ipairs(originals or {}) do
        character.graph_id = slice.characters[i] and slice.characters[i].graph_id or character.graph_id
    end
    PersonDates.note(graph, book.index, slice.characters, cache.characters)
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
    for _, relations in utils.sortedPairs(slice.chapter_relations or {}) do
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
    -- Before merges: a merged person keeps the earlier of two dates, so both must be right.
    local moved = PersonDates.apply(graph, store)
    if moved > 0 and self.log then self:log("XRayPlugin: first appearance corrected for " .. moved .. " people of the family tree.") end
    -- Remove deleted/tombstoned characters from the graph
    if self.getDeletedEntries then
        local deleted = self:getDeletedEntries() or {}
        local deleted_names = {}
        for _, d in ipairs(deleted) do
            -- Only the character's own name counts: a deleted term or a shared alias such as
            -- "Le Roi" must not take somebody else out of the graph.
            if d.category == "characters" and type(d.name) == "string" then
                deleted_names[utils.nameKey(d.name)] = true
            end
        end
        local ids = {}
        for id, person in pairs(graph.people or {}) do
            local pname = utils.nameKey(person.name)
            if deleted_names[pname] then table.insert(ids, id) end
        end
        for _, id in ipairs(ids) do store:removePerson(graph, id) end
    end
    if self.applyMergesToGraph then self:applyMergesToGraph(graph, store) end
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
    graph.restore_final = graph.restore_mine -- every volume is in: corrections find their people now or never
    store:save(ctx.slug, graph)
    local adopted, why = pcall(function() M.adoptGraphPeople(self, graph, ctx) end)
    if not adopted and self.log then self:log("XRayPlugin: entries for the people of the tree failed: " .. tostring(why)) end
    self._series_graph = graph
    self._series_graph_ctx = ctx
    if self.noteSeriesGraphView then self:noteSeriesGraphView(ctx) end
    return graph, ctx, store
end

-- Everybody in the tree needs an entry in the book's list: without one there is nothing to
-- edit, merge or underline. An entry can be missing after the list was lost, or because a
-- relationship brought the person in. Returns how many entries were added.
function M:adoptGraphPeople(graph, ctx)
    local index = tonumber(ctx and ctx.book_index)
    local own_index = tonumber(self.book_data and self.book_data.series_index)
    -- While another volume is being scanned, the lists are not those of the open book.
    if not graph or not index or type(self.characters) ~= "table" or (own_index and own_index ~= index) then return 0 end
    if self.isAnthologyMode and self:isAnthologyMode() then return 0 end
    local listed = {}
    local listed_ids = {}
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or nil
    for _, item in ipairs(self.characters) do
        listed[utils.nameKey(item.name)] = true
        for _, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do
            if type(alias) == "string" then listed[utils.nameKey(alias)] = true end
        end
        -- The same person can have another name in this volume
        local person = item.graph_id and (graph.people or {})[item.graph_id]
        if person and store and store.storedIdFits and store:storedIdFits(graph, item, person) then listed_ids[person.id] = true end
    end
    local added = 0
    for _, person in utils.sortedPairs(graph.people or {}) do
        local gate = type(person.visible_from) == "table" and person.visible_from or {}
        local book = tonumber(gate.book_index) or index
        local key = utils.nameKey(person.name)
        -- A name that is already somebody's alias is a possible duplicate: the reader decides.
        if key ~= "" and not listed[key] and not listed_ids[person.id] and book <= index
            and not (self.isListedAsMerged and self:isListedAsMerged(person.name, self.characters)) then
            local entry = M.characterFromGraphPerson(person)
            entry.id, entry.books, entry.aliases = nil, nil, {}
            for _, alias in ipairs(person.aliases or {}) do table.insert(entry.aliases, alias) end
            if book == index then
                entry.source = nil
                entry.visible_from = { chapter_index = tonumber(gate.chapter_index) or 1, page_hint = tonumber(gate.page_hint) }
                entry.states = {}
                for _, state in ipairs(person.states or {}) do
                    if (tonumber(state.book_index) or index) == index then
                        local copy = {}
                        for field, value in pairs(state) do if field ~= "book_index" then copy[field] = value end end
                        table.insert(entry.states, copy)
                    end
                end
                if #entry.states == 0 then entry.states = nil end
            else
                -- Known from an earlier volume: like the other copies of earlier volumes.
                entry.source, entry.visible_from = "series_prior", nil
                entry.is_series, entry.from_series, entry.source_book = true, true, book
            end
            if not (self.isBlockedByDeletion and self:isBlockedByDeletion("characters", entry)) then
                table.insert(self.characters, entry)
                listed[key] = true
                added = added + 1
            end
        end
    end
    if added > 0 then
        self.book_data = self.book_data or {}
        self.book_data.characters = self.characters
        if self.log then self:log("XRayPlugin: " .. added .. " people of the family tree had no entry in this book; added.") end
        if self.checkpointHorizonScan then pcall(function() self:checkpointHorizonScan() end) end
    end
    return added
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
    if self.activateReachedCorrections then pcall(function() self:activateReachedCorrections() end) end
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
    if self.hideUnreached then self:hideUnreached(copy, character) end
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
        if copy.occupation or character.user_edits then
            copy.occupation = self:resolveEntityDetail(character, "occupation") or copy.occupation
        end
    end
    if self.applyDetailEdits then self:applyDetailEdits(copy, character) end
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
    if disk_graph and not (disk_graph.restore_mine and next(disk_graph.people) == nil) then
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
    if self.applyChapterCorrections and type(delta) == "table" and delta.corrections then
        local at = self:getSeriesGraphContext()
        pcall(function() self:applyChapterCorrections(delta, opts.book_index or at.book_index, opts.chapter_index or at.chapter_index) end)
    end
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
        is_gate_unlocked = ctx.is_gate_unlocked,
    }
    -- The people of an earlier volume belong to that volume, and the reader knows all of it
    local earlier = book_index and book_is_fully_readable(book_index, { book_index = ctx.book_index })
    if earlier then
        feed_ctx.book_index, feed_ctx.chapter_index, feed_ctx.page = book_index, nil, nil
    end
    local characters = opts.characters or self.characters
    if type(characters) == "table" then
        local visible_chars = {}
        for _, character in ipairs(characters) do
            local visible = true
            if self.isEntityVisibleAtCurrentPosition and not feed_ctx.full_book and not earlier then
                visible = self:isEntityVisibleAtCurrentPosition(character, reader_chapter, reader_page)
            end
            if visible then
                local sheet = character
                if self.resolvedCharacterForGraph and not earlier then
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
    -- With its place in the chapter, a page of the open book keeps its meaning in another layout
    if opts.page_hint and self._buildGateForPage and book_index == tonumber(ctx.book_index)
        and self.getCurrentChapterIndex and self:getCurrentChapterIndex(opts.page_hint) == chapter_index then
        gate = self:_buildGateForPage(opts.page_hint)
        gate.book_index = book_index
    end
    local stamped = store:stampChapterRelationGates(relations, gate)
    local merge_ctx = {
        slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = tonumber(ctx.book_index) or book_index,
        chapter_index = reader_chapter,
        page = reader_page or ctx.page,
        require_visible = true,
        full_book = false,
        is_gate_unlocked = ctx.is_gate_unlocked,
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
        -- One person looked up by the reader adds links; only a scan of the chapter replaces them.
        if opts.append then
            local kept = {}
            for _, item in ipairs(cache.chapter_relations[key] or {}) do table.insert(kept, item) end
            for _, item in ipairs(stamped) do table.insert(kept, item) end
            cache.chapter_relations[key] = kept
        else
            cache.chapter_relations[key] = stamped
        end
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
        text = t(self, "graph_rebuild_cache", "Rebuild cache from graph"),
        callback = function()
            if self.active_details_dialog then
                UIManager:close(self.active_details_dialog)
                self.active_details_dialog = nil
            end
            UIManager:nextTick(function()
                self:rebuildCacheFromGraph()
            end)
        end,
    })
end

function M:rebuildCacheFromGraph()
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local slug = ctx.slug
    local store = self:getSeriesGraphStore()
    if not slug or not store then return 0 end

    local graph = store:load(slug)
    if not graph then return 0 end

    local cache_relations = store:exportRelationsToCache(graph, ctx)
    local total = 0

    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    for _, book in ipairs(books) do
        local bi = tonumber(book.index)
        if bi then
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
            for key, rels in utils.sortedPairs(cache_relations) do
                local kbi, kci = key:match("^(%d+):(%d+)$")
                if tonumber(kbi) == bi then
                    book_relations[key] = rels
                    cache.chapters_fetched[key] = true
                    total = total + #rels
                end
            end

            if next(book_relations) then
                for key, rels in utils.sortedPairs(book_relations) do
                    cache.chapter_relations[key] = rels
                end
            end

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

        if cache and cache.books then
            for bi_str, book_data in utils.sortedPairs(cache.books) do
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

-- Row role (the other person's) -> label for the sheet character: key, male, female, neutral.
local KIN_SENTENCE = {
    spouse = { "graph_role_spouse", "husband", "wife", "spouse" },
    parent = { "graph_role_child", "son", "daughter", "child" },
    child = { "graph_role_parent", "father", "mother", "parent" },
    sibling = { "graph_role_sibling", "brother", "sister", "sibling" },
    half_sibling = { "graph_role_half_sibling", "half-brother", "half-sister", "half-sibling" },
    grandparent = { "graph_role_grandchild", "grandson", "granddaughter", "grandchild" },
    grandchild = { "graph_role_grandparent", "grandfather", "grandmother", "grandparent" },
    great_grandparent = { "graph_role_great_grandchild", "great-grandson", "great-granddaughter", "great-grandchild" },
    great_grandchild = { "graph_role_great_grandparent", "great-grandfather", "great-grandmother", "great-grandparent" },
    ancestor = { "graph_role_descendant", "descendant", "descendant", "descendant" },
    descendant = { "graph_role_ancestor", "ancestor", "ancestor", "ancestor" },
    uncle = { "graph_role_niece", "nephew", "niece", "niece or nephew" },
    niece = { "graph_role_uncle", "uncle", "aunt", "uncle or aunt" },
    great_uncle = { "graph_role_great_niece", "great-nephew", "great-niece", "great-niece or great-nephew" },
    great_niece = { "graph_role_great_uncle", "great-uncle", "great-aunt", "great-uncle or great-aunt" },
    cousin = { "graph_role_cousin", "cousin", "cousin", "cousin" },
    distant_cousin = { "graph_role_distant_cousin", "distant cousin", "distant cousin", "distant cousin" },
    distant_relative = { "graph_role_distant_relative", "distant relative", "distant relative", "distant relative" },
}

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
        -- from_role is what the link's first person is to the second, whoever's sheet is open.
        local role = row.from_role or row.role
        if row.outgoing then
            return sentence:format(person_name, lower_role(role), other_name)
        end
        return sentence:format(other_name, lower_role(role), person_name)
    end
    if row and row.kind == "marriage" then return sentence:format(person_name, row.term.text, other_name) end
    -- The row names what the other person is; the sentence says what the sheet character is.
    local labels = row and KIN_SENTENCE[row.role]
    local role
    if labels then
        role = gendered_role(self, person, labels[1] .. "_m", labels[2], labels[1] .. "_f", labels[3], labels[1] .. "_n", labels[4])
    else
        role = lower_role(row and row.role)
    end
    -- A cousin can be a brother-in-law too
    if row and row.also then role = role .. " " .. t(self, "graph_and", "and") .. " " .. row.also.text end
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
        -- Recorded links can be changed. Deduced ones only follow from them.
        local sections = {
            { rows = {}, title = t(self, "graph_section_family", "Recorded family links (hold to change)") },
            { rows = {}, title = t(self, "graph_section_deduced", "Deduced from the family tree") },
            { rows = {}, title = t(self, "graph_section_marriage", "By marriage, deduced from the family tree") },
            { rows = {}, title = t(self, "graph_section_other", "Other links (hold to change)") },
        }
        for _, row in ipairs(rels) do
            local section = (row.kind == "asso" and 4) or (row.kind == "marriage" and 3) or (row.derived and 2) or 1
            table.insert(sections[section].rows, row)
        end
        local ordered = {}
        for _, section in ipairs(sections) do
            for i, row in ipairs(section.rows) do
                table.insert(ordered, { row = row, header = i == 1 and section or nil })
            end
        end
        for _, entry in ipairs(ordered) do
            local row = entry.row
            if entry.header then
                if #items > 0 then items[#items].separator = true end
                table.insert(items, {
                    text = entry.header.title,
                    mandatory = tostring(#entry.header.rows),
                    bold = true,
                    select_enabled = false,
                })
            end
            local other = graph.people[row.other_id]
            local other_name = other and other.name or row.other_id
            table.insert(items, {
                text = M.relationSentence(self, person, other, row),
                callback = function()
                    -- A relative absent from this book's list still has a sheet in the series graph.
                    local target_char = self:findBookCharacterForPerson(other)
                        or M.characterFromGraphPerson(store:resolvePersonAt(other, ctx))
                    if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
                    self.active_graph_menu = nil
                    if target_char then self:showCharacterDetails(target_char, opts) end
                end,
                hold_callback = function()
                    if row.derived then
                        -- Through whom: a relation by marriage is hard to follow otherwise
                        local through = {}
                        for i, id in ipairs(row.way and row.way.path or {}) do
                            through[i] = graph.people[id] and graph.people[id].name or tostring(id)
                        end
                        UIManager:show(InfoMessage:new{
                            text = M.relationSentence(self, person, other, row) .. "\n\n"
                                .. (#through > 0 and table.concat(through, " → ") .. "\n\n" or "")
                                .. (present(row.note) and "« " .. row.note .. " »\n\n" or "")
                                .. t(self, "graph_deduced_hint", "This link is deduced from recorded marriages, parents and siblings. To change it, change those."),
                        })
                        return
                    end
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
                                    self:fixWithAI(character, { other = other, on_done = function() self:showCharacterRelationships(character, opts) end })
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
                                    local ok, result, saved = pcall(function()
                                        local removed = store:removeRelation(graph, person.id, row)
                                        local was_saved = store:save(ctx.slug, graph)
                                        if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                                        return removed, was_saved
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
        text = t(self, "graph_find_missing", "Look for missing links with AI (known sheets only)"),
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
            self:showCompanionAddress()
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

-- A character entry built from a series-graph person, as seen at the current position
-- (pass a view from resolvePersonAt or visiblePeople, not the stored record).
function M.characterFromGraphPerson(person)
    if not person then return nil end
    return RichFields.copyPersonRichFields({
        id = person.id,
        graph_id = person.id,
        name = person.name,
        aliases = person.aliases or {},
        role = person.role,
        status = person.status,
        gender = person.gender,
        sex = person.sex,
        occupation = person.occupation,
        description = person.description,
        books = person.books or {},
        visible_from = person.visible_from,
        source = "series_graph",
    }, person)
end

function M:findBookCharacterForPerson(person)
    if not person then return nil end
    local lists = { self.characters, self.book_data and self.book_data.characters }
    local name = utils.nameKey(person.name)
    local names = { [name] = true }
    for _, alias in ipairs(person.aliases or {}) do
        names[utils.nameKey(alias)] = true
    end
    for _, list in ipairs(lists) do
        for _, character in ipairs(list or {}) do
            if utils.nameKey(character.name) == name then return character end
        end
    end
    local graph, store = self._series_graph, self.getSeriesGraphStore and self:getSeriesGraphStore()
    for _, list in ipairs(lists) do
        for _, character in ipairs(list or {}) do
            if character.graph_id and character.graph_id == person.id
                and (not graph or not store or store:storedIdFits(graph, character, person)) then return character end
        end
    end
    -- Aliases such as "Le Roi" are shared, so they only count when they fit one character.
    for _, list in ipairs(lists) do
        local match, count = nil, 0
        for _, character in ipairs(list or {}) do
            local hit = names[utils.nameKey(character.name)]
            for _, alias in ipairs(character.aliases or {}) do
                hit = hit or names[utils.nameKey(alias)]
            end
            if hit then match, count = character, count + 1 end
        end
        if count == 1 then return match end
        if count > 1 then return nil end
    end
    return nil
end

function M:editRelationDialog(character, other, row, person, graph, ctx, store, opts)
    local Menu = require("ui/widget/menu")
    local InputDialog = require("ui/widget/inputdialog")
    local asso = row.asso
    if not asso then
        -- Parent, child, sibling and spouse links have a type and nothing else to edit.
        self:showRelationshipTypeDialog(character, person, other, graph, ctx, store, opts, row)
        return
    end

    -- The words of the link the reader has reached, as everywhere else
    local shown = {}
    if store.linkText then
        shown.rela, shown.to_role = store:linkText(graph, asso, ctx)
        shown.from_role = asso.from_role and shown.rela
    end

    local function openField(field, label, hint)
        local dlg
        dlg = InputDialog:new{
            title = label,
            input = tostring(shown[field] or asso[field] or ""),
            input_hint = hint,
            buttons = {{
                { text = t(self, "cancel", "Cancel"), callback = function() UIManager:close(dlg) end },
                { text = t(self, "save", "Save"), is_enter_default = true, callback = function()
                    local v = dlg:getInputText()
                    UIManager:close(dlg)
                    if v ~= nil then
                        store:editAssociation(graph, asso, field, v)
                    end
                    self:editRelationDialog(character, other, row, person, graph, ctx, store, opts)
                end },
            }},
        }
        UIManager:show(dlg)
        if dlg.onShowKeyboard then dlg:onShowKeyboard() end
    end

    local items = {}
    table.insert(items, { text = t(self, "graph_edit_type", "Change to a family link…"), callback = function()
        if self.active_graph_menu then UIManager:close(self.active_graph_menu) end
        self.active_graph_menu = nil
        self:showRelationshipTypeDialog(character, person, other, graph, ctx, store, opts, row)
    end })
    table.insert(items, { text = t(self, "graph_edit_rela", "Relation: %s"):format(shown.rela or asso.rela or ""), callback = function() openField("rela", t(self, "graph_edit_rela", "Relation"), "spouse, parent, child, sibling…") end })
    table.insert(items, { text = t(self, "graph_edit_from_role", "From role: %s"):format(shown.from_role or asso.from_role or ""), callback = function() openField("from_role", t(self, "graph_edit_from_role", "From role"), "wife, son, daughter…") end })
    table.insert(items, { text = t(self, "graph_edit_to_role", "To role: %s"):format(shown.to_role or asso.to_role or ""), callback = function() openField("to_role", t(self, "graph_edit_to_role", "To role"), "husband, mother…") end })
    table.insert(items, { text = t(self, "graph_edit_between", "Between label: %s"):format(asso.between_label or ""), callback = function() openField("between_label", t(self, "graph_edit_between", "Between label"), "siblings, cousins…") end })
    table.insert(items, { text = t(self, "graph_edit_note", "Note: %s"):format(asso.note or ""), callback = function() openField("note", t(self, "graph_edit_note", "Note"), "optional note") end })
    table.insert(items, { text = t(self, "graph_edit_quote", "Quote: %s"):format(asso.quote or ""), callback = function() openField("quote", t(self, "graph_edit_quote", "Quote"), "source quote") end })
    table.insert(items, { text = t(self, "save", "Save"), callback = function()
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

-- Choose how two people are linked. With `row`, the choice replaces that recorded link.
function M:showRelationshipTypeDialog(character, person, other, graph, ctx, store, opts, row)
    local dialog
    local function choice(text, add)
        return {{
            text = text,
            callback = function()
                UIManager:close(dialog)
                if store:stateRelation(graph, person.id, other.id, row, add) then
                    store:save(ctx.slug, graph)
                    if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                else
                    UIManager:show(InfoMessage:new{ text = t(self, "character_correction_failed", "Could not correct the relationship."), timeout = 5 })
                end
                self:showCharacterRelationships(character, opts)
            end,
        }}
    end
    local buttons = {
        choice(t(self, "graph_role_spouse", "Spouse"), function()
            return store:addSpouse(graph, person.id, other.id, ctx)
        end),
        choice(t(self, "graph_add_as_parent", "Other is parent"), function()
            return store:addParentChild(graph, other.id, person.id, ctx)
        end),
        choice(t(self, "graph_add_as_child", "Other is child"), function()
            return store:addParentChild(graph, person.id, other.id, ctx)
        end),
        choice(t(self, "graph_role_sibling", "Sibling"), function()
            return store:addSibling(graph, person.id, other.id, ctx)
        end),
        {{
            text = t(self, "graph_add_asso", "Other link (ally, rival…)"),
            callback = function()
                UIManager:close(dialog)
                self:promptAssociationLabel(character, person, other, graph, ctx, store, opts, row)
            end,
        }},
    }
    if not row then
        table.insert(buttons, {{
            text = t(self, "graph_determine_ai", "Determine the link with AI"),
            callback = function()
                UIManager:close(dialog)
                if self.determineRelationWithAI then
                    self:determineRelationWithAI(character, person, other, opts)
                end
            end,
        }})
    end
    table.insert(buttons, {{
        text = t(self, "cancel", "Cancel"),
        callback = function()
            UIManager:close(dialog)
            self:showCharacterRelationships(character, opts)
        end,
    }})
    dialog = ButtonDialog:new{
        title = (t(self, "graph_pick_type", "How is %s related to %s?")):format(person.name, other.name),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function M:promptAssociationLabel(character, person, other, graph, ctx, store, opts, row)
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
                        store:stateRelation(graph, person.id, other.id, row, function()
                            return store:addAssociation(graph, person.id, other.id, rela, nil, ctx)
                        end)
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

function M:exportSeriesGedcom(opts)
    if not (opts and opts.rebuilt) and self.rebuildSeriesGraphFromCaches then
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
