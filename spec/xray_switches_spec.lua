require("spec/spec_helper")

describe("pause and companion switches", function()
    local Switches = require("xray_switches")
    local Companion = require("xray_companion")
    local UIManager = require("ui/uimanager")
    local before_schedule, tasks

    before_each(function()
        tasks, before_schedule = {}, UIManager.scheduleIn
        UIManager.scheduleIn = function(_, delay, work) table.insert(tasks, work) end
    end)
    after_each(function() UIManager.scheduleIn = before_schedule end)

    local function plugin()
        local class = { calls = {} }
        for _, name in ipairs({ "schedulePrefetchHorizon", "scanBookForEntities", "scanBookForUnits", "_drawEntityUnderlines", "_handleUnitTap",
            "onPageUpdate", "loadEntityCache", "loadUnitCache", "runPendingRebuilds", "stopCompanionPolling", "startCompanionPolling",
            "scheduleCompanionSync", "cancelSequentialChapterScan", "clearPendingBackgroundFetch" }) do
            class[name] = function(self, first) table.insert(self.calls, name .. (first ~= nil and "=" .. tostring(first) or "")) return true end
        end
        class.companionAutoPullEnabled = function() return true end
        class.companionSettings, class.companionConfigured = Companion.companionSettings, Companion.companionConfigured
        for k, v in pairs(Switches) do class[k] = v end
        Switches.guardAutomaticWork(class)
        local saved = {}
        return setmetatable({ calls = {}, last_pageno = 12, ui = { document = {} }, log = function() end, saved = saved, is_sequential_scan_active = true,
            ai_helper = { settings = { companion_url = "http://server", companion_token = "secret", entity_footnotes_enabled = true },
                saveSettings = function(_, patch) for k, v in pairs(patch) do saved[k] = v end end } }, { __index = class })
    end
    local function said(p) return table.concat(p.calls, " ") end

    it("stops what starts by itself, not what the reader asks for", function()
        local p = plugin()
        assert.is_true(p:schedulePrefetchHorizon(2))
        p:setPaused(true)
        assert.is_true(p.saved.paused)
        assert.is_truthy(said(p):find("cancelSequentialChapterScan=true", 1, true)) -- the answer is kept
        assert.is_truthy(said(p):find("stopCompanionPolling", 1, true))
        p.calls = {}
        p:schedulePrefetchHorizon(2)
        p:scanBookForEntities()
        p:_drawEntityUnderlines()
        assert.is_false(p:_handleUnitTap({}))
        assert.are.equal("", said(p))
        p:scanBookForEntities(true)
        assert.are.equal("scanBookForEntities=true", said(p))
        assert.is_false(p:companionConfigured())
    end)

    it("takes up everything again", function()
        local p = plugin()
        p:setPaused(true)
        p.calls = {}
        p:setPaused(false)
        for _, work in ipairs(tasks) do work() end
        for _, name in ipairs({ "loadEntityCache", "scanBookForEntities", "loadUnitCache", "scanBookForUnits", "onPageUpdate=12", "runPendingRebuilds", "scheduleCompanionSync" }) do
            assert.is_truthy(said(p):find(name, 1, true), name)
        end
        assert.is_true(p:companionConfigured())
    end)

    it("does not start again when paused in the meantime, or in another book", function()
        local p = plugin()
        p:setPaused(false)
        p.calls = {}
        p.ai_helper.settings.paused = true
        for _, work in ipairs(tasks) do work() end
        p.ai_helper.settings.paused, p.ui = false, { document = {} }
        for _, work in ipairs(tasks) do work() end
        assert.are.equal("", said(p))
    end)

    it("switches the companion off and on, and keeps its address", function()
        local p = plugin()
        assert.is_true(p:isCompanionOn())
        p:setCompanionOn(false)
        assert.is_false(p:companionConfigured())
        assert.are.equal("http://server", p:companionSettings().url)
        assert.is_true(p:schedulePrefetchHorizon())
        p:setCompanionOn(true)
        assert.is_true(p:companionConfigured())
        assert.is_true(p.saved.companion_enabled)
    end)

    it("guards functions that the plugin really has", function()
        local sources = {}
        for _, name in ipairs({ "main", "xray_booktype", "xray_rich_fields", "xray_graph_ui", "xray_entity_rebuild", "xray_series_scan", "xray_graph_analyze",
            "xray_timeline_summary", "xray_series_ui", "xray_ui", "xray_fetch", "xray_reading_position", "xray_entityscanner", "xray_unitscanner", "xray_switches" }) do
            local file = io.open("xray.koplugin/" .. name .. ".lua", "rb")
            sources[name] = file:read("*a")
            file:close()
        end
        local list = sources.xray_switches:match("local AUTOMATIC = {(.-)\n}")
        for name in list:gmatch('"([%w_]+)"') do
            local known = false
            for _, text in pairs(sources) do known = known or text:find("function [%w]+:" .. name .. "%(") ~= nil end
            assert.is_true(known, name)
        end
    end)
end)
