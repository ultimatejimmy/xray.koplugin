-- Styled, paginated card used by the entry edit menu and the sentence editor

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Screen = require("device").screen
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local theme = require(plugin_path .. "xray_theme")

local M = {}

local function sc(val)
    return Screen:scaleBySize(val)
end

-- Sentence editing keeps each text box short, so nothing has to be scrolled
local ABBREVIATIONS = {
    mr = true, mrs = true, ms = true, dr = true, st = true, sr = true, jr = true, mt = true,
    prof = true, capt = true, col = true, gen = true, lt = true, sgt = true, rev = true, vs = true,
}

local function endsSentence(before, after)
    local body = before
    -- Drop closing quotes and brackets that follow the punctuation
    local trimmed
    repeat
        trimmed = body
        body = body:gsub("[\"'%)%]]$", ""):gsub("\226\128\157$", ""):gsub("\226\128\153$", "")
    until body == trimmed
    if body:match("\226\128\166$") then return not after:match("^%l") end
    if not body:match("[%.!%?]$") or after:match("^%l") then return false end
    local word = body:match("(%a+)%.$")
    if word and (ABBREVIATIONS[word:lower()] or (#word == 1 and word:match("%u"))) then return false end
    return true
end

-- Returns { { text, sep } }; joining every text and sep gives back the original
function M:splitSentences(text)
    text = tostring(text or "")
    -- Chinese and Japanese sentences have no space between them
    local marked = text
    for _, mark in ipairs({ "\227\128\130", "\239\188\129", "\239\188\159" }) do
        marked = marked:gsub(mark, mark .. "\1")
    end

    local segments, start, from = {}, 1, 1
    while true do
        local s, e = marked:find("[%s\1]+", from)
        if not s then break end
        local before, run, after = marked:sub(start, s - 1), marked:sub(s, e), marked:sub(e + 1)
        if before ~= "" and after ~= "" and (run:find("[\n\1]") or endsSentence(before, after)) then
            table.insert(segments, { text = before, sep = (run:gsub("\1", "")) })
            start = e + 1
        end
        from = e + 1
    end
    local rest = marked:sub(start):gsub("\1", "")
    if rest ~= "" then table.insert(segments, { text = rest, sep = "" }) end
    return segments
end

function M:joinSentences(segments)
    local parts = {}
    for i, segment in ipairs(segments) do
        table.insert(parts, segment.text)
        if i < #segments then table.insert(parts, segment.sep ~= "" and segment.sep or "") end
    end
    return table.concat(parts)
end

local function tappable(frame, callback)
    local item = InputContainer:new{ frame }
    item.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = function()
            return frame.dimen or Geom:new{ x = -1, y = -1, w = 1, h = 1 }
        end } },
    }
    item.onTap = function()
        callback()
        return true
    end
    return item
end

local function buildRow(row, width, focused, rtl)
    local inner = width - sc(20)
    local align = rtl and "right" or "left"
    local content = VerticalGroup:new{ align = align }
    if row.label then
        table.insert(content, TextWidget:new{
            text = row.label,
            face = Font:getFace("cfont", 18),
            bold = true,
            max_width = inner,
        })
        table.insert(content, TextWidget:new{
            text = (row.value or ""):gsub("%s+", " "),
            face = Font:getFace("cfont", 15),
            fgcolor = theme.color_label_dim,
            max_width = inner, -- one line, cut off with an ellipsis
        })
    else
        table.insert(content, TextBoxWidget:new{
            text = row.value or "",
            face = Font:getFace("cfont", 17),
            width = inner,
            alignment = align,
        })
    end
    return FrameContainer:new{
        width = width,
        padding = sc(8),
        bordersize = focused and theme.border_focus or sc(1),
        radius = theme.radius_btn,
        color = focused and theme.color_focus_border or theme.color_section_rule,
        background = focused and theme.color_focus_bg or theme.color_bg,
        content,
    }
end

-- args: category, title, hint, rows = { { label, value, callback } },
--       buttons = { { text, callback } }, on_back, page, rtl
-- Returns the overlay; overlay.rows, overlay.buttons and overlay:close() are available to callers.
function M:showCard(args)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local dialog_w = math.min(sw - sc(20), sc(420))
    local content_w = dialog_w - sc(32)
    local rows, buttons = args.rows or {}, args.buttons or {}

    -- Split the rows into pages by their real height
    local pages, used = { {} }, 0
    local max_h = math.floor(sh * 0.55)
    for i, row in ipairs(rows) do
        local measure = buildRow(row, content_w, false, args.rtl)
        local size = measure:getSize()
        local h = ((size and size.h) or sc(50)) + sc(4)
        if measure.free then measure:free() end
        if used + h > max_h and #pages[#pages] > 0 then
            table.insert(pages, {})
            used = 0
        end
        table.insert(pages[#pages], i)
        used = used + h
    end

    local page = math.max(1, math.min(args.page or 1, #pages))
    local focus = 1
    local overlay
    local targets -- focusable callbacks on this page, in order
    local render

    local function close()
        UIManager:close(overlay, "ui")
    end

    local function turn(step)
        local target = math.max(1, math.min(page + step, #pages))
        if target ~= page then
            page, focus = target, 1
            render()
        end
    end

    local function button(text, width, callback)
        table.insert(targets, callback)
        local focused = #targets == focus
        return Button:new{
            text = text,
            width = width,
            bordersize = focused and theme.border_focus or theme.border_btn,
            background = focused and theme.color_focus_bg or nil,
            radius = theme.radius_btn,
            callback = callback,
        }
    end

    render = function()
        targets = {}
        local vg = VerticalGroup:new{ align = "left" }
        local function span(h) table.insert(vg, VerticalSpan:new{ width = h or theme.gap }) end

        table.insert(vg, TextWidget:new{
            text = (args.category or ""):upper(),
            face = Font:getFace("infofont", 14),
            fgcolor = theme.color_label_dim,
        })
        table.insert(vg, TextBoxWidget:new{
            text = args.title or "",
            face = Font:getFace("cfont", 22),
            bold = true,
            width = content_w,
        })
        if args.hint then
            table.insert(vg, TextBoxWidget:new{
                text = args.hint,
                face = Font:getFace("cfont", 14),
                fgcolor = theme.color_label_dim,
                width = content_w,
            })
        end
        span()

        for _, i in ipairs(pages[page]) do
            local row = rows[i]
            table.insert(targets, row.callback)
            table.insert(vg, tappable(buildRow(row, content_w, #targets == focus, args.rtl), row.callback))
            span(sc(4))
        end

        if #pages > 1 then
            span(sc(4))
            local nav_w = math.floor(content_w / 4)
            table.insert(vg, HorizontalGroup:new{
                align = "center",
                button("\226\128\185", nav_w, function() turn(-1) end),
                CenterContainer:new{
                    dimen = Geom:new{ w = content_w - nav_w * 2, h = sc(36) },
                    TextWidget:new{ text = page .. "/" .. #pages, face = Font:getFace("cfont", 16) },
                },
                button("\226\128\186", nav_w, function() turn(1) end),
            })
        end

        if #buttons > 0 then
            span()
            local gap = sc(8)
            local width = math.floor((content_w - gap * (#buttons - 1)) / #buttons)
            local group = HorizontalGroup:new{ align = "center" }
            for i, b in ipairs(buttons) do
                if i > 1 then table.insert(group, HorizontalSpan:new{ width = gap }) end
                table.insert(group, button(b.text, width, b.callback))
            end
            table.insert(vg, group)
        end

        -- Double border, as in the other X-Ray cards
        overlay[1] = CenterContainer:new{
            dimen = Geom:new{ w = sw, h = sh },
            FrameContainer:new{
                width = dialog_w,
                padding = 0,
                bordersize = sc(1),
                color = Blitbuffer.Color8(180),
                radius = theme.radius_window,
                background = theme.color_bg,
                FrameContainer:new{
                    width = dialog_w - sc(2),
                    padding = sc(12),
                    bordersize = sc(2),
                    color = Blitbuffer.COLOR_BLACK,
                    radius = theme.radius_window,
                    background = theme.color_bg,
                    vg,
                },
            },
        }
        -- A shorter page must also repaint what the taller one covered
        UIManager:setDirty("all", "ui")
    end

    overlay = InputContainer:new{
        modal = true,
        key_events = {
            FocusUp = { { "Up" }, { "Left" } },
            FocusDown = { { "Down" }, { "Right" } },
            Select = { { "Return" }, { "KP_Enter" }, { "Select" }, { "Space" } },
            PrevCardPage = { { "PrevPage" }, { "RPgBack" }, { "LPgBack" } },
            NextCardPage = { { "NextPage" }, { "RPgFwd" }, { "LPgFwd" } },
            Close = { { "Escape" }, { "Back" }, { "q" } },
        },
    }
    local function move(step)
        focus = (focus - 1 + step) % math.max(1, #targets) + 1
        render()
        return true
    end
    overlay.onFocusUp = function() return move(-1) end
    overlay.onFocusDown = function() return move(1) end
    overlay.onPrevCardPage = function() turn(-1) return true end
    overlay.onNextCardPage = function() turn(1) return true end
    overlay.onSelect = function()
        if targets[focus] then targets[focus]() end
        return true
    end
    overlay.onClose = function()
        close()
        if args.on_back then args.on_back() end
        return true
    end
    overlay.rows, overlay.buttons, overlay.close = rows, buttons, close
    overlay.currentPage = function() return page end

    render()
    UIManager:show(overlay, "ui")
    return overlay
end

return M
