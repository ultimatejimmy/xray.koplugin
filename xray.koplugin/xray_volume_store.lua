--[[
    xray_volume_store.lua
    Permanent home of the AI analysis of each book: one file per book.

    xray_cache.lua (in the book's .sdr folder) is a working copy. It also holds what the
    reader knows from earlier volumes, and it can be rebuilt from here without any AI.
    A record belongs to a book file, never to a volume number, so renumbering a series
    cannot move one book's analysis into another.

    settings/xray/books/<book file name>.lua         current analysis
    settings/xray/books/<book file name>.lua.prev    the same, up to a day older
    settings/xray/books/<book file name>.lua.meta    saved_at, entry count, book path
    settings/xray/books/<book file name>.lua.names   names of its entries, to notice a loss
    settings/xray/books/history/                     earlier versions: <name>.<date>-<why>.lua
                                                     why: daily, lost, cleared, before-restore
]]

local DataStorage = require("datastorage")
local logger = require("logger")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Loss = require(plugin_path .. "xray_volume_loss")

local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then
    ok_lfs, lfs = pcall(require, "lfs")
    if not ok_lfs or type(lfs) ~= "table" then lfs = nil end
end

local VolumeStore = {}

local FORMAT = 1
local PREV_MAX_AGE = 24 * 3600
-- How many earlier versions of a book are kept, by reason. The others are never removed.
local KEPT_VERSIONS = { daily = 7, lost = 10, cleared = 5, ["before-restore"] = 5 }

local LISTS = { "characters", "historical_figures", "locations", "terms", "timeline" }

-- Derived or per-copy fields: rebuilt from other volumes, or meaningless elsewhere.
local NOT_PERMANENT = {
    cache_version = true,
    cached_at = true,
    series_prior_stamps = true,
}

function VolumeStore.dir()
    return DataStorage:getSettingsDir() .. "/xray/books"
end

local function file_exists(path)
    local f = path and io.open(path, "r")
    if not f then return false end
    f:close()
    return true
end

local function make_dir(path)
    if not lfs or not lfs.mkdir then return end
    local built = path:sub(1, 1) == "/" and "" or nil
    for part in path:gmatch("[^/]+") do
        built = built and (built .. "/" .. part) or part
        if not lfs.attributes(built, "mode") then pcall(lfs.mkdir, built) end
    end
end

local function copy_file(from, to)
    local src = io.open(from, "rb")
    if not src then return false end
    local content = src:read("*a")
    src:close()
    local dst = io.open(to, "wb")
    if not dst then return false end
    dst:write(content)
    dst:close()
    return true
end

local function read_meta(file)
    local f = io.open(file .. ".meta", "r")
    if not f then return nil end
    local saved_at, count, path = f:read("*l"), f:read("*l"), f:read("*l")
    f:close()
    return { saved_at = tonumber(saved_at) or 0, count = tonumber(count) or 0, path = path }
end

-- The record file of a book, and its meta when it has one. Two different books may
-- share a file name in separate folders; the second one gets a numbered record.
function VolumeStore.locate(book_path)
    local name = tostring(book_path or ""):match("([^/\\]+)$")
    if not name then return nil end
    name = name:gsub("%.[^%.]+$", ""):gsub('[%c:*?"<>|]', "_")
    if name == "" then return nil end
    for n = 1, 20 do
        local file = VolumeStore.dir() .. "/" .. name .. (n > 1 and (" (" .. n .. ")") or "") .. ".lua"
        local meta = read_meta(file)
        if not meta then return file, nil end
        -- Same book, or the same file name after the book was moved.
        if meta.path == book_path or not file_exists(meta.path) then return file, meta end
    end
    return nil
end

function VolumeStore.meta(book_path)
    local file, meta = VolumeStore.locate(book_path)
    return file and meta or nil
end

-- Entries this book's own analysis produced. Copies from earlier volumes are left out,
-- unless the reader changed them here.
local function own_entries(list)
    local own = {}
    for _, item in ipairs(list or {}) do
        if type(item) == "table" and (item.source ~= "series_prior" or item.user_edits or item.name_backup) then
            table.insert(own, item)
        end
    end
    return own
end

-- What later volumes need of this book's merges: all but the removed entries themselves
function VolumeStore.mergesForSeries(merges)
    local list = {}
    for _, merge in ipairs(merges or {}) do
        local copy = {}
        for key, value in pairs(merge) do
            if key ~= "entity" then copy[key] = value end
        end
        table.insert(list, copy)
    end
    return #list > 0 and list or nil
end

function VolumeStore.extract(data)
    local own = {}
    for key, value in pairs(data or {}) do
        if not NOT_PERMANENT[key] and not (type(key) == "string" and key:sub(1, 1) == "_") then own[key] = value end
    end
    for _, key in ipairs(LISTS) do
        if data[key] then own[key] = own_entries(data[key]) end
    end
    return own
end

function VolumeStore.count(data)
    local count = 0
    for _, key in ipairs(LISTS) do count = count + #own_entries(data and data[key]) end
    return count
end

function VolumeStore.hasAnalysis(data)
    if type(data) ~= "table" then return false end
    return VolumeStore.count(data) > 0 or (type(data.chapters_fetched) == "table" and next(data.chapters_fetched) ~= nil)
end

function VolumeStore.loadFile(book_path)
    local file, meta = VolumeStore.locate(book_path)
    if not file or not meta then return nil end
    for _, candidate in ipairs({ file, file .. ".prev" }) do
        local record = utils.loadLuaTableFile(candidate)
        if type(record) == "table" and type(record.data) == "table" then return record end
    end
    logger.warn("VolumeStore: unreadable record", file)
    return nil
end

-- The present analysis of a book, from the library or from its file
function VolumeStore.load(book_path)
    local Library = require(plugin_path .. "xray_library")
    local data = Library.available() and Library.peek(book_path)
    if not data then return VolumeStore.loadFile(book_path) end
    return { format = FORMAT, path = book_path, title = data.title, author = data.author, series_slug = data.series_slug,
        series_index = data.series_index, saved_at = data.cached_at, data = data }
end

function VolumeStore.ofSeries(slug, known_paths)
    local records = VolumeStore.filesOfSeries(slug, known_paths)
    local Library = require(plugin_path .. "xray_library")
    if not Library.available() then return records end
    local by_path = {}
    for i, record in ipairs(records) do by_path[record.path] = i end
    for _, path in ipairs(Library.paths(slug)) do
        local record = VolumeStore.load(path)
        if record and tonumber(record.series_index) then
            if by_path[path] then records[by_path[path]] = record else records[#records + 1] = record end
        end
    end
    table.sort(records, function(a, b) return tonumber(a.series_index) < tonumber(b.series_index) end)
    return records
end

-- Records of every book of one series, as a list of { path, series_index, data, ... }.
-- `known_paths` (volume number -> book path) covers records that lack the series or number.
function VolumeStore.filesOfSeries(slug, known_paths)
    local known = {}
    for index, path in pairs(known_paths or {}) do known[path] = tonumber(index) end
    local records = {}
    if not lfs or not lfs.dir or not slug then return records end
    local dir = VolumeStore.dir()
    pcall(function()
        for name in lfs.dir(dir) do
            if name:match("%.lua$") then
                local record = utils.loadLuaTableFile(dir .. "/" .. name)
                if type(record) == "table" and type(record.data) == "table" then
                    local index = known[record.path] or (record.series_slug == slug and tonumber(record.series_index))
                    if index then
                        record.series_index = index
                        table.insert(records, record)
                    end
                end
            end
        end
    end)
    table.sort(records, function(a, b) return tonumber(a.series_index) < tonumber(b.series_index) end)
    return records
end

local function record_name(file) return file:match("([^/]+)%.lua$") end

-- "<name>.20261230-153000-lost.lua" -> "20261230-153000", "lost"
local function version_parts(file_name, name)
    if file_name:sub(1, #name + 1) ~= name .. "." then return nil end
    return file_name:sub(#name + 2):match("^(%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)%-(.-)%.lua$")
end

local function files_in(dir)
    local names = {}
    if lfs and lfs.dir then pcall(function() for name in lfs.dir(dir) do names[#names + 1] = name end end) end
    return names
end

local function prune(name, reason)
    local keep = KEPT_VERSIONS[reason]
    if not keep then return end
    local history, versions = VolumeStore.dir() .. "/history", {}
    for _, file_name in ipairs(files_in(history)) do
        local date, why = version_parts(file_name, name)
        if date and why:gsub("%-%d+$", "") == reason then versions[#versions + 1] = file_name end
    end
    table.sort(versions)
    for i = 1, #versions - keep do
        for _, suffix in ipairs({ "", ".info" }) do pcall(os.remove, history .. "/" .. versions[i] .. suffix) end
    end
end

-- The numbers shown in the list of versions, kept beside each one: reading a version takes long.
local function write_info(target, saved_at, data)
    local f = io.open(target .. ".info", "w")
    if not f then return nil end
    local info = { saved_at = tonumber(saved_at) or 0 }
    local parts = { tostring(info.saved_at) }
    for _, key in ipairs(LISTS) do
        info[key] = #own_entries(data[key])
        parts[#parts + 1] = tostring(info[key])
    end
    f:write(table.concat(parts, "\n"), "\n")
    f:close()
    return info
end

local function read_info(target)
    local f = io.open(target .. ".info", "r")
    if not f then return nil end
    local info = { saved_at = tonumber(f:read("*l")) or 0 }
    for _, key in ipairs(LISTS) do info[key] = tonumber(f:read("*l")) end
    f:close()
    return info.timeline and info or nil
end

-- Earlier versions of a book, the newest first: { file, reason, saved_at, characters = n, ... }
function VolumeStore.versions(book_path)
    local file = VolumeStore.locate(book_path)
    local list = {}
    if not file then return list end
    local name, history = record_name(file), VolumeStore.dir() .. "/history"
    local function add(path, reason)
        local info = read_info(path)
        if not info then
            local record = utils.loadLuaTableFile(path)
            if type(record) ~= "table" or type(record.data) ~= "table" then return end
            info = write_info(path, record.saved_at, record.data)
            if not info then return end
        end
        info.file, info.reason = path, reason
        list[#list + 1] = info
    end
    for _, file_name in ipairs(files_in(history)) do
        local date, reason = version_parts(file_name, name)
        if date then add(history .. "/" .. file_name, (reason:gsub("%-%d+$", ""))) end
    end
    if file_exists(file .. ".prev") then add(file .. ".prev", "daily") end
    table.sort(list, function(a, b)
        if a.saved_at ~= b.saved_at then return a.saved_at > b.saved_at end
        return a.file > b.file
    end)
    return list
end

function VolumeStore.loadVersion(version)
    local record = utils.loadLuaTableFile(version.file)
    return type(record) == "table" and type(record.data) == "table" and record or nil
end

-- Keep a dated copy of the current analysis under history/.
function VolumeStore.archive(book_path, reason)
    local file, meta = VolumeStore.locate(book_path)
    if not file or not meta or not file_exists(file) then return nil end
    local history = VolumeStore.dir() .. "/history"
    make_dir(history)
    local name = file:match("([^/]+)%.lua$")
    local base = history .. "/" .. name .. "." .. os.date("%Y%m%d-%H%M%S") .. "-" .. (reason or "replaced")
    local target, n = base .. ".lua", 1
    while file_exists(target) do
        n = n + 1
        target = base .. "-" .. n .. ".lua"
    end
    if not copy_file(file, target) then return nil end
    prune(name, reason or "replaced")
    return target
end

-- The previous version gives way to today's, and joins the dated ones.
local function rotate_previous(file)
    local prev = file .. ".prev"
    local attr = lfs and lfs.attributes(prev)
    local made = attr and tonumber(attr.modification) or 0
    if attr and os.time() - made <= PREV_MAX_AGE then return end
    if attr then
        local history, name = VolumeStore.dir() .. "/history", record_name(file)
        make_dir(history)
        local target = history .. "/" .. name .. "." .. os.date("%Y%m%d-%H%M%S", made) .. "-daily.lua"
        if not file_exists(target) and copy_file(prev, target) then
            pcall(os.rename, prev .. ".info", target .. ".info")
            prune(name, "daily")
        end
        pcall(os.remove, prev .. ".info")
    end
    copy_file(file, prev)
end

-- Called with (book_path, title, loss) when a save lost entries the reader did not remove.
VolumeStore.on_loss = nil
local expected = {}

-- The next save of this book replaces its analysis on purpose.
function VolumeStore.expectChange(book_path) expected[book_path] = true end

local function outline_before(book_path, file)
    local outline = Loss.readOutline(file .. ".names")
    if outline then return outline end
    local record = VolumeStore.loadFile(book_path)
    return record and Loss.outline(record.data) or nil
end

-- The reader cleared this book on purpose: nothing may bring it back by itself, but the
-- analysis stays in history/. Without that copy, the record is left in place.
function VolumeStore.retire(book_path, reason)
    local file, meta = VolumeStore.locate(book_path)
    if not file or not meta then return true end
    if file_exists(file) and not VolumeStore.archive(book_path, reason or "cleared") then return false end
    for _, suffix in ipairs({ "", ".prev", ".prev.info", ".meta", ".names" }) do pcall(os.remove, file .. suffix) end
    return true
end

-- What to write for `data`, or nil when it must not replace the current record.
-- Protects the record first: a daily previous version, and a dated copy when the new data
-- lost entries. A big loss is not saved at all when that copy cannot be made.
function VolumeStore.prepare(book_path, data)
    if not book_path or not VolumeStore.hasAnalysis(data) then return nil end
    local file, meta = VolumeStore.locate(book_path)
    if not file then return nil end
    local count = VolumeStore.count(data)
    if meta and meta.count > 0 and count == 0 then
        logger.warn("VolumeStore: refused to replace an analysis with an empty one", file)
        return nil
    end
    make_dir(VolumeStore.dir())
    if meta and file_exists(file) then
        local before = not expected[book_path] and outline_before(book_path, file)
        local loss = before and Loss.compare(before, data)
        if loss then
            local kept = VolumeStore.archive(book_path, "lost")
            logger.warn("VolumeStore: entries lost:", loss.total, "copy:", tostring(kept))
            if not kept and loss.tell then return nil end
            if loss.tell and VolumeStore.on_loss then
                pcall(VolumeStore.on_loss, book_path, data.book_title or data.title, loss)
            end
        end
        rotate_previous(file)
    end
    local record = {
        format = FORMAT,
        path = book_path,
        title = data.book_title or data.title,
        author = data.author,
        series_slug = data.series_slug,
        series_index = data.series_index,
        saved_at = tonumber(data.cached_at) or os.time(),
        data = VolumeStore.extract(data),
    }
    return file, record, count
end

-- Written after the record itself, so a missing meta never points to a half-written file.
function VolumeStore.commit(file, record, count)
    local f = io.open(file .. ".meta", "w")
    if not f then return false end
    f:write(string.format("%d\n%d\n%s\n", record.saved_at, count, tostring(record.path)))
    f:close()
    expected[record.path] = nil
    if type(record.data) == "table" then Loss.writeOutline(file .. ".names", Loss.outline(record.data)) end
    return true
end

-- A working copy rebuilt from the permanent record. Earlier volumes are missing from it:
-- without its stamps, the series import adds them again from their own files.
function VolumeStore.rebuild(book_path)
    local record = VolumeStore.load(book_path)
    if not record or not VolumeStore.hasAnalysis(record.data) then return nil end
    local data = {}
    for key, value in pairs(record.data) do data[key] = value end
    for _, key in ipairs({ "characters", "locations", "terms", "timeline" }) do data[key] = data[key] or {} end
    return data
end

-- Analysis known only from the series file, turned into this book's own record.
function VolumeStore.fromSeriesEntry(entry, slug, index)
    if type(entry) ~= "table" then return nil end
    local data = {
        book_title = entry.title, title = entry.title, author = entry.author,
        series_slug = slug, series_index = tonumber(index),
        characters = entry.characters, locations = entry.locations, terms = entry.terms, timeline = entry.timeline,
        historical_figures = entry.historical_figures, deleted_entities = entry.deleted_entities,
        entity_merges = entry.entity_merges,
        timeline_summarized = entry.timeline_summarized,
        chapters_fetched = entry.chapters_fetched,
    }
    if not data.chapters_fetched then
        -- A chapter with an event has been analysed: it must not be sent to the AI again.
        data.chapters_fetched = {}
        for _, event in ipairs(own_entries(entry.timeline)) do
            if type(event.chapter) == "string" and event.chapter ~= "" and tonumber(event.page) then
                data.chapters_fetched[event.chapter .. "_" .. tostring(event.page)] = true
            end
        end
    end
    return VolumeStore.count(data) > 0 and data or nil
end

return VolumeStore
