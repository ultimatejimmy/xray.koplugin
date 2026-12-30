require("spec/spec_helper")

local Companion = require("xray_companion")

describe("xray_companion", function()
    it("skips work when page, chapter and data are unchanged", function()
        local prev = {
            book_index = 4,
            chapter_index = 2,
            page = 18,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }
        assert.are.equal("skip", Companion.companionSyncPlan(prev, {
            has_snapshot = true,
            book_index = 4,
            chapter_index = 2,
            page = 18,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }))
    end)

    it("sends only the reading position when a page turn keeps the same visible set", function()
        local prev = {
            book_index = 4,
            chapter_index = 2,
            page = 18,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }
        assert.are.equal("position", Companion.companionSyncPlan(prev, {
            has_snapshot = true,
            book_index = 4,
            chapter_index = 2,
            page = 19,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }))
    end)

    it("sends a snapshot when the chapter or the collected data changes", function()
        local prev = {
            book_index = 4,
            chapter_index = 2,
            page = 18,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }
        assert.are.equal("snapshot", Companion.companionSyncPlan(prev, {
            has_snapshot = true,
            book_index = 4,
            chapter_index = 3,
            page = 22,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }))
        assert.are.equal("snapshot", Companion.companionSyncPlan(prev, {
            has_snapshot = true,
            book_index = 4,
            chapter_index = 2,
            page = 19,
            data_sig = "g:11;c:75",
            vis_sig = "I0001,I0002,I0003|0|0|1",
        }))
        assert.are.equal("snapshot", Companion.companionSyncPlan(prev, {
            has_snapshot = false,
            book_index = 4,
            chapter_index = 2,
            page = 18,
            data_sig = "g:10;c:74",
            vis_sig = "I0001,I0002|0|0|1",
        }))
    end)

    it("includes chapter page bounds in the live reading manifest", function()
        local plugin = {
            getSeriesGraphContext = function()
                return {
                    slug = "les_rois_maudits",
                    series_name = "Les Rois maudits",
                    book_index = 4,
                    chapter_index = 3,
                    page = 21,
                    ch_start_page = 8,
                    ch_end_page = 27,
                    chapter_pct = 0.6842,
                }
            end,
        }
        local manifest = Companion.buildCompanionManifest(plugin, plugin:getSeriesGraphContext())
        assert.are.equal(21, manifest.page)
        assert.are.equal(8, manifest.ch_start_page)
        assert.are.equal(27, manifest.ch_end_page)
        assert.are.equal(0.6842, manifest.chapter_pct)
    end)

    it("rebuilds a stale graph, but not the same incomplete caches twice", function()
        local plugin = {}
        setmetatable(plugin, { __index = Companion })
        plugin.companionCacheSignature = function() return "1:10;2:20" end
        assert.is_true(plugin:companionGraphNeedsRebuild(true, false, { people = { I0001 = {} } }, false))
        assert.is_true(plugin:companionGraphNeedsRebuild(false, true, { people = { I0001 = {} } }, false))
        plugin._graph_frieze_rebuild_sig = "1:10;2:20"
        assert.is_false(plugin:companionGraphNeedsRebuild(false, true, { people = { I0001 = {} } }, false))
        assert.is_true(plugin:companionGraphNeedsRebuild(false, true, { people = { I0001 = {} } }, true))
        assert.is_false(plugin:companionGraphNeedsRebuild(false, false, { people = { I0001 = {} } }, false))
    end)

    it("does not treat a book cache as newer when its saved time matches the graph", function()
        assert.is_false(Companion.cacheIsNewerThanGraph(1798226161, 1798226161))
        assert.is_false(Companion.cacheIsNewerThanGraph(1798226161, 1798226100))
        assert.is_true(Companion.cacheIsNewerThanGraph(1798226161, 1798226200))
        assert.is_true(Companion.cacheIsNewerThanGraph(0, 1798226161))
    end)

    it("includes the bearer token and JSON headers on companion posts", function()
        local original_http = package.loaded["socket.http"]
        local original_ltn12 = package.loaded["ltn12"]
        local captured
        package.loaded["socket.http"] = {
            request = function(req)
                captured = req
                return 1, 200
            end,
        }
        package.loaded["ltn12"] = {
            sink = { table = function() return function() end end },
            source = { string = function(value) return value end },
        }
        local ok, code = pcall(function()
            return Companion:httpPostJson("http://companion.test/api/live/sync", { a = 1 }, "token-123")
        end)
        package.loaded["socket.http"] = original_http
        package.loaded["ltn12"] = original_ltn12
        assert.is_true(ok)
        assert.are.equal(200, code)
        assert.are.equal("Bearer token-123", captured.headers["Authorization"])
        assert.are.equal("application/json", captured.headers["Content-Type"])
        assert.are.equal(tostring(#captured.source), captured.headers["Content-Length"])
    end)
    describe("requests in line", function()
        local ui = require("ui/uimanager")
        local queue, flags, schedule
        before_each(function()
            queue, schedule = {}, ui.scheduleIn
            flags = { _G.XRAY_DISABLE_COMPANION_HTTP_SUBPROCESS, _G.XRAY_DISABLE_UNIT_SUBPROCESS, _G.XRAY_LIVE_SYNC_INLINE_HTTP }
            _G.XRAY_DISABLE_COMPANION_HTTP_SUBPROCESS, _G.XRAY_DISABLE_UNIT_SUBPROCESS, _G.XRAY_LIVE_SYNC_INLINE_HTTP = true, nil, nil
            ui.scheduleIn = function(_, _, callback) table.insert(queue, callback) end
        end)
        after_each(function()
            ui.scheduleIn = schedule
            _G.XRAY_DISABLE_COMPANION_HTTP_SUBPROCESS, _G.XRAY_DISABLE_UNIT_SUBPROCESS, _G.XRAY_LIVE_SYNC_INLINE_HTTP = flags[1], flags[2], flags[3]
        end)

        it("answers every sender once, and only the newest position is sent", function()
            local plugin, answered = setmetatable({}, { __index = Companion }), {}
            local function send(name, kind)
                plugin:httpRequestAsync("POST", "http://c.test", "", "k", function(_, response)
                    table.insert(answered, name .. (response == Companion.SUPERSEDED and ":superseded" or ""))
                end, kind)
            end
            send("first", "position")
            send("snapshot", "snapshot")
            send("old page", "position")
            send("pull", "pull")
            send("new page", "position")
            while #queue > 0 do table.remove(queue, 1)() end
            assert.are.equal("old page:superseded, first, snapshot, new page, pull", table.concat(answered, ", "))
        end)
    end)

    it("needs a snapshot in another chapter, even after the page was sent", function()
        local plugin = setmetatable({
            _companion_has_snapshot = true,
            _companion_snapshot_at = { book_index = 4, chapter_index = 10 },
            _companion_last = { book_index = 4, chapter_index = 11, page = 163 },
        }, { __index = Companion })
        assert.is_true(plugin:companionNeedsSnapshot({ book_index = 4, chapter_index = 11 }))
        assert.is_false(plugin:companionNeedsSnapshot({ book_index = 4, chapter_index = 10 }))
    end)

    describe("sync window", function()
        local Progress = require("xray_companion_progress")
        local utils = require("xray_utils")
        local network, plugin, pull, snapshot
        before_each(function()
            network = utils.isSilentNetworkAvailable
            utils.isSilentNetworkAvailable = function() return true end
            plugin = setmetatable({
                companionConfigured = function() return true end,
                pullCompanionUpdates = function(_, opts) pull = opts end,
                scheduleCompanionSnapshot = function(_, done, opts) snapshot = { done = done, opts = opts } end,
            }, { __index = Progress })
        end)
        after_each(function() utils.isSilentNetworkAvailable = network end)

        it("follows each step to the end", function()
            plugin:forceCompanionSync()
            local progress = plugin._sync_progress
            assert.are.equal("active", progress.state.edits)
            pull.on_edits(2, 1)
            pull.on_done(true, "updated")
            assert.is_true(snapshot.opts.force)
            plugin:noteSyncStep("graph")
            assert.are.equal("done", progress.state.edits)
            plugin:noteSyncStep("send", { people = 222, chapter = 10 })
            local text = plugin:companionSyncText(progress)
            assert.truthy(text:find("2 received, 1 could not be applied", 1, true))
            assert.truthy(text:find("222 people, up to chapter 10", 1, true))
            snapshot.done(true, "snapshot")
            assert.are.equal("done", progress.state.send)
            assert.truthy(progress.result:find("up to date", 1, true))
            assert.is_nil(plugin._sync_progress)
        end)

        it("says where it stopped and why", function()
            plugin:forceCompanionSync()
            local progress = plugin._sync_progress
            pull.on_done(false, "http_401")
            assert.are.equal("failed", progress.state.edits)
            assert.truthy(progress.result:find("token", 1, true))
            utils.isSilentNetworkAvailable = function() return false end
            assert.is_false(plugin:forceCompanionSync())
            assert.is_nil(plugin._sync_progress)
        end)
    end)
end)
