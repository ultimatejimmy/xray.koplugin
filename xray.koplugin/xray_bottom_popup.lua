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

local function makeMenuIcon(icon_file, icon_sz, container_w)
    local sz = icon_sz or (Screen.scaleBySize and Screen:scaleBySize(18) or 18)
    local w = container_w or (Screen.scaleBySize and Screen:scaleBySize(28) or 28)
    return CenterContainer:new{
        dimen = Geom:new{ w = w, h = Screen.scaleBySize and Screen:scaleBySize(36) or 36 },
        ImageWidget:new{
            file = getAssetPath(icon_file),
            width = sz,
            height = sz,
            scale_factor = 0,
            is_icon = true,
            alpha = true,
        }
    }
end

local DEFAULT_POPUP_FONT_SIZE = 22

local function _textHasCJK(text)
    return utils:textHasCJK(text)
end

local function _getTruncatedText(text, limit_en, threshold_en)
    return utils:getTruncatedText(text, limit_en, threshold_en)
end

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
    local btn_padding_v   = (Size.padding and Size.padding.small) or 4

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

    local icon_box = math.floor(fs * 1.8)
    local icon_gap = math.max(6, math.floor(fs * 0.4))
    local function make_icon_btn(bdef, is_focused)
        -- No box around the icon unless it has hardware-key focus
        local border = is_focused and 3 or 0
        local frame = FrameContainer:new{
            padding    = 0,
            margin     = 0,
            radius     = 4,
            bordersize = border,
            color      = Blitbuffer.COLOR_BLACK,
            CenterContainer:new{
                dimen = Geom:new{ w = icon_box - 2 * border, h = icon_box - 2 * border },
                ImageWidget:new{
                    file = getAssetPath(bdef.icon),
                    width = math.floor(fs * 1.1),
                    height = math.floor(fs * 1.1),
                    scale_factor = 0,
                    is_icon = true,
                    alpha = true,
                },
            },
        }
        local item = InputContainer:new{ frame }
        item.getSize = function() return { w = icon_box, h = icon_box } end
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

    -- 2. Aliases
    local aliases_str
    if e.aliases then
        local kept = {}
        local name_lower = (e.name or ""):lower()
        local src = (type(e.aliases) == "table") and e.aliases
                 or (type(e.aliases) == "string") and { e.aliases } or {}
        for _, a in ipairs(src) do
            local al = tostring(a):match("^%s*(.-)%s*$")
            if #al > 1 and not name_lower:find(al:lower(), 1, true) then
                table.insert(kept, al)
            end
        end
        if #kept > 0 then aliases_str = table.concat(kept, ", ") end
    end
    if aliases_str then
        table.insert(vg_components, VerticalSpan:new{ width = gap })
        table.insert(vg_components, make_text(get_loc_t("label_aliases", "ALIASES") .. ": " .. aliases_str, face_small_normal, "justify"))
        has_metadata = true
    end

    -- 3. Combined non-description attributes (Role, Occupation, Gender)
    local attrs = {}
    if e.role and e.role ~= "" and e.role ~= "---" then
        table.insert(attrs, e.role)
    end
    if e.occupation and e.occupation ~= "" and e.occupation ~= "---" then
        table.insert(attrs, e.occupation)
    end
    local gender = require(plugin_path .. "xray_utils").localizeAttribute("gender", e.gender, self.plugin and self.plugin.loc)
    if gender then
        table.insert(attrs, gender)
    end

    if #attrs > 0 then
        table.insert(vg_components, VerticalSpan:new{ width = gap })
        table.insert(vg_components, make_text(table.concat(attrs, " | "), face_small_normal, "justify"))
        has_metadata = true
    end

    -- 6. AI Reasoning
    if e.ai_reasoning and e.ai_reasoning ~= "" then
        table.insert(vg_components, VerticalSpan:new{ width = gap })
        table.insert(vg_components, make_text("[" .. get_loc_t("label_reasoning", "AI REASONING") .. "]\n" .. e.ai_reasoning, face_small_normal, "justify"))
        has_metadata = true
    end

    -- 7. Description (with Preview/Read More truncation)
    local desc_str = tostring(e.description or e.biography or e.definition or e.desc or "")
    desc_str = desc_str:match("^%s*(.-)%s*$")
    local display_desc = desc_str
    local is_truncated = false
    if desc_str ~= "" then
        display_desc, is_truncated = _getTruncatedText(desc_str, 350, 400)
        if is_truncated then
            local last_space = display_desc:match("^.*()%s")
            if last_space then
                display_desc = display_desc:sub(1, last_space - 1)
            end
            display_desc = display_desc .. " ..."
        end
        local desc_gap = has_metadata and fs or gap
        table.insert(vg_components, VerticalSpan:new{ width = desc_gap })
        table.insert(vg_components, make_text(display_desc, face_normal, "justify"))
    end

    -- ── buttons ──────────────────────────────────────────────────────────────
    local plugin = self.plugin
    local linked_enabled = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.linked_entries_enabled ~= false
    local related = {}
    if linked_enabled and plugin and plugin.findRelatedEntities then
        related = plugin:findRelatedEntities(desc_str or "", e.name, e) or {}
    end
    local mentions_enabled = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.mentions_enabled ~= false

    local raw_button_defs = {}

    -- A. Read More button (if truncated)
    if is_truncated then
        table.insert(raw_button_defs, {
            label = get_loc_t("read_more", "Read More"),
            cb = function()
                UIManager:close(self)
                local TextViewer = require("ui/widget/textviewer")
                local full_text_for_viewer = tostring(e.name or "?") .. "\n"
                if #attrs > 0 then
                    full_text_for_viewer = full_text_for_viewer .. table.concat(attrs, " | ") .. "\n"
                end
                if aliases_str then
                    full_text_for_viewer = full_text_for_viewer .. get_loc_t("label_aliases", "Aliases") .. ": " .. aliases_str .. "\n"
                end
                full_text_for_viewer = full_text_for_viewer .. "\n" .. desc_str
                if e.ai_reasoning and e.ai_reasoning ~= "" then
                    full_text_for_viewer = full_text_for_viewer .. "\n\n[" .. get_loc_t("label_reasoning", "AI Reasoning") .. "]\n" .. e.ai_reasoning
                end
                local viewer = TextViewer:new{
                    modal = true, -- the list underneath is modal
                    title = e.name,
                    text = full_text_for_viewer,
                }
                UIManager:show(viewer)
            end,
        })
    end

    -- Past Evolution button
    local evolution_enabled = plugin and plugin.ai_helper and plugin.ai_helper.settings and plugin.ai_helper.settings.evolution_enabled ~= false
    local has_evo = evolution_enabled and (((plugin and plugin.hasEntityEvolution) and plugin:hasEntityEvolution(e))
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
            label = get_loc_t("linked_entries", "Linked Entries"),
            cb = function()
                UIManager:close(self)
                if plugin and plugin.showRelatedEntities then
                    plugin:showRelatedEntities(related, nil, e)
                end
            end,
        })
    end

    -- C. Find Mentions button
    if mentions_enabled and not e.is_timeline and not e.is_conversion then
        table.insert(raw_button_defs, {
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

    -- Edit and Delete (list popups only) are icons beside the name
    local edit_btn = self.list_entity and plugin and plugin.getEditButton
        and plugin:getEditButton(self.list_entity, self.list_opts)
    if edit_btn then
        table.insert(raw_button_defs, { label = edit_btn.label, cb = edit_btn.callback, icon = "edit-3.svg" })
    end
    -- The popup stays open until a deletion is confirmed
    local delete_btn = self.list_entity and plugin and plugin.getDeleteButton
        and plugin:getDeleteButton(self.list_entity)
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

    if #raw_button_defs > 0 then
        if self.focused_btn_index > #raw_button_defs then self.focused_btn_index = #raw_button_defs end
        if self.focused_btn_index < 1 then self.focused_btn_index = 1 end
    else
        self.focused_btn_index = 1
    end

    self.active_button_defs = raw_button_defs

    -- Read More sits directly under the text; every other action shares one row.
    -- Font/padding shrink step by step until the whole row fits the popup width.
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

    local has_read_more = is_truncated and #raw_button_defs > 0
    local action_count = #raw_button_defs - (has_read_more and 1 or 0)
    for _, bdef in ipairs(raw_button_defs) do
        if bdef.icon then action_count = action_count - 1 end
    end
    local cur_fs_btn = (action_count >= 3) and math.max(12, math.min(14, fs_btn - 2)) or fs_btn
    local cur_pad_h = (action_count >= 3) and 8 or btn_padding_h
    local span_w = (action_count >= 3) and math.max(6, gap) or math.max(12, gap * 2)

    local active_btns = build_btns(cur_fs_btn, cur_pad_h)
    local tries = { {cur_fs_btn, cur_pad_h}, {12, 6}, {11, 5}, {10, 4} }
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
            icons_w = icons_w + icon_box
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
    table.insert(vg_components, 1, name_widget)

    if btn_row and #btn_row > 0 then
        table.insert(vg_components, VerticalSpan:new{ width = has_read_more and math.max(14, gap * 3) or math.max(18, gap * 4) })
        table.insert(vg_components, btn_row)
    end

    local vg = VerticalGroup:new(vg_components)

    -- ── frame: line flush on top, then padded content ─────────────────────
    local line_h    = (Size.line and Size.line.thick) or 2
    local separator = LineWidget:new{
        dimen      = Geom:new{ w = sw, h = line_h },
        background = Blitbuffer.COLOR_DARK_GRAY,
    }

    local pad_top_px    = math.floor(fs * 0.55)
    local pad_bottom_px = math.floor(fs * 0.85)
    if Device:isAndroid() then
        local safe_bottom = 20
        if Screen.scaleBySize then
            safe_bottom = Screen:scaleBySize(20)
        end
        pad_bottom_px = pad_bottom_px + safe_bottom
    end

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
    local popup_y = sh - popup_h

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
    return true
end

function XRayBottomPopup:onCloseWidget()
    if self.plugin then
        self.plugin.active_details_dialog = nil
    end
    UIManager:setDirty(nil, "ui")
end

local function showBottomPopup(plugin, entity, opts)
    if not entity then return end
    if plugin.active_details_dialog then
        UIManager:close(plugin.active_details_dialog)
        plugin.active_details_dialog = nil
    end

    local normalized = {}
    for k, v in pairs(entity) do normalized[k] = v end

    if plugin.getUnlockedAliases then
        normalized.aliases = plugin:getUnlockedAliases(entity)
    end
    if plugin.getDisplayName and entity.name_history then
        normalized.name = plugin:getDisplayName(entity)
    end

    if plugin.resolveEntityState and (entity.states and #entity.states > 0) then
        local r_role, r_status, r_desc = plugin:resolveEntityState(entity)
        if r_role then normalized.role = r_role end
        if r_status then normalized.status = r_status end
        if r_desc and r_desc ~= "---" then normalized.description = r_desc end
    elseif plugin.resolveDescriptionForPage then
        local resolved = plugin:resolveDescriptionForPage(entity)
        if resolved and resolved ~= "---" then
            normalized.description = resolved
        end
    end
    if entity.user_edits and plugin.resolveEntityState then
        local r_role, r_status = plugin:resolveEntityState(entity)
        normalized.role, normalized.status = r_role, r_status
        normalized.gender = plugin:resolveEntityDetail(entity, "gender")
        normalized.occupation = plugin:resolveEntityDetail(entity, "occupation")
        local resolved = plugin:resolveDescriptionForPage(entity)
        if resolved and resolved ~= "---" then
            -- The popup reads `description` first, whatever the entry type
            normalized.description = resolved
        end
    end
    if not normalized.description and normalized.biography then
        normalized.description = normalized.biography
    end
    if not normalized.description and normalized.definition then
        normalized.description = normalized.definition
    end
    if not normalized.role and normalized.category and normalized.category ~= "" then
        normalized.role = require(plugin_path .. "xray_utils").localizeAttribute("category", normalized.category, plugin and plugin.loc)
            or normalized.category
    end

    local fs  = _getPopupFontSize(plugin)
    local pad = 28  -- default
    if G_reader_settings then
        pad = G_reader_settings:readSetting("xray_popup_margin") or pad
    end
    local popup = XRayBottomPopup:new{
        modal           = true,
        entity          = normalized,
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
    UIManager:show(popup)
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



-- Multi-calling convention wrappers
local raw_showBottomPopup = showBottomPopup
M.showBottomPopup = function(self_or_plugin, entity_or_opts, maybe_opts)
    if type(entity_or_opts) == "table" and (entity_or_opts.name or entity_or_opts.description or entity_or_opts.category or entity_or_opts.biography or entity_or_opts.definition) then
        return raw_showBottomPopup(self_or_plugin, entity_or_opts, maybe_opts)
    else
        return raw_showBottomPopup(self_or_plugin, entity_or_opts, maybe_opts)
    end
end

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
