--[[
    xray_companion.lua
    Live book companion: zip bundle, self-hosted token URL, and progress upload.
]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local logger = require("logger")
local json = require("json")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Zip = require(plugin_path .. "xray_zip")
local RichFields = require(plugin_path .. "xray_rich_fields")
local ChapterEvents = require(plugin_path .. "xray_chapter_events")
local SeriesGraph = require(plugin_path .. "xray_series_graph")
local Gedcom = require(plugin_path .. "xray_gedcom")

local M = {}

M.SUPERSEDED = "superseded"
-- What the lists of the chapters hold: 1 people, 2 people and places. A new number sends them again.
M.NAMED_LISTS = 2

local function t(self, key, fallback)
    if self.loc and self.loc.t then
        local val = self.loc:t(key)
        if val and val ~= key then
            return val
        end
    end
    return fallback
end

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function readFile(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end

function M:companionSettings()
    local settings = self.ai_helper and self.ai_helper.settings or {}
    return {
        url = trim(settings.companion_url or ""),
        token = trim(settings.companion_token or ""),
        live = settings.companion_live ~= false,
    }
end

-- An address and a token, and nothing switched off (see xray_switches.lua)
function M:companionConfigured()
    if self.isCompanionOn and not self:isCompanionOn() or self.isPaused and self:isPaused() then return false end
    local cfg = self:companionSettings()
    return cfg.url ~= "" and cfg.token ~= ""
end

function M:companionLiveUrl()
    local cfg = self:companionSettings()
    if cfg.url == "" or cfg.token == "" then return nil end
    local base = cfg.url:gsub("/+$", "")
    return base .. "/?token=" .. cfg.token .. "&live=1"
end

local function urlEncodeComponent(value)
    return tostring(value or ""):gsub("([^%w%-%._~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
end

local function companionSettingsFilePath()
    local ok, DataStorage = pcall(require, "datastorage")
    if ok and DataStorage and DataStorage.getSettingsDir then
        return DataStorage:getSettingsDir() .. "/xray/live_sync.json"
    end
    return nil
end

local function readJsonFile(path)
    if not path then return nil end
    local raw = readFile(path)
    if not raw or raw == "" then return nil end
    local ok, data = pcall(json.decode, raw)
    if ok and type(data) == "table" then return data end
    return nil
end

local function writeJsonFile(path, data)
    if not path then return false end
    local dir = path:match("^(.*)/[^/]+$")
    if dir then
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then ok_lfs, lfs = pcall(require, "lfs") end
        if ok_lfs and lfs and lfs.mkdir and lfs.attributes(dir) == nil then lfs.mkdir(dir) end
    end
    local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(1000, 9999))
    local fh = io.open(tmp, "w")
    if not fh then return false end
    fh:write(json.encode(data))
    fh:close()
    if os.rename(tmp, path) then return true end
    os.remove(tmp)
    return false
end

local function writeFileAtomic(path, data)
    if not path then return false, "missing path" end
    local dir = path:match("^(.*)/[^/]+$")
    if dir then
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then ok_lfs, lfs = pcall(require, "lfs") end
        if ok_lfs and lfs and lfs.mkdir and lfs.attributes(dir) == nil then lfs.mkdir(dir) end
    end
    local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(1000, 9999))
    local fh = io.open(tmp, "w")
    if not fh then return false, "cannot open temporary file" end
    fh:write(data)
    fh:close()
    if os.rename(tmp, path) then return true end
    os.remove(tmp)
    return false, "cannot replace file"
end

function M:liveSyncStatePath()
    if self._live_sync_state_path then return self._live_sync_state_path end
    return companionSettingsFilePath()
end

function M:loadLiveSyncState()
    local state = readJsonFile(self:liveSyncStatePath()) or {}
    if type(state.series) ~= "table" then state.series = {} end
    return state
end

function M:saveLiveSyncState(state)
    state = state or {}
    if type(state.series) ~= "table" then state.series = {} end
    return writeJsonFile(self:liveSyncStatePath(), state)
end

function M:liveSyncEntry(slug)
    local state = self:loadLiveSyncState()
    local entry = state.series and state.series[slug]
    if type(entry) ~= "table" then entry = {} end
    return state, entry
end

function M:storedContentHash(slug)
    local state, entry = self:liveSyncEntry(slug)
    if entry.content_hash then return tostring(entry.content_hash) end
    if state.series_slug == nil or state.series_slug == slug then
        return state.content_hash and tostring(state.content_hash) or nil
    end
    return nil
end

function M:storedRevision(slug)
    local state, entry = self:liveSyncEntry(slug)
    if entry.revision ~= nil then return entry.revision end
    if state.series_slug == nil or state.series_slug == slug then return state.revision end
    return nil
end

function M:localContentHashes(ged_path, sidecar_path)
    local hashes = {}
    local ged = ged_path and readFile(ged_path)
    if not ged then return hashes end
    local sidecar = sidecar_path and readFile(sidecar_path)
    local ok_crypto, Crypto = pcall(require, plugin_path .. "xray_crypto")
    if not ok_crypto or not Crypto then return hashes end
    local function add(data)
        local hex = Crypto:bytesToHex(Crypto:sha256(data))
        hashes[hex] = true
        hashes["sha256:" .. hex] = true
    end
    add(ged)
    if sidecar then
        add(sidecar)
        add(ged .. sidecar)
        add(ged .. "\0" .. sidecar)
        add(ged .. "\n" .. sidecar)
        add(sidecar .. ged)
    end
    return hashes
end

function M:companionPullUrl(slug)
    local cfg = self:companionSettings()
    if cfg.url == "" or cfg.token == "" or not slug or slug == "" then return nil end
    local base = cfg.url:gsub("/+$", "")
    return base .. "/api/live/sync/updated?series_slug=" .. urlEncodeComponent(slug)
        .. "&token=" .. urlEncodeComponent(cfg.token)
end

function M:companionAutoPullEnabled()
    local settings = self.ai_helper and self.ai_helper.settings or {}
    return settings.companion_pull_auto == true
end

function M:companionPullIntervalSeconds()
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local interval = tonumber(settings.companion_pull_interval)
    if not interval or interval < 20 then return 60 end
    if interval > 3600 then return 3600 end
    return math.floor(interval)
end

function M:saveCompanionSettings(patch)
    patch = patch or {}
    local settings = self.ai_helper and self.ai_helper.settings
    if not settings then return false end
    for key, value in pairs(patch) do settings[key] = value end
    if self.ai_helper and self.ai_helper.saveSettings then
        self.ai_helper:saveSettings(settings)
    end
    return true
end

-- Overridden by xray_companion_progress.lua while its window is open.
function M:noteSyncStep()
end

function M:toggleCompanionAutoPull()
    local enabled = not self:companionAutoPullEnabled()
    self:saveCompanionSettings({ companion_pull_auto = enabled })
    if enabled then
        self:startCompanionPolling()
        if self.forceCompanionSync then self:forceCompanionSync() end
    else
        self:stopCompanionPolling()
    end
    return enabled
end

function M:cycleCompanionPullInterval()
    local intervals = { 30, 60, 120, 300, 600 }
    local current = self:companionPullIntervalSeconds()
    local next_interval = intervals[1]
    for _, value in ipairs(intervals) do
        if value > current then
            next_interval = value
            break
        end
    end
    self:saveCompanionSettings({ companion_pull_interval = next_interval })
    return next_interval
end

function M:reportPullFailure(reason, opts)
    if self._live_sync_warned then return false, tostring(reason) end
    self._live_sync_warned = true
    UIManager:show(InfoMessage:new{
        text = t(self, "companion_pull_failed", "Could not update from companion: %s"):format(tostring(reason)),
        timeout = 4,
    })
    return false, tostring(reason)
end

function M:applyPulledGedcom(ged_path, sidecar_path, slug, ctx)
    local Gedcom = require(plugin_path .. "xray_gedcom")
    local parsed, err = Gedcom.parseFile(ged_path)
    if not parsed then return false, err or "cannot parse GEDCOM" end
    local graph, graph_ctx, store = self:syncSeriesGraphFromBook()
    if not graph and self.ensureCompanionGraph then
        graph, graph_ctx, store = self:ensureCompanionGraph()
    end
    if not graph then return false, "no graph" end
    if not store and self.getSeriesGraphStore then store = self:getSeriesGraphStore() end
    if not store then return false, "no graph store" end
    local first_seen = store.firstSeenFromSnapshots and store:firstSeenFromSnapshots({ parsed }) or nil
    local import_ctx = {
        slug = slug,
        series_name = (ctx and ctx.series_name) or graph.series_name,
        book_index = tonumber((ctx and ctx.book_index)) or 1,
        import_chapter = parsed.chapter_index or tonumber((ctx and ctx.chapter_index)) or 1,
        first_seen = first_seen,
    }
    local next_graph, stats = store:importParsedGedcom(graph, parsed, import_ctx)
    if next_graph then graph = next_graph end
    graph.series_slug = slug
    graph.gedcom_coverage = {
        book_index = import_ctx.book_index,
        through_chapter = import_ctx.import_chapter,
        path = ged_path,
    }
    if store.save then store:save(slug, graph) end
    self._series_graph = graph
    self._series_graph_ctx = graph_ctx or ctx
    if self.applyImportedGraphToBookCache then self:applyImportedGraphToBookCache(graph, store) end
    if self.noteSeriesGraphView then self:noteSeriesGraphView(graph_ctx or ctx) end
    if self.onSeriesGraphRefreshed then pcall(self.onSeriesGraphRefreshed, self, "companion") end
    if self.refreshSeriesGraphUI then pcall(self.refreshSeriesGraphUI, self) end
    return true, stats
end

function M:applyPulledCompanionData(data, slug, ctx, opts)
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or nil
    local ged_path = store and store.getExportPath and store:getExportPath(slug) or nil
    if not ged_path then return self:reportPullFailure("missing export path", opts) end
    if store.ensureDirectory then store:ensureDirectory(ged_path) end
    local sidecar_path = RichFields.sidecarPathForGedcom(ged_path)
    local sidecar = data.sidecar
    local sidecar_text
    if sidecar == nil then
        sidecar_text = "{}"
    elseif type(sidecar) == "string" then
        sidecar_text = sidecar
    else
        sidecar_text = json.encode(sidecar or {})
    end
    local ged_backup = readFile(ged_path)
    local ok_ged, err_ged = writeFileAtomic(ged_path, data.ged)
    if not ok_ged then return self:reportPullFailure(err_ged, opts) end
    local ok_side, err_side = writeFileAtomic(sidecar_path, sidecar_text)
    if not ok_side then
        if ged_backup then writeFileAtomic(ged_path, ged_backup) end
        return self:reportPullFailure(err_side, opts)
    end
    local ok_apply, apply_reason = self:applyPulledGedcom(ged_path, sidecar_path, slug, ctx)
    if not ok_apply then return self:reportPullFailure(apply_reason, opts) end
    local state = self:loadLiveSyncState()
    state.series = state.series or {}
    state.series[slug] = {
        content_hash = data.content_hash,
        revision = data.revision,
        version_at = data.version_at,
        updated_at = os.time(),
        applied_edits = type(state.series[slug]) == "table" and state.series[slug].applied_edits or nil,
    }
    state.content_hash = data.content_hash
    state.series_slug = slug
    state.revision = data.revision
    state.updated_at = os.time()
    self:saveLiveSyncState(state)
    if opts and opts.feedback and not opts.silent then
        UIManager:show(InfoMessage:new{
            text = t(self, "companion_updated", "Updated from companion."),
            timeout = 3,
        })
    end
    return true, "updated"
end

function M:pullCompanionUpdates(opts)
    opts = opts or {}
    if self.destroyed then return false, "destroyed" end
    if not self:companionConfigured() then
        if opts.on_done then opts.on_done(false, "not_configured") end
        return false, "not_configured"
    end
    if self._live_sync_in_progress then
        if opts.on_done then opts.on_done(false, "in_progress") end
        return false, "in_progress"
    end
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local slug = ctx.slug
    if not slug or slug == "" then
        if opts.on_done then opts.on_done(false, "no_series") end
        return false, "no_series"
    end
    local cfg = self:companionSettings()
    local url = self:companionPullUrl(slug)
    if not url then
        if opts.on_done then opts.on_done(false, "not_configured") end
        return false, "not_configured"
    end

    local stored_hash = self:storedContentHash(slug)
    local stored_revision = self:storedRevision(slug)
    local local_hashes = {}
    do
        local ok_store, store = pcall(function()
            return self.getSeriesGraphStore and self:getSeriesGraphStore() or nil
        end)
        local ged_path = ok_store and store and store.getExportPath and store:getExportPath(slug) or nil
        local sidecar_path = ged_path and RichFields.sidecarPathForGedcom(ged_path) or nil
        local_hashes = self:localContentHashes(ged_path, sidecar_path)
    end

    local function finish(ok, reason)
        self._live_sync_in_progress = false
        if opts.on_done then opts.on_done(ok, reason) end
        return ok, reason
    end

    self._live_sync_in_progress = true
    local function check(remote_hash, remote_revision, data)
        local normalized = remote_hash and tostring(remote_hash):gsub("^sha256:", "") or nil
        local in_sync = false
        if stored_hash and normalized and normalized == tostring(stored_hash):gsub("^sha256:", "") then
            in_sync = true
        end
        if not in_sync and normalized then
            for hash in pairs(local_hashes) do
                if tostring(hash):gsub("^sha256:", "") == normalized then
                    in_sync = true
                    break
                end
            end
        end
        if not in_sync and not remote_hash and stored_revision and remote_revision
            and tostring(remote_revision) == tostring(stored_revision) then
            in_sync = true
        end
        if in_sync then
            if opts.feedback and not opts.silent then
                UIManager:show(InfoMessage:new{
                    text = t(self, "companion_up_to_date", "Already up to date."),
                    timeout = 3,
                })
            end
            return finish(true, "unchanged")
        end
        local ok, reason = self:applyPulledCompanionData(data, slug, ctx, opts)
        return finish(ok, reason)
    end

    -- A server that keeps a list of edits answers with that list. An older one ignores
    -- the parameter and answers with the whole file.
    self:httpGetJsonAsync(url .. "&edits_only=1", cfg.token, function(code, response)
        if self.destroyed then return finish(false, "destroyed") end
        if code ~= 200 then return finish(false, "http_" .. tostring(code)) end
        local ok, data = pcall(json.decode, response)
        if not ok or type(data) ~= "table" or data.ok == false then
            return finish(false, "invalid_response")
        end
        if type(data.edits) == "table" and self.receiveCompanionEdits then
            local ran, taken, reason = pcall(self.receiveCompanionEdits, self, data.edits, slug, opts)
            if not ran then return finish(false, taken) end
            if data.sync_requested == true and #data.edits == 0 and not opts.no_snapshot then
                self:scheduleCompanionSnapshot(nil, { force = true })
            end
            return finish(taken, reason)
        end
        if type(data.ged) ~= "string" or data.ged == "" then
            return finish(false, "missing_ged")
        end
        check(data.content_hash, data.revision, data)
    end)
    return true, "queued"
end

function M:startCompanionPolling()
    if self.destroyed then return false end
    if self._companion_pull_polling then return true end
    self._companion_pull_polling = true
    local gen = (self._companion_pull_poll_gen or 0) + 1
    self._companion_pull_poll_gen = gen
    local sync_scheduling = false
    local function tick()
        if sync_scheduling then return end
        if self.destroyed or not self._companion_pull_polling or self._companion_pull_poll_gen ~= gen then return end
        if self:companionAutoPullEnabled() and self:companionConfigured() then
            pcall(function() self:pullCompanionUpdates({ silent = true }) end)
        end
        if self._companion_pull_poll_gen ~= gen then return end
        sync_scheduling = true
        UIManager:scheduleIn(self:companionPullIntervalSeconds(), tick)
        sync_scheduling = false
    end
    sync_scheduling = true
    UIManager:scheduleIn(self:companionPullIntervalSeconds(), tick)
    sync_scheduling = false
    return true
end

function M:stopCompanionPolling()
    self._companion_pull_polling = false
    self._companion_pull_poll_gen = (self._companion_pull_poll_gen or 0) + 1
end

function M:companionPullIntervalText()
    local seconds = self:companionPullIntervalSeconds()
    local every = seconds < 60 and (seconds .. " s") or (math.floor(seconds / 60) .. " min")
    return t(self, "companion_check_every", "Check for updates every:") .. " " .. every
end

function M:pullUpdates(opts)
    return self:pullCompanionUpdates(opts)
end

function M:checkForCompanionUpdates(opts)
    return self:pullCompanionUpdates(opts)
end

function M:pullUpdatedGedcom(opts)
    return self:pullCompanionUpdates(opts)
end

function M:companionPublicUrl(ctx)
    local site = SeriesGraph.SITE_URL
    if not ctx then return site end
    local extra = string.format("&series=%s&book=%s&chapter=%s",
        tostring(ctx.slug or ""),
        tostring(ctx.book_index or ""),
        tostring(ctx.chapter_index or ""))
    return site .. extra
end

function M:buildCompanionManifest(ctx)
    ctx = ctx or self:getSeriesGraphContext()
    local props = self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps() or {}
    return {
        format = "xray-character-map-bundle",
        version = 1,
        series_slug = ctx.slug,
        series_name = ctx.series_name,
        book_index = ctx.book_index,
        chapter_index = ctx.chapter_index,
        page = ctx.page,
        ch_start_page = ctx.ch_start_page,
        ch_end_page = ctx.ch_end_page,
        chapter_pct = ctx.chapter_pct,
        book_title = props.title,
        exported_at = os.time(),
    }
end

function M:exportCompanionZip(opts)
    local ged_path, err, _, ctx = self:exportSeriesGedcom(opts)
    if not ged_path then return nil, err end
    local sidecar_path = RichFields.sidecarPathForGedcom(ged_path)
    local ged = readFile(ged_path)
    local sidecar = sidecar_path and readFile(sidecar_path) or "{}"
    if not ged then return nil, "ged missing" end
    local zip_path = ged_path:gsub("%.ged$", "") .. ".zip"
    local manifest = self:buildCompanionManifest(ctx)
    local ok, zip_err = Zip.writeStoreZip(zip_path, {
        { name = "manifest.json", data = json.encode(manifest) },
        { name = (ctx.slug or "series") .. ".ged", data = ged },
        { name = (ctx.slug or "series") .. ".xray.json", data = sidecar or "{}" },
    })
    if not ok then return nil, zip_err end
    self:sharePathHint(zip_path)
    return zip_path, nil, ctx
end

local function companionHttpRequest(method, url, body, token, headers, connect_timeout, send_timeout)
    local ok_http, http = pcall(require, "socket.http")
    local ltn12 = require("ltn12")
    if not ok_http or not http then
        return nil, "http unavailable"
    end
    local ok_su, socketutil = pcall(require, "socketutil")
    if ok_su and socketutil and socketutil.set_timeout then
        socketutil:set_timeout(connect_timeout or 3, send_timeout or 8)
    end
    local response = {}
    local req_headers = headers or {}
    req_headers["Authorization"] = "Bearer " .. tostring(token or "")
    local req = {
        url = url,
        method = method or "GET",
        headers = req_headers,
        sink = ltn12.sink.table(response),
    }
    if body and body ~= "" then
        req.source = ltn12.source.string(body)
    end
    local _, code = http.request(req)
    if ok_su and socketutil and socketutil.reset_timeout then
        socketutil:reset_timeout()
    end
    return tonumber(code), table.concat(response)
end

local function companionHttpPost(url, body, token)
    return companionHttpRequest("POST", url, body, token, {
        ["Content-Type"] = "application/json",
        ["Content-Length"] = tostring(#body),
    }, 3, 8)
end

local function companionHttpGet(url, token)
    return companionHttpRequest("GET", url, nil, token, {
        ["Authorization"] = "Bearer " .. tostring(token or ""),
    }, 5, 15)
end

function M:httpPostJson(url, payload, token)
    return companionHttpPost(url, json.encode(payload), token)
end

function M:httpGetJson(url, token)
    return companionHttpGet(url, token)
end

local function companionSettingsDir()
    local ok, DataStorage = pcall(require, "datastorage")
    if ok and DataStorage and DataStorage.getSettingsDir then
        return DataStorage:getSettingsDir() .. "/xray"
    end
    return nil
end

local function companionSubprocess()
    if _G.XRAY_DISABLE_COMPANION_HTTP_SUBPROCESS then return nil end
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or type(ffiutil) ~= "table" then
        ok, ffiutil = pcall(require, "ffiutil")
    end
    if ok and ffiutil and ffiutil.runInSubProcess then return ffiutil end
    return nil
end

-- One request at a time; the others wait in line. A newer request of the same `kind` takes
-- the place of the one waiting. Every callback is called exactly once: a sender that never
-- hears back would block all later syncs.
function M:httpRequestAsync(method, url, body, token, callback, kind)
    callback = callback or function() end
    method = method or "GET"
    if self._companion_http_busy then
        local waiting = self._companion_http_queue or {}
        self._companion_http_queue = waiting
        local request = {
            method = method,
            url = url,
            body = body,
            token = token,
            callback = callback,
            kind = kind,
        }
        for i, other in ipairs(waiting) do
            if kind and other.kind == kind then
                waiting[i] = request
                pcall(other.callback, nil, M.SUPERSEDED)
                return
            end
        end
        table.insert(waiting, request)
        return
    end
    self._companion_http_busy = true

    local function finish(code, response)
        self._companion_http_busy = false
        pcall(callback, code, response)
        -- The callback may have started the next request itself.
        if self._companion_http_busy or self.destroyed then return end
        local queued = self._companion_http_queue and table.remove(self._companion_http_queue, 1)
        if queued then
            self:httpRequestAsync(queued.method, queued.url, queued.body, queued.token, queued.callback, queued.kind)
        end
    end

    local ffiutil = companionSubprocess()
    local dir = companionSettingsDir()
    if not ffiutil or not dir then
        if _G.XRAY_DISABLE_UNIT_SUBPROCESS or _G.XRAY_LIVE_SYNC_INLINE_HTTP then
            finish(companionHttpGet(url, token))
            return
        end
        UIManager:scheduleIn(0, function()
            finish(nil, "companion http subprocess unavailable")
        end)
        return
    end

    local stamp = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local req_path = dir .. "/companion_http_" .. stamp .. ".req"
    local res_path = dir .. "/companion_http_" .. stamp .. ".res"
    local req = io.open(req_path, "w")
    if not req then
        UIManager:scheduleIn(0, function()
            finish(nil, "companion request file failed")
        end)
        return
    end
    req:write(method .. "\n")
    req:write(tostring(url or ""))
    req:write("\n")
    req:write(tostring(token or ""))
    req:write("\n")
    req:write(body or "")
    req:close()

    local child_logic = function()
        local rf = io.open(req_path, "r")
        local code, response = nil, "companion request missing"
        if rf then
            local req_method = rf:read("*l") or "GET"
            local req_url = rf:read("*l")
            local req_token = rf:read("*l")
            local req_body = rf:read("*a") or ""
            rf:close()
            local headers = nil
            if req_method == "POST" then
                headers = {
                    ["Content-Type"] = "application/json",
                    ["Content-Length"] = tostring(#req_body),
                }
            end
            code, response = companionHttpRequest(req_method, req_url, req_body, req_token, headers, 5, 15)
        end
        local out = io.open(res_path .. ".tmp", "w")
        if out then
            out:write(tostring(code or ""))
            out:write("\n")
            out:write(tostring(response or ""))
            out:close()
            pcall(os.remove, res_path)
            os.rename(res_path .. ".tmp", res_path)
        end
        pcall(os.remove, req_path)
        local ok_ffi, ffi = pcall(require, "ffi")
        if ok_ffi and ffi then
            pcall(function()
                ffi.cdef[[ void _exit(int status); ]]
                ffi.C._exit(0)
            end)
        end
        os.exit(0)
    end

    local pid = ffiutil.runInSubProcess(child_logic, true)
    if not pid or pid <= 0 then
        pcall(os.remove, req_path)
        UIManager:scheduleIn(0, function()
            finish(nil, "companion http subprocess failed")
        end)
        return
    end

    local started = os.time()
    local function poll()
        if self.destroyed then
            pcall(os.remove, req_path)
            pcall(os.remove, res_path)
            finish(nil, "destroyed")
            return
        end
        local rf = io.open(res_path, "r")
        if rf then
            local code_line = rf:read("*l")
            local response = rf:read("*a") or ""
            rf:close()
            pcall(os.remove, res_path)
            pcall(os.remove, req_path)
            finish(tonumber(code_line), response)
            return
        end
        local done = ffiutil.isSubProcessDone and ffiutil.isSubProcessDone(pid)
        if done or (os.time() - started) > 20 then
            pcall(os.remove, req_path)
            pcall(os.remove, res_path)
            finish(nil, done and "companion http finished without a response" or "companion http timed out")
            return
        end
        UIManager:scheduleIn(0.2, poll)
    end
    UIManager:scheduleIn(0.2, poll)
end

function M:httpGetJsonAsync(url, token, callback)
    return self:httpRequestAsync("GET", url, nil, token, callback, "pull")
end

function M:httpPostJsonAsync(url, payload, token, callback)
    payload = payload or {}
    return self:httpRequestAsync("POST", url, json.encode(payload), token, callback, payload.mode)
end

local function cache_path_for(book_path)
    if not book_path then return nil end
    local ok, DocSettings = pcall(require, "docsettings")
    if ok and DocSettings and DocSettings.getSidecarDir then
        return DocSettings:getSidecarDir(book_path) .. "/xray_cache.lua"
    end
    return book_path .. ".sdr/xray_cache.lua"
end

local function file_mtime(path)
    if not path then return 0 end
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok or type(lfs) ~= "table" then
        ok, lfs = pcall(require, "lfs")
    end
    if ok and type(lfs) == "table" and lfs.attributes then
        local attr = lfs.attributes(path)
        return tonumber(attr and attr.modification) or 0
    end
    local f = io.open(path, "r")
    if not f then return 0 end
    f:close()
    return 1
end

-- Shared storage on the tablet can leave a rewritten file with an old mtime.
-- The timestamps written inside the Lua files are the reliable clock.
-- Never scan a whole cache file on a page turn: large caches freeze the reader.
local function file_stamp(path, key)
    if not path or not key then return 0 end
    local stamp_file = io.open(path .. ".stamp", "r")
    if stamp_file then
        local raw = stamp_file:read("*l")
        stamp_file:close()
        local stamped = tonumber(raw)
        if stamped and stamped > 0 then return stamped end
    end
    local f = io.open(path, "r")
    if not f then return 0 end
    local stamp = 0
    for _ = 1, 40 do
        local line = f:read("*l")
        if not line then break end
        local value = line:match("^%s*" .. key .. "%s*=%s*(%d+)")
        if value then
            stamp = tonumber(value) or 0
            break
        end
    end
    f:close()
    return stamp
end

function M.cacheIsNewerThanGraph(graph_updated_at, cache_cached_at)
    graph_updated_at = tonumber(graph_updated_at) or 0
    cache_cached_at = tonumber(cache_cached_at) or 0
    if graph_updated_at <= 0 then return true end
    if cache_cached_at <= 0 then return false end
    return cache_cached_at > graph_updated_at
end

function M.companionSyncPlan(prev, now)
    prev = prev or {}
    now = now or {}
    if now.force or not now.has_snapshot then
        return "snapshot"
    end
    if tonumber(prev.book_index) ~= tonumber(now.book_index)
        or tonumber(prev.chapter_index) ~= tonumber(now.chapter_index) then
        return "snapshot"
    end
    if tostring(prev.data_sig or "") ~= tostring(now.data_sig or "")
        or tostring(prev.vis_sig or "") ~= tostring(now.vis_sig or "") then
        return "snapshot"
    end
    if tonumber(prev.page) ~= tonumber(now.page) then
        return "position"
    end
    return "skip"
end

function M.companionVisibilitySignature(snap)
    snap = snap or {}
    local ids = {}
    for id, _ in pairs(snap.people or {}) do
        table.insert(ids, tostring(id))
    end
    table.sort(ids)
    local fam, asso, narr = 0, 0, 0
    for _ in pairs(snap.families or {}) do fam = fam + 1 end
    for _ in ipairs(snap.associations or {}) do asso = asso + 1 end
    for _ in pairs(snap.chapter_narratives or {}) do narr = narr + 1 end
    return table.concat(ids, ",") .. "|" .. fam .. "|" .. asso .. "|" .. narr .. "|" .. ChapterEvents.count(snap.chapter_narratives)
end

local function companionBookCaches(self)
    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    if #books == 0 then
        local file = self.ui and self.ui.document and self.ui.document.file
        if file then table.insert(books, { path = file }) end
    end
    return books
end

local function companionSignatureFromStamps(self, use_content)
    local parts = {}
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or SeriesGraph:new()
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local graph_path = store.getGraphPath and store:getGraphPath(ctx.slug)
    local graph_stamp = file_stamp(graph_path, "updated_at")
    if graph_stamp <= 0 then graph_stamp = file_mtime(graph_path) end
    table.insert(parts, "g:" .. tostring(graph_stamp))
    for _, book in ipairs(companionBookCaches(self)) do
        local cache_path = cache_path_for(book.path)
        local cache_stamp = 0
        if use_content then
            local content_file = cache_path and io.open(cache_path .. ".content", "r")
            if content_file then
                cache_stamp = tonumber(content_file:read("*l")) or 0
                content_file:close()
            end
        end
        if cache_stamp <= 0 then
            cache_stamp = file_stamp(cache_path, "cached_at")
        end
        if cache_stamp <= 0 then cache_stamp = file_mtime(cache_path) end
        table.insert(parts, tostring(book.index or 0) .. ":" .. tostring(cache_stamp))
    end
    local chars = (self.book_data and self.book_data.characters) or self.characters or {}
    table.insert(parts, "c:" .. tostring(#chars))
    return table.concat(parts, ";")
end

function M:companionDataSignature()
    return companionSignatureFromStamps(self, true)
end

-- Cache stamps only. The graph stamp changes when the graph is saved, so it
-- cannot tell whether another rebuild would see new book data.
function M:companionCacheSignature()
    local parts = {}
    for _, book in ipairs(companionBookCaches(self)) do
        local cache_path = cache_path_for(book.path)
        local cache_stamp = 0
        local content_file = cache_path and io.open(cache_path .. ".content", "r")
        if content_file then
            cache_stamp = tonumber(content_file:read("*l")) or 0
            content_file:close()
        end
        if cache_stamp <= 0 then
            cache_stamp = file_stamp(cache_path, "cached_at")
        end
        if cache_stamp <= 0 then cache_stamp = file_mtime(cache_path) end
        table.insert(parts, tostring(book.index or 0) .. ":" .. tostring(cache_stamp))
    end
    return table.concat(parts, ";")
end

-- A rebuild copies friezes that the caches already contain. If the same caches
-- still look incomplete afterwards, rebuilding again only freezes the reader.
function M:companionGraphNeedsRebuild(stale, missing, graph, force)
    if force or stale or not graph or not next(graph.people or {}) then
        return true
    end
    if not missing then
        return false
    end
    local sig = self.companionCacheSignature and self:companionCacheSignature() or ""
    if sig ~= "" and self._graph_frieze_rebuild_sig == sig then
        return false
    end
    return true
end

-- Older publishes stored cached_at. A content stamp can replace that clock
-- without the sheets themselves having changed.
function M:companionLegacyDataSignature()
    return companionSignatureFromStamps(self, false)
end

function M.companionSavedSignatureMatches(saved_sig, data_sig, legacy_sig)
    saved_sig = tostring(saved_sig or "")
    return saved_sig ~= "" and (saved_sig == tostring(data_sig or "") or saved_sig == tostring(legacy_sig or ""))
end

function M:companionGraphIsStale()
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or SeriesGraph:new()
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local graph_path = store.getGraphPath and store:getGraphPath(ctx.slug)
    local graph_mtime = file_mtime(graph_path)
    if graph_mtime == 0 and file_stamp(graph_path, "updated_at") == 0 then return true end
    local graph = self._series_graph
    if (not graph or graph.series_slug ~= ctx.slug) and store.load then
        graph = store:load(ctx.slug)
    end
    if graph and tonumber(graph.graph_version) ~= tonumber(SeriesGraph.VERSION) then
        return true
    end
    local graph_stamp = tonumber(graph and graph.updated_at) or file_stamp(graph_path, "updated_at")
    if graph_stamp <= 0 then graph_stamp = graph_mtime end
    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    for _, book in ipairs(books) do
        local cache_path = cache_path_for(book.path)
        local cache_stamp = file_stamp(cache_path, "cached_at")
        if cache_stamp <= 0 then cache_stamp = file_mtime(cache_path) end
        if M.cacheIsNewerThanGraph(graph_stamp, cache_stamp) then
            return true
        end
    end
    return false
end

function M:companionGraphMissingFriezes(graph, ctx)
    graph = graph or self._series_graph
    if not graph then return true end
    ctx = ctx or (self.getSeriesGraphContext and self:getSeriesGraphContext()) or {}
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or SeriesGraph:new()
    if not store.missingTimelineFriezes then return false end
    if not self.cache_manager then
        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    end
    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    for _, book in ipairs(books) do
        local cache = book.path and self.cache_manager:loadCache(book.path) or nil
        if type(cache) == "table" and store:missingTimelineFriezes(graph, cache, book.index, ctx) then
            return true
        end
        if type(cache) == "table" and store.cacheFriezeOutrunsGraph
            and store:cacheFriezeOutrunsGraph(graph, cache, book.index, ctx) then
            return true
        end
    end
    return false
end

-- Same check as companionGraphMissingFriezes, one series book per UI tick.
function M:companionGraphMissingFriezesLater(graph, ctx, callback)
    if type(callback) ~= "function" then return end
    graph = graph or self._series_graph
    if not graph then
        callback(true)
        return
    end
    ctx = ctx or (self.getSeriesGraphContext and self:getSeriesGraphContext()) or {}
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or SeriesGraph:new()
    if not store.missingTimelineFriezes then
        callback(false)
        return
    end
    if not self.cache_manager then
        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    end
    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    local index = 1
    local function step()
        if self.destroyed then return end
        if index > #books then
            callback(false)
            return
        end
        local book = books[index]
        index = index + 1
        local cache = book and book.path and self.cache_manager:loadCache(book.path) or nil
        if type(cache) == "table" and store:missingTimelineFriezes(graph, cache, book.index, ctx) then
            callback(true)
            return
        end
        if type(cache) == "table" and store.cacheFriezeOutrunsGraph
            and store:cacheFriezeOutrunsGraph(graph, cache, book.index, ctx) then
            callback(true)
            return
        end
        UIManager:scheduleIn(0, step)
    end
    UIManager:scheduleIn(0, step)
end

function M:ensureCompanionGraph()
    -- Loading the saved graph is cheap. Rebuilding it from every series cache
    -- belongs on the deferred snapshot path, not on a page turn.
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or SeriesGraph:new()
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local graph = self._series_graph
    if not graph or graph.series_slug ~= ctx.slug then
        graph = store:load(ctx.slug) or store:emptyGraph(ctx.slug, ctx.series_name)
    end
    self._series_graph = graph
    self._series_graph_ctx = ctx
    if self.migrateGraphChapterNumbering then
        pcall(function() self:migrateGraphChapterNumbering(graph, ctx.book_index) end)
    end
    return graph, ctx, store
end

-- Long work in short steps: `work(pause)` calls pause() where the screen may be drawn and a page
-- turned. `on_stop(reason)` when it could not finish: closed book, or an error.
local STEP_GAP = 0.02
function M:runInSteps(work, on_stop)
    local document = self.ui and self.ui.document
    local thread = coroutine.create(function() work(coroutine.yield) end)
    local function step()
        if self.destroyed or (document and (not self.ui or self.ui.document ~= document)) then
            if on_stop then on_stop("destroyed") end
            return
        end
        local ok, err = coroutine.resume(thread)
        if not ok then
            if on_stop then on_stop(err) end
        elseif coroutine.status(thread) ~= "dead" then
            UIManager:scheduleIn(STEP_GAP, step)
        end
    end
    UIManager:scheduleIn(0, step)
end

-- Which edits of the website the graph contains now
function M:companionEditMarks(ctx)
    return {
        applied = self.appliedCompanionEdits and self:appliedCompanionEdits(ctx.slug) or nil,
        failed = self.failedCompanionEdits and self:failedCompanionEdits(ctx.slug) or nil,
    }
end

-- `made`: what the caller has already, and how to pause: { snap, edits, pause }
function M:buildCompanionSnapshotPayload(graph, ctx, store, made)
    made = made or {}
    local pause = made.pause or function() end
    store = store or SeriesGraph:new()
    local lang = self.loc and self.loc.getLanguage and self.loc:getLanguage() or "en"
    ctx = ctx or {}
    ctx.language = lang
    local snap, edits = made.snap, made.edits
    if not snap then
        if self.firstPagesInChapter then ctx.first_named = self:firstPagesInChapter(ctx) end
        if self.unreachedPlaces then ctx.unreached_places = self:unreachedPlaces(ctx) end
        if store.relocalizeRelationLabels then
            local rewritten = store:relocalizeRelationLabels(graph, lang)
            if rewritten and rewritten > 0 and ctx.slug then
                store:save(ctx.slug, graph)
            end
        end
        snap = store:snapshotAt(graph, ctx)
    end
    edits = edits or self:companionEditMarks(ctx)
    local mention = (lang == "fr") and "Première mention" or "First mention"
    local ged = Gedcom.write(snap, {
        source = ctx.series_name or ctx.slug,
        first_mention_type = mention,
        note = string.format("X-Ray snapshot at book %s, chapter %s.",
            tostring(ctx.book_index or 1), tostring(ctx.chapter_index or 1)),
    })
    pause()
    if self.collectCompanionPlaces then
        ctx.places = self:collectCompanionPlaces(ctx)
    end
    pause()
    local sidecar = RichFields.buildSidecar(snap, ctx)
    pause()
    local named = false
    if self.addNamedPeople then
        local ok, done = pcall(function() return self:addNamedPeople(sidecar, snap.people, ctx) end)
        if not ok then logger.warn("XRay companion: people named in the chapters:", tostring(done)) end
        named = not ok or done -- a failure must not send the same snapshot again and again
    end
    local payload = self:buildCompanionManifest(ctx)
    payload.has_named = named
    payload.mode = "snapshot"
    payload.ged = ged
    payload.sidecar = sidecar
    payload.vis_sig = M.companionVisibilitySignature(snap)
    -- Read together with the graph: this snapshot contains the edits up to here.
    payload.applied_edits = edits.applied
    payload.failed_edits = edits.failed
    return payload, snap
end

-- The companion file list reads the tablet export. Keep that export aligned
-- with the live snapshot, otherwise tome 4 chapters never reach the site.
function M:writeCompanionExport(ged, sidecar, ctx)
    ctx = ctx or {}
    local slug = ctx.slug
    if not slug or slug == "" then return false end
    local store = self.getSeriesGraphStore and self:getSeriesGraphStore() or SeriesGraph:new()
    local ged_path = store.getExportPath and store:getExportPath(slug)
    if not ged_path or type(ged) ~= "string" or ged == "" then return false end
    if store.ensureDirectory then store:ensureDirectory(ged_path) end
    local f = io.open(ged_path, "w")
    if not f then return false end
    f:write(ged)
    f:close()
    local sidecar_path = RichFields.sidecarPathForGedcom(ged_path)
    if sidecar_path and type(sidecar) == "table" then
        RichFields.writeSidecar(sidecar_path, sidecar)
    end
    return true
end

function M:companionPublishPath()
    local dir = companionSettingsDir()
    if not dir then return nil end
    return dir .. "/companion_publish.json"
end

function M:rememberCompanionPublish(ctx, data_sig, vis_sig)
    local path = self:companionPublishPath()
    if not path then return end
    ctx = ctx or {}
    local payload = json.encode({
        slug = ctx.slug,
        book_index = ctx.book_index,
        chapter_index = ctx.chapter_index,
        page = ctx.page,
        data_sig = data_sig,
        vis_sig = vis_sig,
        met = ctx.met,
        named = ctx.named,
    })
    local fh = io.open(path, "w")
    if not fh then return end
    fh:write(payload)
    fh:close()
end

-- A new KOReader process has no in-memory snapshot flag. If the last publish
-- still matches the saved caches, the companion already has this graph.
function M:restoreCompanionPublish()
    if self._companion_has_snapshot then return true end
    local path = self:companionPublishPath()
    if not path then return false end
    local raw = readFile(path)
    if not raw or raw == "" then return false end
    local ok, saved = pcall(json.decode, raw)
    if not ok or type(saved) ~= "table" or not saved.data_sig then return false end
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    if tostring(saved.slug or "") ~= tostring(ctx.slug or "") then return false end
    if tonumber(saved.book_index) ~= tonumber(ctx.book_index) then return false end
    if tonumber(saved.chapter_index) ~= tonumber(ctx.chapter_index) then return false end
    local data_sig = self:companionDataSignature()
    local legacy_sig = self.companionLegacyDataSignature and self:companionLegacyDataSignature() or data_sig
    if not M.companionSavedSignatureMatches(saved.data_sig, data_sig, legacy_sig) then
        return false
    end
    self._companion_has_snapshot = true
    self._companion_snapshot_at = { book_index = saved.book_index, chapter_index = saved.chapter_index, met = tonumber(saved.met), named = saved.named }
    self._companion_last = {
        book_index = saved.book_index,
        chapter_index = saved.chapter_index,
        page = saved.page,
        data_sig = data_sig,
        vis_sig = saved.vis_sig,
    }
    if tostring(saved.data_sig) ~= tostring(data_sig) and self.rememberCompanionPublish then
        self:rememberCompanionPublish({
            slug = saved.slug,
            book_index = saved.book_index,
            chapter_index = saved.chapter_index,
            page = saved.page,
            met = saved.met,
            named = saved.named,
        }, data_sig, saved.vis_sig)
    end
    return true
end

function M:companionNeedsSnapshot(ctx)
    ctx = ctx or {}
    if not self._companion_has_snapshot and self.restoreCompanionPublish and not self._companion_restore_tried then
        -- Asked too early, before the entries of the book are read, the comparison fails and everything
        -- was sent again at each opening. It is tried once, but only when there is something to compare.
        local entries = (self.book_data and self.book_data.characters) or self.characters
        self._companion_restore_tried = type(entries) == "table" and #entries > 0
        self:restoreCompanionPublish()
    end
    local prev = self._companion_last
    if not self._companion_has_snapshot or not prev then
        return true
    end
    -- A snapshot holds what is visible at one chapter. In another chapter, forward or
    -- back, the website needs another one, even when the graph itself did not change.
    -- _companion_last follows every page; only this says what the server really has.
    local sent = self._companion_snapshot_at or prev
    if tonumber(sent.book_index) ~= tonumber(ctx.book_index)
        or tonumber(sent.chapter_index) ~= tonumber(ctx.chapter_index) then
        return true
    end
    -- Sent before the names in the text were known, right after the book was opened
    if self:companionLacksNamed(sent) then return true end
    -- People also appear in the middle of a chapter
    return sent.met ~= nil and self:companionPeopleMet(ctx) > sent.met
end

-- Whether the website has no list of the people named in the chapters, while it can now be made
function M:companionLacksNamed(sent)
    return sent ~= nil and sent.named ~= M.NAMED_LISTS and self.addNamedPeople ~= nil
        and type(self.entity_xp_matches) == "table" and #self.entity_xp_matches > 0
end

-- How many people of the current chapter the reader has already met, and events and places reached
function M:companionPeopleMet(ctx)
    if ctx and self.firstPagesInChapter then ctx.first_named = self:firstPagesInChapter(ctx) end
    if ctx and self.unreachedPlaces then ctx.unreached_places = self:unreachedPlaces(ctx) end
    local chapter, met = tonumber(ctx and ctx.chapter_index), 0
    if not chapter or not self.isPositionGateUnlocked then return 0 end
    for _, character in ipairs(self.characters or {}) do
        local gate = character.visible_from
        if type(gate) == "table" and tonumber(gate.chapter_index) == chapter
            and self:isPositionGateUnlocked(gate, chapter, ctx.page) then
            met = met + 1
        end
    end
    local graph = self._series_graph
    if type(graph) == "table" and graph.people and self.getSeriesGraphStore then
        local store = self:getSeriesGraphStore()
        if store and store.eventsReached then met = met + store:eventsReached(graph, ctx) end
    end
    if self.placesReached then met = met + self:placesReached(ctx) end
    return met
end

-- KOReader writes an empty table as {} unless it is marked as a list
function M.emptyList() return setmetatable({}, { __is_luajson_array = true, __jsontype = "array" }) end

-- For the website: who is named on the page being read. See peopleOnPage.
function M:addPagePeople(payload, ctx)
    if not self.peopleOnPage or not self.getSeriesGraphStore then return end
    local ok, err = pcall(function()
        local graph, store = self._series_graph, self:getSeriesGraphStore()
        if type(graph) ~= "table" or type(graph.people) ~= "table" then return end
        local met = {}
        for id, person in pairs(graph.people) do
            if store:isPersonVisible(person, ctx) then met[id] = person end
        end
        local named = self:peopleOnPage(met, ctx)
        -- An empty table alone would be written as {} instead of []
        if named then payload.page_people = #named > 0 and named or M.emptyList() end
    end)
    self._page_people_missing = payload.page_people == nil
    if not ok and self.log then self:log("XRayPlugin: people of the page not sent: " .. tostring(err)) end
end

-- The names of the text are known now. What was sent without them is sent again, or the website
-- would lack the people of this page until the reader turns it.
function M:companionNamesFound()
    if self.destroyed or not self:companionConfigured() then return end
    if not self._page_people_missing and not self:companionLacksNamed(self._companion_snapshot_at) then return end
    self._page_people_due = self._page_people_missing or nil
    self:scheduleCompanionSync()
end

function M:syncCompanionPosition(ctx, callback)
    local cfg = self:companionSettings()
    ctx = ctx or (self.getSeriesGraphContext and self:getSeriesGraphContext()) or {}
    local prev = self._companion_last or {}
    if tonumber(prev.page) == tonumber(ctx.page)
        and tonumber(prev.book_index) == tonumber(ctx.book_index)
        and tonumber(prev.chapter_index) == tonumber(ctx.chapter_index)
        and not self._companion_snapshot_pending_flag and not self._page_people_due then
        if callback then callback(true, "unchanged") end
        return true, "unchanged"
    end
    local payload = self:buildCompanionManifest(ctx)
    payload.mode = "position"
    payload.data_sig = prev.data_sig
    payload.vis_sig = prev.vis_sig
    self:addPagePeople(payload, ctx)
    self._page_people_due = nil
    payload.snapshot_pending = self:companionNeedsSnapshot(ctx)
        or self._companion_snapshot_running
        or false
    local url = cfg.url:gsub("/+$", "") .. "/api/live/sync"
    self:httpPostJsonAsync(url, payload, cfg.token, function(code, response)
        if self.destroyed then
            if callback then callback(false, "destroyed") end
            return
        end
        if code == 409 then
            self:scheduleCompanionSnapshot()
            if callback then callback(false, "need_snapshot") end
            return
        end
        if response == M.SUPERSEDED then -- a newer position is already on its way
            if callback then callback(false, response) end
            return
        end
        if code ~= 200 then
            logger.warn("XRay companion sync failed:", tostring(code), tostring(response))
            if callback then callback(false, tostring(code or response or "sync failed")) end
            return
        end
        self._companion_last_sync = os.time()
        self._companion_last = {
            book_index = ctx.book_index,
            chapter_index = ctx.chapter_index,
            page = ctx.page,
            data_sig = prev.data_sig,
            vis_sig = prev.vis_sig,
        }
        if self.noticeCompanionEdits then self:noticeCompanionEdits(response) end
        if callback then callback(true, "position") end
        if self.companionRowsOnContact and not payload.snapshot_pending then self:companionRowsOnContact(response) end
    end)
    return true, "queued"
end

function M:syncCompanionNow(opts)
    opts = opts or {}
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    self:log(string.format("[XRayTRACE] syncCompanionNow book=%s chapter=%s force=%s snapshot=%s inline=%s",
        tostring(ctx.book_index), tostring(ctx.chapter_index), tostring(opts.force and true or false), tostring(opts.snapshot and true or false), tostring(opts.inline and true or false)))
    local function finish_sync(ok, reason)
        if opts.on_done then opts.on_done(ok, reason) end
        return ok, reason
    end
    if not self:companionConfigured() then
        return finish_sync(false, "not_configured")
    end
    local cfg = self:companionSettings()
    if not cfg.live and not opts.force then
        return finish_sync(false, "live_disabled")
    end

    if not opts.force and not opts.snapshot and not self:companionNeedsSnapshot(ctx) then
        local data_sig = self:companionDataSignature()
        local prev = self._companion_last or {}
        if tostring(prev.data_sig or "") ~= tostring(data_sig or "") then
            self:scheduleCompanionSnapshot()
        end
        return self:syncCompanionPosition(ctx, opts.on_done)
    end

    if not opts.inline and (opts.force or opts.snapshot or self:companionNeedsSnapshot(ctx)) then
        self:scheduleCompanionSnapshot()
        if self._companion_has_snapshot then
            self:syncCompanionPosition(ctx)
        end
        return true, "deferred"
    end

    -- Snapshot planning and GED assembly stay off the page-turn tick, and are done in short steps:
    -- the reader can turn pages between two of them.
    self:runInSteps(function(pause)
        if self.destroyed then
            finish_sync(false, "destroyed")
            return
        end
        local graph, _, store = self:ensureCompanionGraph()
        ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or ctx
        ctx.language = self.loc and self.loc.getLanguage and self.loc:getLanguage() or ctx.language or "en"
        if store.relocalizeRelationLabels then
            local rewritten = store:relocalizeRelationLabels(graph, ctx.language)
            if rewritten and rewritten > 0 and ctx.slug then
                store:save(ctx.slug, graph)
            end
        end
        local data_sig = self:companionDataSignature()
        pause()
        local met = self:companionPeopleMet(ctx) -- also finds the first pages, which the snapshot uses
        pause()
        local snap = store:snapshotAt(graph, ctx)
        -- Read together with the graph: what follows works on this copy
        local edits = self:companionEditMarks(ctx)
        local vis_sig = M.companionVisibilitySignature(snap)
        local now = {
            force = (opts.force or self:companionLacksNamed(self._companion_snapshot_at)) and true or false,
            has_snapshot = self._companion_has_snapshot and true or false,
            book_index = ctx.book_index,
            chapter_index = ctx.chapter_index,
            page = ctx.page,
            data_sig = data_sig,
            vis_sig = vis_sig,
        }
        local prev, sent = {}, self._companion_snapshot_at
        for k, v in pairs(self._companion_last or {}) do prev[k] = v end
        if sent then prev.book_index, prev.chapter_index = sent.book_index, sent.chapter_index end
        local plan = M.companionSyncPlan(prev, now)
        -- Whatever the plan, these people have been considered: do not ask again at each page
        if sent and plan ~= "snapshot" then sent.met = met end
        if plan == "skip" then
            finish_sync(true, "unchanged")
            return
        end
        if plan == "position" and not opts.force then
            self:syncCompanionPosition(ctx, opts.on_done)
            return
        end
        pause()
        local payload = self:buildCompanionSnapshotPayload(graph, ctx, store, { snap = snap, pause = pause, edits = edits })
        payload.mode = "snapshot"
        payload.data_sig = data_sig
        payload.snapshot_pending = false

        pause()
        -- The reader may have gone on meanwhile. In another chapter this snapshot is of no use, and
        -- would take the website back; in the same one only the place is told again.
        local here = self.getSeriesGraphContext and self:getSeriesGraphContext() or ctx
        if tonumber(here.book_index) ~= tonumber(ctx.book_index) or tonumber(here.chapter_index) ~= tonumber(ctx.chapter_index) then
            self._companion_snapshot_pending = true -- once more, for where the reader is
            finish_sync(false, "moved")
            return
        end
        for _, field in ipairs({ "page", "ch_start_page", "ch_end_page", "chapter_pct" }) do
            ctx[field], payload[field] = here[field], here[field]
        end
        self:addPagePeople(payload, ctx)
        local url = cfg.url:gsub("/+$", "") .. "/api/live/sync"
        local people = 0
        for _ in pairs(snap.people or {}) do people = people + 1 end
        self:noteSyncStep("send", { people = people, chapter = ctx.chapter_index, book = ctx.book_index })
        self:httpPostJsonAsync(url, payload, cfg.token, function(code, response)
            if self.destroyed then
                finish_sync(false, "destroyed")
                return
            end
            if code ~= 200 then
                logger.warn("XRay companion sync failed:", tostring(code), tostring(response))
                self._companion_snapshot_retry_at = os.time() + 45
                finish_sync(false, tostring(code or response or "sync failed"))
                return
            end
            self._companion_snapshot_retry_at = nil
            if payload.ged and payload.sidecar then
                pcall(function() self:writeCompanionExport(payload.ged, payload.sidecar, ctx) end)
            end
            self._companion_last_sync = os.time()
            self._companion_last_chapter = ctx.chapter_index
            self._companion_has_snapshot = true
            self._companion_snapshot_pending_flag = false
            self._companion_last = {
                book_index = ctx.book_index,
                chapter_index = ctx.chapter_index,
                page = ctx.page,
                data_sig = data_sig,
                vis_sig = payload.vis_sig or vis_sig,
            }
            ctx.met = met
            ctx.named = payload.has_named and M.NAMED_LISTS or nil
            self._companion_snapshot_at = { book_index = ctx.book_index, chapter_index = ctx.chapter_index, met = met, named = ctx.named }
            self:rememberCompanionPublish(ctx, data_sig, payload.vis_sig or vis_sig)
            if payload.failed_edits and self.forgetFailedCompanionEdits then
                self:forgetFailedCompanionEdits(ctx.slug, payload.applied_edits)
            end
            if self.noticeCompanionEdits then self:noticeCompanionEdits(response) end
            finish_sync(true, "snapshot")
            if self.sendCompanionRows then self:sendCompanionRows() end
        end)
    end, function(reason)
        self:log("XRayPlugin: update of the companion stopped: " .. tostring(reason))
        finish_sync(false, tostring(reason))
    end)
    return true, "queued"
end

function M:companionCachePaths()
    local paths, seen = {}, {}
    local function add(path)
        if type(path) == "string" and path ~= "" and not seen[path] then
            seen[path] = true
            table.insert(paths, path)
        end
    end
    if self.seriesBookCaches then
        for _, book in ipairs(self:seriesBookCaches() or {}) do
            add(book and book.path)
        end
    end
    add(self.ui and self.ui.document and self.ui.document.file)
    return paths
end

function M:companionCacheSavePending()
    local cm = self.cache_manager
    if not cm or not cm.isCacheSavePending then return false end
    for _, path in ipairs(self:companionCachePaths()) do
        if cm:isCacheSavePending(path) then return true end
    end
    return false
end

function M:afterCompanionCachesSaved(callback)
    if type(callback) ~= "function" then return end
    local cm = self.cache_manager
    if not cm or not cm.whenCacheSaved then
        callback(true)
        return
    end
    local paths = self:companionCachePaths()
    local index = 1
    local function next_path()
        if self.destroyed then return end
        if index > #paths then
            callback(true)
            return
        end
        local path = paths[index]
        index = index + 1
        if cm:isCacheSavePending(path) then
            cm:whenCacheSaved(path, function()
                next_path()
            end)
        else
            next_path()
        end
    end
    next_path()
end

function M:scheduleCompanionSnapshot(on_done, opts)
    opts = opts or {}
    if on_done then
        self._companion_snapshot_waiters = self._companion_snapshot_waiters or {}
        table.insert(self._companion_snapshot_waiters, on_done)
    end
    if opts.force then
        self._companion_snapshot_force = true
    end
    if self.destroyed or not self:companionConfigured() then
        local waiters = self._companion_snapshot_waiters
        self._companion_snapshot_waiters = nil
        for _, waiter in ipairs(waiters or {}) do
            pcall(waiter, false, "not_configured")
        end
        return
    end
    if self._companion_snapshot_running then
        self._companion_snapshot_pending = true
        return
    end
    local force = (opts.force or self._companion_snapshot_force) and true or false
    if not force and self._companion_snapshot_retry_at and os.time() < self._companion_snapshot_retry_at then
        local waiters = self._companion_snapshot_waiters
        self._companion_snapshot_waiters = nil
        for _, waiter in ipairs(waiters or {}) do
            pcall(waiter, false, "retry_later")
        end
        return
    end
    self._companion_snapshot_running = true
    self._companion_snapshot_pending = false
    local gen = (self._companion_snapshot_gen or 0) + 1
    self._companion_snapshot_gen = gen
    self._companion_snapshot_force = nil

    local function finish(ok, reason)
        if self._companion_snapshot_gen ~= gen then return end
        self._companion_snapshot_running = false
        if self._companion_snapshot_pending and not self.destroyed then
            self._companion_snapshot_pending = false
            self:scheduleCompanionSnapshot(nil, { force = force or self._companion_snapshot_force })
            return
        end
        local waiters = self._companion_snapshot_waiters
        self._companion_snapshot_waiters = nil
        for _, waiter in ipairs(waiters or {}) do
            pcall(waiter, ok and true or false, reason)
        end
    end

    local function send_snapshot()
        if self.destroyed or self._companion_snapshot_gen ~= gen then return end
        self:noteSyncStep("prepare")
        UIManager:scheduleIn(0.05, function()
            if self.destroyed or self._companion_snapshot_gen ~= gen then return end
            local ran, sync_err = pcall(function()
                self:syncCompanionNow({
                    snapshot = true,
                    inline = true,
                    force = force,
                    on_done = function(sync_ok, sync_reason)
                        finish(sync_ok and true or false, sync_reason)
                    end,
                })
            end)
            if not ran then
                finish(false, sync_err)
            end
        end)
    end

    local function start()
        if self.destroyed or self._companion_snapshot_gen ~= gen then return end
        -- A website that lives on the rows alone: no package, and no earlier volume read for it
        if self.companionTakesRowsOnly and self:companionTakesRowsOnly() then
            self:noteSyncStep("prepare")
            self:afterCompanionCachesSaved(function()
                if self.destroyed or self._companion_snapshot_gen ~= gen then return end
                self:sendRowsForPackage(finish)
            end)
            return
        end
        -- The graph rebuild reads cache files. A scan can finish while the
        -- cooperative cache write is still replacing those files.
        self:noteSyncStep("graph")
        self:afterCompanionCachesSaved(function()
            if self.destroyed or self._companion_snapshot_gen ~= gen then return end
            local graph = self:ensureCompanionGraph()
            local stale = self.companionGraphIsStale and self:companionGraphIsStale()
            local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
            local function decide(missing)
                if self.destroyed or self._companion_snapshot_gen ~= gen then return end
                local needs_rebuild = self.companionGraphNeedsRebuild
                    and self:companionGraphNeedsRebuild(stale, missing, graph, force)
                    or (stale or missing or force or not graph or not next(graph.people or {}))
                if needs_rebuild and self.scheduleRebuildSeriesGraphFromCaches then
                    local cache_sig = self.companionCacheSignature and self:companionCacheSignature() or nil
                    self:scheduleRebuildSeriesGraphFromCaches(function()
                        if cache_sig then self._graph_frieze_rebuild_sig = cache_sig end
                        send_snapshot()
                    end)
                    return
                end
                send_snapshot()
            end
            -- A cache can be newer in content while its saved stamp is older than
            -- the graph. Compare the visible friezes before publishing.
            if self.companionGraphMissingFriezesLater then
                self:companionGraphMissingFriezesLater(graph, ctx, decide)
            else
                decide(self.companionGraphMissingFriezes and self:companionGraphMissingFriezes(graph, ctx))
            end
        end)
    end

    UIManager:scheduleIn(0.1, start)
end

function M:publishCompanionAfterScan(on_done)
    self:afterCompanionCachesSaved(function()
        if self.destroyed then return end
        if not self:companionConfigured() then
            if on_done then on_done(false, "not_configured") end
            return
        end
        local cfg = self:companionSettings()
        if not cfg.live then
            if on_done then on_done(false, "live_disabled") end
            return
        end
        self:scheduleCompanionSnapshot(function(ok, reason)
            if on_done then on_done(ok, reason) end
        end, { force = true })
    end)
end

local SAVE_PATIENCE = 6 -- seconds

function M:scheduleCompanionSync()
    if self.destroyed or not self:companionConfigured() then return end
    local cfg = self:companionSettings()
    if not cfg.live then return end
    self._companion_sync_gen = (self._companion_sync_gen or 0) + 1
    local gen = self._companion_sync_gen
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local chapter_changed = self:companionNeedsSnapshot(ctx)
    if chapter_changed then
        self._companion_snapshot_pending_flag = true
    end
    -- Chapter changes tell the companion immediately that new people are loading.
    -- Ordinary page turns stay debounced so rapid turns do not pile up posts.
    local delay = chapter_changed and 0.2 or 2.5
    -- The first snapshot after opening can rebuild the series graph. Give the
    -- book time to paint, and leave the first chapter change free of that work.
    if chapter_changed and not self._companion_has_snapshot then
        delay = 8
    end
    self:log(string.format("[XRayTRACE] scheduleCompanionSync book=%s chapter=%s chapter_changed=%s delay=%s has_snapshot=%s",
        tostring(ctx.book_index), tostring(ctx.chapter_index), tostring(chapter_changed), tostring(delay), tostring(self._companion_has_snapshot and true or false)))
    UIManager:scheduleIn(delay, function()
        if self.destroyed or gen ~= self._companion_sync_gen then return end
        local sent = false
        local function send()
            if sent or self.destroyed or gen ~= self._companion_sync_gen then return end
            sent = true
            pcall(function() self:syncCompanionNow() end)
        end
        self:afterCompanionCachesSaved(send)
        -- A book that is being saved again and again must not silence the website
        if not sent then UIManager:scheduleIn(SAVE_PATIENCE, send) end
    end)
end

-- Address of the companion server, then its token.
function M:showCompanionSettings()
    local dialog
    dialog = InputDialog:new{
        title = t(self, "companion_server_address", "Address of the X-Ray Companion server"),
        input = self:companionSettings().url,
        input_hint = "http://192.168.1.10:3010",
        buttons = {{
            {
                text = t(self, "cancel", "Cancel"),
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = t(self, "companion_next_token", "Next: token"),
                is_enter_default = true,
                callback = function()
                    local url = trim(dialog:getInputText() or "")
                    UIManager:close(dialog)
                    self:showCompanionTokenDialog(url)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function M:showCompanionTokenDialog(url)
    local cfg = self:companionSettings()
    local dialog
    dialog = InputDialog:new{
        title = t(self, "companion_token", "Companion token"),
        input = cfg.token,
        input_hint = t(self, "companion_token_hint", "Token printed by the local server"),
        buttons = {{
            {
                text = t(self, "cancel", "Cancel"),
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = t(self, "save", "Save"),
                is_enter_default = true,
                callback = function()
                    local token = trim(dialog:getInputText() or "")
                    UIManager:close(dialog)
                    if self.ai_helper and self.ai_helper.saveSettings then
                        self.ai_helper:saveSettings({
                            companion_url = url,
                            companion_token = token,
                            companion_live = true,
                        })
                    end
                    UIManager:show(InfoMessage:new{
                        text = t(self, "companion_saved", "Companion server saved. Live updates are on."),
                        timeout = 3,
                    })
                    self:scheduleCompanionSync()
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return M
