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
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LineWidget = require("ui/widget/linewidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local RichFields = require(plugin_path .. "xray_rich_fields")
local xray_utils = require(plugin_path .. "xray_utils")
local TermCategory = require(plugin_path .. "xray_term_category")

local M = {}

-- Dark enough to read on e-ink, still lighter than the value below it
local LABEL_COLOR = Blitbuffer.Color8 and Blitbuffer.Color8(0x50) or Blitbuffer.COLOR_DARK_GRAY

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
    if type(quotes) ~= "table" then return nil end
    local lines = {}
    for _, quote in ipairs(quotes) do
        local text = quote
        if type(quote) == "table" then text = quote.text or quote.quote or quote.phrase end
        if present(text) then
            table.insert(lines, "« " .. trim(text) .. " »")
        end
        if #lines >= 6 then break end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

local function sex_of(plugin, entity)
    local raw = detail(plugin, entity, "gender") or entity.gender or entity.sex
    if not present(raw) then return nil end
    local key = xray_utils.genderKey(raw)
    if key == "female" then return loc_t(plugin, "sex_female", "Female") end
    if key == "male" then return loc_t(plugin, "sex_male", "Male") end
    return trim(raw)
end

local function events_of(entity)
    local events = entity.events
    if type(events) ~= "table" or #events == 0 then return nil end
    local lines = {}
    for _, event in ipairs(events) do
        if #lines >= 6 then break end
        if type(event) == "table" then
            local when = trim(event.date or event.date_label or "")
            local place = trim(event.place or "")
            local note = trim(event.note or event.summary or event.type or "")
            local head = table.concat({ when, place }, when ~= "" and place ~= "" and " · " or "")
            local line = head
            if note ~= "" then
                line = head ~= "" and (head .. " — " .. note) or note
            end
            if line ~= "" then table.insert(lines, line) end
        elseif present(event) then
            table.insert(lines, trim(event))
        end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

local function missing(value)
    if value == nil then return true end
    if type(value) == "table" then return #value == 0 end
    return not present(value)
end

function M.enrichCharacter(plugin, entity)
    entity = entity or {}
    local copy = {}
    for key, value in pairs(entity) do copy[key] = value end
    -- What the reader typed is final, an emptied field included: the graph must not refill it
    local edited = plugin and plugin.applyDetailEdits and plugin:applyDetailEdits(copy) or {}
    if not plugin or not plugin.loadOrCreateSeriesGraph then return copy end
    local ok, graph, ctx, store = pcall(function()
        return plugin:loadOrCreateSeriesGraph()
    end)
    if not ok or type(graph) ~= "table" or not store then return copy end
    local person = nil
    if copy.graph_id and graph.people then person = graph.people[copy.graph_id] end
    if person and store.storedIdFits and not store:storedIdFits(graph, copy, person) then person = nil end
    if not person and store.findPersonByName then
        person = store:findPersonByName(graph, copy.name)
    end
    if not person then return copy end
    if store.isPersonVisible and ctx and not store:isPersonVisible(person, ctx) then
        return copy
    end
    local view = person
    if store.resolvePersonAt and ctx then
        view = store:resolvePersonAt(person, ctx) or person
    end
    for _, field in ipairs(RichFields.TEXT_FIELDS) do
        if not edited[field] and missing(copy[field]) and present(view[field]) then
            copy[field] = view[field]
        end
    end
    if not edited.gender and missing(copy.sex) and present(view.sex) then copy.sex = view.sex end
    if not edited.quotes and missing(copy.quotes) and type(view.quotes) == "table" then copy.quotes = view.quotes end
    if missing(copy.events) and type(view.events) == "table" then copy.events = view.events end
    if missing(copy.opinions) then
        local opinions = RichFields.opinionsOf(view)
        if opinions then copy.opinions = opinions end
    end
    return copy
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
        -- Says at once that this is a place, and whether the companion can show it
        local on_map = tonumber(entity.lat) and tonumber(entity.lon)
        add(fields, loc_t(plugin, "label_category", "CATEGORY"),
            not on_map and loc_t(plugin, "place_kind_unplaced", "Place, not on the map yet")
            or tonumber(entity.geo_accuracy_km) and loc_t(plugin, "place_kind_approximate", "Place, approximate position on the map")
            or loc_t(plugin, "place_kind", "Place"))
        add(fields, loc_t(plugin, "label_description", "DESCRIPTION"), description_of(entity), true)
        add(fields, loc_t(plugin, "label_aliases", "ALIAS"), aliases_of(plugin, entity))
        return fields
    end

    if kind == "term" then
        add(fields, loc_t(plugin, "label_in_passage", "IN THIS PASSAGE"), entity.conversion)
        if present(entity.expanded) and trim(entity.expanded) ~= trim(entity.name) then
            add(fields, loc_t(plugin, "label_expanded", "MEANS"), entity.expanded)
        end
        add(fields, loc_t(plugin, "label_category", "CATEGORY"), TermCategory.shown(plugin, entity))
        add(fields, loc_t(plugin, "label_definition", "DEFINITION"), description_of(entity), true)
        return fields
    end

    -- Character sheet: identity, then the portrait, then the spoken lines,
    -- then the supporting details a reader looks up afterwards.
    entity = M.enrichCharacter(plugin, entity)
    add(fields, loc_t(plugin, "label_role", "ROLE"), entity.role)
    add(fields, loc_t(plugin, "label_age", "AGE"), RichFields.ageDisplayForCharacter(plugin, entity))
    add(fields, loc_t(plugin, "label_sex", "SEX"), sex_of(plugin, entity))
    local status = xray_utils.statusKey(entity.status) or trim(entity.status):lower()
    if present(entity.status) and status ~= "alive" then
        local status_key = "status_" .. status:gsub("%s+", "_")
        local status_text = loc_t(plugin, status_key, entity.status)
        add(fields, loc_t(plugin, "label_status", "STATUS"), status_text)
    end
    add(fields, loc_t(plugin, "label_description", "DESCRIPTION"), description_of(entity), true)
    add(fields, loc_t(plugin, "label_quotes", "QUOTES"), quotes_of(entity), true)
    if present(entity.first_mention) then
        add(fields, loc_t(plugin, "label_first_mention", "FIRST MENTION"), "« " .. trim(entity.first_mention) .. " »", true)
    end
    add(fields, loc_t(plugin, "label_aliases", "ALIAS"), aliases_of(plugin, entity))
    add(fields, loc_t(plugin, "label_occupation", "OCCUPATION"), detail(plugin, entity, "occupation"))
    add(fields, loc_t(plugin, "label_birth", "BIRTH"), birth_of(plugin, entity), true)
    add(fields, loc_t(plugin, "label_death", "DEATH"), death_of(entity), true)
    add(fields, loc_t(plugin, "label_physical_traits", "PHYSICAL TRAITS"), entity.physical_traits, true)
    add(fields, loc_t(plugin, "label_mental_traits", "MENTAL TRAITS"), entity.mental_traits, true)
    add(fields, loc_t(plugin, "label_opinions", "OPINIONS"), RichFields.opinionsOf(entity), true)
    add(fields, loc_t(plugin, "label_decisive_actions", "DECISIVE ACTIONS"), entity.decisive_actions, true)
    add(fields, loc_t(plugin, "label_events", "EVENTS"), events_of(entity), true)
    return fields
end

local function scale(value)
    if Screen.scaleBySize then return Screen:scaleBySize(value) end
    return value
end

function M.appendHeader(components, title, opts)
    opts = opts or {}
    local align = opts.align or "left"
    local width = opts.width or 400
    local face = opts.face or Font:getFace("cfont", opts.fs or 22)
    local close_size = math.max(scale(48), math.floor((opts.fs or 22) * 1.8))
    table.insert(components, VerticalSpan:new{ width = scale(18) })
    local title_widget = TextBoxWidget:new{
        text = title or "???",
        face = face,
        width = math.max(40, width - close_size - scale(12)),
        bold = true,
        alignment = align,
    }
    local close_widget = nil
    if opts.on_close then
        local ok_button, Button = pcall(require, "ui/widget/button")
        if ok_button and Button then
            local ok_close, button = pcall(function()
                return Button:new{
                    text = "✕",
                    text_font_size = math.max(28, math.floor(close_size * 0.55)),
                    text_font_bold = true,
                    width = close_size,
                    height = close_size,
                    bordersize = scale(2),
                    radius = scale(6),
                    margin = 0,
                    padding = 0,
                    callback = opts.on_close,
                }
            end)
            if ok_close then close_widget = button end
        end
    end
    if close_widget then
        local row = HorizontalGroup:new{ align = "center" }
        if align == "right" then
            table.insert(row, close_widget)
            table.insert(row, HorizontalSpan:new{ width = scale(8) })
            table.insert(row, title_widget)
        else
            table.insert(row, title_widget)
            table.insert(row, HorizontalSpan:new{ width = scale(8) })
            table.insert(row, close_widget)
        end
        table.insert(components, row)
    else
        table.insert(components, title_widget)
    end
    table.insert(components, VerticalSpan:new{ width = scale(8) })
end

-- opts.flat leaves out the frame, so that fields line up with the name above them
local function card_pad(opts)
    return opts.flat and 0 or opts.pad or 12
end

local function inner_width(opts)
    local width = opts.width or 400
    local pad = card_pad(opts)
    return math.max(40, width - 2 * pad - (opts.flat and 0 or 2))
end

local function make_card(rows, opts)
    return FrameContainer:new{
        bordersize = opts.flat and 0 or 1,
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
            fgcolor = LABEL_COLOR,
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
            fgcolor = LABEL_COLOR,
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
    local screen_h = Screen:getHeight()
    -- Leave room for the action rows and the close icon row. A sheet capped
    -- only by a screen ratio can still push the dialog past the screen edges.
    local reserved = math.max(scale(220), math.floor(screen_h * 0.30))
    local max_h = math.min(math.floor(screen_h * (max_ratio or 0.62)), screen_h - reserved)
    max_h = math.max(scale(160), max_h)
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
