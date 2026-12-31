-- CacheManager - X-Ray data caching system
local ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok or type(lfs) ~= "table" then
    ok, lfs = pcall(require, "lfs")
end
if not ok or type(lfs) ~= "table" then
    lfs = nil
end
local logger = require("logger")
local DocSettings = require("docsettings")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local AIHelper = require(plugin_path .. "xray_aihelper")
local utils = require(plugin_path .. "xray_utils")
local ReferenceFacts = require(plugin_path .. "xray_reference_facts")
local Corrections = require(plugin_path .. "xray_correction_store")
local ReaderWords = require(plugin_path .. "xray_reader_words")
local Memory = require(plugin_path .. "xray_memory")
local RichFields = require(plugin_path .. "xray_rich_fields")
local VolumeStore = require(plugin_path .. "xray_volume_store")
local PriorCopies = require(plugin_path .. "xray_prior_copies")
local Library = require(plugin_path .. "xray_library")

local CURRENT_CACHE_VERSION = "6.1"
local SUPPORTED_CACHE_VERSIONS = {
    ["6.0"] = true,
    ["6.1"] = true,
}
local SUPPORTED_SCHEMA_VERSIONS = {
    ["1.0"] = true,
}
-- Quiet time after a cache save before the book's permanent record is written
local VOLUME_SAVE_DELAY = 4
local LIBRARY_SAVE_DELAY = 1.5
local MAX_JSON_CACHE_BYTES = 5 * 1024 * 1024 -- 5MB safety guard for low-RAM e-ink devices

local function getJsonModule()
    local ok_j, mod = pcall(require, "json")
    if ok_j and type(mod) == "table" and type(mod.decode) == "function" then
        return mod
    end
    local ok_rj, rmod = pcall(require, "rapidjson")
    if ok_rj and type(rmod) == "table" and type(rmod.decode) == "function" then
        return rmod
    end
    return nil
end

local CacheManager = {
    CURRENT_CACHE_VERSION = CURRENT_CACHE_VERSION,
    SUPPORTED_CACHE_VERSIONS = SUPPORTED_CACHE_VERSIONS,
    SUPPORTED_SCHEMA_VERSIONS = SUPPORTED_SCHEMA_VERSIONS,
    MAX_JSON_CACHE_BYTES = MAX_JSON_CACHE_BYTES,
    _active_by_file = {},
    _pending_by_file = {},
    _volume_dirty = {},
    _volume_timer = {},
}

local function atomicRename(temp_file, cache_file)
    local ren_ok, ren_err = os.rename(temp_file, cache_file)
    if not ren_ok then
        -- Fallback for platforms where os.rename cannot overwrite an existing destination (e.g. Windows CRT)
        pcall(os.remove, cache_file)
        ren_ok, ren_err = os.rename(temp_file, cache_file)
    end
    return ren_ok, ren_err
end

function CacheManager:new(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    o._active_saves = {}
    o._loaded_caches = Memory.shelf()
    return o
end

function CacheManager:forgetLoadedCache(book_path)
    if self._loaded_caches and book_path then self._loaded_caches:forget(book_path) end
end

function CacheManager:cancelAsyncSaves(flush)
    if flush then
        return self:flushAsyncSaves()
    end
    if CacheManager._active_by_file then
        for cache_file, entry in pairs(CacheManager._active_by_file) do
            entry.cancelled = true
            if entry.file then
                pcall(function() entry.file:close() end)
                entry.file = nil
            end
            if entry.path then
                pcall(os.remove, entry.path)
            end
            if entry.callbacks then
                for _, cb in ipairs(entry.callbacks) do
                    pcall(cb, false)
                end
            end
        end
        CacheManager._active_by_file = {}
    end
    if CacheManager._pending_by_file then
        for _, entry in pairs(CacheManager._pending_by_file) do
            if entry.callbacks then
                for _, cb in ipairs(entry.callbacks) do
                    pcall(cb, false)
                end
            end
        end
        CacheManager._pending_by_file = {}
    end
    self._active_saves = {}
end

function CacheManager:flushAsyncSaves()
    local to_save = {}

    if CacheManager._pending_by_file then
        for cache_file, entry in pairs(CacheManager._pending_by_file) do
            to_save[cache_file] = {
                book_path = entry.book_path,
                data = entry.data,
                callbacks = entry.callbacks or {}
            }
        end
        CacheManager._pending_by_file = {}
    end

    if CacheManager._active_by_file then
        for cache_file, entry in pairs(CacheManager._active_by_file) do
            entry.cancelled = true
            if entry.file then
                pcall(function() entry.file:close() end)
                entry.file = nil
            end
            if entry.path then
                pcall(os.remove, entry.path)
            end
            if not to_save[cache_file] then
                to_save[cache_file] = {
                    book_path = entry.book_path,
                    data = entry.data,
                    callbacks = entry.callbacks or {}
                }
            else
                if entry.callbacks then
                    for _, cb in ipairs(entry.callbacks) do
                        table.insert(to_save[cache_file].callbacks, cb)
                    end
                end
            end
        end
        CacheManager._active_by_file = {}
    end

    self._active_saves = {}

    for _, item in pairs(to_save) do
        -- A permanent record has no book path here: it is still marked dirty, see below.
        local ok = item.book_path and self:saveCache(item.book_path, item.data) or false
        for _, cb in ipairs(item.callbacks) do
            pcall(cb, ok)
        end
    end

    local dirty = {}
    for book_path, data in pairs(CacheManager._volume_dirty) do dirty[book_path] = data end
    for book_path, data in pairs(dirty) do self:saveVolume(book_path, data) end
end

-- Write the book's permanent record now. See xray_volume_store.lua.
function CacheManager:saveVolume(book_path, data)
    CacheManager._volume_dirty[book_path] = nil
    local file, record, count = VolumeStore.prepare(book_path, data)
    if not file then return false end
    local temp_file = file .. ".tmp"
    local f = io.open(temp_file, "w")
    if not f then return false end
    local ok = pcall(function()
        f:write("-- X-Ray analysis of one book. Permanent: not a cache.\nreturn ")
        self:serializeToFile(f, record, "")
        f:write("\n")
    end)
    f:close()
    if not ok or not atomicRename(temp_file, file) then
        pcall(os.remove, temp_file)
        logger.warn("CacheManager: could not save the permanent record of", book_path)
        return false
    end
    return VolumeStore.commit(file, record, count)
end

-- Saves come in bursts while the reader turns pages. Write the permanent record once
-- things are quiet, in the same small slices as the cache.
function CacheManager:scheduleVolumeSave(book_path, data)
    if not VolumeStore.hasAnalysis(data) then return end
    CacheManager._volume_dirty[book_path] = data
    if CacheManager._volume_timer[book_path] then return end
    local ok_ui, UIManager = pcall(require, "ui/uimanager")
    if not ok_ui or not UIManager then
        self:saveVolume(book_path, data)
        return
    end
    CacheManager._volume_timer[book_path] = true
    UIManager:scheduleIn(VOLUME_SAVE_DELAY, function()
        CacheManager._volume_timer[book_path] = nil
        local latest = CacheManager._volume_dirty[book_path]
        if not latest then return end
        local file, record, count = VolumeStore.prepare(book_path, latest)
        if not file then
            CacheManager._volume_dirty[book_path] = nil
            return
        end
        if CacheManager._active_by_file[file] then
            self:scheduleVolumeSave(book_path, latest)
            return
        end
        self:_startAsyncSave(file, nil, record, { function(ok)
            if not ok then return end
            VolumeStore.commit(file, record, count)
            if CacheManager._volume_dirty[book_path] == latest and not CacheManager._volume_timer[book_path] then
                CacheManager._volume_dirty[book_path] = nil
            end
        end })
    end)
end


-- Get cache file path for a book
function CacheManager:getCachePath(book_path)
    if not book_path then
        return nil
    end
    
    -- Use KOReader's sidecar directory
    local cache_dir = DocSettings:getSidecarDir(book_path)
    local cache_file = cache_dir .. "/xray_cache.lua"
    
    return cache_file
end

function CacheManager:writeCacheStamp(cache_file, cached_at)
    if not cache_file or not cached_at then return end
    local f = io.open(cache_file .. ".stamp", "w")
    if not f then return end
    f:write(tostring(cached_at))
    f:close()
end

-- Rewriting a cache updates cached_at even when the sheets did not change.
-- The companion signature uses this content stamp so a rewrite alone does not
-- republish the graph to every open companion.
function CacheManager:writeContentStamp(cache_file, data)
    if not cache_file or type(data) ~= "table" then return end
    local hash = 5381
    local function add(text)
        hash = (hash * 33 + PriorCopies.textHash(tostring(text or ""))) % 2147483647
    end
    -- Everything the website shows about an entry, not only its text: coordinates found
    -- later or a corrected date must reach it too.
    local FIELDS = { "role", "status", "birth_date", "death_date", "lat", "lon", "wikipedia_url" }
    local function add_list(list, field)
        for _, item in ipairs(list or {}) do
            if type(item) == "table" then
                add(item.name)
                add(item[field])
                for _, key in ipairs(FIELDS) do
                    if item[key] ~= nil then add(key) add(item[key]) end
                end
                for _, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do add(alias) end
                add(type(item.quotes) == "table" and #item.quotes or 0)
                add(type(item.states) == "table" and #item.states or 0)
            end
        end
    end
    add_list(data.characters, "description")
    add_list(data.locations, "description")
    add_list(data.terms, "definition")
    add(#(data.characters or {}))
    add(#(data.locations or {}))
    add(#(data.terms or {}))
    local narr = 0
    for _ in pairs(data.chapter_narratives or {}) do narr = narr + 1 end
    add(narr)
    add(#(data.timeline or {}))
    local f = io.open(cache_file .. ".content", "w")
    if not f then return end
    f:write(tostring(hash))
    f:close()
end

-- Get external JSON cache file path for a book (read-only by X-Ray)
function CacheManager:getJsonCachePath(book_path)
    if not book_path then
        return nil
    end
    local cache_dir = DocSettings:getSidecarDir(book_path)
    if not cache_dir then
        return nil
    end
    return cache_dir .. "/xray_cache.json"
end

-- Returns true if the cache data requests protection against background AI overwrites
function CacheManager:isOverwriteProtected(data)
    if type(data) ~= "table" then return false end
    if data.read_only == true or data.prevent_overwrite == true then
        return true
    end
    if type(data.external_source) == "table" then
        return data.external_source.prevent_overwrite ~= false
    end
    return false
end

-- Returns true if the cache data is strictly read-only (blocks local saves)
function CacheManager:isReadOnly(data)
    if type(data) ~= "table" then return false end
    if data.read_only == true then return true end
    if type(data.external_source) == "table" and data.external_source.read_only == true then
        return true
    end
    return false
end

-- Ensure directory exists
function CacheManager:ensureDirectory(path)
    if not lfs then return true end -- Assume it exists if we can't check
    local dir = path:match("(.+)/[^/]+$")
    if not dir then
        return false
    end
    
    if not lfs then return true end
    local attr = lfs.attributes(dir)
    if attr and attr.mode == "directory" then
        return true
    end

    
    logger.info("CacheManager: Creating directory:", dir)
    local success, err = lfs.mkdir(dir)
    
    if not success then
        logger.warn("CacheManager: Failed to create directory:", err or "unknown error")
        return false
    end
    
    return true
end

local function applyReferenceFacts(data)
    Corrections.applyToPeople(Corrections.load(data.series_slug), data.characters)
    ReaderWords.applyToBook(data)
    local index = ReferenceFacts.forSeries(data.series_slug)
    if not index then return end
    ReferenceFacts.apply(index, data.characters)
    ReferenceFacts.apply(index, data.historical_figures)
end

-- The entries copied from earlier volumes go to their own file, written when they changed.
-- Returns what is left to write, and the signature of the copies when there are any. Without a
-- way to list files, or when that file cannot be written, everything stays together.
function CacheManager:setCopiesApart(cache_file, data, write)
    if not lfs or not lfs.dir then return data end
    local main, copies, signature = PriorCopies.split(data)
    if not main then return data end
    local path = PriorCopies.fileFor(cache_file, signature)
    if lfs.attributes(path) then return main, signature end
    local out = io.open(path .. ".tmp", "w")
    if not out then return data end
    out:write("return ")
    local ok = pcall(write, out, copies)
    out:write("\n")
    out:close()
    if not ok or not atomicRename(path .. ".tmp", path) then
        os.remove(path .. ".tmp")
        return data
    end
    return main, signature
end

-- What the old files of a book hold, for the library to bring over. Not what another program prepared
-- and marked read_only: that is read where it is, as before.
function CacheManager.oldFile(book_path)
    local data = CacheManager:new():readCache(book_path)
    if not data or CacheManager:isReadOnly(data) then return nil end
    return data
end

-- Returns the data, and whether the library answered. When its file cannot be opened the old files are
-- shown rather than nothing; saveToLibrary then refuses to write.
function CacheManager:loadFromLibrary(book_path)
    -- Changed a moment ago and not written yet
    local cache_file = self:getCachePath(book_path)
    local waiting = cache_file and CacheManager._pending_by_file[cache_file]
    if waiting then return waiting.data, true end
    local stamp, problem = Library.stamp(book_path)
    if problem then return nil, false end
    self._loaded_caches = self._loaded_caches or Memory.shelf()
    if stamp then
        local known = self._loaded_caches:get(book_path, stamp)
        if type(known) == "table" then return known, true end
    end
    local data
    data, problem = Library.load(book_path)
    if not data then return nil, false end
    local mark = type(data.prior_copies) == "table" and data.prior_copies.signature
    if mark and not PriorCopies.join(data, utils.loadLuaTableFile(PriorCopies.fileFor(cache_file, tostring(mark)))) then
        AIHelper:log("CacheManager: the entries of earlier volumes are missing, they will be copied again")
    end
    data.series_context_loaded = data.series_prior_stamps ~= nil or nil
    applyReferenceFacts(data)
    AIHelper:log("CacheManager: Loaded from the library: " .. tostring(book_path))
    self._loaded_caches:put(book_path, Library.stamp(book_path), data)
    return data, true
end

-- A direct save answers for those that waited, once it is done
local function answerLater(callbacks)
    if #callbacks == 0 then return end
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not ok or not UIManager.scheduleIn then return end
    UIManager:scheduleIn(0, function() for _, callback in ipairs(callbacks) do pcall(callback, true) end end)
end

-- Saves come in bursts while pages are turned: one write, once things are quiet for a moment.
-- flushAsyncSaves() writes at once what still waits, when the book closes or the device sleeps.
function CacheManager:saveToLibrarySoon(book_path, data, on_done_cb)
    local cache_file = self:getCachePath(book_path)
    local ok_ui, UIManager = pcall(require, "ui/uimanager")
    if not cache_file or not ok_ui or not UIManager.scheduleIn or self:isReadOnly(data) then
        local saved = self:saveToLibrary(book_path, data)
        if on_done_cb then on_done_cb(saved) end
        return saved
    end
    local waiting = CacheManager._pending_by_file[cache_file]
    if waiting then
        waiting.data = data
        if on_done_cb then table.insert(waiting.callbacks, on_done_cb) end
        return true
    end
    CacheManager._pending_by_file[cache_file] = { book_path = book_path, data = data, callbacks = on_done_cb and { on_done_cb } or {}, cm = self }
    UIManager:scheduleIn(LIBRARY_SAVE_DELAY, function()
        local now = CacheManager._pending_by_file[cache_file]
        if not now then return end -- written meanwhile
        CacheManager._pending_by_file[cache_file] = nil
        local saved = self:saveToLibrary(book_path, now.data)
        for _, callback in ipairs(now.callbacks) do pcall(callback, saved) end
    end)
    return true
end

function CacheManager:saveToLibrary(book_path, data)
    self:forgetLoadedCache(book_path)
    -- What waited is older than this
    local cache_file = self:getCachePath(book_path)
    local waiting = cache_file and CacheManager._pending_by_file[cache_file]
    if waiting then
        CacheManager._pending_by_file[cache_file] = nil
        answerLater(waiting.callbacks)
    end
    if self:isReadOnly(data) then
        AIHelper:log("CacheManager: Cache is marked read_only, skipping save")
        return false
    end
    if not cache_file or not self:ensureDirectory(cache_file) then return false end
    applyReferenceFacts(data)
    data.cached_at = data.cached_at or os.time()
    data.cache_version = CURRENT_CACHE_VERSION
    local written, mark = self:setCopiesApart(cache_file, data, function(out, copies) self:serializeToFile(out, copies, "") end)
    local saved, news = Library.save(book_path, written)
    if not saved then
        logger.warn("CacheManager: the library did not take", book_path)
        return false
    end
    -- The stamps wake the tree, the word search and the website: only for something new
    if news then
        data.cached_at = os.time()
        self:writeCacheStamp(cache_file, data.cached_at)
        self:writeContentStamp(cache_file, data)
    end
    PriorCopies.clean(lfs, cache_file, mark)
    -- A copy as text, once a day: what "Restore an earlier version" offers
    local meta = VolumeStore.meta(book_path)
    if VolumeStore.hasAnalysis(data) and (not meta or os.time() - meta.saved_at > 24 * 3600) then
        self:scheduleVolumeSave(book_path, data)
    end
    return true
end

-- Save book data to cache.
-- Writes the serialized data directly to the file handle token-by-token so
-- that no large string ever exists in RAM. Peak memory is just the recursion
-- stack plus the OS file buffer, not the full serialized text.
function CacheManager:saveCache(book_path, data)
    if not book_path or not data then
        logger.warn("CacheManager: Cannot save cache - invalid parameters")
        return false
    end
    if Library.available() then return self:saveToLibrary(book_path, data) end
    self:forgetLoadedCache(book_path)
    if self:isReadOnly(data) then
        logger.info("CacheManager: Cache is marked read_only, skipping save")
        AIHelper:log("CacheManager: Cache is marked read_only, skipping save")
        return false
    end
    
    local cache_file = self:getCachePath(book_path)
    if not cache_file then
        logger.warn("CacheManager: Cannot determine cache path")
        return false
    end
    
    -- Ensure directory exists
    if not self:ensureDirectory(cache_file) then
        logger.warn("CacheManager: Cannot create cache directory")
        return false
    end

    -- Cancel any active or pending async save on this file before synchronous write
    if CacheManager._active_by_file and CacheManager._active_by_file[cache_file] then
        local active = CacheManager._active_by_file[cache_file]
        active.cancelled = true
        if active.file then
            pcall(function() active.file:close() end)
            active.file = nil
        end
        if active.path then
            pcall(os.remove, active.path)
        end
        if active.callbacks then
            for _, cb in ipairs(active.callbacks) do
                pcall(cb, false)
            end
        end
        CacheManager._active_by_file[cache_file] = nil
        if self._active_saves then
            for idx, entry in ipairs(self._active_saves) do
                if entry == active then
                    table.remove(self._active_saves, idx)
                    break
                end
            end
        end
    end

    if CacheManager._pending_by_file and CacheManager._pending_by_file[cache_file] then
        local pending = CacheManager._pending_by_file[cache_file]
        if pending.callbacks then
            for _, cb in ipairs(pending.callbacks) do
                pcall(cb, false)
            end
        end
        CacheManager._pending_by_file[cache_file] = nil
    end
    
    -- Add timestamp
    applyReferenceFacts(data)
    data.cached_at = os.time()
    data.cache_version = CURRENT_CACHE_VERSION
    self:writeCacheStamp(cache_file, data.cached_at)
    self:writeContentStamp(cache_file, data)
    
    local temp_file = cache_file .. ".tmp"
    local written, copies_mark = self:setCopiesApart(cache_file, data, function(out, copies) self:serializeToFile(out, copies, "") end)
    local success, err = pcall(function()
        local f, open_err = io.open(temp_file, "w")
        
        if not f then
            logger.warn("CacheManager: Cannot open file for writing:", temp_file)
            logger.warn("CacheManager: Error:", open_err or "unknown")
            return false
        end
        
        f:write("-- X-Ray Cache v" .. CURRENT_CACHE_VERSION .. "\n")
        f:write("-- Generated: " .. os.date("%Y-%m-%d %H:%M:%S") .. "\n\n")
        f:write("return ")
        
        local ok2, write_err = pcall(function()
            self:serializeToFile(f, written, "")
        end)
        
        f:write("\n")
        f:close()
        
        if not ok2 then
            pcall(os.remove, temp_file)
            logger.warn("CacheManager: Serialization error:", write_err or "unknown")
            AIHelper:log("CacheManager: Serialization error: " .. tostring(write_err or "unknown"))
            return false
        end
        
        local ren_ok, ren_err = atomicRename(temp_file, cache_file)
        if not ren_ok then
            pcall(os.remove, temp_file)
            logger.warn("CacheManager: Failed to rename temp file to cache file:", ren_err or "unknown")
            AIHelper:log("CacheManager: Failed to rename temp file: " .. tostring(ren_err or "unknown"))
            return false
        end
        PriorCopies.clean(lfs, cache_file, copies_mark)
        logger.info("CacheManager: Saved cache to:", cache_file)
        AIHelper:log("CacheManager: Saved cache to: " .. tostring(cache_file))
        return true
    end)
    
    if not success then
        pcall(os.remove, temp_file)
        logger.warn("CacheManager: Failed to save cache:", err or "unknown error")
        AIHelper:log("CacheManager: Failed to save cache: " .. tostring(err or "unknown error"))
        return false
    end

    self:saveVolume(book_path, data)
    return success
end

function CacheManager:_triggerPendingSave(cache_file)
    local pending = CacheManager._pending_by_file and CacheManager._pending_by_file[cache_file]
    if pending then
        CacheManager._pending_by_file[cache_file] = nil
        local cm = pending.cm or self
        cm:_startAsyncSave(cache_file, pending.book_path, pending.data, pending.callbacks)
    end
end

function CacheManager:isCacheSavePending(book_path)
    local cache_file = book_path and self.getCachePath and self:getCachePath(book_path)
    if not cache_file then return false end
    if CacheManager._active_by_file and CacheManager._active_by_file[cache_file] then
        return true
    end
    if CacheManager._pending_by_file and CacheManager._pending_by_file[cache_file] then
        return true
    end
    return false
end

-- Companion rebuilds read the cache file. Wait until the cooperative write has
-- replaced that file, including a save that was queued behind the current one.
function CacheManager:whenCacheSaved(book_path, callback)
    if type(callback) ~= "function" then return end
    if not self:isCacheSavePending(book_path) then
        callback(true)
        return
    end
    local cache_file = self:getCachePath(book_path)
    local function done(ok)
        if self:isCacheSavePending(book_path) then
            self:whenCacheSaved(book_path, callback)
            return
        end
        callback(ok and true or false)
    end
    local pending = cache_file and CacheManager._pending_by_file and CacheManager._pending_by_file[cache_file]
    if pending then
        pending.callbacks = pending.callbacks or {}
        table.insert(pending.callbacks, done)
        return
    end
    local active = cache_file and CacheManager._active_by_file and CacheManager._active_by_file[cache_file]
    if active then
        active.callbacks = active.callbacks or {}
        table.insert(active.callbacks, done)
        return
    end
    callback(true)
end

-- Save book data to cache asynchronously using a cooperative coroutine-based recursive serializer.
-- Writing is executed in the background by yielding to KOReader's UIManager loop periodically,
-- ensuring that all database tables (characters, terms, locations, etc.) are saved incrementally
-- without blocking the UI thread. Concurrent saves to the same book cache are serialized and coalesced.
function CacheManager:asyncSaveCache(book_path, data, on_done_cb)
    self:forgetLoadedCache(book_path)
    if not book_path or not data then
        logger.warn("CacheManager: Cannot save cache async - invalid parameters")
        if on_done_cb then on_done_cb(false) end
        return false
    end
    if Library.available() then
        return self:saveToLibrarySoon(book_path, data, on_done_cb)
    end
    if self:isReadOnly(data) then
        logger.info("CacheManager: Cache is marked read_only, skipping async save")
        AIHelper:log("CacheManager: Cache is marked read_only, skipping async save")
        if on_done_cb then on_done_cb(false) end
        return false
    end

    local cache_file = self:getCachePath(book_path)
    if not cache_file then
        logger.warn("CacheManager: Cannot determine cache path for async save")
        if on_done_cb then on_done_cb(false) end
        return false
    end

    if not self:ensureDirectory(cache_file) then
        logger.warn("CacheManager: Cannot create cache directory for async save")
        if on_done_cb then on_done_cb(false) end
        return false
    end

    applyReferenceFacts(data)
    data.cached_at = os.time()
    data.cache_version = CURRENT_CACHE_VERSION
    self:writeCacheStamp(cache_file, data.cached_at)
    self:writeContentStamp(cache_file, data)
    self:scheduleVolumeSave(book_path, data)

    -- Check if an active save is already in progress for this cache file
    if CacheManager._active_by_file and CacheManager._active_by_file[cache_file] then
        local pending = CacheManager._pending_by_file[cache_file]
        if pending then
            pending.data = data
            pending.book_path = book_path
            if on_done_cb then
                table.insert(pending.callbacks, on_done_cb)
            end
        else
            CacheManager._pending_by_file[cache_file] = {
                book_path = book_path,
                data = data,
                callbacks = on_done_cb and { on_done_cb } or {},
                cm = self
            }
        end
        logger.info("CacheManager: Queued/coalesced async save for:", cache_file)
        return true
    end

    return self:_startAsyncSave(cache_file, book_path, data, on_done_cb and { on_done_cb } or {})
end

function CacheManager:_startAsyncSave(cache_file, book_path, data, callbacks)
    callbacks = callbacks or {}

    -- ── UIManager cooperative coroutine path (primary) ──────────────────────
    local temp_file = cache_file .. ".tmp"
    local ok_ui, UIManager = pcall(require, "ui/uimanager")
    if ok_ui and UIManager then
        local f, open_err = io.open(temp_file, "w")
        if not f then
            logger.warn("CacheManager: Cannot open cache file for async write:", open_err or "unknown")
            for _, cb in ipairs(callbacks) do pcall(cb, false) end
            self:_triggerPendingSave(cache_file)
            return false
        end

        f:write("-- X-Ray Cache v" .. CURRENT_CACHE_VERSION .. "\n")
        f:write("-- Generated: " .. os.date("%Y-%m-%d %H:%M:%S") .. "\n\n")
        f:write("return ")

        self._active_saves = self._active_saves or {}
        local save_entry = {
            cancelled = false,
            file = f,
            path = temp_file,
            cache_file = cache_file,
            book_path = book_path,
            data = data,
            callbacks = callbacks
        }
        table.insert(self._active_saves, save_entry)
        CacheManager._active_by_file[cache_file] = save_entry

        local function cleanupSave()
            if self._active_saves then
                for idx, entry in ipairs(self._active_saves) do
                    if entry == save_entry then
                        table.remove(self._active_saves, idx)
                        break
                    end
                end
            end
            if CacheManager._active_by_file[cache_file] == save_entry then
                CacheManager._active_by_file[cache_file] = nil
            end
        end

        local write_count, copies_mark = 0, nil
        local main_file, serializeCo = f, nil
        serializeCo = function(obj, indent, seen)
            seen = seen or {}
            local t = type(obj)

            if t == "table" then
                if seen[obj] then
                    f:write("{--[[circular reference]]}")
                    return
                end
                seen[obj] = true

                f:write("{\n")
                local child_indent = indent .. "  "
                for k, v in pairs(obj) do
                    if type(v) ~= "function" and type(v) ~= "userdata" and type(v) ~= "thread" and (type(k) ~= "string" or k:sub(1, 1) ~= "_") then
                        f:write(child_indent)
                        if type(k) == "number" then
                            f:write("[" .. k .. "] = ")
                        elseif type(k) == "string" and utils.isSafeLuaKey(k) then
                            f:write(k .. " = ")
                        else
                            f:write("[" .. string.format("%q", tostring(k)) .. "] = ")
                        end
                        serializeCo(v, child_indent, seen)
                        f:write(",\n")

                        -- Yield control back to UIManager loop periodically
                        write_count = write_count + 1
                        if write_count >= 100 then
                            write_count = 0
                            coroutine.yield()
                        end
                    end
                end
                f:write(indent .. "}")
                seen[obj] = nil -- only a table inside itself is circular, not one used twice
            elseif t == "string" then
                f:write(string.format("%q", obj))
            elseif t == "number" or t == "boolean" then
                f:write(tostring(obj))
            else
                f:write("nil")
            end
        end

        local co = coroutine.create(function()
            local written, mark, copies = data, nil, nil
            if lfs and lfs.dir then written, copies, mark = PriorCopies.split(data) end
            if not written then written = data end
            if mark then
                local path = PriorCopies.fileFor(cache_file, mark)
                if not lfs.attributes(path) then
                    local out = io.open(path .. ".tmp", "w")
                    if out then
                        f = out
                        f:write("return ")
                        serializeCo(copies, "")
                        f:write("\n")
                        f = main_file
                        out:close()
                        if not atomicRename(path .. ".tmp", path) then out = nil end
                    end
                    if not out then written, mark = data, nil end
                end
            end
            copies_mark = mark
            serializeCo(written, "")
            f:write("\n")
        end)

        local function resumeCoroutine()
            if save_entry.cancelled then
                pcall(function() f:close() end)
                pcall(os.remove, temp_file)
                cleanupSave()
                for _, cb in ipairs(save_entry.callbacks) do pcall(cb, false) end
                self:_triggerPendingSave(cache_file)
                return
            end

            local ok, err = coroutine.resume(co)
            if not ok then
                logger.warn("CacheManager: Error during async serialization:", err or "unknown")
                pcall(function() f:close() end)
                pcall(os.remove, temp_file)
                cleanupSave()
                for _, cb in ipairs(save_entry.callbacks) do pcall(cb, false) end
                self:_triggerPendingSave(cache_file)
                return
            end

            if coroutine.status(co) == "dead" then
                pcall(function() f:close() end)
                local ren_ok, ren_err = atomicRename(temp_file, cache_file)
                cleanupSave()
                if not ren_ok then
                    logger.warn("CacheManager: Failed to rename temp file to cache file:", ren_err or "unknown")
                    AIHelper:log("CacheManager: Failed to rename temp file: " .. tostring(ren_err or "unknown"))
                    pcall(os.remove, temp_file)
                    for _, cb in ipairs(save_entry.callbacks) do pcall(cb, false) end
                else
                    PriorCopies.clean(lfs, cache_file, copies_mark)
                    logger.info("CacheManager: Saved cache asynchronously (cooperative) to:", cache_file)
                    AIHelper:log("CacheManager: Saved cache asynchronously (cooperative) to: " .. tostring(cache_file))
                    for _, cb in ipairs(save_entry.callbacks) do pcall(cb, true) end
                end
                self:_triggerPendingSave(cache_file)
            else
                if not save_entry.cancelled then
                    UIManager:scheduleIn(0.05, resumeCoroutine)
                else
                    pcall(function() f:close() end)
                    pcall(os.remove, temp_file)
                    cleanupSave()
                    for _, cb in ipairs(save_entry.callbacks) do pcall(cb, false) end
                    self:_triggerPendingSave(cache_file)
                end
            end
        end

        UIManager:scheduleIn(0.05, resumeCoroutine)
        logger.info("CacheManager: Started cooperative async save to:", cache_file)
        return true
    end

    -- ── Fork-based fallback (rarely reached in practice) ─────────────────────
    local ok_ffi, ffiutil = pcall(require, "ffi/util")
    if not ok_ffi then
        ok_ffi, ffiutil = pcall(require, "ffiutil")
    end

    local function child_logic(pid, write_fd)
        local header = "-- X-Ray Cache v" .. CURRENT_CACHE_VERSION .. "\n-- Generated: " .. os.date("%Y-%m-%d %H:%M:%S") .. "\n\nreturn "
        local serialized_str = header .. self:serialize(data, "") .. "\n"
        pcall(function()
            local f = io.open(cache_file, "w")
            if f then
                f:write(serialized_str)
                f:close()
            end
        end)
        if write_fd and write_fd > 0 then
            pcall(function()
                local ffi = require("ffi")
                ffi.cdef[[ int close(int fd); ]]
                ffi.C.close(write_fd)
            end)
        end
        local ffi_ok, ffi = pcall(require, "ffi")
        if ffi_ok then
            pcall(function()
                ffi.cdef[[ void _exit(int status); ]]
                ffi.C._exit(0)
            end)
        end
        local posix_ok, posix = pcall(require, "posix.unistd")
        if posix_ok and posix and posix._exit then
            posix._exit(0)
        else
            os.exit(0)
        end
    end

    if ok_ffi and ffiutil and ffiutil.runInSubProcess then
        local pid, read_fd = ffiutil.runInSubProcess(child_logic, true)
        if pid and pid > 0 then
            if read_fd and read_fd > 0 then
                pcall(function()
                    local ffi = require("ffi")
                    ffi.cdef[[ int close(int fd); ]]
                    ffi.C.close(read_fd)
                end)
            end
            logger.info("CacheManager: Saved cache asynchronously (fork PID " .. tostring(pid) .. ") to:", cache_file)
            for _, cb in ipairs(callbacks) do pcall(cb, true) end
            self:_triggerPendingSave(cache_file)
            return true
        end
    end

    -- ── Final fallback: synchronous ───────────────────────────────────────────
    logger.info("CacheManager: Async save unavailable, using synchronous save")
    local success = self:saveCache(book_path, data)
    for _, cb in ipairs(callbacks) do pcall(cb, success) end
    self:_triggerPendingSave(cache_file)
    return success
end


-- Load book data from an external JSON cache file (read-only)
function CacheManager:loadJsonCache(json_file)
    if not json_file then return nil end

    local max_bytes = self.MAX_JSON_CACHE_BYTES or MAX_JSON_CACHE_BYTES
    if lfs then
        local attr = lfs.attributes(json_file)
        if not attr or attr.mode ~= "file" then
            return nil
        end
        if attr.size and attr.size > max_bytes then
            logger.warn("CacheManager: JSON cache exceeds size limit, ignoring:", json_file, attr.size)
            AIHelper:log("CacheManager: JSON cache exceeds size limit (" .. tostring(attr.size) .. " bytes)")
            return nil
        end
    end

    local f = io.open(json_file, "r")
    if not f then
        return nil
    end
    local raw = f:read("*all")
    f:close()

    if not raw or raw == "" then
        return nil
    end
    if #raw > max_bytes then
        raw = nil
        logger.warn("CacheManager: JSON cache exceeds size limit, ignoring:", json_file)
        return nil
    end

    local json = getJsonModule()
    if not json then
        raw = nil
        logger.warn("CacheManager: No JSON decoder available to load:", json_file)
        return nil
    end

    local ok_dec, data = pcall(json.decode, raw)
    raw = nil -- Release raw buffer immediately for low-RAM devices

    if not ok_dec or type(data) ~= "table" then
        logger.warn("CacheManager: Failed to decode JSON cache:", tostring(data or "unknown error"))
        AIHelper:log("CacheManager: Failed to decode JSON cache: " .. tostring(data or "unknown error"))
        return nil
    end

    local valid_schema = data.schema_version ~= nil and SUPPORTED_SCHEMA_VERSIONS[tostring(data.schema_version)]
    local valid_cache = data.cache_version ~= nil and SUPPORTED_CACHE_VERSIONS[tostring(data.cache_version)]
    if not valid_schema and not valid_cache then
        logger.warn("CacheManager: JSON cache version mismatch, ignoring")
        AIHelper:log("CacheManager: JSON cache version mismatch (schema_version=" .. tostring(data.schema_version) .. ", cache_version=" .. tostring(data.cache_version) .. ")")
        return nil
    end

    data.cache_version = data.cache_version or CURRENT_CACHE_VERSION

    -- Normalize expected entity lists and default imported entries to source="external"
    local list_keys = { "characters", "locations", "terms", "historical_figures", "timeline" }
    for _, key in ipairs(list_keys) do
        if type(data[key]) ~= "table" then
            data[key] = {}
        else
            for _, entry in ipairs(data[key]) do
                if type(entry) == "table" and entry.source == nil then
                    entry.source = "external"
                end
            end
        end
    end

    data._loaded_from_json = true
    logger.info("CacheManager: Loaded JSON cache from:", json_file)
    AIHelper:log("CacheManager: Loaded JSON cache from " .. tostring(json_file))
    return data
end

-- Load a book's data. The working copy is rebuilt from the permanent record when it is
-- missing or unreadable, so losing it never costs an AI request.
function CacheManager:loadCache(book_path)
    if not book_path then return nil end
    if Library.available() then
        local data, handled = self:loadFromLibrary(book_path)
        if handled then return data end
    end
    local data = self:readCache(book_path)
    if data then
        applyReferenceFacts(data)
        self._volume_checked = self._volume_checked or {}
        if not self._volume_checked[book_path] and not self:isReadOnly(data) then
            self._volume_checked[book_path] = true
            local meta = VolumeStore.meta(book_path)
            if not meta or meta.saved_at < (tonumber(data.cached_at) or 0) then
                self:scheduleVolumeSave(book_path, data)
            end
        end
        return data
    end

    local rebuilt = VolumeStore.rebuild(book_path)
    if not rebuilt then return nil end
    AIHelper:log("CacheManager: Rebuilt the working copy from the permanent record of " .. tostring(book_path)
        .. " (" .. tostring(VolumeStore.count(rebuilt)) .. " entries, no AI)")
    if RichFields.restoreNarrativeMoments then RichFields.restoreNarrativeMoments(rebuilt) end
    self:saveCache(book_path, rebuilt)
    return self:readCache(book_path) or rebuilt
end

-- Read the working copy (supports both native xray_cache.lua and external xray_cache.json)
function CacheManager:readCache(book_path)
    if not book_path then
        return nil
    end

    local cache_file = self:getCachePath(book_path)
    if not cache_file then
        logger.warn("CacheManager: Cannot determine cache path")
        AIHelper:log("CacheManager: Cannot determine cache path")
        return nil
    end
    local json_file = self:getJsonCachePath(book_path)

    local lua_exists, json_exists = false, false
    local lua_mtime, json_mtime = 0, 0

    if lfs then
        local lua_attr = lfs.attributes(cache_file)
        if lua_attr then
            lua_exists = true
            lua_mtime = tonumber(lua_attr.modification) or 0
        end
        if json_file then
            local json_attr = lfs.attributes(json_file)
            if json_attr then
                json_exists = true
                json_mtime = tonumber(json_attr.modification) or 0
            end
        end
    else
        local f_lua = io.open(cache_file, "r")
        if f_lua then
            f_lua:close()
            lua_exists = true
        end
        if json_file then
            local f_json = io.open(json_file, "r")
            if f_json then
                f_json:close()
                json_exists = true
            end
        end
    end

    if not lua_exists and not json_exists then
        logger.info("CacheManager: No cache file found")
        AIHelper:log("CacheManager: No cache file found for " .. tostring(book_path))
        return nil
    end

    local function file_stamp(path)
        if not path then return "0:0" end
        local size = 0
        if lfs then
            local attr = lfs.attributes(path)
            size = tonumber(attr and attr.size) or 0
        end
        local cached_at = ""
        local f = io.open(path, "r")
        if f then
            for _ = 1, 30 do
                local line = f:read("*l")
                if not line then break end
                local value = line:match("cached_at%s*=%s*(%d+)")
                if value then
                    cached_at = value
                    break
                end
            end
            f:close()
        end
        return cached_at .. ":" .. tostring(size)
    end
    local mem_key = tostring(lua_mtime) .. ":" .. tostring(json_mtime)
        .. ":" .. file_stamp(lua_exists and cache_file or nil)
        .. ":" .. file_stamp(json_exists and json_file or nil)
    self._loaded_caches = self._loaded_caches or Memory.shelf()
    local cached = self._loaded_caches:get(book_path, mem_key)
    if type(cached) == "table" then return cached end

    -- Prefer xray_cache.json when xray_cache.lua is absent or JSON has a newer modification time
    if json_exists and (not lua_exists or json_mtime > lua_mtime) then
        local json_data = self:loadJsonCache(json_file)
        if json_data then
            self._loaded_caches:put(book_path, mem_key, json_data)
            return json_data
        end
        if not lua_exists then
            return nil
        end
    end

    -- Load native Lua cache, repairing reserved keys such as `end` when needed.
    local data, load_err = utils.loadLuaTableFile(cache_file)

    if not data or type(data) ~= "table" then
        logger.warn("CacheManager: Failed to load cache:", tostring(load_err or "unknown error"))
        AIHelper:log("CacheManager: Failed to load cache: " .. tostring(load_err or "unknown error"))
        if json_exists then
            return self:loadJsonCache(json_file)
        end
        return nil
    end
    local mark = type(data.prior_copies) == "table" and data.prior_copies.signature
    if mark and not PriorCopies.join(data, utils.loadLuaTableFile(PriorCopies.fileFor(cache_file, tostring(mark)))) then
        AIHelper:log("CacheManager: the entries of earlier volumes are missing, they will be copied again")
    end
    if RichFields.restoreNarrativeMoments then
        RichFields.restoreNarrativeMoments(data)
    end

    -- Check cache version (support current 6.1 and legacy 6.0)
    if not SUPPORTED_CACHE_VERSIONS[data.cache_version] then
        logger.warn("CacheManager: Cache version mismatch, ignoring")
        AIHelper:log("CacheManager: Cache version mismatch (found " .. tostring(data.cache_version) .. ", expected 6.0 or 6.1)")
        if json_exists then
            return self:loadJsonCache(json_file)
        end
        return nil
    end

    logger.info("CacheManager: Loaded cache from:", cache_file)
    AIHelper:log("CacheManager: Loaded cache from " .. tostring(cache_file))
    if data.cached_at then
        local cache_age_days = math.floor((os.time() - data.cached_at) / 86400)
        logger.info("CacheManager: Cache age:", cache_age_days, "days (no expiration)")
        AIHelper:log("CacheManager: Cache age: " .. tostring(cache_age_days) .. " days")
    end

    self._loaded_caches:put(book_path, mem_key, data)
    local content_file = io.open(cache_file .. ".content", "r")
    if content_file then
        content_file:close()
    else
        self:writeContentStamp(cache_file, data)
    end
    return data
end

-- Serialize a Lua value by writing tokens directly to an open file handle.
-- This avoids ever holding the full serialized text in RAM at once —
-- the OS file buffer absorbs each small write transparently.
function CacheManager:serializeToFile(f, obj, indent, seen)
    seen = seen or {}
    local t = type(obj)

    if t == "table" then
        if seen[obj] then
            f:write("{--[[circular reference]]}")
            return
        end
        seen[obj] = true

        f:write("{\n")
        local child_indent = indent .. "  "
        for k, v in pairs(obj) do
            if type(v) ~= "function" and type(v) ~= "userdata" and type(v) ~= "thread" and (type(k) ~= "string" or k:sub(1, 1) ~= "_") then
                f:write(child_indent)
                if type(k) == "string" then
                    if utils.isSafeLuaKey(k) then
                        f:write(k)
                        f:write(" = ")
                    else
                        f:write("[")
                        f:write(string.format("%q", k))
                        f:write("] = ")
                    end
                else
                    f:write("[")
                    f:write(tostring(k))
                    f:write("] = ")
                end
                self:serializeToFile(f, v, child_indent, seen)
                f:write(",\n")
            end
        end
        f:write(indent)
        f:write("}")
        seen[obj] = nil -- only a table inside itself is circular, not one used twice

    elseif t == "string" then
        f:write(string.format("%q", obj))
    elseif t == "number" or t == "boolean" then
        f:write(tostring(obj))
    else
        f:write("nil")
    end
end

-- Legacy serialize() retained for any external callers.
-- Internally, saveCache now uses serializeToFile instead.
function CacheManager:serialize(obj, indent, seen)
    indent = indent or ""
    seen = seen or {}
    local t = type(obj)
    if t == "table" then
        if seen[obj] then return "{--[[circular reference]]}" end
        seen[obj] = true
        local parts = {}
        for k, v in pairs(obj) do
            if type(v) ~= "function" and type(v) ~= "userdata" and type(v) ~= "thread" and (type(k) ~= "string" or k:sub(1, 1) ~= "_") then
                local key
                if type(k) == "string" and utils.isSafeLuaKey(k) then
                    key = k .. " = "
                elseif type(k) == "string" then
                    key = "[" .. string.format("%q", k) .. "] = "
                else
                    key = "[" .. tostring(k) .. "] = "
                end
                table.insert(parts, indent .. "  " .. key .. self:serialize(v, indent .. "  ", seen) .. ",")
            end
        end
        seen[obj] = nil
        return "{\n" .. table.concat(parts, "\n") .. "\n" .. indent .. "}"
    elseif t == "string" then
        return string.format("%q", obj)
    elseif t == "number" or t == "boolean" then
        return tostring(obj)
    else
        return "nil"
    end
end

-- Clear cache for a book (removes both native xray_cache.lua and external xray_cache.json)
function CacheManager:clearCache(book_path)
    self:forgetLoadedCache(book_path)
    if Library.available() then
        -- The text copy may be a day old: what is thrown away now is kept first
        local now = Library.peek(book_path)
        if now then self:saveVolume(book_path, now) end
        Library.clear(book_path)
    end
    -- Cleared on purpose, so it must not come back by itself. The analysis moves to history/.
    CacheManager._volume_dirty[book_path or ""] = nil
    if not VolumeStore.retire(book_path, "cleared") then
        logger.warn("CacheManager: could not archive the analysis, keeping it:", book_path)
    end
    local removed_any = false
    local cache_file = self:getCachePath(book_path)
    if cache_file then
        local success, err = os.remove(cache_file)
        if success then
            logger.info("CacheManager: Cleared cache:", cache_file)
            removed_any = true
            PriorCopies.clean(lfs, cache_file, nil)
        else
            logger.warn("CacheManager: Failed to clear cache:", err or "unknown")
        end
    end
    local json_file = self:getJsonCachePath(book_path)
    if json_file then
        local ok_j = os.remove(json_file)
        if ok_j then
            logger.info("CacheManager: Cleared JSON cache:", json_file)
            removed_any = true
        end
    end
    return removed_any
end

return CacheManager