-- Full-page entry editor

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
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

local function sizeOf(widget)
    local size = widget.getSize and widget:getSize()
    return (size and size.w) or 0, (size and size.h) or 0
end

local function icon(name, size)
    -- Resolve the assets folder from this file, wherever the plugin is installed
    local source = debug.getinfo(1, "S").source or ""
    local dir = source:match("^@?(.*[/\\])") or "plugins/xray.koplugin/"
    return ImageWidget:new{
        file = dir .. "assets/" .. name,
        width = size,
        height = size,
        scale_factor = 0,
        is_icon = true,
        alpha = true,
    }
end

-- Tappable across the whole width, not only where the text is
local function tappable(frame, width, callback)
    local item = InputContainer:new{ frame }
    item.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = function()
            local d = frame.dimen
            if not d then return Geom:new{ x = -1, y = -1, w = 1, h = 1 } end
            return Geom:new{ x = d.x, y = d.y, w = width, h = d.h }
        end } },
    }
    item.onTap = function()
        callback()
        return true
    end
    return item
end

-- A row or block with a border only while it has hardware-key focus
local function focusFrame(content, width, focused)
    local border = theme.border_focus
    return FrameContainer:new{
        width = width,
        padding = sc(6),
        margin = 0,
        bordersize = border,
        radius = theme.radius_btn,
        color = focused and theme.color_focus_border or theme.color_bg,
        background = focused and theme.color_focus_bg or theme.color_bg,
        content,
    }
end

-- args: title, content, on_back, rtl
-- content() returns fields = { { label, value, callback } },
--   description = { label, value, button, callback }, on_reset and footer = { text, callback },
--   and is read on every draw.
-- Rows that do not fit are put on further pages, reached with the arrows or a swipe.
-- Returns the overlay: it stays open under any dialog, and refresh() redraws it afterwards.
-- It also exposes fields, description, reset, back and close.
function M:showEditPage(args)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local pad = sc(16)
    local width = sw - pad * 2
    local inner = width - sc(6) * 2 - theme.border_focus * 2
    local focus = 1
    local device = require("device")
    local focus_visible = not (device.isTouchDevice and device:isTouchDevice())
    local overlay, targets, render
    local page_no, page_count = 1, 1

    local function turnPage(step)
        local wanted = math.max(1, math.min(page_count, page_no + step))
        if wanted ~= page_no then
            page_no, focus = wanted, 1
            render()
        end
        return true
    end

    local function close()
        UIManager:close(overlay, "ui")
    end
    local function back()
        close()
        if args.on_back then args.on_back() end
    end

    local function target(callback)
        table.insert(targets, callback)
        return focus_visible and #targets == focus
    end

    local function headerButton(name, callback)
        local focused = target(callback)
        local box = sc(40)
        local frame = FrameContainer:new{
            padding = 0,
            margin = 0,
            bordersize = theme.border_focus,
            radius = theme.radius_btn,
            color = focused and theme.color_focus_border or theme.color_bg,
            background = focused and theme.color_focus_bg or theme.color_bg,
            CenterContainer:new{ dimen = Geom:new{ w = box, h = box }, icon(name, sc(26)) },
        }
        return tappable(frame, box + theme.border_focus * 2, callback)
    end

    local function fieldRow(field)
        local focused = target(field.callback)
        local label = TextWidget:new{
            text = field.label,
            face = Font:getFace("cfont", 18),
            fgcolor = Blitbuffer.COLOR_BLACK, -- grey is too faint on e-ink
        }
        local chevron = icon("chevron-right.svg", sc(18))
        local label_w, label_h = sizeOf(label)
        local gap = sc(10)
        local value = TextWidget:new{
            text = (field.value or ""):gsub("%s+", " "),
            face = Font:getFace("cfont", 19),
            max_width = math.max(sc(60), inner - label_w - sc(18) - gap * 2),
        }
        local value_w = sizeOf(value)
        local row = HorizontalGroup:new{
            align = "center",
            label,
            HorizontalSpan:new{ width = math.max(gap, inner - label_w - value_w - sc(18) - gap) },
            value,
            HorizontalSpan:new{ width = gap },
            chevron,
        }
        local content = VerticalGroup:new{
            align = "left",
            VerticalSpan:new{ width = math.max(0, math.floor((sc(34) - label_h) / 2)) },
            row,
            VerticalSpan:new{ width = math.max(0, math.floor((sc(34) - label_h) / 2)) },
        }
        return tappable(focusFrame(content, width, focused), width, field.callback)
    end

    local function rule(thickness)
        return LineWidget:new{
            dimen = Geom:new{ w = width, h = thickness or sc(1) },
            background = thickness and Blitbuffer.COLOR_BLACK or theme.color_border,
        }
    end

    render = function()
        local fields, description, on_reset, footer = args.content()
        overlay.fields, overlay.description, overlay.reset = fields, description, on_reset
        overlay.footer = footer
        targets = {}
        local page = VerticalGroup:new{ align = "left" }
        local used = 0
        local function add(widget)
            table.insert(page, widget)
            local _, h = sizeOf(widget)
            used = used + h
        end
        local function gap(h)
            table.insert(page, VerticalSpan:new{ width = h })
            used = used + h
        end

        local back_button = headerButton("chevron-left.svg", back)
        local button_w = sc(40) + theme.border_focus * 2
        local title = TextWidget:new{
            text = (type(args.title) == "function" and args.title() or args.title) or "",
            face = Font:getFace("cfont", 22),
            bold = true,
            max_width = width - button_w * 2 - sc(16),
        }
        local header = HorizontalGroup:new{ align = "center", back_button, HorizontalSpan:new{ width = sc(8) }, title }
        if on_reset then
            local title_w = sizeOf(title)
            table.insert(header, HorizontalSpan:new{ width = math.max(sc(8), width - button_w * 2 - sc(8) - title_w) })
            table.insert(header, headerButton("history.svg", on_reset))
        end
        add(header)
        gap(sc(6))
        add(rule(sc(2)))

        -- Share the rows out over as many pages as they need
        local BUTTON_H, NAV_H = sc(48), sc(52)
        local first_row, last_row, show_description = 1, #fields, description ~= nil
        local row_h = sc(34) + sc(6) * 2 + theme.border_focus * 2 + sc(1)
        if fields[1] then
            local before = #targets
            local _, measured = sizeOf(fieldRow(fields[1]))
            while #targets > before do table.remove(targets) end
            row_h = math.max(row_h, measured + sc(1))
        end
        local room_all = sh - pad * 2 - used
        local description_h = description and sc(190) or 0
        local footer_h = footer and (BUTTON_H + sc(20)) or 0
        if #fields * row_h + description_h + footer_h <= room_all then
            page_no, page_count = 1, 1
        else
            local room = room_all - NAV_H - footer_h
            local per_page = math.max(1, math.floor(room / row_h))
            page_count = math.max(1, math.ceil(#fields / per_page))
            local on_last = #fields - (page_count - 1) * per_page
            local description_page = page_count
            if description and room - on_last * row_h < description_h then
                page_count = page_count + 1
                description_page = page_count
            end
            page_no = math.min(page_no, page_count)
            first_row = (page_no - 1) * per_page + 1
            last_row = math.min(#fields, page_no * per_page)
            show_description = description ~= nil and page_no == description_page
        end
        overlay.page_no, overlay.page_count = page_no, page_count
        overlay.shown_rows = { first_row, last_row }
        overlay.shows_description = show_description
        local nav_h = page_count > 1 and NAV_H or 0

        for i = first_row, last_row do
            add(fieldRow(fields[i]))
            add(rule())
        end

        if show_description then
            local text_focused = target(description.callback)
            local function pageButton(text, button_width, callback)
                local button_focused = target(callback)
                return Button:new{
                    text = text,
                    width = button_width,
                    bordersize = button_focused and theme.border_focus or theme.border_btn,
                    background = button_focused and theme.color_focus_bg or nil,
                    radius = theme.radius_btn,
                    callback = callback,
                }
            end
            local button
            if description.extra then
                local half = math.floor((width - sc(8)) / 2)
                button = HorizontalGroup:new{
                    align = "center",
                    pageButton(description.button, half, description.callback),
                    HorizontalSpan:new{ width = sc(8) },
                    pageButton(description.extra.text, half, description.extra.callback),
                }
            else
                button = pageButton(description.button, width, description.callback)
            end
            gap(sc(8))
            local label = TextWidget:new{
                text = description.label,
                face = Font:getFace("cfont", 18),
                fgcolor = Blitbuffer.COLOR_BLACK, -- grey is too faint on e-ink
            }
            add(label)

            -- The description takes whatever is left above the button
            local _, button_h = sizeOf(button)
            if button_h == 0 then button_h = sc(44) end
            local room = math.max(sc(60), sh - pad * 2 - used - button_h - sc(32) - nav_h)
            local text_args = {
                text = description.value or "",
                face = Font:getFace("cfont", 19),
                width = inner,
                alignment = args.rtl and "right" or "left",
            }
            local text = TextBoxWidget:new(text_args)
            local _, text_h = sizeOf(text)
            if text_h > room then
                if text.free then text:free() end
                text = TextBoxWidget:new{
                    text = text_args.text,
                    face = text_args.face,
                    width = inner,
                    alignment = text_args.alignment,
                    height = room,
                    height_adjust = true,
                    height_overflow_show_ellipsis = true,
                }
                _, text_h = sizeOf(text)
            end
            add(tappable(focusFrame(text, width, text_focused), width, description.callback))
            gap(math.max(sc(8), room - text_h))
            add(button)
        end

        if footer then
            local focused = target(footer.callback)
            local button = Button:new{
                text = footer.text,
                width = width,
                bordersize = focused and theme.border_focus or theme.border_btn,
                background = focused and theme.color_focus_bg or nil,
                radius = theme.radius_btn,
                callback = footer.callback,
            }
            local _, button_h = sizeOf(button)
            if button_h == 0 then button_h = sc(44) end
            gap(math.max(sc(12), sh - pad * 2 - used - button_h - sc(8) - nav_h))
            add(button)
        end

        if page_count > 1 then
            local side = math.floor(width / 3)
            local function arrow(name, step)
                if page_no + step < 1 or page_no + step > page_count then
                    return HorizontalSpan:new{ width = side }
                end
                local function go() turnPage(step) end
                local focused = target(go)
                return tappable(FrameContainer:new{
                    padding = 0,
                    margin = 0,
                    bordersize = theme.border_focus,
                    radius = theme.radius_btn,
                    color = focused and theme.color_focus_border or theme.color_bg,
                    background = focused and theme.color_focus_bg or theme.color_bg,
                    CenterContainer:new{
                        dimen = Geom:new{ w = side - theme.border_focus * 2, h = sc(40) },
                        icon(name, sc(26)),
                    },
                }, side, go)
            end
            local previous = arrow("chevron-left.svg", -1)
            local following = arrow("chevron-right.svg", 1)
            gap(math.max(0, sh - pad * 2 - used - sc(44)))
            add(HorizontalGroup:new{
                align = "center",
                previous,
                CenterContainer:new{
                    dimen = Geom:new{ w = width - side * 2, h = sc(40) },
                    TextWidget:new{
                        text = string.format("%d / %d", page_no, page_count),
                        face = Font:getFace("cfont", 18),
                        fgcolor = Blitbuffer.COLOR_BLACK,
                    },
                },
                following,
            })
        end

        overlay[1] = FrameContainer:new{
            width = sw,
            height = sh,
            padding = pad,
            margin = 0,
            bordersize = 0,
            background = theme.color_bg,
            page,
        }
        UIManager:setDirty("all", "ui")
    end

    overlay = InputContainer:new{
        modal = true,
        covers_fullscreen = true,
        key_events = {
            FocusUp = { { "Up" }, { "Left" } },
            FocusDown = { { "Down" }, { "Right" } },
            Select = { { "Return" }, { "Press" }, { "KP_Enter" }, { "Select" }, { "Space" } },
            Close = { { "Escape" }, { "Back" }, { "q" } },
            NextEditPage = { { "PgFwd" }, { "RPgFwd" }, { "LPgFwd" } },
            PreviousEditPage = { { "PgBack" }, { "RPgBack" }, { "LPgBack" } },
        },
        ges_events = {
            Swipe = { GestureRange:new{ ges = "swipe", range = Geom:new{ x = 0, y = 0, w = sw, h = sh } } },
        },
    }
    overlay.onNextEditPage = function() return turnPage(1) end
    overlay.onPreviousEditPage = function() return turnPage(-1) end
    overlay.onSwipe = function(_, _, ges)
        local direction = ges and ges.direction
        if direction == "west" or direction == "north" then return turnPage(1) end
        if direction == "east" or direction == "south" then return turnPage(-1) end
        return true
    end
    local function move(step)
        if focus_visible then
            focus = (focus - 1 + step) % math.max(1, #targets) + 1
        else
            focus_visible = true -- the first press only shows where the focus is
        end
        render()
        return true
    end
    overlay.onFocusUp = function() return move(-1) end
    overlay.onFocusDown = function() return move(1) end
    overlay.onSelect = function()
        if not focus_visible then return move(1) end -- only reveals the focus
        if targets[focus] then targets[focus]() end
        return true
    end
    overlay.onClose = function()
        back()
        return true
    end
    overlay.back, overlay.close, overlay.refresh, overlay.turnPage = back, close, render, turnPage

    render()
    UIManager:show(overlay, "ui")
    return overlay
end

return M
