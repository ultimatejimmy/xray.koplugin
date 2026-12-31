require("spec/spec_helper")
local Companion, Rows = require("xray_companion"), require("xray_companion_rows")

-- Once the website lives on the rows, the package is no longer made. It comes back if an older website does.
describe("a website that needs no package", function()
    local plugin, UIManager, schedule, waiting, state, sent, packages, positions
    local function run() while #waiting > 0 do table.remove(waiting, 1)() end end
    before_each(function()
        UIManager = require("ui/uimanager")
        schedule, waiting, state = UIManager.scheduleIn, {}, { series = {} }
        UIManager.scheduleIn = function(_, _, work) waiting[#waiting + 1] = work end
        sent, packages, positions = {}, 0, 0
        plugin = {}
        for _, mod in ipairs({ Companion, Rows }) do for k, v in pairs(mod) do plugin[k] = v end end
        plugin.log, plugin.noteSyncStep = function() end, function() end
        plugin.companionConfigured = function() return true end
        plugin.companionSettings = function() return { live = true, url = "http://site", token = "t" } end
        plugin.loadLiveSyncState = function() return state end
        plugin.saveLiveSyncState = function(_, one) state = one return true end
        plugin.getSeriesGraphContext = function() return { slug = "s", book_index = 1, chapter_index = 3, page = 30 } end
        plugin.companionDataSignature, plugin.companionPeopleMet = function() return "sig" end, function() return 5 end
        plugin.rememberCompanionPublish = function(_, ctx) sent.remembered = ctx.chapter_index end
        plugin.syncCompanionPosition = function() positions = positions + 1 end
        plugin.ensureCompanionGraph = function() return { people = { I1 = {} } } end
        plugin.companionGraphIsStale, plugin.companionGraphNeedsRebuild = function() return false end, function() return false end
        plugin.companionGraphMissingFriezesLater = function(_, _, _, done) done(false) end
        plugin.syncCompanionNow = function(_, opts) packages = packages + 1 opts.on_done(true, "snapshot") end
        plugin.addNamedPeople = nil
        plugin.answers = { { true, 4 } }
        plugin.sendCompanionRows = function(self, done)
            sent[#sent + 1] = true
            done(unpack(table.remove(self.answers, 1)))
        end
    end)
    after_each(function() UIManager.scheduleIn = schedule end)
    local function snapshot()
        local ok, why
        plugin:scheduleCompanionSnapshot(function(a, b) ok, why = a, b end)
        run()
        return ok, why
    end

    it("gets the package until it says that it needs none", function()
        assert.is_true((snapshot()))
        assert.equals(1, packages)
        assert.equals(0, #sent)
    end)

    it("then gets rows alone, in this session and the next ones", function()
        plugin:noteRowsOnly(true)
        assert.is_true(state.rows_only)
        plugin._companion_rows_only = nil -- another session
        local ok, why = snapshot()
        assert.is_true(ok)
        assert.equals("rows", why)
        assert.equals(0, packages)
        assert.equals(1, #sent)
        assert.equals(3, sent.remembered)
        assert.equals(1, positions)
        assert.is_false(plugin:companionNeedsSnapshot(plugin:getSeriesGraphContext()))
        assert.is_true(plugin:companionNeedsSnapshot({ slug = "s", book_index = 1, chapter_index = 4 }))
    end)

    it("waits for a transfer under way, and tells a failure", function()
        plugin:noteRowsOnly(true)
        plugin.answers = { { false, "busy" }, { false, "busy" }, { true, 0 } }
        assert.is_true((snapshot()))
        assert.equals(3, #sent)
        plugin.answers = { { false, "no answer" } }
        local ok, why = snapshot()
        assert.is_false(ok)
        assert.equals("no answer", why)
        assert.is_true(plugin:companionTakesRowsOnly())
    end)

    it("gets its package again when an older website is put back", function()
        plugin:noteRowsOnly(true)
        plugin.answers = { { false, "unknown" } }
        assert.is_false((snapshot()))
        assert.is_nil(state.rows_only)
        plugin._companion_snapshot_retry_at = nil
        assert.is_true((snapshot()))
        assert.equals(1, packages)
    end)
end)
