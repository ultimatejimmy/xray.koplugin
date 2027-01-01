require("spec/spec_helper")

describe("Opening the companion", function()
    local Open, UIManager, Device, shown, original, plugin

    before_each(function()
        package.loaded["xray_companion_open"] = nil
        Open = require("xray_companion_open")
        UIManager = require("ui/uimanager")
        Device = require("device")
        original = { show = UIManager.show, close = UIManager.close, input = Device.input,
            canOpenLink = Device.canOpenLink, openLink = Device.openLink }
        shown = {}
        UIManager.show = function(_, widget) table.insert(shown, widget) end
        UIManager.close = function(_, widget) widget.closed = true end
        plugin = setmetatable({
            companionLiveUrl = function() return "http://pc:3010/?token=abc&live=1" end,
            scheduleCompanionSync = function(self) self.synced = true end,
        }, { __index = Open })
    end)
    after_each(function()
        UIManager.show, UIManager.close = original.show, original.close
        Device.input, Device.canOpenLink, Device.openLink = original.input, original.canOpenLink, original.openLink
    end)

    local function press(dialog, label)
        for _, row in ipairs(dialog.buttons) do
            for _, button in ipairs(row) do
                if button.text == label then return button.callback() end
            end
        end
        error("no button " .. label)
    end

    it("copies the address and sends the current page, without making a file", function()
        plugin.exportCompanionZip = function() error("no file is needed here") end
        local copied
        Device.input = { setClipboardText = function(text) copied = text end }
        plugin:showCompanionAddress()
        assert.is_true(plugin.synced)
        press(shown[1], "Copy the address")
        assert.are.equal("http://pc:3010/?token=abc&live=1", copied)
    end)

    it("says so when no app can open the website, and keeps the code on screen", function()
        Device.canOpenLink = function() return true end
        Device.openLink = function() return false end
        plugin:showCompanionAddress()
        press(shown[1], "Open the website on this device")
        assert.is_nil(shown[1].closed)
        assert.truthy(shown[2].args.text:find("No app on this device", 1, true))
        Device.openLink = function() return true end
        press(shown[1], "Open the website on this device")
        assert.is_true(shown[1].closed)
    end)

    it("offers to open the website only on devices that can", function()
        Device.canOpenLink = function() return false end
        plugin:showCompanionAddress()
        assert.is_false(pcall(press, shown[1], "Open the website on this device"))
    end)

    it("explains the zip at once and makes it in the background", function()
        local rebuilt
        plugin.scheduleRebuildSeriesGraphFromCaches = function(_, done) rebuilt = done end
        plugin.exportCompanionZip = function(_, opts) assert.is_true(opts.rebuilt); return "/x/saga.zip" end
        assert.is_true(plugin:exportCompanionZipInBackground())
        assert.truthy(shown[1].title:find("family tree", 1, true))
        assert.is_false(plugin:exportCompanionZipInBackground()) -- one at a time
        rebuilt()
        assert.truthy(shown[2].title:find("/x/saga.zip", 1, true))
        plugin:exportCompanionZipInBackground()
        press(shown[3], "Continue in the background")
        plugin.exportCompanionZip = function() error("disk full") end
        rebuilt()
        assert.truthy(shown[4].args.text:find("disk full", 1, true))
    end)
end)
