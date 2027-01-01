--[[
    xray_library_copies.lua
    Maintenance: put back a copy of the library. The library makes one a day and keeps the last two
    (Store:dailyCopy). The present one is copied first, so going back can itself be undone.

    All the books go back together: they share their people. The book is then opened again, as
    everything on screen came from the library that was replaced.
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Library = require(plugin_path .. "xray_library")
local TextDialog = require(plugin_path .. "xray_text_dialog")

local M = {}

local function t(self, key, fallback)
    local value = self.loc and self.loc.t and self.loc:t(key)
    return value and value ~= "" and value ~= key and value or fallback
end
local function say(text) UIManager:show(InfoMessage:new{ text = text, timeout = 6 }) end

function M:showLibraryCopies()
    local copies = Library.available() and Library.copies() or {}
    if #copies == 0 then
        say(t(self, "copies_none", "No copy of the library has been made yet. One is made each day you read."))
        return false
    end
    local dialog
    local rows = {}
    for _, copy in ipairs(copies) do
        local reason = copy.before and "\n" .. t(self, "copies_before", "kept before the last time a copy was put back") or ""
        table.insert(rows, {{
            text = t(self, "copies_line", "%s · %d people, %d places, %d terms"):format(os.date("%d/%m/%Y %H:%M", copy.made_at), copy.people, copy.places, copy.terms) .. reason,
            callback = function()
                UIManager:close(dialog)
                self:confirmLibraryCopy(copy)
            end,
        }})
    end
    table.insert(rows, {{ text = t(self, "close", "Close"), callback = function() UIManager:close(dialog) end }})
    dialog = TextDialog.show{ title = t(self, "menu_library_copies", "Put back a copy of the library"), text = "", buttons = rows, plain = true }
    return true
end

function M:confirmLibraryCopy(copy)
    UIManager:show(require("ui/widget/confirmbox"):new{
        modal = true,
        text = t(self, "copies_confirm", "Put back the library of %s? What was learnt or corrected since, in every book, will go. The present library is copied first."):format(os.date("%d/%m/%Y %H:%M", copy.made_at)),
        ok_text = t(self, "copies_put_back", "Put back"),
        cancel_text = t(self, "cancel", "Cancel"),
        ok_callback = function() self:putLibraryCopyBack(copy) end,
    })
end

function M:putLibraryCopyBack(copy)
    -- What waits belongs to the library that is there now, and to its copy
    if self.cache_manager and self.cache_manager.flushAsyncSaves then self.cache_manager:flushAsyncSaves() end
    local done, why = Library.putBack(copy)
    if not done then
        if self.log then self:log("XRayPlugin: copy of the library not put back: " .. tostring(why)) end
        say(t(self, "copies_failed", "Nothing was changed: the copy cannot be read, or the present library could not be copied first."))
        return false
    end
    if self.log then self:log("XRayPlugin: a copy of the library was put back") end
    self._series_graph = nil
    if self.ui and self.ui.reloadDocument then UIManager:nextTick(function() self.ui:reloadDocument() end) end
    return true
end

return M
