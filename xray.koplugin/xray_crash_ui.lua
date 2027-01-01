-- Shows the errors kept by xray_crash_recorder.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local UIManager = require("ui/uimanager")
local Recorder = require(plugin_path .. "xray_crash_recorder")

local M = {}

local function t(self, key, fallback)
    local value = self.loc and self.loc.t and self.loc:t(key)
    return value and value ~= "" and value ~= key and value or fallback
end

local function position(self)
    local document = self.ui and self.ui.document
    local ok, pages = pcall(function() return document:getPageCount() end)
    local Screen = require("device").screen
    return string.format("Page: %s of %s, screen %dx%d", tostring(self.last_pageno), tostring(ok and pages or "?"),
        Screen:getWidth(), Screen:getHeight())
end

function M:startCrashRecorder()
    local ok, err = pcall(function()
        local ok_meta, meta = pcall(dofile, tostring(self.path) .. "/_meta.lua")
        local ok_log, Logger = pcall(require, plugin_path .. "xray_logger")
        if ok_log and type(Logger) == "table" then Logger.on_line = Recorder.noteLog end
        pcall(function() require(plugin_path .. "xray_menu_guard").install() end)
        Recorder.install(UIManager, {
            version = ok_meta and type(meta) == "table" and meta.version or nil,
            context = function() return position(self) end,
            on_survived = function(report)
                UIManager:nextTick(function()
                    if not self.destroyed then self:showCrash(report, t(self, "crash_survived", "X-Ray met an error and carried on.")) end
                end)
            end,
        })
    end)
    if not ok then self:log("XRayPlugin: errors will not be recorded: " .. tostring(err)) end
end

function M:showCrash(report, title)
    if self._crash_dialog then return end
    local ButtonDialog = require("ui/widget/buttondialog")
    local where, message = Recorder.summary(report)
    local dialog
    local function close()
        UIManager:close(dialog)
        self._crash_dialog = nil
    end
    dialog = ButtonDialog:new{
        modal = true,
        title = title .. "\n\n" .. tostring(where) .. "\n" .. tostring(message):sub(1, 300),
        tap_close_callback = function() self._crash_dialog = nil end,
        buttons = {{
            { text = t(self, "crash_details", "Details"), callback = function() close() self:showCrashText(report) end },
            { text = t(self, "close", "Close"), callback = close },
        }},
    }
    self._crash_dialog = dialog
    UIManager:show(dialog)
end

function M:showCrashText(text)
    UIManager:show(require("ui/widget/textviewer"):new{ title = t(self, "menu_view_crashes", "View errors"), text = text })
end

function M:offerLastCrash()
    local report = Recorder.takeUnseen()
    if report then self:showCrash(report, t(self, "crash_closed", "KOReader closed because of an error.")) end
end

-- The newest first
function M:showCrashReports()
    local list, newest_first = Recorder.reports(), {}
    for i = #list, 1, -1 do newest_first[#newest_first + 1] = list[i] end
    if #newest_first == 0 then
        UIManager:show(require("ui/widget/infomessage"):new{ text = t(self, "crash_none", "No error has been recorded."), timeout = 4 })
        return
    end
    self:showCrashText(table.concat(newest_first))
end

return M
