--[[
    xray_sheet.lua
    Builds the labeled fields shown on character, place, term, and timeline sheets.
    The layout follows the companion sheet: a small label, then the value.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local FrameContainer = require("ui/widget/container/framecontainer")
local LineWidget = require("ui/widget/linewidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local RichFields = require(plugin_path .. "xray_rich_fields")

local M = {}

local function present(value)
    if value == nil then return false end
    local text = tostring(value):match("^%s*(.-)%s*$")
    return text ~= "" and text ~= "---"
end

local function trim(value)
    return tostring(value or ""):match("^%s*(.-)%s*$")
end

local function loc_t(plugin, key, fallback)
    if plugin and plugin.loc and plugin.loc.t then
        local val = plugin.loc:t(key)
        if val and val ~= "" and val ~= key then return val end
    end
    return fallback
end

local function add(fields, label, value, linkable)
    if present(value) then
        table.insert(fields, { label = label, value = trim(value), linkable = linkable and true or false })
    end
end

local function detail(plugin, entity, field)
    if plugin and plugin.resolveEntityDetail then
        local resolved = plugin:resolveEntityDetail(entity, field)
        if present(resolved) then return resolved end
    end
    return entity and entity[field]
end

local function aliases_of(plugin, entity)
    local src = entity and entity.aliases
    if plugin and plugin.getUnlockedAliases then
        src = plugin:getUnlockedAliases(entity) or src
    end
    if type(src) == "string" then src = { src } end
    if type(src) ~= "table" then return nil end
    local name = trim((plugin and plugin.getDisplayName and plugin:getDisplayName(entity)) or (entity and entity.name) or ""):lower()
    local kept = {}
    for _, alias in ipairs(src) do
        local text = trim(alias)
        if #text > 1 and not name:find(text:lower(), 1, true) then
            table.insert(kept, text)
        end
    end
    if #kept == 0 then return nil end
    return table.concat(kept, " · ")
end

local function birth_of(plugin, entity)
    local date = entity.birth_date or (type(entity.birth) == "table" and entity.birth.date) or nil
    local place = entity.birth_place or (type(entity.birth) == "table" and entity.birth.place) or nil
    if present(date) then
        date = RichFields.formatBirthDateForDisplay(date, entity.birth_estimated, plugin and plugin.loc)
    end
    if not present(date) and not present(place) then return nil end
    if present(date) and present(place) then return trim(date) .. ", " .. trim(place) end
    return present(date) and trim(date) or trim(place)
end

local function death_of(entity)
    local date = entity.death_date or (type(entity.death) == "table" and entity.death.date) or nil
    local place = entity.death_place or (type(entity.death) == "table" and entity.death.place) or nil
    if not present(date) and not present(place) then return nil end
    if present(date) and present(place) then return trim(date) .. ", " .. trim(place) end
    return present(date) and trim(date) or trim(place)
end

local function description_of(entity)
    local text = entity.description or entity.biography or entity.definition or entity.desc
    if not present(text) or trim(text) == "---" then return nil end
    return trim(text)
end

local function quotes_of(entity)
    local quotes = entity.quotes or {}
    if type(quotes) ~= "table" or #quotes == 0 then return nil end
    local lines = {}
    for i = 1, math.min(#quotes, 4) do
        if present(quotes[i]) then
            table.insert(lines, "« " .. trim(quotes[i]) .. " »")
        end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

function M.fieldsFor(plugin, entity, kind)
    entity = entity or {}
    local fields = {}

    if kind == "timeline" then
        local ev = entity.timeline_event or entity
        add(fields, loc_t(plugin, "label_when", "WHEN"), ev.date_label or ev.date or ev.start)
        add(fields, loc_t(plugin, "label_place", "PLACE"), ev.place or ev.location, true)
        local description = description_of(entity) or description_of(ev) or (present(ev.event) and trim(ev.event) or nil)
        local moments = {}
        for i, moment in ipairs(ev.moments or {}) do
            if i > 6 then break end
            local label = trim(moment.label or "")
            local summary = trim(moment.summary or "")
            if label ~= "" or summary ~= "" then
                table.insert(moments, (label ~= "" and (label .. " — ") or "") .. summary)
            end
        end
        if #moments > 0 then
            local moment_text = table.concat(moments, "\n")
            description = description and (description .. "\n" .. moment_text) or moment_text
        end
        add(fields, loc_t(plugin, "label_description", "DESCRIPTION"), description, true)
        return fields
    end

    if kind == "location" then
        add(fields, loc_t(plugin, "label_description", "DESCRIPTION"), description_of(entity), true)
        add(fields, loc_t(plugin, "label_aliases", "ALIAS"), aliases_of(plugin, entity))
        return fields
    end

    if kind == "term" then
        if present(entity.expanded) and trim(entity.expanded) ~= trim(entity.name) then
            add(fields, loc_t(plugin, "label_expanded", "MEANS"), entity.expanded)
        end
        add(fields, loc_t(plugin, "label_category", "CATEGORY"), entity.category)
        add(fields, loc_t(plugin, "label_definition", "DEFINITION"), description_of(entity), true)
        return fields
    end

    -- Character sheet: identity, then the portrait, then the spoken lines,
    -- then the supporting details a reader looks up afterwards.
    add(fields, loc_t(plugin, "label_role", "ROLE"), entity.role)
    add(fields, loc_t(plugin, "label_age", "AGE"), RichFields.ageDisplayForCharacter(plugin, entity))
    if present(entity.status) and trim(entity.status):lower() ~= "alive" then
        add(fields, loc_t(plugin, "label_status", "STATUS"), entity.status)
    end
    add(fields, loc_t(plugin, "label_description", "DESCRIPTION"), description_of(entity), true)
    add(fields, loc_t(plugin, "label_quotes", "QUOTES"), quotes_of(entity), true)
    add(fields, loc_t(plugin, "label_aliases", "ALIAS"), aliases_of(plugin, entity))
    add(fields, loc_t(plugin, "label_occupation", "OCCUPATION"), detail(plugin, entity, "occupation"))
    add(fields, loc_t(plugin, "label_gender", "GENDER"), detail(plugin, entity, "gender"))
    add(fields, loc_t(plugin, "label_birth", "BIRTH"), birth_of(plugin, entity), true)
    add(fields, loc_t(plugin, "label_death", "DEATH"), death_of(entity), true)
    add(fields, loc_t(plugin, "label_physical_traits", "PHYSICAL TRAITS"), entity.physical_traits, true)
    add(fields, loc_t(plugin, "label_mental_traits", "MENTAL TRAITS"), entity.mental_traits, true)
    add(fields, loc_t(plugin, "label_opinions", "OPINIONS"), RichFields.opinionsOf(entity), true)
    add(fields, loc_t(plugin, "label_decisive_actions", "DECISIVE ACTIONS"), entity.decisive_actions, true)
    if present(entity.first_mention) then
        add(fields, loc_t(plugin, "label_first_mention", "FIRST MENTION"), "« " .. trim(entity.first_mention) .. " »", true)
    end
    return fields
end

local function card_pad(opts)
    return opts.pad or 12
end

local function inner_width(opts)
    local width = opts.width or 400
    local pad = card_pad(opts)
    return math.max(40, width - 2 * pad - 2)
end

local function make_card(rows, opts)
    return FrameContainer:new{
        bordersize = 1,
        radius = 0,
        margin = 0,
        padding = card_pad(opts),
        color = Blitbuffer.COLOR_GRAY,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new(rows),
    }
end

function M.appendFields(components, fields, opts)
    opts = opts or {}
    if not fields or #fields == 0 then return end
    local align = opts.align or "left"
    local label_face = opts.label_face or Font:getFace("cfont", opts.fs_small or 16)
    local value_face = opts.value_face or Font:getFace("cfont", opts.fs or 20)
    local gap = opts.gap or 8
    local width = inner_width(opts)
    local rows = { align = align }
    for index, field in ipairs(fields) do
        if index > 1 then
            table.insert(rows, VerticalSpan:new{ width = gap })
            table.insert(rows, LineWidget:new{
                dimen = Geom:new{ w = width, h = 1 },
                background = Blitbuffer.COLOR_GRAY,
            })
            table.insert(rows, VerticalSpan:new{ width = gap })
        end
        table.insert(rows, TextBoxWidget:new{
            text = field.label,
            face = label_face,
            width = width,
            bold = true,
            alignment = align,
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        })
        table.insert(rows, VerticalSpan:new{ width = math.max(2, math.floor(gap * 0.35)) })
        local value_widget = nil
        if field.linkable and opts.link_value then
            value_widget = opts.link_value(field.value, width, value_face, align)
        end
        table.insert(rows, value_widget or TextBoxWidget:new{
            text = field.value,
            face = value_face,
            width = width,
            alignment = align,
        })
    end
    table.insert(components, VerticalSpan:new{ width = gap })
    table.insert(components, make_card(rows, opts))
end

function M.appendSection(components, label, body, opts)
    opts = opts or {}
    if not body then return end
    local align = opts.align or "left"
    local label_face = opts.label_face or Font:getFace("cfont", opts.fs_small or 16)
    local gap = opts.gap or 8
    local width = inner_width(opts)
    local rows = { align = align }
    if label and label ~= "" then
        table.insert(rows, TextBoxWidget:new{
            text = label,
            face = label_face,
            width = width,
            bold = true,
            alignment = align,
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        })
        table.insert(rows, VerticalSpan:new{ width = math.max(4, math.floor(gap * 0.6)) })
    end
    table.insert(rows, body)
    table.insert(components, VerticalSpan:new{ width = gap })
    table.insert(components, make_card(rows, opts))
end

function M.fitHeight(widget, width, max_ratio)
    if not widget or not widget.getSize then return widget end
    local ok, size = pcall(function() return widget:getSize() end)
    if not ok or not size or not size.h then return widget end
    local max_h = math.floor(Screen:getHeight() * (max_ratio or 0.58))
    if size.h <= max_h then return widget end
    local ok_scroll, ScrollableContainer = pcall(require, "ui/widget/container/scrollablecontainer")
    if not ok_scroll or not ScrollableContainer then return widget end
    local scroll = ScrollableContainer:new{
        dimen = Geom:new{ w = width or size.w, h = max_h },
        widget,
    }
    scroll.not_focusable = true
    return scroll
end

function M.plainText(fields)
    local lines = {}
    for _, field in ipairs(fields or {}) do
        table.insert(lines, field.label)
        table.insert(lines, field.value)
    end
    return table.concat(lines, "\n")
end

return M
