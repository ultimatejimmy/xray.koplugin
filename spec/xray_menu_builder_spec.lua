require("spec/spec_helper")

local MenuBuilder = require("xray_menu_builder")

describe("xray_menu_builder", function()
    local plugin

    before_each(function()
        plugin = {
            loc = { t = function(_, key) return key end },
            ai_helper = { settings = { series_context_enabled = true } },
            hasXRayData = function() return true end,
            updateFromAI = function() end,
            fetchFromAI = function() end,
            startFullBookPreGeneration = function() end,
            showCharacters = function() end,
            showTimeline = function() end,
            showHistoricalFigures = function() end,
            showLocations = function() end,
            showTerms = function() end,
            showImages = function() end,
            showAuthorInfo = function() end,
            showAbout = function() end,
        }
        for k, v in pairs(MenuBuilder) do plugin[k] = v end
        _G.ui_tracker.last_shown = nil
        _G.ui_tracker.shown = {}
    end)

    local function texts(items)
        local out = {}
        for _, item in ipairs(items) do
            local text = item.text
            if item.text_func then text = item.text_func() end
            table.insert(out, text)
        end
        return out
    end

    local function contains(list, value)
        for _, item in ipairs(list) do
            if item == value then return true end
        end
        return false
    end

    it("offers one AI scan entry, the series and the companion on the main menu", function()
        plugin.getForceScanMenuText = function() return "force_scan_menu" end
        local labels = texts(plugin:getSubMenuItems())
        for _, key in ipairs({ "force_scan_menu", "menu_series", "X-Ray Companion" }) do
            assert.is_true(contains(labels, key))
        end
        for _, key in ipairs({ "Open X-Ray Companion", "menu_this_book", "menu_scan_help", "menu_update_xray", "menu_pregenerate_book" }) do
            assert.is_false(contains(labels, key))
        end
    end)

    it("keeps only series matters in the series menu", function()
        local series = texts(plugin:getSeriesMenuItems())
        assert.are.equal("menu_manage_series", series[1])
        assert.are.equal(5, #series)
        for _, key in ipairs({ "graph_import_map", "graph_analyze", "companion_settings", "companion_sync_settings" }) do
            assert.is_false(contains(series, key))
        end
        plugin._graph_analyze_job = { paused = true }
        plugin.getGraphAnalyzeProgressText = function() return "paused job" end
        assert.is_true(contains(texts(plugin:getSeriesMenuItems()), "paused job"))
    end)

    it("keeps every companion option in one submenu right under the series", function()
        local items, companion = plugin:getSubMenuItems(), nil
        for i, item in ipairs(items) do
            if item.text == "X-Ray Companion" then
                companion = item
                assert.are.equal("menu_series", items[i - 1].text)
                assert.is_true(items[i - 1].separator and item.separator)
            elseif item.text == "menu_settings" then
                for _, sub in ipairs(item.sub_item_table) do
                    assert.is_false(contains(texts(sub.sub_item_table or {}), "X-Ray Companion"))
                end
            end
        end
        assert.is_not_nil(companion)
        for _, name in ipairs({ "xray_companion", "xray_switches" }) do
            for k, v in pairs(require(name)) do plugin[k] = v end
        end
        plugin.ai_helper.settings.companion_pull_interval = 120
        local labels = texts(companion.sub_item_table_func())
        assert.are.equal(6, #labels)
        assert.are.equal("Use X-Ray Companion", labels[1])
        assert.are.equal("Open X-Ray Companion", labels[2])
        assert.are.equal("Force Sync with X-Ray Companion", labels[3])
        assert.truthy(labels[5]:find("2 min", 1, true))
        plugin.getForceScanMenuText = function() return "force_scan_menu" end
        assert.is_true(contains(texts(items), "Pause X-Ray"))
    end)

    describe("Force AI scan", function()
        local scans
        before_each(function()
            for k, v in pairs(require("xray_scan_dialog")) do plugin[k] = v end
            scans = {}
            plugin.scanRangeChapters = function(_, range)
                return ({ new = {}, unscanned = {}, current = { {} }, next = { {} }, remaining = { {}, {}, {}, {} }, read = { {}, {} } })[range]
            end
            plugin.forceScanChapterAndRelations = function(_, range, only) table.insert(scans, { range, only }) end
            plugin.updateFromAI = function() table.insert(scans, { "update" }) end
            plugin.startFullBookPreGeneration = function() table.insert(scans, { "book" }) end
        end)
        local function buttons()
            return _G.ui_tracker.last_shown.args.buttons
        end

        it("asks what to look for, then where", function()
            plugin:showForceScanDialog()
            buttons()[1][1].callback() -- characters off
            buttons()[3][1].callback() -- places off
            buttons()[4][2].callback()
            assert.is_false(buttons()[1][1].enabled) -- no new pages
            assert.is_false(buttons()[4][1].enabled) -- every chapter ahead is scanned
            assert.truthy(buttons()[5][1].text:find("to check and fix it — 2 chapters", 1, true))
            assert.truthy(buttons()[6][1].text:find("about 2 AI requests", 1, true))
            buttons()[2][1].callback()
            assert.are.equal("current", scans[1][1])
            assert.is_true(scans[1][2].terms)
            assert.is_nil(scans[1][2].characters)
        end)

        it("does not continue with nothing selected", function()
            plugin:showForceScanDialog({})
            buttons()[4][2].callback()
            assert.are.equal("InfoMessage", _G.ui_tracker.last_shown.type)
        end)

        it("keeps the complete scan when everything is selected", function()
            plugin:showForceScanDialog()
            buttons()[4][2].callback()
            buttons()[6][1].callback()
            assert.are.equal("book", scans[1][1])
        end)

        it("offers the next chapter not scanned yet", function()
            plugin.scanRangeChapters = function(_, range) return range == "unscanned" and { {} } or {} end
            plugin:showForceScanDialog()
            buttons()[4][2].callback()
            buttons()[4][1].callback()
            assert.are.equal("unscanned", scans[1][1])
            assert.is_nil(scans[1][2])
        end)
    end)
end)
