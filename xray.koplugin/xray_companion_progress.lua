--[[
    xray_companion_progress.lua
    "Force Sync with X-Ray Companion": a two-way sync started by the reader, with a window
    that says what is happening. Automatic syncs run the same steps without a window.
]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local STEPS = {
    { id = "edits", key = "sync_step_edits", text = "Get the changes made on the website" },
    { id = "graph", key = "sync_step_graph", text = "Bring the family graph up to date" },
    { id = "prepare", key = "sync_step_prepare", text = "Prepare what you can see at this page" },
    { id = "send", key = "sync_step_send", text = "Send it to X-Ray Companion" },
}
local MARK = { done = "✓  ", active = "▸  ", failed = "✗  ", waiting = "·  " }

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

-- What went wrong, in words the reader can act on.
local function explain(self, reason)
    reason = tostring(reason or "")
    if reason:find("401", 1, true) then
        return t(self, "sync_error_token", "The server refused the token. Check it in X-Ray → X-Ray Companion.")
    end
    if reason:find("^http_%d") or reason:find("^%d%d%d$") then
        return t(self, "sync_error_server", "The server answered with an error (%s)."):format(reason:match("%d+"))
    end
    if reason == "no graph" or reason == "no_series" then
        return t(self, "sync_error_series", "This book is not part of a series X-Ray knows, so there is nothing to sync.")
    end
    return t(self, "sync_error_unreachable", "The server did not answer. Check the Wi-Fi and that X-Ray Companion is running.")
end

function M:companionSyncText(progress)
    local lines = { t(self, "sync_title", "Sync with X-Ray Companion"), "" }
    for _, step in ipairs(STEPS) do
        local state = progress.state[step.id] or "waiting"
        local line = MARK[state] .. t(self, step.key, step.text)
        if progress.detail[step.id] then line = line .. "\n      " .. progress.detail[step.id] end
        table.insert(lines, line)
    end
    if progress.result then
        table.insert(lines, "")
        table.insert(lines, progress.result)
    end
    return table.concat(lines, "\n")
end

-- The window is drawn again only when a step changes: an e-ink screen flashes each time.
local function show(self, progress)
    if progress.hidden or self.destroyed then return end
    if progress.dialog then UIManager:close(progress.dialog) end
    local dialog
    dialog = ButtonDialog:new{
        title = self:companionSyncText(progress),
        title_align = "left",
        dismissable = progress.result ~= nil,
        buttons = { { {
            text = progress.result and t(self, "close", "Close")
                or t(self, "sync_hide", "Continue in the background"),
            callback = function()
                progress.hidden = true
                UIManager:close(dialog)
            end,
        } } },
    }
    progress.dialog = dialog
    UIManager:show(dialog)
end

local function advance(self, progress, id, detail)
    for _, step in ipairs(STEPS) do
        if step.id == id then
            if progress.state[id] == "active" and progress.detail[id] == detail then return end
            progress.state[id], progress.detail[id] = "active", detail
            break
        end
        progress.state[step.id] = "done"
    end
    show(self, progress)
end

-- Called by the sync itself, see xray_companion.lua.
function M:noteSyncStep(id, info)
    local progress = self._sync_progress
    if not progress or progress.result then return end
    local detail
    if id == "send" and info then
        detail = t(self, "sync_detail_send", "%d people, up to chapter %s"):format(info.people or 0, tostring(info.chapter or "?"))
        progress.sent = info
    end
    advance(self, progress, id, detail)
end

local function finish(self, progress, ok, reason)
    if self._sync_progress == progress then self._sync_progress = nil end
    for _, step in ipairs(STEPS) do
        if ok then
            progress.state[step.id] = "done"
        elseif progress.state[step.id] == "active" then
            progress.state[step.id] = "failed"
        end
    end
    progress.result = ok and t(self, "sync_done", "Done. The website is up to date.") or explain(self, reason)
    show(self, progress)
end

function M:forceCompanionSync()
    if self.destroyed then return false end
    if self.isCompanionOn and not self:isCompanionOn() or self.isPaused and self:isPaused() then
        local paused = self.isPaused and self:isPaused()
        UIManager:show(require("ui/widget/infomessage"):new{ timeout = 5, text = paused
            and t(self, "switch_paused_no_sync", "X-Ray is paused. End the pause in its menu to exchange with the companion.")
            or t(self, "switch_companion_off_no_sync", "X-Ray Companion is switched off. Switch it on in its menu first.") })
        return false
    end
    if not self:companionConfigured() then
        self:showCompanionSettings()
        return false
    end
    if self._sync_progress then -- already running: show its window again
        self._sync_progress.hidden = nil
        show(self, self._sync_progress)
        return true
    end
    local progress = { state = {}, detail = {} }
    self._sync_progress = progress
    advance(self, progress, "edits")
    if not utils:isSilentNetworkAvailable() then
        finish(self, progress, false, "offline")
        return false
    end
    self:pullCompanionUpdates({
        silent = true,
        no_snapshot = true, -- sent below, with its own step
        on_edits = function(count, failed, clashes)
            local detail = count == 0 and t(self, "sync_detail_no_edits", "Nothing new")
                or t(self, "sync_detail_edits", "%d received"):format(count)
            if failed > 0 then
                detail = detail .. ", " .. t(self, "sync_detail_failed", "%d could not be applied (see the website)"):format(failed)
            end
            if (clashes or 0) > 0 then
                detail = detail .. ", " .. t(self, "sync_detail_clash", "%d also changed here: choose on the website"):format(clashes)
            end
            progress.detail.edits = detail
        end,
        on_done = function(ok, reason)
            if self.destroyed then return end
            -- "in_progress": an automatic check is already fetching them.
            if not ok and reason ~= "in_progress" then
                finish(self, progress, false, reason)
                return
            end
            self:scheduleCompanionSnapshot(function(sent, why)
                if not self.destroyed then finish(self, progress, sent, why) end
            end, { force = true })
        end,
    })
    return true
end

return M
