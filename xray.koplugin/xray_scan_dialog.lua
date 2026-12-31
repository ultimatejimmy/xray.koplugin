--[[
    xray_scan_dialog.lua
    "Force AI scan": choose what to look for, then which pages to read.
]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")

local M = {}

local KINDS = {
    { id = "characters", key = "force_scan_kind_characters", text = "Characters & relationships" },
    { id = "terms", key = "force_scan_kind_terms", text = "Terms" },
    { id = "places", key = "force_scan_kind_places", text = "Places" },
}

-- A request holds up to three chapters.
local CHAPTERS_PER_REQUEST = 3

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

-- nil when everything is wanted: a full scan also updates the timeline.
local function scope_of(selected)
    local only, count = {}, 0
    for _, kind in ipairs(KINDS) do
        if selected[kind.id] then
            only[kind.id] = true
            count = count + 1
        end
    end
    return count < #KINDS and only or nil, count
end

function M:getForceScanMenuText()
    if self.is_sequential_scan_active then
        local done = self.active_sequential_completed_chapters or 0
        local total = self.active_sequential_total_chapters or 0
        return t(self, "pregeneration_progress", "Scanning this book: chapter %d of %d..."):format(done, total)
    end
    return t(self, "force_scan_menu", "Force AI scan…")
end

-- Step 1: what to look for
function M:showForceScanDialog(selected)
    if self.is_sequential_scan_active then
        self:startFullBookPreGeneration() -- shows the progress of the running scan
        return
    end
    selected = selected or { characters = true, terms = true, places = true }
    local dialog
    local buttons = {}
    for _, kind in ipairs(KINDS) do
        table.insert(buttons, {{
            text = (selected[kind.id] and "☑  " or "☐  ") .. t(self, kind.key, kind.text),
            align = "left",
            callback = function()
                selected[kind.id] = not selected[kind.id]
                UIManager:close(dialog)
                self:showForceScanDialog(selected)
            end,
        }})
    end
    table.insert(buttons, {
        {
            text = t(self, "cancel", "Cancel"),
            callback = function() UIManager:close(dialog) end,
        },
        {
            text = t(self, "force_scan_continue", "Continue"),
            is_enter_default = true,
            callback = function()
                local _, count = scope_of(selected)
                if count == 0 then
                    UIManager:show(InfoMessage:new{
                        text = t(self, "force_scan_pick_one", "Choose at least one thing to scan."), timeout = 3,
                    })
                    return
                end
                UIManager:close(dialog)
                self:showForceScanRangeDialog(selected)
            end,
        },
    })
    dialog = ButtonDialog:new{
        title = t(self, "force_scan_what", "What should the AI look for?\n\nThe timeline is updated when everything is selected."),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- Step 2: which pages to read
function M:showForceScanRangeDialog(selected)
    local only = scope_of(selected)
    local dialog
    local function choice(text, chapters, run)
        if chapters == 0 then text = text .. " — " .. t(self, "force_scan_nothing", "nothing to scan") end
        return {{
            text = text,
            align = "left",
            enabled = chapters ~= 0,
            callback = function()
                UIManager:close(dialog)
                run()
            end,
        }}
    end
    local function count(range)
        local ok, chapters = pcall(function() return self:scanRangeChapters(range) end)
        return ok and chapters and #chapters or 0
    end

    local has_data = self:hasXRayData()
    local new_count = has_data and count("new") or -1 -- the first scan always has pages to read
    local remaining = count("remaining")
    local remaining_text = t(self, "force_scan_range_remaining", "All chapters not scanned yet")
    if remaining > 0 then
        remaining_text = remaining_text .. " — " .. t(self, "force_scan_cost", "%d chapters, about %d AI requests")
            :format(remaining, math.ceil(remaining / CHAPTERS_PER_REQUEST))
    end

    local read_count = count("read")
    local read_text = t(self, "force_scan_range_read", "Everything read so far, to check and fix it")
    if read_count > 0 then
        read_text = read_text .. " — " .. t(self, "force_scan_cost", "%d chapters, about %d AI requests")
            :format(read_count, math.ceil(read_count / CHAPTERS_PER_REQUEST))
    end

    dialog = ButtonDialog:new{
        title = t(self, "force_scan_where", "Which pages should it read?\n\nAnything you have not read yet stays hidden."),
        buttons = {
            choice(t(self, "force_scan_range_new", "Pages read since the last scan"), new_count, function()
                if only then
                    self:forceScanChapterAndRelations("new", only)
                elseif has_data then
                    self:updateFromAI()
                else
                    self:fetchFromAI()
                end
            end),
            choice(t(self, "force_scan_range_current", "Current chapter"), count("current"), function()
                self:forceScanChapterAndRelations("current", only)
            end),
            choice(t(self, "force_scan_range_next", "Next chapter"), count("next"), function()
                self:forceScanChapterAndRelations("next", only)
            end),
            choice(t(self, "force_scan_range_unscanned", "Next chapter not scanned yet"), count("unscanned"), function()
                self:forceScanChapterAndRelations("unscanned", only)
            end),
            choice(read_text, read_count, function()
                self:forceScanChapterAndRelations("read", only)
            end),
            choice(remaining_text, remaining, function()
                if only then
                    self:forceScanChapterAndRelations("remaining", only)
                else
                    self:startFullBookPreGeneration()
                end
            end),
            {
                {
                    text = t(self, "back", "Back"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showForceScanDialog(selected)
                    end,
                },
                {
                    text = t(self, "cancel", "Cancel"),
                    callback = function() UIManager:close(dialog) end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

return M
