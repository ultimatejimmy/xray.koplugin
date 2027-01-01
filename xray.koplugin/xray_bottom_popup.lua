-- Bottom-panel popup widget and popup font metric calculations
local Blitbuffer      = require("ffi/blitbuffer")
local Font            = require("ui/font")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local InputContainer  = require("ui/widget/container/inputcontainer")
local FrameContainer  = require("ui/widget/container/framecontainer")
local LeftContainer   = require("ui/widget/container/leftcontainer")
local RightContainer  = require("ui/widget/container/rightcontainer")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local TextBoxWidget   = require("ui/widget/textboxwidget")
local LineWidget      = require("ui/widget/linewidget")
local Button          = require("ui/widget/button")
local Size            = require("ui/size")
local CenterContainer = require("ui/widget/container/centercontainer")
local ImageWidget     = require("ui/widget/imagewidget")
local Screen          = require("device").screen
local UIManager       = require("ui/uimanager")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")
local Sheet = require(plugin_path .. "xray_sheet")

local _asset_path_cache = {}
local function getAssetPath(filename)
    if _asset_path_cache[filename] then
        return _asset_path_cache[filename]
    end
    local info = debug.getinfo(1, "S")
    local file_dir = (info and info.source and info.source:match("^@?(.*[/\\])")) or ""
    local candidates = {
        file_dir .. "assets/" .. filename,
        file_dir .. "../assets/" .. filename,
        "plugins/xray.koplugin/assets/" .. filename,
        "./plugins/xray.koplugin/assets/" .. filename,
    }
    for _, path in ipairs(candidates) do
        local f = io.open(path, "r")
        if f then
            f:close()
            _asset_path_cache[filename] = path
            return path
        end
    end
    local fallback = "plugins/xray.koplugin/assets/" .. filename
    _asset_path_cache[filename] = fallback
    return fallback
end

local DEFAULT_POPUP_FONT_SIZE = 22

local function _isCJKFontFamily(family)
    if not family then return false end
    local fl = family:lower()
    return (fl:find("cjk") or fl:find("han") or fl:find("wenquanyi")
        or fl:find("noto.*jp") or fl:find("noto.*sc") or fl:find("noto.*tc")
        or fl:find("noto.*kr") or fl:find("source han") or fl:find("adobe")
        or fl:find("kozuka") or fl:find("hiragino") or fl:find("meiryo")
        or fl:find("yugothic") or fl:find("simhei") or fl:find("simsun")
        or fl:find("mingliu") or fl:find("kaiti") or fl:find("fangzheng")) ~= nil
end

local function _getPopupFontSize(plugin)
    local p = (plugin and plugin.plugin) or plugin
    local size
    if p and p.ui and p.ui.font and p.ui.font.configurable then
        size = p.ui.font.configurable.font_size
    elseif G_reader_settings then
        size = G_reader_settings:readSetting("cre_font_size")
              or G_reader_settings:readSetting("kopt_font_size")
    end
    if size then
        return size
    end
    if Screen.scaleBySize then
        return Screen:scaleBySize(22)
    end
    return 22
end

local M = {}

function M:calculatePopupFontMetrics(entity_or_text, opts)
    local plugin = (self and self.plugin) or self
    local base_fs = _getPopupFontSize(plugin)

    local font_setting = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.popup_font_size
    local font_offset = 0
    if font_setting == "small" then
        font_offset = -2
    elseif font_setting == "large" then
        font_offset = 3
    elseif font_setting == "xlarge" then
        font_offset = 6
    end
    local adjusted_base = math.max(12, base_fs + font_offset)

    local doc_family
    if plugin and plugin.ui and plugin.ui.font then
        doc_family = plugin.ui.font.font_face
    end
    if not doc_family and G_reader_settings then
        doc_family = G_reader_settings:readSetting("cre_font_family")
    end

    local is_arabic = false
    local is_cjk = false

    if type(entity_or_text) == "table" then
        is_arabic = (utils.entityHasArabic and utils:entityHasArabic(entity_or_text)) == true
        is_cjk = (utils.entityHasCJK and utils:entityHasCJK(entity_or_text)) == true
    elseif type(entity_or_text) == "string" then
        is_arabic = (utils.textHasArabic and utils:textHasArabic(entity_or_text)) == true
        is_cjk = (utils.textHasCJK and utils:textHasCJK(entity_or_text)) == true
    end

    if not is_arabic then
        local is_rtl = (plugin and plugin.isRTL and plugin:isRTL()) == true
        local is_ar_font = (utils.isArabicFontFamily and utils:isArabicFontFamily(doc_family)) == true
        is_arabic = is_rtl or is_ar_font
    end
    if not is_cjk then
        is_cjk = _isCJKFontFamily(doc_family) == true
    end

    is_arabic = (is_arabic == true)
    is_cjk = (is_cjk == true)

    local fs, fs_small, fs_btn
    if is_cjk then
        -- CJK glyphs fill the full em-box; scale down to match Latin optical size
        fs = math.max(12, math.min(math.floor(adjusted_base * 0.75), 20))
        fs_small = math.max(11, fs - 3)
        fs_btn = math.max(13, fs - 1)
    elseif is_arabic then
        -- Arabic glyphs have low body x-height and require diacritic headroom;
        -- scale up by ~1.25x and increase maximum ceiling from 20 to 30.
        fs = math.max(16, math.min(math.floor(adjusted_base * 1.25), 30))
        fs_small = math.max(14, math.floor(fs * 0.88))
        fs_btn = math.max(15, fs - 2)
    else
        -- Standard Latin / Western scripts
        fs = math.max(14, math.min(adjusted_base, 24))
        fs_small = math.max(12, fs - 4)
        fs_btn = math.max(14, fs - 2)
    end

    return {
        fs = fs,
        fs_small = fs_small,
        fs_btn = fs_btn,
        is_arabic = is_arabic,
        is_cjk = is_cjk,
        doc_family = doc_family,
    }
end

local function _calculatePopupFontMetrics(target, entity_or_text, opts)
    local caller = (target and target.calculatePopupFontMetrics and target) or M
    return caller:calculatePopupFontMetrics(entity_or_text, opts)
end

local XRayBottomPopup = InputContainer:extend{
    entity      = nil,
    plugin      = nil,
    font_size   = DEFAULT_POPUP_FONT_SIZE,
    margin_size = 28,   -- default symmetric horizontal margin (px)
}

function XRayBottomPopup:init()
    local Device = require("device")
    self.focused_btn_index = self.focused_btn_index or 1
    -- Touch devices show no highlight until a direction key is used
    self.focus_visible = not (Device.isTouchDevice and Device:isTouchDevice())

    self.key_events = {
        PrevButton = {
            { "Left" },
            { "Up" },
        },
        NextButton = {
            { "Right" },
            { "Down" },
        },
        Select = {
            { "Return" },
            { "Press" },
            { "KP_Enter" },
            { "Select" },
            { "Space" },
        },
        Close = {
            { "Escape" },
            { "Back" },
            { "q" },
            { "Q" },
        },
    }
    if Device.hasKeys and Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
        table.insert(self.key_events.Close, { Device.input.group.Back })
    end

    self:_rebuild()
end

function XRayBottomPopup:_rebuild()
    if self._font_fallback then
        self:_buildContent()
        return
    end

    local ok, err = pcall(function() self:_buildContent() end)
    if not ok then
        if self.plugin and self.plugin.log then
            self.plugin:log("XRayPlugin: XRayBottomPopup:_rebuild failed (" .. tostring(err) .. "), retrying with cfont fallback")
        end
        self._font_fallback = true
        local ok2, err2 = pcall(function() self:_buildContent() end)
        if not ok2 and self.plugin and self.plugin.log then
            self.plugin:log("XRayPlugin: XRayBottomPopup fallback rebuild also failed: " .. tostring(err2))
        end
        self._font_fallback = nil
    end
end

function XRayBottomPopup:_buildContent()
    local sw = Screen:getWidth()
    local sh = Screen:getHeight()
    local fs  = self.font_size
    local pad = self.margin_size  -- symmetric left/right/top/bottom

    local function scaled(value)
        return Screen.scaleBySize and Screen:scaleBySize(value) or value
    end
    -- Uniform gap between every block
    local gap = math.max(1, math.floor(fs * 0.08))

    local inner_w = sw - pad * 2

    local e = self.entity or {}

    local metrics = _calculatePopupFontMetrics(self.plugin, e)
    local fs = metrics.fs
    local fs_small = metrics.fs_small
    local fs_btn = metrics.fs_btn
    local is_cjk = metrics.is_cjk
    local is_arabic = metrics.is_arabic
    local doc_family = self._font_fallback and nil or metrics.doc_family
    local Device = require("device")

    local function getFontSafe(preferred_family, size)
        if self._font_fallback or is_cjk or _isCJKFontFamily(preferred_family) then
            return Font:getFace("cfont", size)
        end
        if preferred_family and preferred_family ~= "" then
            local ok, credoc = pcall(require, "document/credocument")
            if ok and credoc and credoc.engineInit then
                local ok2, cre = pcall(credoc.engineInit, credoc)
                if ok2 and cre and cre.getFontFaceFilenameAndFaceIndex then
                    local filename, faceindex = cre.getFontFaceFilenameAndFaceIndex(preferred_family)
                    if not filename then
                        filename, faceindex = cre.getFontFaceFilenameAndFaceIndex(preferred_family, nil, true)
                    end
                    if filename then
                        local face_ok, face = pcall(Font.getFace, Font, filename, size, faceindex)
                        if face_ok and face then return face end
                    end
                end
            end
        end
        return Font:getFace("cfont", size)
    end

    -- Fonts
    local face_normal = getFontSafe(doc_family, fs)
    local face_btn    = Font:getFace("cfont", fs_btn)

    local face_small_normal = getFontSafe(doc_family, fs_small)

    local function make_text(text, face, align, is_bold, width)
        return TextBoxWidget:new{
            text       = text,
            face       = face,
            width      = width or inner_w,
            alignment  = align or ((self.plugin and self.plugin:isRTL()) and "right" or "justify"),
            justified  = true,
            bold       = is_bold,
        }
    end

    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan  = require("ui/widget/horizontalspan")
    local btn_padding_h   = (Size.padding and Size.padding.large) or 12
    local btn_padding_v   = (Size.padding and Size.padding.default) or 5

    local function make_btn(label, cb, is_focused, custom_fs, custom_pad_h)
        return Button:new{
            text            = label,
            text_font_face  = "cfont",
            text_font_size  = custom_fs or fs_btn,
            text_font_bold  = true,
            padding_h       = custom_pad_h or btn_padding_h,
            padding_v       = btn_padding_v,
            margin          = 0,
            radius          = 4,
            bordersize      = is_focused and 3 or 2,
            background      = is_focused and Blitbuffer.Color8(215) or nil,
            callback        = cb,
        }
    end

    local icon_gap = math.max(6, math.floor(fs * 0.4))
    -- The reading font can be small. Every icon still needs a finger-sized target. The
    -- cross fills half of its image and the others nearly all of it, so at these sizes
    -- they look alike.
    local icon_box = math.max(math.floor(fs * 1.8), Screen.scaleBySize and Screen:scaleBySize(64) or 64)
    local close_glyph = math.max(math.floor(fs * 1.1), Screen.scaleBySize and Screen:scaleBySize(40) or 40)
    local action_glyph = math.floor(close_glyph * 0.7)
    local function make_icon_btn(bdef, is_focused)
        -- No box around the icon unless it has hardware-key focus
        local border = is_focused and 3 or 0
        local box = icon_box
        local glyph = bdef.icon == "x.svg" and close_glyph or action_glyph
        local frame = FrameContainer:new{
            padding    = 0,
            margin     = 0,
            radius     = 4,
            bordersize = border,
            color      = Blitbuffer.COLOR_BLACK,
            CenterContainer:new{
                dimen = Geom:new{ w = box - 2 * border, h = box - 2 * border },
                ImageWidget:new{
                    file = getAssetPath(bdef.icon),
                    width = glyph,
                    height = glyph,
                    scale_factor = 0,
                    is_icon = true,
                    alpha = true,
                },
            },
        }
        local item = InputContainer:new{ frame }
        item.getSize = function() return { w = box, h = box } end
        item.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = function()
                return frame.dimen or Geom:new{ x = -1, y = -1, w = 1, h = 1 }
            end } },
        }
        item.onTap = function()
            bdef.cb()
            return true
        end
        return item
    end

    local function get_loc_t(key, default)
        return (self.plugin and self.plugin.loc and self.plugin.loc:t(key)) or default
    end

    -- ── content ──────────────────────────────────────────────────────────────
    local align = (self.plugin and self.plugin:isRTL()) and "right" or "left"
    local vg_components = { align = align }

    -- 1. Name (bold). Added once the buttons are known, as Edit and Delete sit beside it.
    local has_metadata = false

    -- 2. Labeled fields, in the same order as the companion sheet
    local sheet_kind = "character"
    local place_record = e
    if e.is_timeline then
        sheet_kind = "timeline"
    elseif e.definition or e.expanded then
        sheet_kind = "term"
    elseif self.plugin and self.plugin.locations then
        for _, loc_item in ipairs(self.plugin.locations) do
            if loc_item.name and e.name and loc_item.name == e.name then
                sheet_kind = "location"
                place_record = loc_item
                break
            end
        end
    end
    if e.is_timeline and self.timeline_event then
        e.timeline_event = self.timeline_event
    end
    local sheet_fields = Sheet.fieldsFor(self.plugin, e, sheet_kind)
    if #sheet_fields > 0 then
        -- A long sheet scrolls: without room kept for the scrollbar, the text would be cut
        -- on the right and a second bar would appear below it.
        local bar_w = scaled(18)
        local ok_scroll, Scrollable = pcall(require, "ui/widget/container/scrollablecontainer")
        if ok_scroll and type(Scrollable) == "table" and Scrollable.getScrollbarWidth then
            bar_w = Scrollable:getScrollbarWidth()
        end
        local sheet_opts = {
            width = inner_w - bar_w,
            align = align,
            label_face = face_small_normal,
            value_face = face_normal,
            gap = scaled(6),
            flat = true,
        }
        if self.plugin and self.plugin.attachSheetLinks then
            self.plugin:attachSheetLinks(sheet_opts, e, self.list_opts)
        end
        Sheet.appendFields(vg_components, sheet_fields, sheet_opts)
        has_metadata = true
    end

    local wiki_action = sheet_kind == "location" and self.plugin and self.plugin.placeWikipediaAction
        and self.plugin.placeWikipediaAction(self.plugin, place_record)
    if wiki_action == "message" then
        table.insert(vg_components, VerticalSpan:new{ width = gap })
        table.insert(vg_components, make_text(
            get_loc_t("places_start_companion", "Start the companion to see more details."),
            face_small_normal, align))
        has_metadata = true
    end

    -- 6. AI Reasoning
    if e.ai_reasoning and e.ai_reasoning ~= "" then
        table.insert(vg_components, VerticalSpan:new{ width = gap })
        table.insert(vg_components, make_text("[" .. get_loc_t("label_reasoning", "AI REASONING") .. "]\n" .. e.ai_reasoning, face_small_normal, "justify"))
        has_metadata = true
    end

    local desc_str = tostring(e.description or e.biography or e.definition or e.desc or "")
    desc_str = desc_str:match("^%s*(.-)%s*$")

    -- ── buttons ──────────────────────────────────────────────────────────────
    local plugin = self.plugin
    local linked_enabled = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.linked_entries_enabled ~= false
    local related = {}
    if linked_enabled and plugin and plugin.findRelatedEntities then
        plugin:log("XRayPlugin: Sheet related scan start for '" .. tostring(e.name) .. "'")
        related = plugin:findRelatedEntities(desc_str or "", e.name, e) or {}
        plugin:log("XRayPlugin: Sheet related scan done for '" .. tostring(e.name) .. "': " .. tostring(#related))
    end
    local mentions_enabled = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.mentions_enabled ~= false

    -- `secondary` actions move into the "More" menu when the row gets crowded
    local raw_button_defs = {}

    if wiki_action == "button" and plugin and plugin.openPlaceWikipedia then
        table.insert(raw_button_defs, {
            label = get_loc_t("places_open_wikipedia", "Wikipedia"),
            cb = function()
                UIManager:close(self)
                UIManager:nextTick(function()
                    plugin:openPlaceWikipedia(place_record)
                end)
            end,
        })
    end

    if sheet_kind == "location" and plugin and plugin.canShowPlaceOnMap and plugin:canShowPlaceOnMap(place_record) then
        table.insert(raw_button_defs, {
            label = get_loc_t("place_show_on_map", "Show on the map"),
            cb = function()
                UIManager:close(self)
                UIManager:nextTick(function() plugin:showPlaceOnMap(place_record) end)
            end,
        })
    end

    -- Past Evolution button
    local evolution_enabled = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.evolution_enabled ~= false
    -- A word means what it means: only people and places have a story to tell
    local has_evo = evolution_enabled and sheet_kind ~= "term" and (((plugin and plugin.hasEntityEvolution) and plugin:hasEntityEvolution(e))
                    or (e.states and #e.states > 1) or (e.history and #e.history > 1))
    if has_evo and plugin and plugin.showPastEvolution then
        table.insert(raw_button_defs, {
            label = get_loc_t("past_evolution", "Story Arc"),
            cb = function()
                UIManager:close(self)
                UIManager:nextTick(function()
                    plugin:showPastEvolution(e)
                end)
            end,
        })
    end

    -- B. Linked Entries button
    if #related > 0 and not e.is_conversion then
        table.insert(raw_button_defs, {
            secondary = true,
            label = get_loc_t("linked_entries", "Linked Entries"),
            cb = function()
                UIManager:close(self)
                if plugin and plugin.showRelatedEntities then
                    plugin:showRelatedEntities(related, nil, e)
                end
            end,
        })
    end

    -- Character graph / relationships (characters only)
    if plugin and plugin.showCharacterRelationships and e and not e.is_timeline and not e.is_conversion
        and (e.category == "character" or e.source == "series_graph" or e.gender or e.occupation or (plugin.characters and e.name)) then
        -- People listed from the series graph are not in this book's own character list.
        local is_character = e.category == "character" or e.source == "series_graph"
        if not is_character and plugin.characters then
            for _, ch in ipairs(plugin.characters) do
                if ch == e or ch == self.source_entity or (ch.name and e.name and ch.name == e.name) then
                    is_character = true
                    break
                end
            end
        end
        if is_character then
            table.insert(raw_button_defs, 1, {
                label = get_loc_t("graph_relationships", "Relationships"),
                cb = function()
                    UIManager:close(self)
                    plugin:showCharacterRelationships(e)
                end,
            })
            if plugin.askLinkWith then
                table.insert(raw_button_defs, {
                    secondary = true,
                    label = get_loc_t("graph_which_link", "Link with…"),
                    cb = function()
                        UIManager:close(self)
                        plugin:askLinkWith(e)
                    end,
                })
            end
        end
    end

    if self.list_opts and self.list_opts.source == "in_text" and plugin and plugin.correctMentionIdentity
        and not e.is_timeline and not e.is_conversion then
        table.insert(raw_button_defs, {
            secondary = true,
            label = get_loc_t("not_this_person", "This is not that person"),
            cb = function()
                UIManager:close(self)
                local stored = e
                for _, character in ipairs(plugin.characters or {}) do
                    if character.name == e.name then stored = character; break end
                end
                plugin:correctMentionIdentity(stored, self.list_opts)
            end,
        })
    end

    if plugin and sheet_kind ~= "timeline" then
        local word = require(plugin_path .. "xray_reader_words").button(plugin, self.source_entity or e, sheet_kind, self.list_opts,
            function() UIManager:close(self) end)
        if word then table.insert(raw_button_defs, { secondary = true, label = word.label, cb = word.callback }) end
    end

    if sheet_kind == "character" and plugin and plugin.completeFromPage and not e.is_conversion then
        table.insert(raw_button_defs, {
            secondary = true,
            label = get_loc_t("complete_from_page", "Complete with these pages (AI)"),
            cb = function()
                UIManager:close(self)
                local stored = self.source_entity or e
                for _, character in ipairs(plugin.characters or {}) do
                    if character == stored or character.name == e.name then stored = character; break end
                end
                plugin:completeFromPage(stored, self.list_opts)
            end,
        })
    end

    -- C. Find Mentions button
    if mentions_enabled and not e.is_timeline and not e.is_conversion then
        table.insert(raw_button_defs, {
            secondary = true,
            label = get_loc_t("find_mentions", "Find Mentions"),
            cb = function()
                UIManager:close(self)
                if plugin then
                    if     plugin.showMentionsForEntity then plugin:showMentionsForEntity(e)
                    elseif plugin.findMentions          then plugin:findMentions(e)
                    elseif plugin.showMentions          then plugin:showMentions(e)
                    end
                end
            end,
        })
    end

    -- Edit and Delete are icons beside the name
    local editable = self.list_entity or (not e.is_timeline and not e.is_conversion and self.source_entity)
    local edit_btn = editable and plugin and plugin.getEditButton
        and plugin:getEditButton(editable, self.list_opts)
    if edit_btn then
        table.insert(raw_button_defs, { label = edit_btn.label, cb = edit_btn.callback, icon = "edit-3.svg" })
    end
    -- The popup stays open until a deletion is confirmed
    local deletable = self.list_entity or (not e.is_timeline and not e.is_conversion and self.source_entity)
    local delete_btn = deletable and plugin and plugin.getDeleteButton
        and plugin:getDeleteButton(deletable)
    if delete_btn then
        table.insert(raw_button_defs, { label = delete_btn.label, cb = delete_btn.callback, icon = "trash-2.svg" })
    end

    if self.timeline_event and plugin and plugin.getTimelineButtons then
        local icons = { "edit-3.svg", "trash-2.svg" }
        for i, button in ipairs(plugin:getTimelineButtons(self.timeline_event, self.list_opts)) do
            table.insert(raw_button_defs, { label = button.label, cb = button.callback, icon = icons[i] })
        end
    end

    -- D. Highlight Menu button (when opened via auto-popup)
    if self.restore_menu_cb then
        table.insert(raw_button_defs, {
            label = get_loc_t("highlight_menu_btn", "Highlight Menu"),
            cb = function()
                UIManager:close(self)
                self.restore_menu_cb()
            end,
        })
    end

    -- Always keep a visible close control: a tall sheet can leave no room to tap outside.
    table.insert(raw_button_defs, {
        label = get_loc_t("close", "Close"),
        icon = "x.svg",
        cb = function()
            UIManager:close(self)
        end,
    })

    -- Four text buttons no longer fit at a readable size: keep the main ones and put the
    -- others behind one button.
    local text_count, more = 0, {}
    for _, bdef in ipairs(raw_button_defs) do
        if not bdef.icon then text_count = text_count + 1 end
    end
    if text_count > 3 then
        local kept, last_text = {}, 0
        for _, bdef in ipairs(raw_button_defs) do
            if bdef.secondary then
                table.insert(more, bdef)
            else
                table.insert(kept, bdef)
                if not bdef.icon then last_text = #kept end
            end
        end
        if #more > 1 then
            raw_button_defs = kept
            table.insert(raw_button_defs, last_text + 1, {
                label = get_loc_t("more_actions", "More…"),
                cb = function() self:showMoreActions(more) end,
            })
        end
    end

    if #raw_button_defs > 0 then
        if self.focused_btn_index > #raw_button_defs then self.focused_btn_index = #raw_button_defs end
        if self.focused_btn_index < 1 then self.focused_btn_index = 1 end
    else
        self.focused_btn_index = 1
    end

    self.active_button_defs = raw_button_defs

    -- Every action shares one row. Font/padding shrink until the row fits.
    local function build_btns(fs_try, pad_try)
        local out = {}
        for idx, bdef in ipairs(raw_button_defs) do
            local focused = self.focus_visible and idx == self.focused_btn_index
            out[idx] = bdef.icon and make_icon_btn(bdef, focused) or make_btn(bdef.label, bdef.cb, focused, fs_try, pad_try)
        end
        return out
    end
    local function row_width(btns, span, skip_first)
        local w, n = 0, 0
        for i, b in ipairs(btns) do
            if not (skip_first and i == 1) and not raw_button_defs[i].icon then
                w = w + b:getSize().w
                n = n + 1
            end
        end
        return w + math.max(0, n - 1) * span
    end

    local has_read_more = false
    local cur_fs_btn, cur_pad_h = fs_btn, btn_padding_h
    local span_w = scaled(8)

    local active_btns = build_btns(cur_fs_btn, cur_pad_h)
    local tries = { {cur_fs_btn, cur_pad_h}, {16, 10}, {14, 8}, {12, 6}, {11, 5}, {10, 4} }
    for _, t in ipairs(tries) do
        cur_fs_btn, cur_pad_h = math.min(t[1], cur_fs_btn), math.min(t[2], cur_pad_h)
        active_btns = build_btns(cur_fs_btn, cur_pad_h)
        if row_width(active_btns, span_w, has_read_more) <= inner_w then break end
    end

    -- Layout buttons
    local btn_row
    if #active_btns > 0 then
        local rows_vg = { align = "left" }
        local function add_row(list)
            local comps = { align = "center" }
            for i, b in ipairs(list) do
                if i > 1 then table.insert(comps, HorizontalSpan:new{ width = span_w }) end
                table.insert(comps, b)
            end
            if #rows_vg > 0 then table.insert(rows_vg, VerticalSpan:new{ width = math.max(14, gap * 3) }) end
            table.insert(rows_vg, LeftContainer:new{
                dimen = Geom:new{ w = inner_w, h = list[1]:getSize().h },
                HorizontalGroup:new(comps),
            })
        end
        local action_btns = {}
        for i, b in ipairs(active_btns) do
            if not raw_button_defs[i].icon and not (has_read_more and i == 1) then
                table.insert(action_btns, b)
            end
        end
        if has_read_more then add_row({ active_btns[1] }) end
        if #action_btns > 0 then add_row(action_btns) end
        btn_row = VerticalGroup:new(rows_vg)
    end

    local icons, icons_w = { align = "center" }, 0
    for i, b in ipairs(active_btns) do
        if raw_button_defs[i].icon then
            if #icons > 0 then
                table.insert(icons, HorizontalSpan:new{ width = icon_gap })
                icons_w = icons_w + icon_gap
            end
            table.insert(icons, b)
            icons_w = icons_w + b:getSize().w
        end
    end
    local name_widget = make_text(tostring(e.name or "?"), face_normal, "justify", true,
        icons_w > 0 and (inner_w - icons_w - icon_gap) or nil)
    if icons_w > 0 then
        name_widget = HorizontalGroup:new{
            align = "center",
            name_widget,
            HorizontalSpan:new{ width = icon_gap },
            HorizontalGroup:new(icons),
        }
    end
    local function widget_height(widget)
        if not widget or not widget.getSize then return 0 end
        local ok, size = pcall(function() return widget:getSize() end)
        if ok and size and size.h then return size.h end
        return 0
    end

    local body = VerticalGroup:new(vg_components)
    -- Frame padding and the name row sit outside the body. Leaving them out of
    -- the budget makes the sheet taller than the screen, and the name is clipped.
    local line_h = (Size.line and Size.line.thick) or 2
    local pad_top_px = math.max(math.floor(fs * 0.9), Screen.scaleBySize and Screen:scaleBySize(36) or 36)
    local pad_bottom_px = math.floor(fs * 0.85)
    if Device:isAndroid() then
        local safe_bottom = Screen.scaleBySize and Screen:scaleBySize(20) or 20
        pad_bottom_px = pad_bottom_px + safe_bottom
    end
    local name_h = widget_height(name_widget)
    local btn_h = widget_height(btn_row)
    local name_gap = math.max(8, math.floor(fs * 0.25))
    local btn_gap = 0
    if btn_row and #btn_row > 0 then
        btn_gap = scaled(12)
    end
    local chrome_h = line_h + pad_top_px + pad_bottom_px + name_h + name_gap + btn_h + btn_gap
    local body_budget = math.max(math.floor(sh * 0.22), sh - chrome_h)
    local body_widget = body
    if widget_height(body) > body_budget then
        local ok_scroll, ScrollableContainer = pcall(require, "ui/widget/container/scrollablecontainer")
        if ok_scroll and ScrollableContainer then
            body_widget = ScrollableContainer:new{
                dimen = Geom:new{ w = inner_w, h = body_budget },
                show_parent = self,
                -- A long press selects text; a drag or a swipe still scrolls
                ignore_events = { "hold", "hold_pan", "hold_release" },
                body,
            }
            self.cropping_widget = body_widget
        end
    end

    local vg_parts = { align = "left", name_widget }
    table.insert(vg_parts, VerticalSpan:new{ width = name_gap })
    table.insert(vg_parts, body_widget)
    if btn_row and #btn_row > 0 then
        table.insert(vg_parts, VerticalSpan:new{ width = btn_gap })
        table.insert(vg_parts, btn_row)
    end
    local vg = VerticalGroup:new(vg_parts)

    -- ── frame: line flush on top, then padded content ─────────────────────
    local separator = LineWidget:new{
        dimen      = Geom:new{ w = sw, h = line_h },
        background = Blitbuffer.COLOR_DARK_GRAY,
    }

    local outer_vg = VerticalGroup:new{
        align = "left",
        separator,
        FrameContainer:new{
            background     = Blitbuffer.COLOR_WHITE,
            bordersize     = 0,
            radius         = 0,
            padding_top    = pad_top_px,
            padding_bottom = pad_bottom_px,
            padding_left   = pad,
            padding_right  = pad,
            width          = sw,
            vg,
        }
    }

    self.popup_frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        radius     = 0,
        padding    = 0,
        width      = sw,
        outer_vg,
    }

    -- ── positioning ───────────────────────────────────────────────────────
    local popup_h = self.popup_frame:getSize().h
    if popup_h > sh then popup_h = sh end
    local popup_y = math.max(0, sh - popup_h)

    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }

    self.ges_events = {
        TapOutside = {
            GestureRange:new{
                ges     = "tap",
                range   = Geom:new{ x = 0, y = 0, w = sw, h = popup_y },
            },
        },
    }

    local BottomContainer = require("ui/widget/container/bottomcontainer")
    self[1] = BottomContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        self.popup_frame,
    }
    if self.plugin and self.plugin.bindSheetLinkDialog then
        self.plugin:bindSheetLinkDialog(self, self)
    end
    if self.plugin and self.plugin.makeSheetSelectable then
        self.plugin:makeSheetSelectable(self, self.popup_frame, e)
    end
end

-- The less used actions, one per line. The sheet stays open below until one is chosen.
function XRayBottomPopup:showMoreActions(actions)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local rows = {}
    for _, action in ipairs(actions) do
        table.insert(rows, {{
            text = action.label,
            callback = function()
                UIManager:close(dialog)
                action.cb()
            end,
        }})
    end
    dialog = ButtonDialog:new{ modal = true, buttons = rows }
    UIManager:show(dialog)
end

function XRayBottomPopup:onPrevButton()
    local count = self.active_button_defs and #self.active_button_defs or 0
    if count == 0 then return true end
    if not self.focus_visible then
        self.focus_visible = true -- the first press only shows where the focus is
    elseif self.focused_btn_index > 1 then
        self.focused_btn_index = self.focused_btn_index - 1
    else
        self.focused_btn_index = count
    end
    self:_rebuild()
    UIManager:setDirty(self, "ui")
    return true
end

function XRayBottomPopup:onNextButton()
    local count = self.active_button_defs and #self.active_button_defs or 0
    if count == 0 then return true end
    if not self.focus_visible then
        self.focus_visible = true
    elseif self.focused_btn_index < count then
        self.focused_btn_index = self.focused_btn_index + 1
    else
        self.focused_btn_index = 1
    end
    self:_rebuild()
    UIManager:setDirty(self, "ui")
    return true
end

function XRayBottomPopup:onSelect()
    if self.active_button_defs and #self.active_button_defs > 0 then
        if not self.focus_visible then
            self.focus_visible = true -- show what Enter would open before opening it
            self:_rebuild()
            UIManager:setDirty(self, "ui")
            return true
        end
        local def = self.active_button_defs[self.focused_btn_index or 1]
        if def and def.cb then
            def.cb()
            return true
        end
    end
    return true
end

function XRayBottomPopup:onTapOutside()
    UIManager:close(self)
    return true
end

function XRayBottomPopup:onClose()
    UIManager:close(self)
    return true
end

function XRayBottomPopup:onShow()
    UIManager:setDirty(self, "ui")
    if self.plugin then self.plugin._details_sheet_open = true end
    return true
end

function XRayBottomPopup:onCloseWidget()
    if self.plugin then
        self.plugin.active_details_dialog = nil
        local pending_rebuild = self.plugin._pending_series_graph_rebuild
        self.plugin._pending_series_graph_rebuild = nil
        self.plugin._details_sheet_open = false
        if self.plugin.refreshEntityUnderlinesAfterSheet then
            pcall(function() self.plugin:refreshEntityUnderlinesAfterSheet() end)
        end
        if pending_rebuild and self.plugin.scheduleRebuildSeriesGraphFromCaches then
            UIManager:nextTick(function()
                if self.plugin and not self.plugin.destroyed and not self.plugin._details_sheet_open then
                    pcall(function() self.plugin:scheduleRebuildSeriesGraphFromCaches() end)
                end
            end)
        end
    end
    UIManager:setDirty(nil, "ui")
end

-- shown: what the library says of it here, when that was asked already (xray_shown.lua)
local function showBottomPopup(plugin, entity, opts, shown)
    if not entity then return end
    local started = os.clock()
    if plugin.active_details_dialog then
        UIManager:close(plugin.active_details_dialog)
        plugin.active_details_dialog = nil
    end
    if plugin.stashEntityUnderlineBoxes then
        pcall(function() plugin:stashEntityUnderlineBoxes() end)
    end

    local normalized = {}
    if shown == nil and plugin.shownFromLibrary then shown = plugin:shownFromLibrary(entity) end
    for k, v in pairs(shown or entity) do normalized[k] = v end
    normalized.conversion = opts and opts.conversion or nil
    if not shown then
        if plugin.hideUnreached and not entity.is_timeline then plugin:hideUnreached(normalized, entity) end

        if plugin.getUnlockedAliases and entity.aliases and #entity.aliases > 0 and (entity.alias_visible_from or entity.alias_hidden_from or entity.name_history) then
            normalized.aliases = plugin:getUnlockedAliases(entity)
        elseif entity.aliases then
            normalized.aliases = entity.aliases
        end
        if plugin.getDisplayName and entity.name_history then
            normalized.name = plugin:getDisplayName(entity)
        end

        -- Resolved on every opening: a saved copy would still show the text an edit has just replaced
        local resolved_role, resolved_status, resolved_desc
        if plugin.resolveEntityState and ((entity.states and #entity.states > 0) or entity.user_edits) then
            resolved_role, resolved_status, resolved_desc = plugin:resolveEntityState(entity)
        elseif plugin.resolveDescriptionForPage then
            resolved_desc = plugin:resolveDescriptionForPage(entity)
        end
        if resolved_role then normalized.role = resolved_role end
        if resolved_status then normalized.status = resolved_status end
        if resolved_desc and resolved_desc ~= '---' then normalized.description = resolved_desc end

        -- Every other edited field is applied by Sheet.enrichCharacter
        if entity.user_edits and plugin.resolveEntityDetail then
            normalized.gender = plugin:resolveEntityDetail(entity, 'gender')
            normalized.occupation = plugin:resolveEntityDetail(entity, 'occupation')
        end
    end
    if not normalized.description and normalized.biography then
        normalized.description = normalized.biography
    end
    if not normalized.description and normalized.definition then
        normalized.description = normalized.definition
    end
    if normalized.is_timeline and SeriesManager.displayBookChapterLabel then
        normalized.name = SeriesManager.displayBookChapterLabel(normalized.name, entity.source_book or (opts and opts.timeline_event and opts.timeline_event.source_book), plugin and plugin.loc)
    end
    -- Rich fields stay separate so the sheet can show them as labeled rows.
    if normalized.description and SeriesManager.displaySeriesDescription then
        normalized.description = SeriesManager.displaySeriesDescription(normalized.description, plugin and plugin.loc)
    end
    if normalized.definition and SeriesManager.displaySeriesDescription then
        normalized.definition = SeriesManager.displaySeriesDescription(normalized.definition, plugin and plugin.loc)
    end
    if normalized.biography and SeriesManager.displaySeriesDescription then
        normalized.biography = SeriesManager.displaySeriesDescription(normalized.biography, plugin and plugin.loc)
    end
    if not normalized.role and normalized.category and normalized.category ~= "" then
        normalized.role = normalized.category
    end

    local fs  = _getPopupFontSize(plugin)
    local pad = math.max(28, Screen.scaleBySize and Screen:scaleBySize(16) or 28)
    if G_reader_settings then
        pad = G_reader_settings:readSetting("xray_popup_margin") or pad
    end
    local popup = XRayBottomPopup:new{
        modal           = true,
        entity          = normalized,
        source_entity   = entity,
        plugin          = plugin,
        font_size       = fs,
        margin_size     = pad,
        restore_menu_cb = opts and opts.restore_menu_cb,
        -- The stored entry itself; `entity` above is a copy resolved for display
        list_entity     = opts and opts.source == "menu" and entity or nil,
        list_opts       = opts,
        timeline_event  = opts and opts.source == "menu" and opts.timeline_event or nil,
    }
    plugin.active_details_dialog = popup
    plugin._details_sheet_open = true
    UIManager:show(popup)
    if plugin.log then plugin:log(string.format("XRayPlugin: Sheet built in %.0f ms", (os.clock() - started) * 1000)) end
end

local function shouldUseBottomPopup(plugin, opts)
    local settings = plugin.ai_helper and plugin.ai_helper.settings
    if not settings then return false end

    -- Migrate old settings if they exist and booleans are not set yet
    if settings.entity_ui_mode and settings.ui_popup_intext == nil and settings.ui_popup_menu == nil then
        local mode = settings.entity_ui_mode
        local intext = (mode == "both" or mode == "in_text_only")
        local menu = (mode == "both" or mode == "menu_only")
        settings.ui_popup_intext = intext
        settings.ui_popup_menu = menu
        settings.entity_ui_mode = nil
        pcall(function() plugin.ai_helper:saveSettings({
            ui_popup_intext = intext,
            ui_popup_menu = menu
        }) end)
    end

    local ui_popup_intext = settings.ui_popup_intext
    if ui_popup_intext == nil then ui_popup_intext = true end
    local ui_popup_menu = settings.ui_popup_menu
    if ui_popup_menu == nil then ui_popup_menu = false end

    if opts and opts.source == "in_text" then
        return ui_popup_intext
    elseif opts and opts.source == "menu" then
        return ui_popup_menu
    end
    return ui_popup_intext
end



M.showBottomPopup = showBottomPopup

-- Called with the plugin twice, or once
local raw_shouldUseBottomPopup = shouldUseBottomPopup
M.shouldUseBottomPopup = function(self_or_plugin, maybe_opts)
    if type(maybe_opts) == "table" or maybe_opts == nil then
        return raw_shouldUseBottomPopup(self_or_plugin, maybe_opts)
    else
        return raw_shouldUseBottomPopup(self_or_plugin)
    end
end

M.XRayBottomPopup = XRayBottomPopup

return M
