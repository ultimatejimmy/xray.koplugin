-- spec_helper.lua
-- Unit scanner must not fork during tests
_G.XRAY_DISABLE_UNIT_SUBPROCESS = true
-- The mock scheduleIn runs callbacks at once, so a real forked child would be polled recursively
_G.XRAY_DISABLE_GATE_SUBPROCESS = true
-- Mention scans and highlights run in-process unless a spec opts in to a fake fork
_G.XRAY_DISABLE_MENTION_SUBPROCESS = true
package.path = package.path .. ";xray.koplugin/?.lua"
package.path = package.path .. ";/home/jpautz/.luarocks/share/lua/5.1/?.lua"
package.path = package.path .. ";/home/jpautz/.luarocks/share/lua/5.1/?/init.lua"

-- Mocking KOReader environment
package.loaded["device"] = {
    getModel = function() return "K5" end,
    isAndroid = function() return false end,
    isKindle = function() return true end,
    isPocketBook = function() return false end,
    isKobo = function() return false end,
    isKoboV2 = function() return false end,
    isTouchDevice = function() return true end,
    screen = {
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
        scaleBySize = function(a, b) return b or a end,
    }
}

package.loaded["docsettings"] = {
    getSidecarDir = function(_, book_path) return book_path .. ".sdr" end
}

package.loaded["lfs"] = {
    attributes = function(path, req) 
        if not path then return nil end
        if path:match("%.sdr$") or path:match("%.sdr/$") then
            return { mode = "directory", modification = 123456789 }
        end
        local ok_dir = os.execute("test -d '" .. tostring(path):gsub("'", "'\\''") .. "' 2>/dev/null")
        if ok_dir == 0 or ok_dir == true then
            return { mode = "directory", modification = 123456789 }
        end
        local f = io.open(path, "r")
        if f then
            local sz = f:seek("end") or 0
            f:close()
            return { mode = "file", size = sz, modification = 123456789 }
        end
        return nil
    end,
    dir = function(path)
        local pipe = io.popen("ls -a1 '" .. tostring(path):gsub("'", "'\\''") .. "' 2>/dev/null")
        if not pipe then
            return function() return nil end
        end
        return function()
            local line = pipe:read("*line")
            if not line then
                pipe:close()
                return nil
            end
            return line
        end
    end,
    mkdir = function() return true end
}
package.loaded["libs/libkoreader-lfs"] = package.loaded["lfs"]

package.loaded["logger"] = {
    info = function(...) end,
    warn = function(...) end,
    err = function(...) end,
    error = function(...) end,
    debug = function(...) end
}

package.loaded["xray_logger"] = {
    init = function(...) end,
    log = function(...) end,
    info = function(...) end,
    warn = function(...) end,
    err = function(...) end,
    error = function(...) end,
}

package.loaded["datastorage"] = {
    getSettingsDir = function() return "/tmp/koreader/settings" end,
    getDataDir = function() return "/tmp/koreader/data" end
}

-- UI tracking for testing
_G.ui_tracker = {
    shown = {},
    last_shown = nil,
    last_refreshtype = nil,
    closed = {}
}

package.loaded["ui/uimanager"] = {
    show = function(self, widget, refreshtype, region, x, y)
        local w = type(self) == "table" and widget or self
        local rtype = type(self) == "table" and refreshtype or nil
        local posX = type(self) == "table" and x or refreshtype
        local posY = type(self) == "table" and y or region
        if w and type(w.onShow) == "function" then
            pcall(function() w:onShow() end)
        end
        table.insert(_G.ui_tracker.shown, w)
        _G.ui_tracker.last_shown = w
        _G.ui_tracker.last_refreshtype = rtype
        _G.ui_tracker.last_show_x = posX
        _G.ui_tracker.last_show_y = posY
    end,
    close = function(a, b)
        local w = b or a
        table.insert(_G.ui_tracker.closed, w)
    end,
    scheduleIn = function(a, b, c)
        if type(a) == "function" then a()
        elseif type(b) == "function" then b()
        elseif type(c) == "function" then c() end
    end,
    nextTick = function(a, b)
        local f = b or a
        if type(f) == "function" then f() end
    end,
    unschedule = function(self, action) end,
    setDirty = function() end,
    forceRePaint = function() end,
    getTime = function() return 0 end,
}
package.loaded["ui/widget/infomessage"] = {
    new = function(a, b) return { type = "InfoMessage", args = b or a } end
}
package.loaded["ui/widget/notification"] = {
    new = function(a, b) return { type = "Notification", args = b or a } end
}
package.loaded["ui/widget/progressbardialog"] = {
    new = function(a, b)
        local dialog = { type = "ProgressBarDialog", args = b or a }
        dialog.show = function() end
        dialog.close = function() end
        dialog.reportProgress = function() end
        return dialog
    end
}
package.loaded["ui/widget/buttondialog"] = {
    new = function(a, b) 
        local args = b or a or {}
        local dialog = { type = "ButtonDialog", args = args }
        for k, v in pairs(args) do dialog[k] = v end
        dialog.getSize = function() return { w = 800, h = 100 } end
        return dialog
    end
}
package.loaded["ui/widget/confirmbox"] = {
    new = function(a, b) return { type = "ConfirmBox", args = b or a } end
}
package.loaded["ui/widget/textviewer"] = {
    new = function(a, b) return { type = "TextViewer", args = b or a } end
}
package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(a, b)
        local args = b or a
        return { type = "ScrollHtmlWidget", args = args, html_body = args and args.html_body }
    end
}
package.loaded["ui/widget/htmlboxwidget"] = {
    new = function(a, b)
        local args = b or a or {}
        local box = { type = "HtmlBoxWidget", args = args, dimen = args.dimen, page_count = 1 }
        box.setContent = function(self, body, css, default_font_size)
            self.html_body = body
            self.css = css
            self.default_font_size = default_font_size
        end
        box.getSinglePageHeight = function() return 40 end
        return box
    end
}
package.loaded["ui/widget/menu"] = {
    new = function(a, b) return { type = "Menu", args = b or a } end
}
package.loaded["ui/widget/menuitem"] = {
    onFocus = function(self) return true end,
    onUnfocus = function(self) return true end,
}
package.loaded["ui/widget/imagewidget"] = {
    new = function(a, b) 
        local iw = { type = "ImageWidget", args = b or a }
        iw.getSize = function() return { w = (b or a or {}).width or 200, h = (b or a or {}).height or 200 } end
        iw.paintTo = function() end
        return iw
    end
}
package.loaded["ui/renderimage"] = {
    renderImageFile = function() return nil end,
    scaleBlitBuffer = function() return nil end,
}
package.loaded["ui/widget/verticalgroup"] = {
    new = function(a, b) return { type = "VerticalGroup", args = b or a, getSize = function() return { w = 400, h = 40 } end } end
}
package.loaded["ui/widget/verticalspan"] = {
    new = function(a, b) return { type = "VerticalSpan", args = b or a, getSize = function() return { w = 0, h = (b or a or {}).width or 0 } end } end
}
package.loaded["ui/widget/widget"] = (function()
    local klass = {}
    klass.extend = function(self, prototype)
        prototype = prototype or {}
        prototype.new = function(cls, args)
            local instance = {}
            for k, v in pairs(prototype) do instance[k] = v end
            for k, v in pairs(args or {}) do instance[k] = v end
            return instance
        end
        return prototype
    end
    klass.new = function(self, args)
        return klass:extend(args):new()
    end
    return klass
end)()
package.loaded["ui/widget/widgetcontainer"] = {
    new = function(a, b) return { type = "WidgetContainer", args = b or a } end
}
package.loaded["ui/widget/container/framecontainer"] = {
    new = function(a, b) 
        local fc = { type = "FrameContainer", args = b or a }
        local args = b or a or {}
        for k, v in pairs(args) do fc[k] = v end
        fc.getSize = function(self)
            local content = self[1] or (self.args and self.args[1])
            if not content then
                error("FrameContainer:getSize called on FrameContainer with no children!")
            end
            return { w = 800, h = 300 }
        end
        fc.paintTo = function(self, bb, x, y)
            local content = self[1] or (self.args and self.args[1])
            if content and content.paintTo then
                content:paintTo(bb, x, y)
            end
        end
        return fc
    end
}
package.loaded["ui/widget/container/alphacontainer"] = {
    new = function(a, b)
        local ac = { type = "AlphaContainer", args = b or a }
        ac.getSize = function() return { w = 800, h = 800 } end
        ac.paintTo = function() end
        ac.onCloseWidget = function() end
        return ac
    end
}
package.loaded["ui/widget/container/centercontainer"] = {
    new = function(a, b) 
        local cc = { type = "CenterContainer", args = b or a }
        cc.getSize = function() return { w = 800, h = 600 } end
        return cc
    end
}
package.loaded["ui/widget/container/leftcontainer"] = {
    new = function(a, b) 
        local lc = { type = "LeftContainer", args = b or a }
        lc.getSize = function() return { w = 400, h = 600 } end
        return lc
    end
}
package.loaded["ui/widget/container/rightcontainer"] = {
    new = function(a, b) 
        local rc = { type = "RightContainer", args = b or a }
        rc.getSize = function() return { w = 400, h = 600 } end
        return rc
    end
}
package.loaded["ui/widget/container/bottomcontainer"] = {
    new = function(a, b) 
        local args = b or a or {}
        local bc = { type = "BottomContainer", args = args }
        for k, v in pairs(args) do bc[k] = v end
        bc.getSize = function() return { w = 800, h = 100 } end
        bc.handleEvent = function(s, ev)
            if s.propagateEvent then return s:propagateEvent(ev) end
            for i = 1, #s do
                if s[i] and s[i].handleEvent and s[i]:handleEvent(ev) then return true end
            end
            return false
        end
        return bc
    end
}
package.loaded["ui/widget/overlapgroup"] = {
    new = function(a, b) 
        local args = b or a or {}
        local og = { type = "OverlapGroup", args = args }
        for k, v in pairs(args) do og[k] = v end
        og.getSize = function() return { w = 800, h = 600 } end
        og.handleEvent = function(s, ev)
            if s.propagateEvent then return s:propagateEvent(ev) end
            for i = 1, #s do
                if s[i] and s[i].handleEvent and s[i]:handleEvent(ev) then return true end
            end
            return false
        end
        return og
    end
}
package.loaded["ui/widget/container/movablecontainer"] = {
    new = function(a, b) return { type = "MovableContainer", args = b or a } end
}
package.loaded["ui/widget/container/widgetcontainer"] = {
    new = function(a, b) return { type = "WidgetContainer", args = b or a } end
}
package.loaded["ui/widget/container/inputcontainer"] = (function()
    local klass = {}
    klass.extend = function(self, prototype)
        prototype = prototype or {}
        prototype.new = function(cls, args)
            args = args or {}
            local instance = {}
            for k, v in pairs(prototype) do instance[k] = v end
            for k, v in pairs(args) do instance[k] = v end
            instance.type = "InputContainer"
            if instance.init then instance:init() end
            return instance
        end
        return prototype
    end
    klass.handleEvent = function(s, ev)
        if s.propagateEvent and s:propagateEvent(ev) then return true end
        for i = 1, #s do
            if s[i] and s[i].handleEvent and s[i]:handleEvent(ev) then return true end
        end
        return false
    end
    klass.new = function(self, args)
        return klass:extend(args):new()
    end
    return klass
end)()
package.loaded["ui/widget/container/leftcontainer"] = {
    new = function(a, b) return { type = "LeftContainer", args = b or a } end
}
package.loaded["ui/widget/container/rightcontainer"] = {
    new = function(a, b) return { type = "RightContainer", args = b or a } end
}
package.loaded["ui/widget/textboxwidget"] = {
    new = function(a, b) return { type = "TextBoxWidget", args = b or a } end
}
package.loaded["ui/widget/linewidget"] = {
    new = function(a, b) return { type = "LineWidget", args = b or a } end
}
package.loaded["ui/widget/verticalspan"] = {
    new = function(a, b) return { type = "VerticalSpan", args = b or a } end
}
package.loaded["ui/widget/horizontalgroup"] = {
    new = function(a, b)
        local hg = { type = "HorizontalGroup", args = b or a }
        hg.getSize = function() return { w = 200, h = 30 } end
        return hg
    end
}
package.loaded["ui/widget/horizontalspan"] = {
    new = function(a, b) return { type = "HorizontalSpan", args = b or a, getSize = function() return { w = (b or a or {}).width or 0, h = 0 } end } end
}
package.loaded["ui/size"] = {
    line = { thick = 2 },
    padding = { small = 4 }
}
package.loaded["ui/geometry"] = {
    new = function(a, b) return b or a end
}
package.loaded["ui/widget/table"] = {
    new = function(a, b) return { type = "Table", args = b or a } end
}
package.loaded["ui/widget/textwidget"] = {
    new = function(a, b) 
        local tw = { type = "TextWidget", args = b or a }
        tw.getSize = function() return nil end
        return tw
    end
}
package.loaded["ui/widget/button"] = {
    new = function(a, b) 
        local btn = { type = "Button", args = b or a }
        btn.getSize = function() return { w = 100, h = 50 } end
        return btn
    end
}
package.loaded["ui/widget/inputdialog"] = {
    new = function(a, b)
        local dialog = { type = "InputDialog", args = b or a }
        dialog.getInputText = function() return "test_key" end
        dialog.onShowKeyboard = function() end
        return dialog
    end
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_BLACK = 0,
    COLOR_WHITE = 1,
    COLOR_GRAY = 2,
    COLOR_LIGHT_GRAY = 3,
    COLOR_DARK_GRAY = 4,
    COLOR_GRAY_B = 5,
    Color8 = function(g) return g end
}
package.loaded["ui/font"] = {
    getFace = function() return {} end
}
package.loaded["ui/rendertext"] = {
    sizeUtf8Text = function(self, ...) return { x = 50, y = 20 } end
}
package.loaded["ui/event"] = {
    new = function(a, b, c) 
        local event_name = type(a) == "string" and a or b
        local event_args = type(a) == "string" and b or c
        return { name = event_name, type = event_name, args = event_args }
    end
}
package.loaded["ui/gesturerange"] = {
    new = function(a, b) return { type = "GestureRange", args = b or a } end
}
package.loaded["gettext"] = {
    _ = function(s) return s end,
    getLanguage = function() return "en" end
}
package.loaded["ui/trapper"] = {
    wrap = function(_, fn) if fn then fn() end; return true end,
    dismissableRunInSubprocess = function(_, task, widget)
        if type(task) == "function" then
            return true, task()
        elseif type(widget) == "function" then
            return true, widget()
        end
        return true
    end
}
package.loaded["ui/network/manager"] = {
    isConnected = function() return true end,
    hasDefaultRoute = function() return true end,
    isOnline = function() return true end,
    runWhenOnline = function(self, fn)
        local callback = type(self) == "function" and self or fn
        if callback then callback() end
    end
}
package.loaded["socket.http"] = {}
package.loaded["ssl.https"] = {}
package.loaded["ltn12"] = {}
package.loaded["socket"] = {}
package.loaded["socketutil"] = {}
package.loaded["util"] = {
    splitToChars = function(text)
        local chars = {}
        for c in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            table.insert(chars, c)
        end
        return chars
    end
}
local json_lib = nil
pcall(function() json_lib = require("dkjson") end)
json_lib = json_lib or dofile("spec/support/json.lua")
package.loaded["json"] = json_lib

function _G.createMockPlugin()
    local plugin = {
        ui = {
            document = {
                file = "test_book.epub",
                isReflowable = function() return true end,
                getToc = function() return {} end,
                getProps = function() return { title = "Test Title", authors = "Test Author" } end,
                compareXPointers = function(self_doc, xp1, xp2)
                    if xp1 == xp2 then return 0 end
                    local mock_positions = {
                        xp_five = 5,
                        xp_25 = 6,
                        xp_37 = 7,
                        xp_minus37 = 7,
                        xp_uni37 = 7,
                        xp_space37 = 7,
                        xp_80 = 8,
                        xp1 = 10,
                        xp2 = 20,
                    }
                    local pos1 = mock_positions[xp1] or 0
                    local pos2 = mock_positions[xp2] or 0
                    if pos1 < pos2 then return 1 end
                    if pos1 > pos2 then return -1 end
                    if xp1 < xp2 then return 1 end
                    return -1
                end
            },
            paging = {
                getCurrentPage = function() return 10 end
            },
            handleEvent = function() end,
            font = {
                font_face = "FreeSerif",
                configurable = {
                    font_size = 22,
                }
            }
        },
        loc = {
            t = function(s, ...)
                local fmt = s
                local args = {...}
                if type(s) == "table" then
                    fmt = args[1]
                    table.remove(args, 1)
                end
                if type(fmt) == "string" and #args > 0 then
                    if fmt:find("%%") then
                        local status, res = pcall(string.format, fmt, unpack(args))
                        if status then return res end
                    end
                    -- Fallback for testing: just append args
                    for i = 1, #args do
                        fmt = fmt .. " " .. tostring(args[i])
                    end
                end
                return fmt
            end,
            getLanguage = function() return "en" end,
            setLanguage = function() end
        },
        ai_helper = {
            log = function() end,
            settings = {},
            providers = {
                gemini = { name = "Google Gemini", api_key = "test_key" },
                chatgpt = { name = "ChatGPT", api_key = "" },
                deepseek = { name = "DeepSeek", api_key = "" },
                claude = { name = "Anthropic Claude", api_key = "" },
                custom1 = { name = "Custom API 1", api_key = "" },
                custom2 = { name = "Custom API 2", api_key = "" },
            },
            clearAllAPIKeys = function() end,
            clearProviderKey = function() end,
        },
        characters = {},
        locations = {},
        timeline = {},
        historical_figures = {},
        log = function(...) end,
        normalizeChapterName = function(self, name) return name:lower() end,
        isNonNarrativeChapter = function() return false end,
        deduplicateByName = function(self, list) return list end,
        sortDataByFrequency = function(self, list) return list end,
        assignTimelinePages = function() end,
        filterOrphanTimelineEvents = function(self, list) return list end,
        sortTimelineByTOC = function() end,
        getSubMenuItems = function() return {} end,
    }
    return plugin
end
