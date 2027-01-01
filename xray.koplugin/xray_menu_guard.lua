--[[
    xray_menu_guard.lua
    KOReader closed itself five times on 30 December 2026 with "readerconfig.lua:171: attempt to index
    field 'config_dialog' (a nil value)".

    One swipe can open its bottom menu twice, or leave it on screen while the book closes. KOReader
    remembers one menu only: closing the first forgets it, and closing the second stops KOReader.
    Here the menu opens once, and closing one that is already forgotten does nothing.
    This was a user patch, but the F-Droid version of KOReader does not run those.
]]

local M = {}

function M.install(ReaderConfig)
    if ReaderConfig == nil then
        local ok, module = pcall(require, "apps/reader/modules/readerconfig")
        ReaderConfig = ok and module or nil
    end
    if type(ReaderConfig) ~= "table" or type(ReaderConfig.onShowConfigMenu) ~= "function"
        or type(ReaderConfig.onCloseCallback) ~= "function" then return false end
    if ReaderConfig._xray_menu_guard or ReaderConfig._opens_once then return true end
    ReaderConfig._xray_menu_guard = true

    local show = ReaderConfig.onShowConfigMenu
    function ReaderConfig:onShowConfigMenu(...)
        if self.config_dialog then
            local ok, UIManager = pcall(require, "ui/uimanager")
            local shown = true
            if ok and UIManager.isWidgetShown then shown = UIManager:isWidgetShown(self.config_dialog) end
            if shown then return true end
        end
        return show(self, ...)
    end

    local closed = ReaderConfig.onCloseCallback
    function ReaderConfig:onCloseCallback(...)
        if not self.config_dialog then return end
        return closed(self, ...)
    end
    return true
end

return M
