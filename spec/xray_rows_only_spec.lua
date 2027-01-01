require("spec/spec_helper")
local Companion, Rows = require("xray_companion"), require("xray_companion_rows")

-- What the website gets at a new chapter, after a scan or a change: the rows, then the place
describe("the update of the website", function()
    local plugin, UIManager, schedule, waiting, state, sent, positions
    local function run() while #waiting > 0 do table.remove(waiting, 1)() end end
    before_each(function()
        UIManager = require("ui/uimanager")
        schedule, waiting, state = UIManager.scheduleIn, {}, { series = {} }
        UIManager.scheduleIn = function(_, _, work) waiting[#waiting + 1] = work end
        sent, positions = {}, 0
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
        plugin.companionGraphIsStale = function() return false end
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

    it("sends the rows, remembers it, then tells the place", function()
        local ok, why = snapshot()
        assert.is_true(ok)
        assert.equals("rows", why)
        assert.equals(1, #sent)
        assert.equals(3, sent.remembered)
        assert.equals(1, positions)
        assert.is_false(plugin:companionNeedsSnapshot(plugin:getSeriesGraphContext()))
        assert.is_true(plugin:companionNeedsSnapshot({ slug = "s", book_index = 1, chapter_index = 4 }))
    end)

    it("waits for a transfer under way, and tells a failure", function()
        plugin.answers = { { false, "busy" }, { false, "busy" }, { true, 0 } }
        assert.is_true((snapshot()))
        assert.equals(3, #sent)
        plugin.answers = { { false, "no answer" } }
        local ok, why = snapshot()
        assert.is_false(ok)
        assert.equals("no answer", why)
    end)

    it("takes the links of a new scan into the tree first", function()
        local order = {}
        plugin.companionGraphIsStale = function() return true end
        plugin.scheduleRebuildSeriesGraphFromCaches = function(_, done) order[#order + 1] = "tree" done() end
        local send = plugin.sendCompanionRows
        plugin.sendCompanionRows = function(self, done) order[#order + 1] = "rows" send(self, done) end
        assert.is_true((snapshot()))
        assert.equals("tree rows", table.concat(order, " "))
    end)
end)
