require("spec/spec_helper")

describe("waiting for the AI", function()
    local UIManager = require("ui/uimanager")
    local tasks, original, clock, now
    before_each(function()
        tasks, original, clock, now = {}, UIManager.scheduleIn, os.time, 1000
        UIManager.scheduleIn = function(_, delay, fn) table.insert(tasks, { delay, fn }) end
        os.time = function(...) if select("#", ...) > 0 then return clock(...) end return now end
    end)
    after_each(function() UIManager.scheduleIn, os.time = original, clock end)
    local function run(count)
        for _ = 1, count do
            local task = table.remove(tasks, 1)
            if not task then return end
            now = now + task[1]
            task[2]()
        end
    end

    describe("keeps the device awake", function()
        local Awake, set, value, device, android
        before_each(function()
            package.loaded["xray_keep_awake"] = nil
            device, android = package.loaded["device"], package.loaded["android"]
            set, value = {}, 0
            package.loaded["device"] = { isAndroid = function() return true end }
            package.loaded["android"] = { timeout = { get = function() return value end, set = function(v) value = v table.insert(set, v) end } }
            Awake = require("xray_keep_awake")
        end)
        after_each(function()
            package.loaded["device"], package.loaded["android"], package.loaded["xray_keep_awake"] = device, android, nil
        end)

        it("for as long as something runs, then gives the reader's setting back", function()
            value = 300000
            local ai, scan = true, true
            Awake.whileBusy("ai", function() return ai end)
            Awake.whileBusy("scan", function() return scan end)
            assert.are.same({ -1 }, set)
            run(10)
            ai = false
            run(20)
            assert.are.equal(-1, value) -- the other one goes on
            scan = false
            run(20)
            assert.are.same({ -1, 300000 }, set)
            assert.are.equal(0, #tasks)
        end)

        it("never for ever, not even when the question itself fails", function()
            Awake.whileBusy("ai", function() return true end, 30)
            run(60)
            assert.are.same({ -1, 0 }, set)
            Awake.whileBusy("ai", function() error("gone") end)
            run(10)
            assert.are.equal(0, value)
        end)

        it("and leaves alone a screen that is always on, or another device", function()
            value = -1
            Awake.whileBusy("ai", function() return false end)
            run(10)
            assert.are.same({}, set)
            value, package.loaded["device"] = 0, { isAndroid = function() return false end }
            Awake.whileBusy("ai", function() return false end)
            run(10)
            assert.are.same({}, set)
        end)
    end)

    it("looks for the places without stopping the reader", function()
        local Places = require("xray_places")
        local AIHelper = require("xray_aihelper")
        local answer, asked, finished
        local ai = setmetatable({ hasApiKey = function() return true end, buildComprehensiveRequest = function(_, _, _, _, prompt) asked = prompt return { {} } end,
            makeRequestAsync = function() return 7 end, checkAsyncResult = function() return answer end, cancelAsyncChild = function() end }, { __index = AIHelper })
        local brest = { name = "Brest" }
        local plugin = setmetatable({ locations = { brest }, ai_helper = ai, ui = { document = {} }, log = function() end }, { __index = Places })
        plugin:locateRealPlacesInBackground({ only = brest }, function() finished = true end)
        assert.truthy(asked:find("Brest", 1, true))
        run(5)
        assert.is_nil(finished)
        plugin:locateRealPlacesInBackground() -- tapped twice
        assert.are.equal(1, #tasks)
        answer = { places = { { name = "Brest", real = true, lat = 48.39, lon = -4.49 } } }
        run(2)
        assert.is_true(finished)
        assert.are.equal(48.39, brest.lat)
    end)

    it("merges two entries at once and joins their texts afterwards", function()
        local Duplicates = require("xray_duplicates")
        local AIHelper = require("xray_aihelper")
        local answer
        local ai = setmetatable({ hasApiKey = function() return true end, prompts = { merge_descriptions = "%s + %s" }, log = function() end,
            buildComprehensiveRequest = function() return { {} } end, makeRequestAsync = function() return 7 end,
            checkAsyncResult = function() return answer end, cancelAsyncChild = function() end }, { __index = AIHelper })
        local saved = 0
        local list = { { name = "Anna Reed", description = "A baker." }, { name = "Annie", description = "She sings." } }
        local plugin = setmetatable({ characters = list, ai_helper = ai, ui = { document = { file = "/tmp/x.epub" } }, log = function() end, book_data = {},
            loc = { t = function() end }, cache_manager = { asyncSaveCache = function() saved = saved + 1 end },
            mergeForGood = function(self, items, category, keep, item)
                keep.description = keep.description .. " " .. item.description
                table.remove(items, 2)
                self.book_data.entity_merges = { { category = category, name = keep.name, description = keep.description } }
                return true, nil, keep
            end }, { __index = Duplicates })
        local kept
        plugin:mergeWithText(list, "characters", list[1], { list[2] }, function(_, entry) kept = entry end)
        assert.are.equal(1, #list) -- nobody waited
        assert.are.equal("A baker. She sings.", kept.description)
        run(4)
        answer = { merged_description = "A baker who sings." }
        run(4)
        assert.are.equal("A baker who sings.", kept.description)
        assert.are.equal("A baker who sings.", plugin.book_data.entity_merges[1].description)
        assert.are.equal(1, saved)
        -- What was written in the meantime stays
        list[2], answer = { name = "Ann", description = "She left." }, nil
        plugin:mergeWithText(list, "characters", list[1], { list[2] }, function() end)
        run(3)
        kept.description = "The reader's own words."
        answer = { merged_description = "Something else." }
        run(6)
        assert.are.equal("The reader's own words.", kept.description)
    end)

    it("compares only what is new with the rest", function()
        local Duplicates = require("xray_duplicates")
        local AIHelper = require("xray_aihelper")
        local list = { { name = "Anna Reed" }, { name = "Tom Hale" }, { name = "Mark Cole" } }
        local plugin = setmetatable({ book_data = {} }, { __index = Duplicates })
        assert.is_nil(plugin:uncheckedNames(list, "characters"))
        plugin:markEntriesChecked({ list[1], list[2] }, "characters")
        assert.are.same({ "Mark Cole" }, plugin:uncheckedNames(list, "characters"))
        local ai = setmetatable({ prompts = { find_duplicates = "%s %s %d %s %s %d" }, getTargetLanguageMandate = function() return "" end }, { __index = AIHelper })
        assert.truthy(ai:duplicatesPrompt("T", "A", list, "characters", 10, nil, nil, { "Mark Cole" }):find("NEW ENTRIES.*\n%- Mark Cole"))
        assert.is_nil(ai:duplicatesPrompt("T", "A", list, "characters", 10):find("NEW ENTRIES", 1, true))
    end)

    it("shows the sheet at once and underlines the word when it is found", function()
        local Scanner = require("xray_entityscanner")
        local child, over
        local ffiutil = { runInSubProcess = function(fn) child = fn return 5 end, isSubProcessDone = function() return over end,
            terminateSubProcess = function() end, readAllFromFD = function() end, writeToFD = function() end }
        local before, before_util, disabled = package.loaded["ffi/util"], package.loaded["ffiutil"], _G.XRAY_DISABLE_ENTITY_SUBPROCESS
        _G.XRAY_DISABLE_ENTITY_SUBPROCESS = nil
        package.loaded["ffi/util"], package.loaded["ffiutil"] = ffiutil, ffiutil
        os.execute("mkdir -p " .. require("datastorage"):getSettingsDir() .. "/xray")
        local searched = false
        local doc = { file = "/tmp/wait.epub", findAllText = function() searched = true return { { start = "/2/1", ["end"] = "/2/2", matched_text = "Brest" } } end,
            getPageFromXPointer = function() return 12 end }
        local plugin = setmetatable({ ui = { document = doc }, ai_helper = { settings = { entity_footnotes_enabled = true } },
            entity_xp_matches = {}, _rebuildEntityPageBuckets = function() end, _resolveEntityHighlightBoxes = function() end,
            saveEntityCache = function() return true end }, { __index = Scanner })
        plugin:addEntityToUnderlines({ name = "Brest" }, "location")
        assert.is_false(searched)
        run(3)
        assert.are.equal(0, #plugin.entity_xp_matches)
        child()
        over = true
        run(8)
        assert.are.equal(1, #plugin.entity_xp_matches)
        assert.are.equal(12, plugin.entity_xp_matches[1].page)
        assert.are.equal("Brest", plugin.entity_xp_matches[1].matched_text)
        -- A search that breaks is made again here
        plugin.entity_xp_matches, over = {}, true
        plugin:addEntityToUnderlines({ name = "Brest" }, "location")
        run(8)
        assert.are.equal(1, #plugin.entity_xp_matches)
        package.loaded["ffi/util"], package.loaded["ffiutil"], _G.XRAY_DISABLE_ENTITY_SUBPROCESS = before, before_util, disabled
    end)
end)
