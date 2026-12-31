--[[
    xray_library.lua
    All the books, in one file: settings/xray/library.sqlite3. It takes the place of xray_cache.lua, of
    settings/xray/books/ and of the series file. Screens still receive entries in their old form
    (xray_store_export.lua) and give them back; here only what changed is written.

    The file is opened for each piece of work and closed again. So no other process ever holds it by
    accident, and it is always whole.

    load(path)        the entries of a book
    save(path, data)  writes the differences since load
    series(slug)      all the volumes of a series
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Store = require(plugin_path .. "xray_store")
local Draft = require(plugin_path .. "xray_store_draft")
local Import = require(plugin_path .. "xray_store_import")
local Export = require(plugin_path .. "xray_store_export")

local M = {}

local LISTS = { "characters", "historical_figures", "locations", "terms" }
local KIND = { characters = "person", historical_figures = "person", locations = "place", terms = "term" }
-- Written as rows, or meaningless in another session
local NOT_A_FIELD = { characters = true, historical_figures = true, locations = true, terms = true, timeline = true,
    chapter_narratives = true, title = true, author = true, book_title = true, book_author = true, series = true, series_slug = true,
    series_index = true, cached_at = true, cache_version = true, series_context_loaded = true, order = true, friezes = true,
    path = true, saved_at = true }

-- What was handed out for each book, to know what changed. Texts are shared with it, not copied.
local sessions = {}
M.sessions = sessions
M.options = {}      -- for tests: SQ3, path, wal, now
M.place_of = nil    -- function(path): { chapter, at }, page_of(chapter, at) for the open book

local function json()
    local ok, lib = pcall(require, "json")
    return ok and lib or require("rapidjson")
end
local function decoded(text)
    local ok, value = pcall(json().decode, text or "")
    return ok and value or nil
end

local function log(text)
    local ok, logger = pcall(require, plugin_path .. "xray_logger")
    if ok and type(logger) == "table" and logger.log then pcall(logger.log, logger, "XRayLibrary: " .. text) end
end

function M.file()
    return M.options.path or require("datastorage"):getSettingsDir() .. "/xray/library.sqlite3"
end

-- KOReader has SQLite everywhere. A computer running the tests may not.
function M.available()
    if M.options.SQ3 then return true end
    if M._found == nil then M._found = (pcall(require, "lua-ljsqlite3/init")) end
    return M._found
end

-- Runs work(store) with the file open. Nil and the reason when it cannot be opened: nothing is
-- then read as empty, and nothing is written.
function M.with(work)
    local wal = M.options.wal
    if wal == nil then
        local ok, device = pcall(require, "device")
        wal = ok and type(device) == "table" and device.canUseWAL and device:canUseWAL() or false
    end
    if not M._folder_made and not M.options.path then
        M._folder_made = true
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        local settings = require("datastorage"):getSettingsDir()
        if ok and type(lfs) == "table" and lfs.mkdir then
            for _, folder in ipairs({ settings, settings .. "/xray" }) do pcall(lfs.mkdir, folder) end
        end
    end
    local store, happened, aside = Store.open(M.file(), { SQ3 = M.options.SQ3, wal = wal, now = M.options.now })
    if not store then
        log("cannot be opened: " .. tostring(happened))
        return nil, happened
    end
    if happened then
        log(happened .. ", the damaged file is " .. tostring(aside))
        sessions = {}
        M.sessions = sessions
    end
    local result = { pcall(work, store) }
    store:close()
    if not result[1] then
        log("failed: " .. tostring(result[2]))
        return nil, result[2]
    end
    return unpack(result, 2)
end

local function is_own(item)
    return type(item) == "table" and (item.source ~= "series_prior" or item.user_edits ~= nil or item.name_backup ~= nil)
end

local function ignored(key)
    return key == "sort_order" or (type(key) == "string" and key:sub(1, 1) == "_")
end

-- A copy of the tables only: texts are never changed in place in Lua
local function snapshot(value, depth)
    if type(value) ~= "table" then return value end
    if (depth or 0) > 12 then return nil end
    local copy = {}
    for k, v in pairs(value) do if not ignored(k) and type(v) ~= "function" then copy[k] = snapshot(v, (depth or 0) + 1) end end
    return copy
end

local function same(a, b, depth)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" or (depth or 0) > 12 then return false end
    for k, v in pairs(a) do if not ignored(k) and type(v) ~= "function" and not same(v, b[k], (depth or 0) + 1) then return false end end
    for k, v in pairs(b) do if a[k] == nil and not ignored(k) and type(v) ~= "function" then return false end end
    return true
end

local function book_at(store, path)
    local row = store:query({ "owner" }, "SELECT owner FROM housekeeping WHERE key='path' AND value=?", path)[1]
    return row and store:find("book", { id = row.owner })[1]
end

local function aside(store, owner, key)
    local row = store:find("housekeeping", { owner = owner, key = key })[1]
    return row and row.value
end

-- ---------------------------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------------------------

local function remember(path, book, data)
    local session = { book = book.id, story = book.id .. "#1", items = {}, fields = {} }
    for _, list in ipairs(LISTS) do
        session.items[list] = {}
        for _, item in ipairs(data[list] or {}) do
            if is_own(item) and item.entity_id then session.items[list][item.entity_id] = snapshot(item) end
        end
    end
    session.timeline, session.narratives = snapshot(data.timeline or {}), snapshot(data.chapter_narratives or {})
    for key, value in pairs(data) do if not NOT_A_FIELD[key] then session.fields[key] = snapshot(value) end end
    sessions[path] = session
    return session
end

local function exporter(store, book, path)
    local options = M.place_of and path and M.place_of(path) or {}
    -- Without the layout of the book, an invented one: 100 pages a chapter. The code that reads old
    -- pages turns them into present ones by the share of the chapter.
    options.page_of = options.page_of or function(chapter, at) return math.floor(100 * (chapter + 1) + 99 * at + 0.5) end
    return Export.open(store, book, options)
end
local function export(store, book, path) return exporter(store, book, path):volume() end

-- Brings the old files over, once: the whole series of this book
function M.bringOver(store, path)
    if aside(store, "path:" .. path, "cleared") then return nil end
    local VolumeStore = require(plugin_path .. "xray_volume_store")
    local CacheManager = require(plugin_path .. "xray_cachemanager")
    local open = VolumeStore.loadFile(path)
    if not open then
        local data = CacheManager.oldFile and CacheManager.oldFile(path)
        if data and VolumeStore.hasAnalysis(data) then
            open = { path = path, title = data.book_title or data.title, series_slug = data.series_slug,
                series_index = data.series_index, data = VolumeStore.extract(data) }
        end
    end
    if not open or not VolumeStore.hasAnalysis(open.data) then return nil end
    local slug = open.data.series_slug or open.series_slug
    if slug == "" then slug = nil end
    local records = {}
    for _, record in ipairs(slug and VolumeStore.filesOfSeries(slug) or {}) do
        if record.path and not book_at(store, record.path) then records[#records + 1] = record end
    end
    local mine
    for _, record in ipairs(records) do if record.path == path then mine = true end end
    if not mine then records[#records + 1] = open end
    local graph
    if slug then
        local full = utils.loadLuaTableFile(require("datastorage"):getSettingsDir() .. "/xray/series/" .. slug .. ".graph.lua")
        if type(full) == "table" and type(full.people) == "table" then
            graph = { people = {} }
            for id, person in pairs(full.people) do graph.people[person.id or id] = { sex = person.sex } end
        end
    end
    local volumes = {}
    for i, record in ipairs(records) do
        record.data.series_index = tonumber(record.data.series_index or record.series_index)
        volumes[i] = { data = record.data, title = record.title }
    end
    local draft = Draft.new()
    local report = Import.run(draft, volumes, { series = slug, series_title = open.data.series, graph = graph })
    local by_story = {}
    for _, volume in ipairs(volumes) do by_story[volume.story] = volume end
    local done
    store:write(function()
        done = draft:finish():apply(store, report.stories)
        for i, volume in ipairs(volumes) do
            store:put("housekeeping", { owner = volume.book, key = "path", value = records[i].path })
            store:put("housekeeping", { owner = volume.book, key = "saved_at", value = tostring(os.time()) })
        end
    end)
    local unplaced = 0
    for _, n in pairs(report.unplaced) do unplaced = unplaced + n end
    log(("%d books brought over from the old files: %d rows%s"):format(#volumes, done.added,
        unplaced > 0 and (", %d FIELDS WITHOUT A PLACE"):format(unplaced) or ""))
    return book_at(store, path)
end

function M.load(path)
    if not path then return nil end
    return M.with(function(store)
        local book = book_at(store, path) or M.bringOver(store, path)
        if not book then return nil end
        local data = export(store, book, path)
        data.cached_at = tonumber((aside(store, book.id, "saved_at") or ""):match("^%d+")) or os.time()
        data.path, data.saved_at = nil, nil
        remember(path, book, data)
        pcall(store.dailyCopy, store)
        return data
    end)
end

-- The entries as they are in the file, without changing what save() compares with
function M.peek(path)
    return path and M.with(function(store)
        local book = book_at(store, path)
        if not book then return nil end
        local data = export(store, book, path)
        data.cached_at = tonumber((aside(store, book.id, "saved_at") or ""):match("^%d+"))
        data.path, data.saved_at, data.prior_copies, data.series_prior_stamps = nil, nil, nil, nil
        return data
    end)
end

function M.has(path)
    return path and M.with(function(store) return book_at(store, path) ~= nil end) or false
end

-- Changes each time something is saved for this book
function M.stamp(path)
    return path and M.with(function(store)
        local book = book_at(store, path)
        return book and aside(store, book.id, "saved_at") or nil
    end)
end

-- ---------------------------------------------------------------------------------------------
-- Writing
-- ---------------------------------------------------------------------------------------------

local function known_names(store, book, session)
    local known, scopes = {}, { [book.id] = true }
    if book.series_id then scopes[book.series_id] = true end
    local kinds, inside = {}, {}
    for scope in pairs(scopes) do for _, row in ipairs(store:find("entity", { scope_id = scope })) do inside[row.id] = true end end
    for _, row in ipairs(store:find("fact", { field = "kind" })) do kinds[row.entity_id] = row.value end
    for _, row in ipairs(store:find("name", { kind = "main" })) do
        local key = (kinds[row.entity_id] or "person") .. ":" .. row.key
        if inside[row.entity_id] and not known[key] then known[key] = row.entity_id end
    end
    for _, row in ipairs(store:find("housekeeping")) do
        local story = inside[row.owner] and row.key:match("^aside (%S+)")
        local value = story and decoded(row.value)
        if value and value.graph_id then known["graph:" .. value.graph_id] = row.owner end
    end
    -- What this very book calls so comes first
    for list, items in pairs(session.items) do
        for id, item in pairs(items) do known[KIND[list] .. ":" .. Import.fold(item.name)] = id end
    end
    return known
end

-- The earliest place at which any of these entities is known
local function first_place(store, ids)
    local order, best = {}, nil
    for _, row in ipairs(store:query({ "id", "number" }, [[SELECT story.id, book.series_number FROM story JOIN book ON book.id = story.book_id]])) do
        order[row.id] = row.number or 0
    end
    for _, id in ipairs(ids) do
        for _, row in ipairs(store:find("name", { entity_id = id })) do
            local a, b = order[row.known_story] or 0, best and (order[best.known_story] or 0)
            if not best or a < b or (a == b and (row.known_chapter < best.known_chapter
                or (row.known_chapter == best.known_chapter and row.known_at < best.known_at))) then best = row end
        end
    end
    return best and { known_story = best.known_story, known_chapter = best.known_chapter, known_at = best.known_at }
end

local function add_at(store, name, place, row)
    for column, value in pairs(place) do row[column] = value end
    return store:add(name, row)
end

local function mark(merge) return tostring(merge.category) .. "\0" .. tostring(merge.name) .. "\0" .. tostring(merge.keep) end

-- Entries that left the lists, or came back
function M._comeAndGo(store, session, data, present, gone)
    local hidden = {}
    local withdrawn = {}
    for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do withdrawn[row.subject] = true end
    for _, row in ipairs(store:find("decision", { kind = "deleted" })) do
        if not withdrawn[row.id] then hidden[row.subject] = hidden[row.subject] or {} table.insert(hidden[row.subject], row) end
    end
    for _, row in ipairs(store:find("link", { kind = "same" })) do
        if not withdrawn[row.id] and row.nature ~= "not" then
            hidden[row.from_id] = hidden[row.from_id] or {}
            table.insert(hidden[row.from_id], row)
        end
    end
    local back = 0
    for id, list in pairs(present) do
        -- A figure of history may stay in its own list while its other sheet was joined to another
        if hidden[id] and list ~= "historical_figures" then
            for _, row in ipairs(hidden[id]) do
                add_at(store, "decision", { known_story = row.known_story, known_chapter = row.known_chapter, known_at = row.known_at },
                    { kind = "withdrawn", subject = row.id })
            end
            back = back + 1
        end
    end
    local merged, deleted = 0, 0
    local by_name = {}
    for _, list in ipairs(LISTS) do
        for _, item in ipairs(data[list] or {}) do
            if is_own(item) and item.entity_id then by_name[list .. "\0" .. Import.fold(item.name)] = item.entity_id end
        end
    end
    for id, one in pairs(gone) do
        if not hidden[id] and not present[id] then
            local keep
            for _, merge in ipairs(data.entity_merges or {}) do
                local entity = merge.entity and merge.entity.entity_id
                if merge.category == one.list and (entity == id or (not entity and Import.fold(merge.name) == Import.fold(one.item.name))) then
                    keep = by_name[one.list .. "\0" .. Import.fold(merge.keep)] or keep
                end
            end
            if keep and keep ~= id then
                add_at(store, "link", first_place(store, { id, keep }) or {}, { kind = "same", nature = "mistake", from_id = id, to_id = keep, source = "reader" })
                merged = merged + 1
            else
                local place = first_place(store, { id })
                if place then
                    add_at(store, "decision", place, { kind = "deleted", subject = id })
                    deleted = deleted + 1
                end
            end
        end
    end
    return back, merged, deleted
end

local function new_book(store, path, data)
    local id = Import.bookId(data.book_title or data.title or path:match("([^/\\]+)$"), data.author or data.book_author)
    local base, n = id, 1
    while #store:find("book", { id = id }) > 0 do n = n + 1 id = base .. "-" .. n end
    local book = { id = id, title = data.book_title or data.title or path:match("([^/\\]+)$"), author = data.author or data.book_author }
    store:put("book", book)
    store:put("housekeeping", { owner = id, key = "path", value = path })
    return book
end

--[[
    Writes what changed since the book was loaded. All or nothing. Returns true, or false when nothing was
    written, in which case the next save tries everything again.
]]
function M.save(path, data)
    if not path or type(data) ~= "table" then return false end
    local started = os.clock()
    local saved = M.with(function(store)
        local book = book_at(store, path) or M.bringOver(store, path)
        local own = 0
        for _, list in ipairs(LISTS) do for _, item in ipairs(data[list] or {}) do if is_own(item) then own = own + 1 end end end
        local session = sessions[path]
        if not book then
            if own == 0 and #(data.timeline or {}) == 0 and not next(data.chapters_fetched or {}) then return true end
            session = nil
        end
        local report
        store:write(function()
            book = book or new_book(store, path, data)
            if not session or session.book ~= book.id then session = remember(path, book, export(store, book, path)) end
            local before = 0
            for _, items in pairs(session.items) do for _ in pairs(items) do before = before + 1 end end
            if before > 0 and own == 0 then error("refused to replace an analysis with an empty one", 0) end

            -- What changed
            local old_part, new_part, touched = {}, {}, {}
            local present, gone, fresh = {}, {}, {}
            local sheets, returned = nil, {}
            local known
            for _, list in ipairs(LISTS) do
                old_part[list], new_part[list] = {}, {}
                for _, item in ipairs(data[list] or {}) do
                    if is_own(item) then
                        if not item.entity_id then
                            known = known or known_names(store, book, session)
                            local id = item.graph_id and known["graph:" .. item.graph_id] or known[KIND[list] .. ":" .. Import.fold(item.name)]
                            if id and present[id] ~= list then item.entity_id = id end
                        elseif present[item.entity_id] == list then
                            item.entity_id = nil -- a copy made from another entry
                        end
                        local id = item.entity_id
                        if id then present[id] = list end
                        local old = id and session.items[list][id]
                        if id and not old then
                            -- Back in the list, or known by its name: what the store holds of it is what may change
                            sheets = sheets or exporter(store, book, path):prepare()
                            old = sheets:sheet(id, list)
                            returned[#returned + 1] = { list, item }
                        end
                        if not old or not same(old, item) then
                            table.insert(new_part[list], item)
                            if old then table.insert(old_part[list], old) end
                            if id then touched[id] = true else fresh[item] = list end
                        end
                    end
                end
            end
            for list, items in pairs(session.items) do
                for id, item in pairs(items) do if present[id] ~= list then gone[id] = { list = list, item = item } end end
            end
            local events = not same(session.timeline, data.timeline or {}) or not same(session.narratives, data.chapter_narratives or {})
            local changed = 0
            for _, list in ipairs(LISTS) do changed = changed + #new_part[list] end

            -- Rows
            local places
            if changed > 0 or events then
                places = Import.Places.new(data)
                for _, row in ipairs(store:find("chapter", { story_id = session.story })) do places:title(row.number, row.title) end
            end
            local function draft_of(part, all)
                local whole = { title = book.title, author = book.author, series_index = data.series_index or book.series_number,
                    entity_merges = data.entity_merges }
                for _, list in ipairs(LISTS) do whole[list] = part[list] end
                if events then whole.timeline, whole.chapter_narratives = all.timeline, all.narratives end
                local draft, trace = Draft.new(), {}
                known = known or known_names(store, book, session)
                local names = {}
                for key, value in pairs(known) do names[key] = value end
                Import.run(draft, { { data = whole, book = book.id, places = places } },
                    { series = data.series_slug ~= "" and data.series_slug or nil, series_title = data.series, known = names, trace = trace, partial = true })
                return draft:finish(), trace
            end
            report = { added = 0, replaced = 0, withdrawn = 0 }
            if changed > 0 or events then
                local before_draft = draft_of(old_part, { timeline = session.timeline, narratives = session.narratives })
                local mine = before_draft:apply(store, { session.story }, { entities = touched }, true)
                local after, trace = draft_of(new_part, { timeline = data.timeline, narratives = data.chapter_narratives })
                local ids
                report, ids = after:apply(store, { session.story }, { entities = touched, mine = mine, others = events and { true } or nil })
                for item in pairs(fresh) do
                    item.entity_id = ids[trace[item]] or trace[item]
                    if item.entity_id then present[item.entity_id] = fresh[item] end
                end
            end
            report.back, report.merged, report.deleted = 0, 0, 0
            if next(gone) or #returned > 0 then
                report.back, report.merged, report.deleted = M._comeAndGo(store, session, data, present, gone)
            end

            -- The book itself, and what no screen shows
            local described = { id = book.id, title = data.book_title or data.title or book.title, author = data.author or data.book_author or book.author,
                language = book.language, series_id = data.series_slug ~= "" and data.series_slug or nil, series_number = tonumber(data.series_index) }
            if not same(described, book) then store:put("book", described) end
            for number, title in pairs(places and places.titles or {}) do
                store:put("chapter", { id = session.story .. "/" .. number, story_id = session.story, number = number, title = title })
            end
            for key, value in pairs(data) do
                if not NOT_A_FIELD[key] and type(value) ~= "function" and type(value) ~= "userdata" and not same(session.fields[key], value) then
                    local clean = snapshot(value)
                    store:put("housekeeping", { owner = book.id, key = key, value = json().encode(clean) })
                    session.fields[key] = clean
                end
            end
            for key in pairs(session.fields) do
                if data[key] == nil then
                    store:remove("housekeeping", { owner = book.id, key = key })
                    session.fields[key] = nil
                end
            end
            local order = {}
            for _, list in ipairs(LISTS) do for _, item in ipairs(data[list] or {}) do
                if is_own(item) and item.entity_id then order[#order + 1] = item.entity_id end
            end end
            order = table.concat(order, " ")
            if order ~= session.order then store:put("housekeeping", { owner = book.id, key = "order", value = order }) end
            session.order = order
            M._count = (M._count or 0) + 1
            store:put("housekeeping", { owner = book.id, key = "saved_at", value = os.time() .. "." .. M._count })

            session.pending = function()
                for list, items in pairs(new_part) do
                    for _, item in ipairs(items) do if item.entity_id then session.items[list][item.entity_id] = snapshot(item) end end
                end
                for _, one in ipairs(returned) do session.items[one[1]][one[2].entity_id] = snapshot(one[2]) end
                for id, one in pairs(gone) do session.items[one.list][id] = nil end
                if events then session.timeline, session.narratives = snapshot(data.timeline or {}), snapshot(data.chapter_narratives or {}) end
            end
        end)
        -- Only once it is in the file
        session.pending()
        session.pending = nil
        if report.added + report.withdrawn + report.back + report.merged + report.deleted > 0 then
            log(("saved in %.0f ms: %d added, %d replaced, %d withdrawn, %d merged, %d deleted, %d back"):format((os.clock() - started) * 1000, report.added, report.replaced,
                report.withdrawn, report.merged, report.deleted, report.back))
        end
        M.last_report = report
        return true
    end)
    if not saved then sessions[path] = nil end
    return saved == true
end

-- The reader cleared this book: it starts again from nothing. Its rows stay, out of every series.
function M.clear(path)
    sessions[path] = nil
    return M.with(function(store)
        local book = book_at(store, path)
        store:write(function()
            store:put("housekeeping", { owner = "path:" .. path, key = "cleared", value = tostring(os.time()) })
            if book then
                store:remove("housekeeping", { owner = book.id, key = "path" })
                store:put("book", { id = book.id, title = book.title, author = book.author, language = book.language })
            end
        end)
        return true
    end)
end

-- ---------------------------------------------------------------------------------------------
-- A series
-- ---------------------------------------------------------------------------------------------

local function series_owner(slug) return "series:" .. slug end

-- What the series file held: { books = { [number] = volume }, book_paths, ... }. Nil when unknown.
function M.series(slug)
    if not slug or slug == "" then return nil end
    return M.with(function(store)
        local text = aside(store, series_owner(slug), "file")
        local kept = decoded(text)
        local volumes = store:find("book", { series_id = slug })
        if not kept and #volumes == 0 then return nil end
        local out = kept or { series_slug = slug }
        local books, paths = {}, {}
        for number, entry in pairs(out.books or {}) do books[tonumber(number)] = entry end
        for number, path in pairs(out.book_paths or {}) do paths[tonumber(number)] = path end
        for _, book in ipairs(volumes) do
            local number = tonumber(book.series_number)
            if number then
                local path = aside(store, book.id, "path")
                local entry = export(store, book, nil)
                local old = books[number]
                entry.source = "local_xray"
                if type(old) == "table" and old.timeline_summarized then
                    entry.timeline, entry.timeline_summarized = old.timeline, true
                end
                books[number], paths[number] = entry, path or paths[number]
            end
        end
        out.books, out.book_paths, out.cache_version, out.series_slug = books, paths, "6.0", slug
        return out
    end)
end

function M.paths(slug)
    return M.with(function(store)
        local out = {}
        for _, book in ipairs(store:find("book", { series_id = slug })) do out[#out + 1] = aside(store, book.id, "path") end
        return out
    end) or {}
end

function M.keepsSeries(slug)
    return M.with(function(store) return aside(store, series_owner(slug), "file") ~= nil end) or false
end

-- Changes when a volume of the series does
function M.seriesStamp(slug)
    return slug and M.with(function(store)
        local parts = { tostring(aside(store, series_owner(slug), "file_at")) }
        for _, book in ipairs(store:find("book", { series_id = slug })) do parts[#parts + 1] = book.id .. tostring(aside(store, book.id, "saved_at")) end
        return table.concat(parts, "|")
    end)
end

-- Keeps what is not in the library: volumes never analysed here, summaries, where the files are
function M.saveSeries(slug, data)
    return M.with(function(store)
        local here = {}
        for _, book in ipairs(store:find("book", { series_id = slug })) do if book.series_number then here[tonumber(book.series_number)] = true end end
        local kept = {}
        for key, value in pairs(data) do if key ~= "books" and key ~= "book_paths" and type(value) ~= "function" then kept[key] = value end end
        kept.books, kept.book_paths = {}, {}
        for number, entry in pairs(data.books or {}) do
            local n = tonumber(number)
            if n and here[n] then
                kept.books[tostring(n)] = { title = entry.title, author = entry.author, timeline_summarized = entry.timeline_summarized,
                    timeline = entry.timeline_summarized and snapshot(entry.timeline) or nil }
            else
                kept.books[tostring(number)] = snapshot(entry)
            end
        end
        for number, path in pairs(data.book_paths or {}) do kept.book_paths[tostring(number)] = path end
        local text = json().encode(kept)
        if text ~= aside(store, series_owner(slug), "file") then
            M._count = (M._count or 0) + 1
            store:put("housekeeping", { owner = series_owner(slug), key = "file", value = text })
            store:put("housekeeping", { owner = series_owner(slug), key = "file_at", value = os.time() .. "." .. M._count })
        end
        return true
    end) == true
end

return M
