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
end)
