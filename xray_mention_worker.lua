-- xray_mention_worker.lua
-- Runs the mention scan and the on-page highlight search in a forked child process, the way
-- the entity underline scan does, so the reader never waits on the main thread.
-- Falls back to the sliced in-process scan when a child can't be used.

local UIManager = require("ui/uimanager")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local XRayLogger = require(plugin_path .. "xray_logger")
local xray_utils = require(plugin_path .. "xray_utils")
local conductor = require(plugin_path .. "xray_conductor")

local M = {}

M.POLL_INTERVAL = 0.1
M.SCAN_TIMEOUT = 300       -- seconds, as the entity scan
M.HIGHLIGHT_TIMEOUT = 20

local scan_counter = 0

local function log(msg)
    XRayLogger:log("MentionWorker: " .. tostring(msg))
end

local function _getFFIUtil()
    if _G.XRAY_DISABLE_MENTION_SUBPROCESS then return nil end
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or type(ffiutil) ~= "table" then return nil end
    if type(ffiutil.runInSubProcess) ~= "function"
        or type(ffiutil.isSubProcessDone) ~= "function"
        or type(ffiutil.terminateSubProcess) ~= "function"
        or type(ffiutil.readAllFromFD) ~= "function"
        or type(ffiutil.writeToFD) ~= "function"
        or type(ffiutil.getNonBlockingReadSize) ~= "function" then
        return nil
    end
    return ffiutil
end

-- Another heavy child is running: don't start a second one on a 256MB device
local function otherChildActive(plugin)
    local ai_pid = plugin.ai_helper and plugin.ai_helper._async_child_pid
    return (plugin._entity_scan_pid ~= nil) or (plugin._unit_scan_pid ~= nil)
        or (plugin._gate_refine_pid ~= nil) or (plugin._mention_scan_pid ~= nil)
        or (ai_pid ~= nil and ai_pid > 0)
end

-- A child needs a working fork, enough free memory and no other X-Ray child running
function M.canFork(plugin)
    if not _getFFIUtil() then return false end
    if xray_utils.isLowMemory and xray_utils:isLowMemory() then return false end
    return not otherChildActive(plugin)
end

local function reapLater(ffiutil, pid, fd)
    local function reap()
        local ok, done = pcall(ffiutil.isSubProcessDone, pid)
        if not ok or done then
            if fd then pcall(ffiutil.readAllFromFD, fd) end
        else
            UIManager:scheduleIn(5, reap)
        end
    end
    UIManager:scheduleIn(1, reap)
end

-- opts: work(write_fd, ffiutil), timeout, result_file, on_poll(unread_bytes),
--       on_done(output), on_fail(reason), on_abort(reason) (silent cancel: document closed)
-- Returns a handle { pid, cancel(reason), finished }, or nil if the fork failed.
function M.startChild(plugin, opts)
    local ffiutil = _getFFIUtil()
    if not ffiutil then return nil end
    local doc = plugin.ui and plugin.ui.document
    pcall(function() XRayLogger:flush() end)

    local pid, read_fd = ffiutil.runInSubProcess(function(_child_pid, write_fd)
        XRayLogger._buf, XRayLogger._buf_count = {}, 0
        pcall(function()
            if doc and doc.setCallback then doc:setCallback() end
        end)
        local ok, err = pcall(opts.work, write_fd, ffiutil)
        if not ok then log("child error: " .. tostring(err)) end
        pcall(function() XRayLogger:flush() end)
        if write_fd then
            ffiutil.writeToFD(write_fd, ok and "ok" or "err", true)
        end
    end, true)

    if not pid then
        log("fork failed: " .. tostring(read_fd))
        return nil
    end

    local handle = { pid = pid, finished = false, started_at = os.time() }
    local poll_fn

    local function removeResultFile()
        if opts.result_file then pcall(os.remove, opts.result_file) end
    end

    function handle.cancel(reason)
        if handle.finished then return end
        handle.finished = true
        if poll_fn then UIManager:unschedule(poll_fn); poll_fn = nil end
        pcall(ffiutil.terminateSubProcess, pid)
        reapLater(ffiutil, pid, read_fd)
        removeResultFile()
        log("child cancelled: " .. tostring(reason))
    end

    local last_unread = -1
    local function poll()
        poll_fn = nil
        if handle.finished then return end
        if plugin.destroyed or not plugin.ui or plugin.ui.document ~= doc then
            handle.cancel("document closed")
            if opts.on_abort then opts.on_abort("document closed") end
            return
        end
        if os.time() - handle.started_at > (opts.timeout or M.SCAN_TIMEOUT) then
            handle.cancel("timeout")
            if opts.on_fail then opts.on_fail("timeout") end
            return
        end

        -- Progress is one byte per chapter; the bytes stay in the pipe until the end
        if opts.on_poll then
            local ok_n, unread = pcall(ffiutil.getNonBlockingReadSize, read_fd)
            if ok_n and unread and unread ~= last_unread then
                last_unread = unread
                opts.on_poll(unread)
            end
        end

        local ok_done, done = pcall(ffiutil.isSubProcessDone, pid)
        if ok_done and not done then
            poll_fn = poll
            UIManager:scheduleIn(M.POLL_INTERVAL, poll)
            return
        end

        local ok_r, out = pcall(ffiutil.readAllFromFD, read_fd)
        out = (ok_r and type(out) == "string") and out or ""
        handle.finished = true
        if out:sub(-2) == "ok" then
            if opts.on_done then opts.on_done(out:sub(1, -3)) end
        elseif opts.on_fail then
            opts.on_fail("child error")
        end
        removeResultFile()
    end

    poll_fn = poll
    UIManager:scheduleIn(M.POLL_INTERVAL, poll)
    return handle
end

-- Starts a mention scan for `args.target` and returns a handle with cancel().
-- args: target, toc, min_page, max_page, on_progress(mentions, done, total), on_complete(mentions, complete)
function M.startScan(plugin, args)
    local handle = { _cancelled = false }
    local fallback_handle, child, slot_done
    local cores_raised = false

    local function finish()
        plugin._mention_scan_pid = nil
        if cores_raised then
            cores_raised = false
            pcall(function() require("device"):enableCPUCores(1) end)
        end
        local done = slot_done
        slot_done = nil
        if done then pcall(done) end
    end

    local function runFallback()
        if handle._cancelled or plugin.destroyed then return end
        fallback_handle = plugin.chapter_analyzer:scanMentionsAsync(
            plugin.ui, args.target, args.toc, args.min_page, args.max_page,
            args.on_progress, args.on_complete)
    end

    function handle:cancel()
        if handle._cancelled then return end
        handle._cancelled = true
        if child then child.cancel("scan cancelled") end
        if fallback_handle then fallback_handle:cancel() end
        finish()
    end

    if not M.canFork(plugin) then
        runFallback()
        return handle
    end

    local ui = plugin.ui
    local doc = ui.document
    local analyzer = plugin.chapter_analyzer

    local function runChild(done)
        slot_done = done
        if handle._cancelled or plugin.destroyed or plugin.ui ~= ui or ui.document ~= doc then
            finish()
            return
        end

        local scan_toc = analyzer:buildMentionToc(ui, args.toc)
        local total = #scan_toc
        scan_counter = scan_counter + 1
        local result_file = require("datastorage"):getSettingsDir() .. "/xray/mentions_"
            .. tostring(os.time()) .. "_" .. scan_counter .. ".tmp"
        pcall(function() require("libs/libkoreader-lfs").mkdir(require("datastorage"):getSettingsDir() .. "/xray") end)

        child = M.startChild(plugin, {
            result_file = result_file,
            timeout = M.SCAN_TIMEOUT,
            work = function(write_fd, ffiutil)
                local f, err = io.open(result_file, "w")
                if not f then error("cannot open result file: " .. tostring(err)) end
                local mentions = analyzer:collectMentions(ui, args.target, scan_toc, args.min_page, args.max_page, {
                    on_chapter = function() ffiutil.writeToFD(write_fd, ".") end,
                })
                for _, m in ipairs(mentions) do
                    local snippet = (tostring(m.snippet or ""):gsub("%s+", " "))
                    if not f:write(tostring(m.page), "\t", tostring(m._toc_idx or 0), "\t", snippet, "\n") then
                        error("cannot write result file")
                    end
                end
                if not f:close() then error("cannot close result file") end
            end,
            on_poll = function(unread)
                if args.on_progress then args.on_progress({}, math.min(unread, total), total) end
            end,
            on_done = function()
                local mentions = {}
                local f = io.open(result_file, "r")
                if f then
                    for line in f:lines() do
                        local page, idx, snippet = line:match("^(%-?%d+)\t(%d+)\t(.*)$")
                        if page then
                            local entry = scan_toc[tonumber(idx)]
                            table.insert(mentions, {
                                chapter = entry and entry.title or "???",
                                page = tonumber(page),
                                snippet = snippet,
                            })
                        end
                    end
                    f:close()
                end
                child = nil
                finish()
                if not handle._cancelled and args.on_complete then args.on_complete(mentions, true) end
            end,
            on_abort = function()
                child = nil
                finish()
            end,
            on_fail = function(reason)
                log("scan child failed (" .. tostring(reason) .. "), using in-process scan")
                child = nil
                finish()
                runFallback()
            end,
        })

        if not child then
            finish()
            runFallback()
            return
        end
        plugin._mention_scan_pid = child.pid
        cores_raised = true
        pcall(function() require("device"):enableCPUCores(2) end)
    end

    conductor.runSlot(plugin, {
        task = "mention_scan",
        priority = "foreground",
        lease_s = 120,
        subprocess = true,
        document = doc,
        run = runChild,
        cancel = function() handle:cancel() end,
        on_rejected = function(reason)
            log("scan deferred by Conductor (" .. tostring(reason) .. "), using in-process scan")
            runFallback()
        end,
    })
    return handle
end

return M
