--[[
    xray_text_dialog.lua
    A window for a text of any length with buttons under it. The text scrolls, so the buttons
    are on screen in every orientation; a ButtonDialog grows with its title instead.

    show{ title, text, buttons, on_close }   on_close: closed by its cross, not by a button
]]

local UIManager = require("ui/uimanager")

local M = {}

function M.show(args)
    local ok, TextViewer = pcall(require, "ui/widget/textviewer")
    local dialog
    if ok and type(TextViewer) == "table" and TextViewer.new and not args.plain then
        dialog = TextViewer:new{
            modal = true, -- lists of entries stay above anything that is not
            title = args.title,
            title_multilines = true,
            text = args.text,
            text_type = "lookup",
            show_menu = false,
            buttons_table = args.buttons,
            close_callback = args.on_close,
        }
    else
        dialog = require("ui/widget/buttondialog"):new{
            modal = true, title = args.title .. "\n\n" .. args.text, title_align = "left",
            dismissable = args.on_close == nil, buttons = args.buttons,
        }
    end
    UIManager:show(dialog)
    return dialog
end

return M
