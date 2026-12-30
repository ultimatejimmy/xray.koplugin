--[[
    xray_companion_open.lua
    "Open X-Ray Companion": the address of the website as a QR code, ready to scan or copy.
    "Export companion zip" (Maintenance): the same data in a file, made in the background.
]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local SeriesGraph = require(plugin_path .. "xray_series_graph")

local M = {}

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

local function notify(text)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = 5 })
end

function M:companionAddress()
    local live = self.companionLiveUrl and self:companionLiveUrl()
    if live then return live, true end
    return SeriesGraph.SITE_URL, false
end

-- QR code, explanation and address: side by side when the screen is wide, so that the
-- buttons still fit under them.
local function addressWidget(address, text, width)
    local Blitbuffer = require("ffi/blitbuffer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local QRWidget = require("ui/widget/qrwidget")
    local Screen = require("device").screen
    local Size = require("ui/size")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")

    local wide = Screen:getWidth() > Screen:getHeight()
    local side = math.floor(math.min(width * (wide and 0.45 or 0.9), Screen:getHeight() * (wide and 0.5 or 0.4)))
    -- Phones need a white border around the code, also in night mode.
    local code = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = Size.padding.large,
        QRWidget:new{ text = address, width = side, height = side, scale_factor = 1 },
    }
    local gap = Size.padding.fullscreen
    local text_width = wide and width - code:getSize().w - gap or width
    local words = VerticalGroup:new{
        align = "left",
        TextBoxWidget:new{ text = text, width = text_width, face = Font:getFace("smallinfofont") },
        VerticalSpan:new{ width = gap },
        TextBoxWidget:new{ text = address, width = text_width, face = Font:getFace("xx_smallinfofont") },
    }
    if wide then
        return HorizontalGroup:new{ align = "center", code, HorizontalSpan:new{ width = gap }, words }
    end
    return VerticalGroup:new{
        align = "center",
        CenterContainer:new{ dimen = Geom:new{ w = width, h = code:getSize().h }, code },
        words,
    }
end

function M:copyCompanionAddress(address)
    local ok, copied = pcall(function()
        require("device").input.setClipboardText(address)
        return true
    end)
    if ok and copied then
        notify(t(self, "companion_address_copied", "Address copied."))
    else
        notify(t(self, "companion_address_not_copied", "This device could not copy the address."))
    end
end

-- Android says yes to every link, then opens nothing when no app is a browser.
function M:openCompanionSite(address)
    local ok, opened = pcall(function() return require("device"):openLink(address) end)
    if ok and opened ~= false then return true end
    notify(t(self, "companion_no_browser",
        "No app on this device can open the website. Scan the QR code with your phone, or copy the address."))
    return false
end

function M:showCompanionAddress()
    local address, live = self:companionAddress()
    local text = live
        and t(self, "companion_scan", "Scan this code with your phone, or open the address on any device on the same network.\n\nIt contains your private key: share it only with people you trust.")
        or t(self, "companion_scan_no_server", "No companion server is set up. Scan this code to open the public website, then load the file made by Maintenance → Export companion zip.")

    local dialog
    local buttons = { { {
        text = t(self, "companion_copy_address", "Copy the address"),
        callback = function() self:copyCompanionAddress(address) end,
    } } }
    local ok, Device = pcall(require, "device")
    if ok and Device.canOpenLink and Device:canOpenLink() then
        table.insert(buttons, { {
            text = t(self, "companion_open_site", "Open the website on this device"),
            callback = function()
                if self:openCompanionSite(address) then UIManager:close(dialog) end
            end,
        } })
    end
    table.insert(buttons, { {
        text = t(self, "close", "Close"),
        callback = function() UIManager:close(dialog) end,
    } })

    dialog = ButtonDialog:new{ width = math.floor(require("device").screen:getWidth() * 0.9), buttons = buttons }
    local drawn, widget = pcall(function()
        return addressWidget(address, text, dialog:getAddedWidgetAvailableWidth())
    end)
    if drawn then
        dialog:addWidget(widget)
    else -- no QR code on this KOReader: the address alone still helps
        dialog = ButtonDialog:new{ title = text .. "\n\n" .. address, buttons = buttons }
    end
    UIManager:show(dialog)
    -- Whoever opens the site wants the current page: send it like a page turn does.
    if live and self.scheduleCompanionSync then self:scheduleCompanionSync() end
end

function M:exportCompanionZipInBackground()
    if self._companion_zip_running then return false end
    self._companion_zip_running = true
    local dialog
    local about = t(self, "companion_zip_about",
        "This file lets you open your series on the website without a server. It holds, up to the page you have reached:\n\n• the family tree (.ged)\n• the characters, places and chapter timelines (.xray.json)\n• the series, volume and page it was made at (manifest.json)")
    local function show(status, button)
        if dialog then UIManager:close(dialog) end
        dialog = ButtonDialog:new{
            title = t(self, "companion_export_zip", "Export companion zip") .. "\n\n" .. about .. "\n\n" .. status,
            title_align = "left",
            buttons = { { { text = button, callback = function()
                UIManager:close(dialog)
                dialog = nil
            end } } },
        }
        UIManager:show(dialog)
    end
    show(t(self, "companion_zip_running", "Preparing the file… You can keep reading meanwhile."),
        t(self, "sync_hide", "Continue in the background"))

    self:scheduleRebuildSeriesGraphFromCaches(function()
        self._companion_zip_running = nil
        if self.destroyed then return end
        local ran, path, err = pcall(function() return self:exportCompanionZip({ rebuilt = true }) end)
        local status
        if ran and path then
            status = t(self, "companion_zip_saved", "Companion zip saved to:\n%s"):format(path)
        else
            status = t(self, "graph_export_failed", "Could not export the GEDCOM file: %s"):format(tostring(err or path))
        end
        if dialog then show(status, t(self, "close", "Close")) else notify(status) end
    end)
    return true
end

return M
