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
-- Where the reader is, and how the text is laid out: written, but nothing is to be worked out again for it
local ONLY_PLACE = { reading_progress_page = true, reading_furthest_page = true, page_markers = true, page_layout = true,
    last_fetch_page = true, last_fetch_xpointer = true, prior_copies = true, series_prior_stamps = true }

-- What was handed out for each book, to know what changed. Texts are shared with it, not copied.
local sessions = {}
M.sessions = sessions
-- Volumes handed out and still in use somewhere: a series does not need a second copy of them
local given = {}
M.options = {}      -- for tests: SQ3, path, wal, now
M.place_of = nil    -- function(path): { place = { chapter, at }, page_of(chapter, at) for the open book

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

-- The key of a name is made from its text (Import.fold). When the way to make it changes, those that are
-- written are made again, once: an old key would no longer find its name, and somebody would be there twice.
local KEYS = "2"
local function current_keys(store)
    if (store:find("housekeeping", { owner = "", key = "name_keys" })[1] or {}).value == KEYS then return end
    store:write(function()
        local count = 0
        for _, row in ipairs(store:query({ "id", "text", "key" }, "SELECT id, text, key FROM name")) do
            local key = Import.fold(row.text)
            if key ~= row.key then
                store:_run('UPDATE "name" SET "key"=? WHERE "id"=?', { key, row.id }, 2)
                count = count + 1
            end
        end
        store:put("housekeeping", { owner = "", key = "name_keys", value = KEYS })
        if count > 0 then log("keys of names made again: " .. count) end
    end)
end

-- Once: the moments of a chapter were all placed at its end. Each goes where it is told (Import.partPlace), so that
-- they unlock while the chapter is read.
local PARTS = "1"
local function placed_parts(store)
    if (store:find("housekeeping", { owner = "", key = "part_places" })[1] or {}).value == PARTS then return end
    store:write(function()
        local gone, heads, lists, count = {}, {}, {}, 0
        for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do gone[row.subject] = true end
        for _, row in ipairs(store:find("replaces")) do gone[row.old_id] = true end
        for _, row in ipairs(store:find("event")) do
            if not gone[row.id] then
                if row.part_of then
                    local key = row.part_of .. (row.note == "journey" and " journey" or "")
                    lists[key] = lists[key] or {}
                    table.insert(lists[key], row)
                else
                    heads[row.id] = row
                end
            end
        end
        for _, list in pairs(lists) do
            local head = heads[list[1].part_of]
            for _, row in ipairs(head and head.known_at == 1 and list or {}) do
                local at = Import.partPlace(head.known_at, row.position or 1, #list)
                if row.known_at ~= at then
                    local function moved(name, old, change)
                        local new = {}
                        for column, value in pairs(old) do new[column] = value end
                        new.id, new.made_on, new.number, new.made_at, new.known_at = nil, nil, nil, nil, at
                        for column, value in pairs(change or {}) do new[column] = value end
                        return store:add(name, new, { old.id })
                    end
                    local id = moved("event", row)
                    for _, one in ipairs(store:find("event_entity", { event_id = row.id })) do
                        if not gone[one.id] then moved("event_entity", one, { event_id = id }) end
                    end
                    count = count + 1
                end
            end
        end
        store:put("housekeeping", { owner = "", key = "part_places", value = PARTS })
        if count > 0 then log(count .. " moments placed inside their chapter") end
    end)
end

-- Once: until 1 January 2027 the tree said again, as its own, a correction made on the website, even after it had been
-- changed there. Such a row repeats one that is gone, a few seconds after the change. What it had pushed aside comes back.
local ECHOES = "2"
local function no_echoes(store)
    if (store:find("housekeeping", { owner = "", key = "no_echoes" })[1] or {}).value == ECHOES then return end
    store:write(function()
        local gone, aside_by, theirs, by_id = {}, {}, {}, {}
        for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do gone[row.subject] = true end
        for _, row in ipairs(store:find("replaces")) do
            gone[row.old_id] = true
            aside_by[row.new_id] = aside_by[row.new_id] or {}
            table.insert(aside_by[row.new_id], row.old_id)
        end
        local rows = store:find("fact", { source = "reader" })
        local function key(row) return row.entity_id .. "\0" .. row.field .. "\0" .. row.value end
        for _, row in ipairs(rows) do
            by_id[row.id] = row
            if row.made_on ~= store.device and gone[row.id] then theirs[key(row)] = row end
        end
        for _, row in ipairs(rows) do
            local first = row.made_on == store.device and not gone[row.id] and theirs[key(row)]
            local pushed, only_theirs = nil, true
            for _, id in ipairs(aside_by[row.id] or {}) do
                local old = by_id[id]
                if old and old.made_on ~= store.device then pushed = old else only_theirs = false end
            end
            if first and row.made_at > first.made_at and only_theirs then
                if pushed then
                    local back = {}
                    for column, value in pairs(pushed) do back[column] = value end
                    back.id, back.made_on, back.number, back.made_at = nil, nil, nil, nil
                    store:add("fact", back, { row.id })
                else
                    store:add("decision", { kind = "withdrawn", subject = row.id, known_story = row.known_story, known_chapter = row.known_chapter, known_at = row.known_at })
                end
            end
        end
        store:put("housekeeping", { owner = "", key = "no_echoes", value = ECHOES })
    end)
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
    local file, result = M.file(), nil
    if M._keys_of ~= file or happened then
        local fine, why = pcall(function() current_keys(store) placed_parts(store) no_echoes(store) end)
        if fine then M._keys_of = file else log("keys of names: " .. tostring(why)) end
    end
    result = { pcall(work, store) }
    store:close()
    if not result[1] then
        log("failed: " .. tostring(result[2]))
        return nil, result[2]
    end
    return unpack(result, 2, table.maxn(result)) -- the first may be nil, and the reason comes after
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
local function export(store, book, path)
    local data = exporter(store, book, path):volume()
    -- The rows read for it are several times its size. Cleaned up now, before the next volume asks for
    -- fresh memory: what is taken from the system is seldom given back.
    if #data.characters + #data.terms > 100 then collectgarbage() end
    return data
end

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
            require(plugin_path .. "xray_tree").mergedNames(full)
            for id, person in pairs(full.people) do graph.people[person.id or id] = { sex = person.sex, name = person.name, aliases = person.aliases, merged = person.merged } end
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
        -- What is needed to save by differences is kept for the open book alone. For another volume it is
        -- read again when it is saved, which is rare.
        if not M.open_path or M.open_path == path then remember(path, book, data) end
        pcall(store.dailyCopy, store)
        given[path] = { stamp = aside(store, book.id, "saved_at"), ref = setmetatable({ data = data }, { __mode = "v" }) }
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

-- Short names two people share are not shown, but nobody took them out: the entries have them back
-- while they are compared and written. Returns what to do once it is done.
local function whole_names(data)
    local shown = {}
    for _, list in ipairs(LISTS) do
        for _, item in ipairs(data[list] or {}) do
            if item._shared_aliases and type(item.aliases) == "table" then
                local all, known = {}, {}
                for i, name in ipairs(item.aliases) do all[i] = name known[Import.fold(name)] = true end
                for _, name in ipairs(item.rejected_aliases or {}) do known[Import.fold(name)] = true end
                for _, one in ipairs(item._shared_aliases) do
                    if not known[Import.fold(one.alias)] then
                        known[Import.fold(one.alias)] = true
                        table.insert(all, math.min(one.place, #all + 1), one.alias)
                    end
                end
                shown[item], item.aliases = item.aliases, all
            end
        end
    end
    return function() for item, names in pairs(shown) do item.aliases = names end end
end

local COPIES = { ".day", ".day2", ".before" }

-- The copies that can be put back, the newest first: { file, made_at, before, people, places, terms }
function M.copies()
    local out = {}
    for _, suffix in ipairs(COPIES) do
        local file = M.file() .. suffix
        local handle = io.open(file, "rb")
        if handle then
            handle:close()
            pcall(function()
                local SQ3 = M.options.SQ3 or require("lua-ljsqlite3/init")
                local copy = SQ3.open(file)
                local one = { file = file, before = suffix == ".before" or nil, people = 0, places = 0, terms = 0 }
                local fine = pcall(function()
                    for _, name in ipairs({ "person", "place", "term" }) do
                        one[({ person = "people", place = "places", term = "terms" })[name]] =
                            tonumber(copy:rowexec("SELECT COUNT(DISTINCT entity_id) FROM fact WHERE field='kind' AND value='" .. name .. "'")) or 0
                    end
                    one.made_at = math.floor(tonumber(copy:rowexec("SELECT MAX(CAST(value AS REAL)) FROM housekeeping WHERE key='saved_at'")))
                end)
                copy:close()
                if fine and one.made_at then out[#out + 1] = one end
            end)
        end
    end
    table.sort(out, function(a, b) return a.made_at > b.made_at end)
    return out
end

--[[
    Puts a copy back, for every book. Nothing more is written until a book is opened: what the
    screens hold came from the library that went.
]]
function M.putBack(copy)
    local done, why = M.with(function(store) return store:replaceWith(copy.file, M.file() .. ".before") end)
    if done then
        M.sealed, M._keys_of = true, nil
        sessions, given = {}, {}
        M.sessions = sessions
    end
    return done, why
end

-- Whether what the screens hold of this entry is in the file: an edit is written a moment after it was made
function M.isWritten(path, item)
    local session = sessions[path]
    if not session or not item.entity_id or not is_own(item) then return true end
    for _, list in ipairs(LISTS) do
        local held = session.items[list][item.entity_id]
        if held then
            local shown = item._shared_aliases and whole_names({ [list] = { item } })
            local written = same(held, item)
            if shown then shown() end
            if written then return true end
        end
    end
    return false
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

local function last_number(store) return store:find("device", { id = store.device })[1].received or 0 end

-- What this device holds of each other one, "device:number ...". A deletion keeps it: what comes later from
-- there about the same entry was not seen, and is a question for the reader (View:conflicts)
function M.heldThen(store)
    local out = {}
    for _, row in ipairs(store:find("device")) do
        if row.id ~= store.device and row.received > 0 then out[#out + 1] = string.format("%s:%d", row.id, row.received) end
    end
    table.sort(out)
    return #out > 0 and table.concat(out, " ") or nil
end

-- Which rows a merge wrote on the entry that was kept: what an undoing takes back
function M._noteMerge(store, removed, keep, first)
    store:put("housekeeping", { owner = removed, key = "merged", value = json().encode({ keep = keep, device = store.device, first = first, last = last_number(store) }) })
end

-- Entries that left the lists, or came back
function M._comeAndGo(store, session, data, present, gone, first)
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
        for _, row in ipairs(not present[id] and hidden[id] or {}) do
            -- The tree has joined them a moment ago, before the sheets were written
            if row.kind == "same" and not aside(store, id, "merged") then M._noteMerge(store, id, row.to_id, first) end
        end
        if not hidden[id] and not present[id] then
            local keep
            for _, merge in ipairs(data.entity_merges or {}) do
                local entity = merge.entity and merge.entity.entity_id
                if merge.category == one.list and (entity == id or (not entity and Import.fold(merge.removed) == Import.fold(one.item.name))) then
                    keep = by_name[one.list .. "\0" .. Import.fold(merge.name)] or by_name[one.list .. "\0" .. Import.fold(merge.keep)] or keep
                end
            end
            if keep and keep ~= id then
                add_at(store, "link", first_place(store, { id, keep }) or {}, { kind = "same", nature = "mistake", from_id = id, to_id = keep, source = "reader" })
                merged = merged + 1
                M._noteMerge(store, id, keep, first)
            else
                local place = first_place(store, { id })
                if place then
                    add_at(store, "decision", place, { kind = "deleted", subject = id, other = M.heldThen(store) })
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
    Writes what changed since the book was loaded. All or nothing. Returns true, or false when it could not
    be written, in which case the next save tries everything again. Then whether anything had changed that
    the tree, the other volumes or the website should know.
]]
function M.save(path, data)
    if not path or type(data) ~= "table" then return false end
    if M.sealed then return true, false end
    local started = os.clock()
    local as_shown = whole_names(data)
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

            local first_number = last_number(store) + 1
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
                report.back, report.merged, report.deleted = M._comeAndGo(store, session, data, present, gone, first_number)
            end

            -- The book itself, and what no screen shows
            local news = changed > 0 or events or next(gone) ~= nil or #returned > 0
            local described = { id = book.id, title = data.book_title or data.title or book.title, author = data.author or data.book_author or book.author,
                language = book.language, series_id = data.series_slug ~= "" and data.series_slug or nil, series_number = tonumber(data.series_index) }
            if not same(described, book) then
                store:put("book", described)
                news = true
            end
            for number, title in pairs(places and places.titles or {}) do
                store:put("chapter", { id = session.story .. "/" .. number, story_id = session.story, number = number, title = title })
            end
            for key, value in pairs(data) do
                if not NOT_A_FIELD[key] and type(value) ~= "function" and type(value) ~= "userdata" and not same(session.fields[key], value) then
                    local clean = snapshot(value)
                    store:put("housekeeping", { owner = book.id, key = key, value = json().encode(clean) })
                    session.fields[key] = clean
                    news = news or not ONLY_PLACE[key]
                end
            end
            for key in pairs(session.fields) do
                if data[key] == nil then
                    store:remove("housekeeping", { owner = book.id, key = key })
                    session.fields[key] = nil
                    news = news or not ONLY_PLACE[key]
                end
            end
            local order = {}
            for _, list in ipairs(LISTS) do for _, item in ipairs(data[list] or {}) do
                if is_own(item) and item.entity_id then order[#order + 1] = item.entity_id end
            end end
            order = table.concat(order, " ")
            if order ~= session.order then store:put("housekeeping", { owner = book.id, key = "order", value = order }) end
            session.order = order
            if news or not aside(store, book.id, "saved_at") then
                M._count = (M._count or 0) + 1
                store:put("housekeeping", { owner = book.id, key = "saved_at", value = os.time() .. "." .. M._count })
                news = true
            end
            report.news = news
            -- Where the reader is in this book: what the others may show of an entity they share with it.
            -- The present place, not the furthest: going back hides again
            local place = (M.place_of and M.place_of(path) or {}).place or {}
            if tonumber(place.chapter) then
                local story, at = book.id .. "#1", math.max(0, math.min(1, tonumber(place.at) or 0))
                local old = store:find("reading", { story_id = story })[1]
                if not old or old.chapter ~= place.chapter or old.at ~= at then store:put("reading", { story_id = story, chapter = place.chapter, at = at }) end
            end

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
    as_shown()
    if not saved then sessions[path] = nil end
    return saved == true, saved == true and M.last_report ~= nil and M.last_report.news == true
end

-- Entries that were joined to another one: { [folded name] = id }
function M.joined()
    return M.with(function(store)
        local withdrawn, out = {}, {}
        for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do withdrawn[row.subject] = true end
        for _, link in ipairs(store:find("link", { kind = "same" })) do
            if not withdrawn[link.id] and link.nature ~= "not" then
                for _, name in ipairs(store:find("name", { entity_id = link.from_id, kind = "main" })) do
                    if not withdrawn[name.id] then out[name.key] = out[name.key] or link.from_id end
                end
            end
        end
        return out
    end) or {}
end

--[[
    Parts two entries that were joined. The one that went comes back with all it knew and its own links; the
    one that was kept loses what the merge gave it, and nothing that was learnt since.
    removed: the id of the entity that went. slug, names: to forget the merge in the family tree as well.
]]
function M.unmerge(path, removed, slug, names)
    sessions[path] = nil
    return M.with(function(store)
        local done = false
        store:write(function()
            local withdrawn, taken = {}, {}
            for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do withdrawn[row.subject] = true end
            for _, row in ipairs(store:find("replaces")) do taken[row.old_id] = row.new_id end
            local function withdraw(row)
                if withdrawn[row.id] then return end
                withdrawn[row.id] = true
                store:add("decision", { kind = "withdrawn", subject = row.id, known_story = row.known_story, known_chapter = row.known_chapter, known_at = row.known_at })
            end
            local keep
            for _, row in ipairs(store:find("link", { kind = "same", from_id = removed })) do
                if not withdrawn[row.id] and not taken[row.id] and row.nature ~= "not" then
                    keep, done = row.to_id, true
                    withdraw(row)
                end
            end
            if not done then return end
            local note = decoded(aside(store, removed, "merged"))
            local function of_merge(row) return note and row.made_on == note.device and row.number >= note.first and row.number <= note.last end
            for _, name in ipairs({ "name", "fact" }) do
                local theirs, rows = {}, store:find(name, { entity_id = keep })
                local function says(row) return table.concat({ row.key or row.field, row.value or "", row.known_story }, "\0") end
                for _, row in ipairs(store:find(name, { entity_id = removed })) do theirs[says(row)] = true end
                local live = {}
                for _, row in ipairs(rows) do if not withdrawn[row.id] and not taken[row.id] then live[row.id] = true end end
                for _, row in ipairs(rows) do
                    -- Brought by the import of an old merge: the same words, and nothing else to tell them by
                    -- A name the kept one has in another volume is its own
                    local borrowed = not note and name == "name" and row.named_as ~= nil and theirs[says(row)]
                    if live[row.id] and (of_merge(row) or borrowed) then withdraw(row) end
                end
                for _, row in ipairs(rows) do
                    -- What the merge had put aside, unless it was changed again since
                    local new = taken[row.id]
                    local by_merge = false
                    for _, other in ipairs(rows) do if other.id == new and of_merge(other) and live[other.id] then by_merge = true end end
                    local gone = false
                    if note and withdrawn[row.id] and not live[row.id] and not new then
                        for _, decision in ipairs(store:find("decision", { subject = row.id })) do if decision.kind == "withdrawn" and of_merge(decision) then gone = true end end
                    end
                    if by_merge or gone then
                        local copy = {}
                        for column, value in pairs(row) do copy[column] = value end
                        copy.id, copy.made_on, copy.number, copy.made_at = nil, nil, nil, nil
                        store:add(name, copy)
                    end
                end
            end
            if note then store:remove("housekeeping", { owner = removed, key = "merged" }) end
            require(plugin_path .. "xray_tree").forgetMerge(store, slug, names or {})
            local book = book_at(store, path)
            M._count = (M._count or 0) + 1
            if book then store:put("housekeeping", { owner = book.id, key = "saved_at", value = os.time() .. "." .. M._count }) end
        end)
        return done
    end) == true
end

-- After rows were added: the books and trees they are about have changed, and somebody new gets a number
local function wake(store, rows, stories, scopes)
    for _, story in ipairs(store:find("story")) do
        if stories[story.id] then
            local book = store:find("book", { id = story.book_id })[1]
            M._count = (M._count or 0) + 1
            store:put("housekeeping", { owner = story.book_id, key = "saved_at", value = os.time() .. "." .. M._count })
            if book and book.series_id then scopes[book.series_id] = true end
        end
    end
    -- Somebody new has no sheet: the number is what the tree knows people by
    local people, last = {}, 0
    for _, row in ipairs(rows.fact or {}) do if row.field == "kind" and row.value == "person" then people[row.entity_id] = true end end
    for _, row in ipairs(next(people) and store:find("housekeeping", { key = "person" }) or {}) do
        people[row.owner] = nil
        last = math.max(last, tonumber(row.value:match("%d+")) or 0)
    end
    for scope in pairs(scopes) do last = math.max(last, (tonumber(decoded(aside(store, "tree:" .. scope, "next_indi"))) or 1) - 1) end
    for _, row in ipairs(rows.entity or {}) do
        if people[row.id] then
            last = last + 1
            store:put("housekeeping", { owner = row.id, key = "person", value = ("I%04d"):format(last) })
        end
    end
    for scope in pairs(scopes) do
        if aside(store, "tree:" .. scope, "updated_at") then
            M._count = (M._count or 0) + 1
            store:put("housekeeping", { owner = "tree:" .. scope, key = "updated_at", value = os.time() .. "." .. M._count })
        end
    end
end

-- What a later save compares with is made again from the rows
local function forget_sessions()
    for path in pairs(sessions) do sessions[path] = nil end
    for path in pairs(given) do given[path] = nil end
end

--[[
    Rows made elsewhere: { table = { row, ... } }. All of them or none. The volumes and the trees they are about
    are then older than the library: the next reading makes them again.
    Returns how many were new, and the paths of the volumes to read again. Nil when nothing could be written.
]]
function M.take(rows)
    return M.with(function(store)
        local count, stories, scopes = 0, {}, {}
        store:write(function()
            for _, tbl in ipairs(require(plugin_path .. "xray_store_schema").tables) do
                for _, row in ipairs(rows[tbl.name] or {}) do
                    if tbl.name == "name" then row.key = Import.fold(row.text) end
                    if store:take(tbl.name, row) then
                        count = count + 1
                        if row.known_story then stories[row.known_story] = true end
                        if row.scope_id then scopes[row.scope_id] = true end
                    end
                end
            end
            if count > 0 then wake(store, rows, stories, scopes) end
        end)
        if count > 0 then
            forget_sessions()
            log(count .. " rows taken from another device")
        end
        return count
    end)
end

--[[
    What the reader or the AI does, as rows: work(store, add), all of it or nothing. add(name, row,
    replaced) is Store:add. An error() of a table { refused = code } gives back nil and the code.
    See xray_writer.lua.
]]
function M.change(work)
    return M.with(function(store)
        local rows, stories, scopes, count = { entity = {}, fact = {} }, {}, {}, 0
        local function add(name, row, replaced)
            if name == "name" then row.key = Import.fold(row.text) end
            local id = store:add(name, row, replaced)
            count = count + 1
            if row.known_story then stories[row.known_story] = true end
            if row.scope_id then scopes[row.scope_id] = true end
            if name == "entity" then table.insert(rows.entity, { id = id }) elseif name == "fact" then table.insert(rows.fact, row) end
            return id
        end
        local done = { pcall(store.write, store, function()
            local out = work(store, add)
            if count > 0 then wake(store, rows, stories, scopes) end
            return out
        end) }
        if not done[1] then
            if type(done[2]) == "table" and done[2].refused then return nil, done[2].refused end
            error(done[2], 0)
        end
        if count > 0 then forget_sessions() end
        return done[2] or true, count
    end)
end

local STANDS = " AND known_at >= 0.999 AND source = 'import' AND id NOT IN (SELECT old_id FROM replaces) AND id NOT IN (SELECT subject FROM decision WHERE kind = 'withdrawn')"
local LINKS_AT_END = "SELECT id FROM link WHERE known_story = ? AND known_chapter = ? AND part_of IS NULL AND passage <> '' AND kind IN ('union', 'parent', 'kin', 'tie')" .. STANDS .. " ORDER BY number"
local FACTS_AT_END = "SELECT id, entity_id, field, value FROM fact WHERE known_story = ? AND known_chapter = ? AND field IN ('birth_date', 'birth_place', 'first_mention') AND value <> ''" .. STANDS .. " ORDER BY number"

-- How many links and births are known from the end of this chapter only, though its text may tell them sooner
function M.endOfChapter(path, chapter)
    return M.with(function(store)
        local book = book_at(store, path)
        if not book then return 0 end
        return #store:query({ "id" }, LINKS_AT_END, book.id .. "#1", chapter)
            + #store:query({ "id", "entity", "field", "value" }, FACTS_AT_END, book.id .. "#1", chapter)
    end) or 0
end

-- Puts them where the text tells them. index: of the whole chapter, from Evidence.index. Returns how many.
function M.placeByText(path, chapter, index)
    local Told, Evidence = require(plugin_path .. "xray_told"), require(plugin_path .. "xray_evidence")
    local moved = 0
    M.change(function(store, add)
        local book = book_at(store, path)
        if not book then return end
        local story = book.id .. "#1"
        local function again(name, row, at, more)
            local copy = {}
            for key, value in pairs(row) do copy[key] = value end
            copy.id, copy.made_on, copy.number, copy.made_at = nil, nil, nil, nil
            copy.known_at = at or row.known_at
            for key, value in pairs(more or {}) do copy[key] = value end
            return add(name, copy, { row.id })
        end
        for _, one in ipairs(store:query({ "id" }, LINKS_AT_END, story, chapter)) do
            local row = store:find("link", { id = one.id })[1]
            local at = Evidence.where(index, row.passage)
            at = at and Told.share(at, index)
            if at and at < 0.98 then
                local parts = store:query({ "id" }, "SELECT id FROM link WHERE part_of = ? AND id NOT IN (SELECT old_id FROM replaces) AND id NOT IN (SELECT subject FROM decision WHERE kind = 'withdrawn') ORDER BY number", row.id)
                local id = again("link", row, at)
                for i, part in ipairs(parts) do
                    part = store:find("link", { id = part.id })[1]
                    -- The passage proves the first word; the others stay where they are
                    local with_it = i == 1 and part.known_story == story and part.known_chapter == chapter and part.known_at >= 0.999
                    again("link", part, with_it and at or nil, { part_of = id })
                end
                moved = moved + 1
            end
        end
        local people, order = {}, {}
        for _, row in ipairs(store:query({ "id", "entity", "field", "value" }, FACTS_AT_END, story, chapter)) do
            if not people[row.entity] then
                people[row.entity] = { rows = {}, aliases = {} }
                order[#order + 1] = row.entity
                for _, name in ipairs(store:find("name", { entity_id = row.entity })) do
                    if name.kind == "main" then people[row.entity].name = name.text elseif name.kind ~= "refused" then table.insert(people[row.entity].aliases, name.text) end
                end
            end
            local one = people[row.entity]
            one[row.field], one.rows[row.field] = row.value, row.id
        end
        for _, entity in ipairs(order) do
            local one = people[entity]
            -- The place is found beside the year, which may have been placed already
            if one.birth_place and not one.birth_date then
                for _, row in ipairs(store:find("fact", { entity_id = entity, field = "birth_date" })) do one.birth_date = row.value end
            end
            for field, at in utils.sortedPairs(Told.where(index, one)) do
                at = Told.share(at, index)
                if one.rows[field] and at < 0.98 then
                    again("fact", store:find("fact", { id = one.rows[field] })[1], at)
                    moved = moved + 1
                end
            end
        end
    end)
    return moved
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
                local one, entry = path and given[path], nil
                local ready = one and path ~= M.open_path and one.stamp == aside(store, book.id, "saved_at") and one.ref.data
                if ready then
                    entry = {}
                    for key, value in pairs(ready) do entry[key] = value end
                    for _, list in ipairs(LISTS) do
                        entry[list] = {}
                        for _, item in ipairs(ready[list] or {}) do if is_own(item) then table.insert(entry[list], item) end end
                    end
                else
                    entry = export(store, book, nil)
                end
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

-- Whether this file is already that volume of that series here
function M.keepsVolume(slug, index, path)
    if not path then return false end
    return M.with(function(store)
        local book = aside(store, series_owner(slug), "file") ~= nil and book_at(store, path)
        return book and book.series_id == slug and tonumber(book.series_number) == tonumber(index)
    end) == true
end

function M.keepsSeries(slug)
    return M.with(function(store) return aside(store, series_owner(slug), "file") ~= nil end) or false
end

-- ---------------------------------------------------------------------------------------------
-- The family tree
-- ---------------------------------------------------------------------------------------------

-- When the links of this series were last written, or nil when they are not here yet
function M.treeStamp(slug)
    return slug and M.with(function(store) return aside(store, "tree:" .. slug, "updated_at") end)
end

-- Where the reader is, as a place of the library
local function here(store)
    local book = M.open_path and M.place_of and book_at(store, M.open_path)
    local place = book and (M.place_of(M.open_path) or {}).place
    return place and tonumber(place.chapter) and { known_story = book.id .. "#1", known_chapter = place.chapter, known_at = math.max(0, math.min(1, tonumber(place.at) or 0)) } or nil
end

-- Writes the links a graph holds. True when they are in the file.
function M.saveTree(slug, graph)
    if M.sealed then return true end
    local Tree = require(plugin_path .. "xray_tree")
    return M.with(function(store)
        if #store:find("book", { series_id = slug }) == 0 then return false end
        local started = os.clock()
        if not Tree.has(store, slug) then
            local parted = Tree.partMistaken(store, slug, graph)
            if parted > 0 then
                sessions = {}
                M.sessions = sessions
                log(parted .. " sheets given back to the right person")
            end
        end
        local rejoined = Tree.rejoinParted(store, slug, graph)
        if rejoined > 0 then
            sessions = {}
            M.sessions = sessions
            log(rejoined .. " sheets put back with the person a merge had named")
        end
        local report = Tree.save(store, slug, graph, M.page_share, here(store))
        if report.added + report.replaced + report.withdrawn > 0 then
            log(("tree saved in %.0f ms: %d added, %d replaced, %d withdrawn, %d same"):format((os.clock() - started) * 1000,
                report.added, report.replaced, report.withdrawn, report.same))
        end
        M.last_tree_report = report
        return true
    end) == true
end

-- The graph made again from the rows alone: people from the sheets of every volume, families and ties
-- from the links. `graphs`: the SeriesGraph object. Nil when the library holds no tree of this series.
function M.makeTree(slug, graphs)
    local Tree = require(plugin_path .. "xray_tree")
    return M.with(function(store)
        if not Tree.has(store, slug) then return nil end
        local graph = graphs:emptyGraph(slug)
        Tree.notes(store, slug, graph)
        graph.people = Tree.people(store, slug)
        for number in pairs(graph.people) do
            graph.next_indi = math.max(graph.next_indi, (tonumber(tostring(number):match("%d+")) or 0) + 1)
        end
        local volumes = store:find("book", { series_id = slug })
        table.sort(volumes, function(a, b) return (tonumber(a.series_number) or 0) < (tonumber(b.series_number) or 0) end)
        local fed, open, numbers = {}, nil, Tree.numbers(store, slug)
        for _, book in ipairs(volumes) do
            local ctx = { slug = slug, series_name = slug, book_index = tonumber(book.series_number) }
            if ctx.book_index then
                local data = export(store, book, aside(store, book.id, "path"))
                -- The library knows who each sheet is about: two people of one name are not guessed apart
                for _, item in ipairs(data.characters or {}) do
                    local number = item.entity_id and numbers(item.entity_id)
                    if number and graph.people[number] then item.graph_id = number end
                end
                graphs:feedFromBook(graph, data, ctx)
                graphs:feedChapterNarratives(graph, data, ctx)
                if aside(store, book.id, "path") == M.open_path then open = book.id .. "#1" end
                for _, item in ipairs(data.characters or {}) do
                    if item.entity_id and item.graph_id then fed[#fed + 1] = { entity = item.entity_id, person = item.graph_id } end
                end
            end
        end
        local next_indi = graph.next_indi
        Tree.fill(store, slug, graph)
        graph.next_indi = math.max(next_indi, tonumber(graph.next_indi) or 1)
        -- The graph is right already: what follows only makes the rows say the same
        local fine, joined = pcall(Tree.joinSheets, store, slug, fed, open)
        local kept, count = pcall(Tree.keepCorrections, store, slug, graph, here(store))
        if not kept then log("corrections of the tree not kept: " .. tostring(count))
        elseif count > 0 then log(count .. " corrections of the tree are rows now") end
        if not fine then log("sheets not joined: " .. tostring(joined))
        elseif joined > 0 then
            for path in pairs(sessions) do if path ~= M.open_path then sessions[path] = nil end end
            for path in pairs(given) do if path ~= M.open_path then given[path] = nil end end
            log(joined .. " sheets of other volumes given to the person they are about")
        end
        return graph
    end)
end

-- Names of places, asked to the file alone, without reading every row to find them
local PLACE_NAMES = [[SELECT n.entity_id, n.text, n.key, n.kind FROM name n
    JOIN fact f ON f.entity_id = n.entity_id AND f.field = 'kind' AND f.value = 'place'
    WHERE n.kind <> 'refused' AND n.id NOT IN (SELECT subject FROM decision WHERE kind = 'withdrawn')
    GROUP BY n.id ORDER BY n.rowid]]

-- The places of the library with all their names: { { name, aliases }, ... }. Whether the reader has come to them
-- is for who shows them: here they are looked for in chapters already reached.
function M.placeNames()
    return M.with(function(store)
        local out, by = {}, {}
        for _, row in ipairs(store:query({ "entity", "text", "key", "kind" }, PLACE_NAMES)) do
            local one = by[row.entity]
            if not one then
                one = { name = row.text, aliases = {} }
                by[row.entity], out[#out + 1] = one, one
            elseif row.kind == "main" then
                table.insert(one.aliases, one.name)
                one.name = row.text
            else
                table.insert(one.aliases, row.text)
            end
        end
        return out
    end) or {}
end

-- Who and what is named in each chapter reached, found in the text of the book: for the website, which has no text.
-- named: { [chapter] = { people = { numbers }, places = { names } } }. By entity: a merge or a new name changes nothing.
function M.keepNamed(path, named)
    return M.with(function(store)
        local book = book_at(store, path)
        if not book then return 0 end
        local by_number, by_name, count = {}, {}, 0
        for _, row in ipairs(store:find("housekeeping", { key = "person" })) do by_number[row.value] = by_number[row.value] or row.owner end
        for _, row in ipairs(store:query({ "entity", "text", "key", "kind" }, PLACE_NAMES)) do
            if row.kind == "main" or not by_name[row.key] then by_name[row.key] = row.entity end
        end
        store:write(function()
            for chapter, one in pairs(named) do
                local value = { people = {}, places = {} }
                for _, number in ipairs(one.people or {}) do table.insert(value.people, by_number[(tostring(number):gsub("@", ""))]) end
                for _, name in ipairs(one.places or {}) do table.insert(value.places, by_name[Import.fold(name)]) end
                local parts = {}
                for _, key in ipairs({ "people", "places" }) do
                    for i, id in ipairs(value[key]) do value[key][i] = '"' .. id .. '"' end
                    parts[#parts + 1] = '"' .. key .. '":[' .. table.concat(value[key], ",") .. "]" -- never {} for an empty list
                end
                local text, owner = "{" .. table.concat(parts, ",") .. "}", ("%s#1/%d"):format(book.id, chapter)
                if aside(store, owner, "named") ~= text then
                    store:put("housekeeping", { owner = owner, key = "named", value = text })
                    count = count + 1
                end
            end
        end)
        return count
    end) or 0
end

local PERSON_NAMES = [[SELECT n.entity_id, n.text FROM name n JOIN entity e ON e.id = n.entity_id
    WHERE n.kind <> 'refused' AND e.scope_id IN (?, ?) AND EXISTS (SELECT 1 FROM fact f WHERE f.entity_id = n.entity_id AND f.field = 'kind' AND f.value = 'person')
    ORDER BY n.entity_id, n.made_on, n.number]]

local function person_names(store, book)
    return store:query({ "entity", "text" }, PERSON_NAMES, book.id, book.series_id or book.id)
end

-- Every name given to the people of this book and its series: { { entity, text }, ... }
function M.personNames(path)
    return M.with(function(store)
        local book = book_at(store, path)
        return book and person_names(store, book) or {}
    end) or {}
end

function M.hasNamesMet()
    return M.with(function(store) return store:query({ "n" }, "SELECT COUNT(*) FROM housekeeping WHERE key='names_met'")[1].n > 0 end) == true
end

-- Where the text of the books first uses each name, for the website: one row for each person, also when nothing was found.
-- volumes: { [number] = { [key_of(name)] = chapter and share as one number, or false } }; upto: the volume being read.
function M.keepNamesMet(path, volumes, upto, key_of)
    return M.with(function(store)
        local book = book_at(store, path)
        if not book then return 0 end
        local stories, order = {}, {}
        for _, row in ipairs(book.series_id and store:find("book", { series_id = book.series_id }) or { book }) do
            local number = row.id == book.id and upto or tonumber(row.series_number)
            if number and number <= upto and volumes[number] then stories[number] = row.id .. "#1" end
        end
        for number in pairs(stories) do order[#order + 1] = number end
        table.sort(order)
        local people, count = {}, 0
        for _, row in ipairs(person_names(store, book)) do
            people[row.entity] = people[row.entity] or {}
            local key = key_of(row.text)
            for _, number in ipairs(order) do
                local at = volumes[number][key]
                if type(at) == "number" then
                    local chapter = math.floor(at)
                    people[row.entity][row.text] = ('["%s",%d,%.3f]'):format(stories[number], chapter, at - chapter)
                    break
                end
            end
        end
        store:write(function()
            for entity, names in pairs(people) do
                local parts = {}
                for text, place in pairs(names) do parts[#parts + 1] = '"' .. text:gsub('[%z\1-\31]', " "):gsub('["\\]', "\\%0") .. '":' .. place end
                table.sort(parts)
                local value = '{"names":{' .. table.concat(parts, ",") .. "}}"
                if aside(store, entity, "names_met") ~= value then
                    store:put("housekeeping", { owner = entity, key = "names_met", value = value })
                    count = count + 1
                end
            end
        end)
        return count
    end) or 0
end

-- Verified dates the tree was just given
function M.keepVerified(slug, graph)
    local ok, count = pcall(M.with, function(store) return require(plugin_path .. "xray_tree").keepVerified(store, slug, graph) end)
    if ok and (count or 0) > 0 then log(count .. " verified dates are rows now") end
    return ok and count or 0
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
    if M.sealed then return true end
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
