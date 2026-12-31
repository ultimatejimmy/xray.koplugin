require("spec/spec_helper")

describe("KOReader's bottom menu", function()
    local Guard = require("xray_menu_guard")
    local UIManager = require("ui/uimanager")
    local Config, reader, stack, before

    before_each(function()
        stack, before = {}, UIManager.isWidgetShown
        UIManager.isWidgetShown = function(_, widget)
            for _, shown in ipairs(stack) do if shown == widget then return true end end
            return false
        end
        -- As in readerconfig.lua
        Config = {}
        function Config:onShowConfigMenu()
            local dialog = { panel_index = 2 }
            dialog.close = function() self:onCloseCallback() end
            self.config_dialog = dialog
            table.insert(stack, dialog)
            return true
        end
        function Config:onCloseCallback()
            self.last_panel_index = self.config_dialog.panel_index
            self.config_dialog = nil
        end
        reader = setmetatable({}, { __index = Config })
    end)
    after_each(function() UIManager.isWidgetShown = before end)

    it("stops KOReader when it is opened twice, without the guard", function()
        reader:onShowConfigMenu()
        reader:onShowConfigMenu()
        stack[1].close()
        assert.is_false(pcall(stack[2].close))
    end)

    it("opens once and closes in peace with it", function()
        assert.is_true(Guard.install(Config))
        assert.is_true(Guard.install(Config)) -- a second book in the same session
        reader:onShowConfigMenu()
        assert.is_true(reader:onShowConfigMenu())
        assert.are.equal(1, #stack)
        stack[1].close()
        assert.are.equal(2, reader.last_panel_index)
        stack[1].close() -- left on screen while the book closed
        reader:onShowConfigMenu()
        assert.are.equal(2, #stack)
        stack = {} -- gone without telling: the menu must still open
        reader:onShowConfigMenu()
        assert.are.equal(1, #stack)
    end)

    it("does nothing to a KOReader that works in another way", function()
        assert.is_false(Guard.install({}))
    end)
end)
