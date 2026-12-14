-- xray_mention_worker_spec.lua
require("spec.spec_helper")

describe("xray_mention_worker", function()
    local UIManager = require("ui/uimanager")
    local worker = require("xray_mention_worker")
    local xray_utils = require("xray_utils")
    local ChapterAnalyzer = require("xray_chapteranalyzer")

    local plugin, orig_ffiutil, orig_schedule, orig_unschedule, orig_lowmem
    local scheduled, pipe, is_done, terminated, fail_fork, child_error, fork_count
    local results, completes, progress

    local PAGES = { "Alice met Bob. ", "Bob sat.\tAlice sang é. ", "Nothing here. ", "Alice left." }
    local TOC = {
        { title = "One", page = 1, xpointer = "xp1" },
        { title = "Two", page = 3, xpointer = "xp3" },
    }

    local function mockDoc()
        local function idx(xp) return tonumber(xp:match("^xp(%d+)$")) end
        local doc = { file = "book.epub" }
        doc.getPageCount = function() return #PAGES end
        doc.getPageXPointer = function(_, p) if p > #PAGES + 1 then return "" end return "xp" .. p end
        doc.getPageFromXPointer = function(_, xp) return idx(xp) end
        doc.getNextVisibleWordEnd = function(_, xp) if xp == "xp4" then return "xp5" end return xp end
        doc.getTextFromXPointers = function(_, a, b)
            local out = {}
            for p = idx(a), idx(b) - 1 do out[#out + 1] = PAGES[p] end
            return table.concat(out)
        end
        doc.getTotalPages = function() return #PAGES end
        return doc
    end

    -- Runs everything scheduled (poll timers, in-process slices) until idle
    local function run_all()
        for _ = 1, 500 do
            local fn = table.remove(scheduled, 1)
            if not fn then return end
            fn()
        end
        error("scheduler never went idle")
    end

    local function start(extra)
        local args = {
            target = { name = "Alice", role = "Hero" },
            toc = TOC,
            on_progress = function(_, done, total) table.insert(progress, { done, total }) end,
            on_complete = function(mentions, complete)
                table.insert(completes, { mentions = mentions, complete = complete })
            end,
        }
        for k, v in pairs(extra or {}) do args[k] = v end
        return worker.startScan(plugin, args)
    end

    local function pagesOf(mentions)
        local t = {}
        for _, m in ipairs(mentions) do table.insert(t, m.page) end
        return table.concat(t, ",")
    end

    before_each(function()
        os.execute("mkdir -p /tmp/koreader/settings/xray")
        os.execute("rm -f /tmp/koreader/settings/xray/mentions_*.tmp")
        plugin = createMockPlugin()
        plugin.ui.rolling = {}
        plugin.ui.document = mockDoc()
        plugin.chapter_analyzer = ChapterAnalyzer:new{ plugin = plugin }
        plugin.log = function() end
        if plugin.ai_helper then plugin.ai_helper._async_child_pid = nil end

        scheduled, pipe, is_done, terminated, fail_fork, child_error, fork_count = {}, "", true, nil, false, false, 0
        results, completes, progress = {}, {}, {}

        orig_schedule, orig_unschedule = UIManager.scheduleIn, UIManager.unschedule
        UIManager.scheduleIn = function(_, delay, fn)
            fn = type(delay) == "function" and delay or fn
            table.insert(scheduled, fn)
        end
        UIManager.unschedule = function(_, fn)
            for i = #scheduled, 1, -1 do
                if scheduled[i] == fn then table.remove(scheduled, i) end
            end
        end

        orig_lowmem = xray_utils.isLowMemory
        xray_utils.isLowMemory = function() return false end

        _G.XRAY_DISABLE_MENTION_SUBPROCESS = false
        orig_ffiutil = package.loaded["ffi/util"]
        package.loaded["ffi/util"] = {
            runInSubProcess = function(child_fn)
                if fail_fork then return false, "fork failed" end
                fork_count = fork_count + 1
                child_fn(4242, "write_fd")
                if child_error then pipe = pipe:gsub("ok$", "err") end
                return 4242, "read_fd"
            end,
            writeToFD = function(_, data)
                if child_error and data == "ok" then data = "err" end
                pipe = pipe .. data
            end,
            isSubProcessDone = function() return is_done end,
            terminateSubProcess = function(pid) terminated = pid; is_done = true end,
            readAllFromFD = function() return pipe end,
            getNonBlockingReadSize = function() return #pipe end,
        }
    end)

    after_each(function()
        _G.XRAY_DISABLE_MENTION_SUBPROCESS = true
        package.loaded["ffi/util"] = orig_ffiutil
        package.loaded["storefront_conductor"] = nil
        UIManager.scheduleIn, UIManager.unschedule = orig_schedule, orig_unschedule
        xray_utils.isLowMemory = orig_lowmem
    end)

    local function tmpFiles()
        local p = io.popen("ls /tmp/koreader/settings/xray/mentions_*.tmp 2>/dev/null")
        local out = p:read("*a"); p:close()
        return out
    end

    it("finds the same mentions in a child as the in-process scan, with real pages", function()
        start()
        run_all()
        assert.are.equal(1, fork_count)
        assert.are.equal(1, #completes)
        assert.is_true(completes[1].complete)
        local child_result = completes[1].mentions

        _G.XRAY_DISABLE_MENTION_SUBPROCESS = true
        completes = {}
        start()
        run_all()
        assert.are.equal(1, fork_count)
        assert.are.equal(pagesOf(completes[1].mentions), pagesOf(child_result))
        assert.are.equal("1,2,4", pagesOf(child_result))
        assert.are.equal("One", child_result[1].chapter)
        assert.are.equal("Two", child_result[3].chapter)
    end)

    it("keeps tabs, newlines and UTF-8 in snippets intact and one mention per line", function()
        start()
        run_all()
        for _, m in ipairs(completes[1].mentions) do
            assert.is_nil(m.snippet:find("[\t\n]"))
        end
        assert.is_truthy(completes[1].mentions[2].snippet:find("Alice sang é", 1, true))
    end)

    it("reports progress from the unread byte count and cleans up", function()
        start()
        run_all()
        assert.is_true(#progress >= 1)
        assert.are.equal(2, progress[#progress][2])
        assert.is_nil(plugin._mention_scan_pid)
        assert.are.equal("", tmpFiles())
    end)

    it("completes with an empty list when nothing matches", function()
        start({ target = { name = "Zebediah", role = "x" } })
        run_all()
        assert.are.equal(0, #completes[1].mentions)
        assert.is_true(completes[1].complete)
    end)

    it("uses the in-process scan once when the fork fails", function()
        fail_fork = true
        start()
        run_all()
        assert.are.equal(1, #completes)
        assert.are.equal("1,2,4", pagesOf(completes[1].mentions))
        assert.is_nil(plugin._mention_scan_pid)
    end)

    it("uses the in-process scan once when the child reports an error", function()
        child_error = true
        start()
        run_all()
        assert.are.equal(1, #completes)
        assert.are.equal("1,2,4", pagesOf(completes[1].mentions))
        assert.are.equal("", tmpFiles())
    end)

    it("kills a child that runs past the time limit and falls back", function()
        is_done = false
        local h = start()
        assert.are.equal(4242, plugin._mention_scan_pid)
        -- find the running child through the poll timer, then pretend it started long ago
        local real_time = os.time
        os.time = function() return real_time() + worker.SCAN_TIMEOUT + 5 end
        run_all()
        os.time = real_time
        assert.are.equal(4242, terminated)
        assert.is_nil(plugin._mention_scan_pid)
        assert.are.equal(1, #completes)
        assert.is_true(h ~= nil)
    end)

    it("does not fork on low memory or while another child is running", function()
        xray_utils.isLowMemory = function() return true end
        start()
        run_all()
        assert.are.equal(0, fork_count)
        assert.are.equal(1, #completes)

        xray_utils.isLowMemory = function() return false end
        completes = {}
        plugin._entity_scan_pid = 77
        start()
        run_all()
        assert.are.equal(0, fork_count)
        assert.are.equal(1, #completes)

        plugin._entity_scan_pid = nil
        plugin.ai_helper = { _async_child_pid = 55 }
        completes = {}
        start()
        run_all()
        assert.are.equal(0, fork_count)
        assert.are.equal(1, #completes)
    end)

    it("uses the in-process scan when the Conductor rejects the slot", function()
        package.loaded["storefront_conductor"] = {
            requestSlot = function(opts) opts.on_rejected("busy") end,
        }
        start()
        run_all()
        assert.are.equal(0, fork_count)
        assert.are.equal(1, #completes)
    end)

    it("cancelling a running scan kills the child, removes the file and gives no result", function()
        is_done = false
        local h = start()
        assert.are.equal(4242, plugin._mention_scan_pid)
        h:cancel()
        assert.are.equal(4242, terminated)
        assert.is_nil(plugin._mention_scan_pid)
        assert.are.equal("", tmpFiles())
        h:cancel() -- safe twice
        run_all()
        assert.are.equal(0, #completes)
    end)

    it("cancelling while queued by the Conductor never starts the child", function()
        local queued
        package.loaded["storefront_conductor"] = {
            requestSlot = function(opts) queued = opts end,
        }
        local h = start()
        assert.is_not_nil(queued)
        h:cancel()
        queued.run(function() end)
        assert.are.equal(0, fork_count)
        run_all()
        assert.are.equal(0, #completes)
    end)

    it("stops quietly when the document is closed mid-scan", function()
        is_done = false
        start()
        plugin.ui.document = {}
        run_all()
        assert.are.equal(4242, terminated)
        assert.is_nil(plugin._mention_scan_pid)
        assert.are.equal(0, #completes)
        assert.are.equal("", tmpFiles())
    end)

    it("releases the Conductor slot exactly once on every way out", function()
        local released = 0
        package.loaded["storefront_conductor"] = {
            requestSlot = function(opts)
                opts.run(function() released = released + 1 end)
            end,
        }
        start()
        run_all()
        assert.are.equal(1, released)

        is_done = false
        local h = start()
        h:cancel()
        h:cancel()
        assert.are.equal(2, released)
    end)
end)
