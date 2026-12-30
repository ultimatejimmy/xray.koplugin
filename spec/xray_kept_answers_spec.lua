require("spec/spec_helper")

describe("answers of the AI that nobody has read yet", function()
    local AIHelper, Status, UIManager, done, started, original, base, dir, scheduled
    local QUESTION = { { body = "a question", model = "m" } }

    local function write(path, text)
        local f = io.open(path, "w")
        f:write(text)
        f:close()
    end
    local function exists(path)
        local f = io.open(path, "r")
        if f then f:close() end
        return f ~= nil
    end
    local function kept() return AIHelper:keptAnswers() end
    -- What the child process does when the AI has answered
    local function answer(entry, data, code)
        write(dir .. entry.file, (code or "200") .. "\ngemini\n" .. (code and "{}" or require("json").encode({
            candidates = { { content = { parts = { { text = require("json").encode(data) } } } } } })))
        done[entry.pid] = true
    end
    local function new_session() -- KOReader was closed or killed
        AIHelper._async_child_pid, AIHelper._async_result_file, AIHelper._async_parse = nil, nil, nil
        AIHelper._async_line, AIHelper._async_tickets, AIHelper._async_unread = nil, nil, nil
        AIHelper._async_real, AIHelper._kept_tickets, AIHelper._own_children, AIHelper._keeping = nil, nil, nil, nil
    end

    before_each(function()
        AIHelper, Status, UIManager = require("xray_aihelper"), require("xray_scan_status"), require("ui/uimanager")
        base = "/tmp/xray_kept"
        dir = base .. "/xray/"
        os.execute("mkdir -p " .. base .. "/xray")
        os.remove(dir .. "kept_answers.json")
        os.remove(dir .. "scan_log.json")
        done, started, scheduled = {}, 0, {}
        original = { ffi = package.loaded["ffi/util"], off = _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS, time = os.time,
            settings = package.loaded["datastorage"].getSettingsDir, schedule = UIManager.scheduleIn, sha = package.loaded["ffi/sha2"],
            terminate = AIHelper._terminateAsyncProcess, parse = AIHelper.parseAIResponse }
        package.loaded["datastorage"].getSettingsDir = function() return base end
        package.loaded["ffi/sha2"] = { md5 = function(text) return "hash" .. #text end }
        _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS = true
        UIManager.scheduleIn = function(_, delay, fn) table.insert(scheduled, { delay = delay, fn = fn }) end
        AIHelper._terminateAsyncProcess = function(_, pid) done[pid] = true return true end
        AIHelper.parseAIResponse = function(_, text) return require("json").decode(text) end
        package.loaded["ffi/util"] = {
            runInSubProcess = function() started = started + 1 return 100 + started end,
            isSubProcessDone = function(pid) return done[pid] == true end,
        }
        new_session()
    end)
    after_each(function()
        for _, entry in ipairs(require("xray_kept_answers").load(dir)) do os.remove(dir .. entry.file) end
        os.remove(dir .. "kept_answers.json")
        os.remove(dir .. "scan_log.json")
        new_session()
        package.loaded["ffi/util"], _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS, os.time = original.ffi, original.off, original.time
        package.loaded["datastorage"].getSettingsDir, package.loaded["ffi/sha2"] = original.settings, original.sha
        UIManager.scheduleIn, AIHelper._terminateAsyncProcess, AIHelper.parseAIResponse = original.schedule, original.terminate, original.parse
    end)

    it("are read normally when whoever asked is still there", function()
        local pid = AIHelper:makeRequestAsync(QUESTION, base .. "/a.json")
        assert.is_nil(AIHelper:checkAsyncResult(base .. "/a.json", pid))
        answer(kept()[1], { word = "yes" })
        assert.are.equal("yes", AIHelper:checkAsyncResult(base .. "/a.json", pid).word)
        assert.are.equal(0, #kept())
        assert.is_false(exists(base .. "/a.json"))
    end)

    it("wait for the same question when the book was closed", function()
        local pid = AIHelper:makeRequestAsync(QUESTION, base .. "/a.json")
        AIHelper:keepAnswers(function() assert.is_true(AIHelper:cancelAsyncChild(pid)) end)
        os.remove(base .. "/a.json") -- the one who asked cleans up behind them
        assert.is_nil(done[pid]) -- not killed
        assert.is_nil(AIHelper._async_child_pid)
        assert.is_false((AIHelper:checkAsyncResult(base .. "/a.json", pid)))

        local again = AIHelper:makeRequestAsync(QUESTION, base .. "/b.json")
        assert.are.equal(1, started) -- not asked twice
        assert.is_nil(AIHelper:checkAsyncResult(base .. "/b.json", again))
        answer(kept()[1], { word = "yes" })
        assert.are.equal("yes", AIHelper:checkAsyncResult(base .. "/b.json", again).word)
        assert.are.equal(0, #kept())
        AIHelper:makeRequestAsync(QUESTION, base .. "/c.json")
        assert.are.equal(2, started) -- once read, the question can be asked again
    end)

    it("survive the end of KOReader", function()
        AIHelper:makeRequestAsync(QUESTION, base .. "/a.json", { key = "k" })
        answer(kept()[1], { word = "yes" })
        new_session()
        local again = AIHelper:makeRequestAsync({ { body = "other words", model = "m" } }, base .. "/b.json", { key = "k" })
        assert.are.equal("yes", AIHelper:checkAsyncResult(base .. "/b.json", again).word)
        assert.are.equal(1, started)
    end)

    it("are asked for again when they never came, or were an error", function()
        local first = AIHelper:makeRequestAsync(QUESTION, base .. "/a.json", { key = "k" })
        AIHelper:keepAnswers(function() AIHelper:cancelAsyncChild(first) end)
        local again = AIHelper:makeRequestAsync(QUESTION, base .. "/b.json", { key = "k" })
        done[first] = true -- it ended without a word
        assert.is_nil(AIHelper:checkAsyncResult(base .. "/b.json", again))
        assert.are.equal(2, started)
        answer(kept()[1], { word = "second" })
        assert.are.equal("second", AIHelper:checkAsyncResult(base .. "/b.json", again).word)

        AIHelper:makeRequestAsync(QUESTION, base .. "/c.json", { key = "k" })
        answer(kept()[1], nil, "503")
        new_session()
        assert.are.equal(0, #kept())
    end)

    it("are forgotten when the reader cancels, or after some days", function()
        local pid = AIHelper:makeRequestAsync(QUESTION, base .. "/a.json", { key = "k" })
        assert.is_true(AIHelper:cancelAsyncChild(pid))
        assert.is_true(done[pid])
        assert.are.equal(0, #kept())

        AIHelper:makeRequestAsync(QUESTION, base .. "/b.json", { key = "k" })
        answer(kept()[1], { word = "old" })
        local now = os.time()
        os.time = function(...) return ... and original.time(...) or now + 4 * 24 * 3600 end
        assert.are.equal(0, #kept())
    end)

    it("stay until they are saved, but not for ever", function()
        for _ = 1, 2 do
            local pid = AIHelper:makeRequestAsync(QUESTION, base .. "/a.json", { key = "k", hold = true })
            if started == 1 and not done[101] then answer(kept()[1], { word = "yes" }) end
            _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS = true
            -- Read by the other process, as on the device
            assert.is_nil(select(2, pcall(function()
                local real = AIHelper._parseAsyncResultNow
                AIHelper._parseAsyncResultNow = function(self, file) self:_writeParsedAsyncResult(file, { word = "yes" }) end
                local data = AIHelper:checkAsyncResult(base .. "/a.json", pid)
                AIHelper._parseAsyncResultNow = real
                return data
            end)))
            assert.are.equal("yes", AIHelper:checkAsyncResult(base .. "/a.json", pid).word)
            new_session()
        end
        assert.are.equal(1, started)
        assert.are.equal(0, #kept()) -- read twice and never saved: something is wrong with it
        AIHelper:makeRequestAsync(QUESTION, base .. "/a.json", { key = "z", hold = true })
        AIHelper:answerUsed("z")
        assert.are.equal(0, #kept())
    end)

    describe("of a chapter scan", function()
        local plugin, queued, shown, original_show
        before_each(function()
            queued, shown, original_show = nil, {}, UIManager.show
            UIManager.show = function(_, w) table.insert(shown, w) end
            plugin = setmetatable({ ai_helper = AIHelper, ui = { document = { file = "book.epub" } },
                expandedScanToc = function() return { { title = "One" }, { title = "Two" }, { title = "Three" } } end,
                isChapterScanned = function(_, ch) return ch.title == "One" end,
                queueSequentialChapterScan = function(self, chapters, _, _, _, _, only)
                    queued = { chapters = chapters, only = only, resuming = self._sequential_resuming, user = self._sequential_user_requested }
                    self.is_sequential_scan_active = true
                end }, { __index = Status })
        end)
        after_each(function() UIManager.show = original_show end)

        local function ask(chapters, extra)
            local meta = { kind = "scan", book = "book.epub", chapters = chapters, titles = { "Two" } }
            for k, v in pairs(extra or {}) do meta[k] = v end
            return AIHelper:makeRequestAsync(QUESTION, base .. "/s.json", { key = "scan" .. table.concat(chapters), meta = meta })
        end

        it("finish the scan at the next opening", function()
            ask({ "2:1:Two", "3:1:Three" }, { user = true, only = { terms = true } })
            answer(kept()[1], {})
            new_session()
            assert.are.equal("Scan to finish: « Two »", plugin:getScanStatusText())
            assert.is_true(plugin:resumeKeptScan())
            assert.are.equal("Two Three", queued.chapters[1].title .. " " .. queued.chapters[2].title)
            assert.is_true(queued.resuming and queued.user and queued.only.terms and queued.chapters[1].force_rescan)
            assert.is_false(plugin:resumeKeptScan()) -- one at a time
        end)

        it("leave other books and finished chapters alone", function()
            ask({ "2:1:Two" }, { book = "other.epub" })
            assert.is_false(plugin:resumeKeptScan())
            assert.are.equal(1, #kept())
            AIHelper:keepAnswers(function() AIHelper:cancelAsyncChild(101) end)
            ask({ "1:1:One" })
            assert.is_false(plugin:resumeKeptScan())
            assert.is_nil(queued)
            assert.are.equal(1, #kept())
        end)

        it("have the same name whatever the pages are", function()
            local a = plugin:scanRequestKey({ { toc_index = 2, title = "Two", page = 10 } }, { terms = true, places = true })
            assert.are.equal(a, plugin:scanRequestKey({ { toc_index = 2, title = "Two", page = 90, part_index = 1 } }, { places = true, terms = true }))
            assert.are_not.equal(a, plugin:scanRequestKey({ { toc_index = 2, title = "Two" } }))
        end)

        it("are told about by name", function()
            plugin:tellScanStarted(plugin:scanTitles({ { title = "Two (1)", parent_title = "Two" }, { title = "Two (2)", parent_title = "Two" },
                { title = "A" }, { title = "B" }, { title = "C" } }))
            assert.are.equal("X-Ray: scanning « Two », « A », « B » and 1 more in the background", shown[1].args.text)
            assert.are.equal("No scan running", plugin:getScanStatusText())
            plugin:noteScan({ "Two" }, true)
            plugin:noteScan({ "Three" }, false, "network")
            assert.is_truthy(plugin:getScanStatusText():find("^No scan running. Last one: %d%d:%d%d %(not done%)$"))
            local text = table.concat(plugin:scanStatusLines(), "\n")
            assert.is_truthy(text:find("« Three » — no connection", 1, true))
            assert.is_truthy(text:find("« Two » — done", 1, true))
            plugin.is_sequential_scan_active, plugin._active_sequential_pid = true, 5
            plugin.active_sequential_current_batch, plugin.active_sequential_batch_start_time = { { title = "Three" } }, os.time() - 75
            assert.is_truthy(plugin:getScanStatusText():find("^Scan running: « Three » %(1 min 1%d s%)$"))
        end)

        it("wait for the device to wake up before the next chapter", function()
            local went_on = 0
            assert.is_false(plugin:holdScanWhileAsleep(function() end))
            plugin._device_asleep = true
            assert.is_true(plugin:holdScanWhileAsleep(function() went_on = went_on + 1 end))
            plugin:wakeScan()
            scheduled[#scheduled].fn()
            assert.are.equal(1, went_on)
            assert.is_false(plugin:holdScanWhileAsleep(function() end))
        end)
    end)
end)
