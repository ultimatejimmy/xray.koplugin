--[[
    xray_switches.lua
    Two switches of the menu, both kept from one book and one start to the next.

    Pause: nothing starts by itself any more. No underlines, no analysis, no check, no exchange with
    the companion. What the reader asks for from the menu still works.
    Companion: every exchange with the website stops. Its address and token stay.
]]

local UIManager = require("ui/uimanager")

local M = {}

-- What starts without being asked. New automatic work belongs in this list.
local AUTOMATIC = {
    "schedulePrefetchHorizon", "scheduleBackgroundCatchUp", "triggerBackgroundMergeFetch", "triggerBookTypeDetection",
    "applyPendingChapterRichFields", "scheduleReadingEnrichment", "refreshCompanionRelationsOnChapterChange", "runPendingRebuilds",
    "onSeriesScanReaderReady", "onGraphAnalyzeReaderReady", "onTimelineReaderReady", "onTimelineResume",
    "checkSeriesContext", "checkBookLanguageMatch", "checkWeeklyUpdate", "considerReadingQuestion",
    "scanBookForEntities", "scanBookForUnits", -- the menu asks with `force`
    "_drawEntityUnderlines", "_drawUnitUnderlines", "_handleEntityTap", "_handleUnitTap",
}
local FORCED = { scanBookForEntities = true, scanBookForUnits = true }

local function settings_of(self)
    return self.ai_helper and self.ai_helper.settings or {}
end

local function save(self, key, value)
    local settings = settings_of(self)
    settings[key] = value
    if self.ai_helper and self.ai_helper.saveSettings then self.ai_helper:saveSettings({ [key] = value }) end
end

function M:isPaused()
    return settings_of(self).paused == true
end

function M:isCompanionOn()
    return settings_of(self).companion_enabled ~= false
end

-- One place for the pause, in front of each automatic function of the plugin
function M.guardAutomaticWork(plugin)
    for _, name in ipairs(AUTOMATIC) do
        local work = plugin[name]
        if type(work) == "function" then
            plugin[name] = function(self, first, ...)
                if self.isPaused and self:isPaused() and not (FORCED[name] and first) then return false end
                return work(self, first, ...)
            end
        end
    end
end

local function redraw(self)
    self._entity_box_cache_sig, self._box_cache_sig, self._entity_underline_page_stash = nil, nil, nil
    self.entity_boxes, self.unit_conversion_boxes = nil, nil
    local view = self.ui and self.ui.view
    UIManager:setDirty(view and view.dialog or nil, "ui")
end

local function later(self, delay, name, ...)
    local document, args = self.ui and self.ui.document, { ... }
    UIManager:scheduleIn(delay, function()
        if self.destroyed or not self.ui or self.ui.document ~= document or not document or self:isPaused() then return end
        if self[name] then pcall(self[name], self, unpack(args)) end
    end)
end

local function start_companion(self)
    if self.companionAutoPullEnabled and self:companionAutoPullEnabled() and self.startCompanionPolling then self:startCompanionPolling() end
    if self.scheduleCompanionSync then self:scheduleCompanionSync() end
end

function M:setPaused(paused)
    save(self, "paused", paused and true or false)
    if self.log then self:log("XRayPlugin: " .. (paused and "paused by the reader" or "no longer paused")) end
    if paused then
        -- An answer already paid for is kept for later
        if self.is_sequential_scan_active and self.cancelSequentialChapterScan then self:cancelSequentialChapterScan(true) end
        if self.clearPendingBackgroundFetch then self:clearPendingBackgroundFetch() end
        if self.stopCompanionPolling then self:stopCompanionPolling() end
    else
        local settings = settings_of(self)
        if settings.entity_footnotes_enabled == true then
            later(self, 0.2, "loadEntityCache")
            later(self, 5, "scanBookForEntities")
        end
        if settings.unit_converter_enabled ~= false then
            later(self, 0.4, "loadUnitCache")
            if settings.unit_auto_scan_enabled ~= false then later(self, 8, "scanBookForUnits") end
        end
        if self.last_pageno then later(self, 1, "onPageUpdate", self.last_pageno) end
        later(self, 12, "runPendingRebuilds")
        if settings.series_context_enabled == true then later(self, 15, "checkSeriesContext") end
        start_companion(self)
    end
    redraw(self)
end

function M:setCompanionOn(on)
    save(self, "companion_enabled", on and true or false)
    if self.log then self:log("XRayPlugin: companion switched " .. (on and "on" or "off")) end
    if on then start_companion(self) elseif self.stopCompanionPolling then self:stopCompanionPolling() end
end

return M
