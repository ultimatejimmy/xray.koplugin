-- xray_unitscanner.lua - Page scanning, underline rendering, and tooltip UI
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local InfoMessage = require("ui/widget/infomessage")
local ProgressBarDialog = require("ui/widget/progressbardialog")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local RenderText = require("ui/rendertext")
local logger = require("logger")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local xray_units = require(plugin_path .. "xray_units")
local OldUnits = require(plugin_path .. "xray_old_units")
local XRayLogger = require(plugin_path .. "xray_logger")
local xray_utils = require(plugin_path .. "xray_utils")
local conductor = require(plugin_path .. "xray_conductor")

local function log(msg)
    XRayLogger:log("UnitScanner: " .. tostring(msg))
end

local RANGE_SEPS = {
    "-",
    "\226\128\145", -- Non-breaking hyphen U+2011 (‑)
    "\226\128\146", -- Figure dash U+2012 (‒)
    "\226\128\147", -- En dash U+2013 (–)
    "\226\128\148", -- Em dash U+2014 (—)
    "\226\128\149", -- Horizontal bar U+2015 (―)
    "\226\136\146", -- Minus sign U+2212 (−)
    "\239\185\163", -- Small hyphen-minus U+FE63 (﹣)
    "\239\188\141", -- Fullwidth hyphen-minus U+FF0D (－)
    "~",
    "/",
    "\227\128\156", -- Wave dash U+301C (〜)
}

-- Word connectors for ranges ("5 to 10", "п'ять чи шість")
local RANGE_WORD_CONNECTORS = { "to", "or", "до", "або", "чи", "или" }
-- Letters (including UTF-8 bytes for Cyrillic), digits and apostrophes
local WORD_CHARS = "[%a\128-\255%d']"

-- Strip edge quotes, dashes and symbols like ° (ASCII quotes, UTF-8 lead bytes C2 and E2)
local function strip_edge_symbols(w)
    local prev
    repeat
        prev = w
        w = w:gsub("^['\"]+", ""):gsub("['\"]+$", "")
        w = w:gsub("^[\194\226][\128-\191]+", ""):gsub("[\194\226][\128-\191]+$", "")
    until w == prev
    return w
end

local function escape_pattern(alias)
    -- Escape for the regex engine, not Lua patterns
    local esc = alias:gsub("([%.%+%?%*%^%$%(%)%[%]{}|\\])", "\\%1")
    -- Replace spaces with [\s·]+ to match standard whitespace and KOReader Guided Dots without SRELL alternation groups
    esc = esc:gsub("%s+", "[\\s\194\183]+")
    return esc
end

local M = {}

local UNIT_SCAN_POLL_INTERVAL = 0.1 -- 100ms for responsive progress & cancel
local UNIT_SCAN_TIMEOUT = 300       -- 5 minutes watchdog
local UNIT_SCAN_FETCH_RETRY_DELAY = 3 -- defer if AI fetch active
local UNIT_SCAN_FETCH_MAX_RETRIES = 40
local UNIT_SCAN_SLICE = 0.03        -- 30ms max slice for cooperative yielding
local UNIT_SCAN_STEP_DELAY = 0.05   -- 50ms event-loop breather between in-process slices
local UNIT_AUTO_RETRY_DELAY = 30    -- seconds before single auto-scan subprocess retry

local function _getFFIUtil()
    if _G.XRAY_DISABLE_UNIT_SUBPROCESS then return nil end
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or type(ffiutil) ~= "table" then return nil end
    if type(ffiutil.runInSubProcess) ~= "function"
        or type(ffiutil.isSubProcessDone) ~= "function"
        or type(ffiutil.terminateSubProcess) ~= "function"
        or type(ffiutil.readAllFromFD) ~= "function"
        or type(ffiutil.writeToFD) ~= "function" then
        return nil
    end
    return ffiutil
end
M._getFFIUtil = _getFFIUtil

-- Returns current page number safely
local function _getCurrentPage(plugin)
    if plugin and plugin.last_pageno then return plugin.last_pageno end
    return xray_utils:getCurrentPage(plugin) or 1
end

-- Tile caches for underline rendering
local _wavy_svg_template
local _wavy_tile_cache = {}
local _circle_tile_cache = {}

-- Clear underlines overlay
function M:clearTileCaches()
    if _wavy_tile_cache then
        for _, tile in pairs(_wavy_tile_cache) do
            if tile and type(tile) == "table" and type(tile.free) == "function" then
                pcall(function() tile:free() end)
            end
        end
        _wavy_tile_cache = {}
    end
    if _circle_tile_cache then
        for _, tile in pairs(_circle_tile_cache) do
            if tile and type(tile) == "table" and type(tile.free) == "function" then
                pcall(function() tile:free() end)
            end
        end
        _circle_tile_cache = {}
    end
end

function M:clearUnitUnderlines()
    self.unit_conversion_boxes = nil
    self.unit_xp_matches = nil
    self.unit_matches_by_page = nil
    self._box_cache_sig = nil
    self._unit_cache_load_attempted = nil
    self:clearTileCaches()
    if self.ui and self.ui.view and self.ui.view.dialog then
        UIManager:setDirty(self.ui.view.dialog, "ui")
    end
end

-- Paint overlay underlines using registerViewModule or fallback to view.paintTo
function M:mountUnderlineOverlay()
    log("mountUnderlineOverlay called")
    local plugin = self
    local view = self.ui and self.ui.view
    if not view then
        log("mountUnderlineOverlay: no self.ui.view found")
        return
    end

    if view.registerViewModule then
        view:registerViewModule("xray_unit_underlines", {
            paintTo = function(_this, bb, _x, _y)
                if plugin.destroyed or not plugin.ui or not plugin.ui.document then return end
                local ok, err = pcall(function() plugin:_drawUnitUnderlines(bb) end)
                if not ok then
                    log("draw error: " .. tostring(err))
                end
            end
        })
        log("mountUnderlineOverlay: registered view module xray_unit_underlines")
        return
    end

    if self._paintTo_wrapped then
        log("mountUnderlineOverlay: already wrapped")
        return
    end
    local orig = view.paintTo
    view.paintTo = function(view_self, bb, x, y)
        orig(view_self, bb, x, y) -- draw reader page first
        if plugin.destroyed or not plugin.ui or not plugin.ui.document then return end
        local ok, err = pcall(function() plugin:_drawUnitUnderlines(bb) end)
        if not ok then
            log("draw error: " .. tostring(err))
            logger.warn("XRayPlugin: draw error: " .. tostring(err))
        end
    end
    self._paintTo_wrapped = true
    log("mountUnderlineOverlay: successfully wrapped view.paintTo")
end

local function _getCacheSig(self)
    local doc = self.ui and self.ui.document
    if not doc then return "" end
    local page = _getCurrentPage(self)
    local pos = ""
    if doc.getCurrentPos then
        pcall(function() pos = doc:getCurrentPos() end)
    end
    local hash = ""
    if doc.getDocumentRenderingHash then
        pcall(function() hash = doc:getDocumentRenderingHash(true) end)
    end
    local sw = Screen:getWidth()
    local sh = Screen:getHeight()
    return table.concat({ tostring(page), tostring(pos), tostring(hash), tostring(sw), tostring(sh) }, "|")
end

function M:_rebuildUnitPageBuckets()
    local buckets = {}
    if self.unit_xp_matches then
        local doc = self.ui and self.ui.document
        local can_get_page = doc and type(doc.getPageFromXPointer) == "function"
        for _, match in ipairs(self.unit_xp_matches) do
            local p = tonumber(match.page)
            if not p and can_get_page and match.start_xp then
                local ok_p, xp_page = pcall(doc.getPageFromXPointer, doc, match.start_xp)
                if ok_p and type(xp_page) == "number" and xp_page > 0 then
                    p = xp_page
                    match.page = xp_page
                end
            end
            if p then
                local bucket = buckets[p]
                if not bucket then
                    bucket = {}
                    buckets[p] = bucket
                end
                table.insert(bucket, match)
            end
        end
    end
    self.unit_matches_by_page = buckets
end

function M:_resolveHighlightBoxes()
    if self.destroyed or not self.ui or not self.ui.document then
        self.unit_conversion_boxes = {}
        return
    end

    local sig = _getCacheSig(self)
    if self._box_cache_sig == sig and self.unit_conversion_boxes then
        return
    end
    
    self._box_cache_sig = sig
    local doc = self.ui and self.ui.document
    if not doc or not self.unit_xp_matches or #self.unit_xp_matches == 0 then
        self.unit_conversion_boxes = {}
        return
    end

    if not self.unit_matches_by_page then
        self:_rebuildUnitPageBuckets()
    end

    local candidates = {}
    local by_page = self.unit_matches_by_page or {}
    local has_buckets = next(by_page) ~= nil
    local has_xp_page_api = type(doc.getPageFromXPointer) == "function"

    if has_buckets or has_xp_page_api then
        local cur_page = _getCurrentPage(self)
        if type(cur_page) == "number" and cur_page > 0 then
            for p = cur_page - 1, cur_page + 1 do
                local bucket = by_page[p]
                if bucket then
                    for _, match in ipairs(bucket) do
                        table.insert(candidates, match)
                    end
                end
            end
        end
        if #candidates == 0 then
            self.unit_conversion_boxes = {}
            log("Resolved 0 visual conversion boxes on screen (empty 3-page window)")
            return
        end
    else
        candidates = self.unit_xp_matches
    end
    
    local resolved = {}
    for _, match in ipairs(candidates) do
        local ok, boxes = pcall(doc.getScreenBoxesFromPositions, doc, match.start_xp, match.end_xp, true)
        if ok and boxes then
            for _, box in ipairs(boxes) do
                table.insert(resolved, {
                    x = box.x,
                    y = box.y,
                    w = box.w,
                    h = box.h,
                    original = match.original,
                    converted = match.converted,
                    category = match.category
                })
            end
        end
    end
    self.unit_conversion_boxes = resolved
    log("Resolved " .. tostring(#resolved) .. " visual conversion boxes on screen")
end

local _sidecar_dir_created = false

local function _ensure_sidecar_dir(dir)
    if _sidecar_dir_created then return end
    local ok_util, util = pcall(require, "util")
    if ok_util and util and util.makePath then
        pcall(util.makePath, dir)
    else
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then
            ok_lfs, lfs = pcall(require, "lfs")
        end
        if ok_lfs and lfs and lfs.mkdir then
            pcall(function() lfs.mkdir(dir) end)
        else
            pcall(function() os.execute("mkdir -p " .. dir) end)
        end
    end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs or not lfs then ok_lfs, lfs = pcall(require, "lfs") end
    if ok_lfs and lfs and lfs.attributes and lfs.attributes(dir, "mode") == "directory" then
        _sidecar_dir_created = true
    end
end

local function _load_wavy_template(plugin_path)
    if _wavy_svg_template then return _wavy_svg_template end
    local path = plugin_path .. "/assets/wavy-underline.svg"
    local fh = io.open(path, "r")
    if not fh then return nil end
    _wavy_svg_template = fh:read("*a")
    fh:close()
    return _wavy_svg_template
end

local function _wavy_tile(plugin_path, raw_width, grey)
    local key = raw_width .. "_" .. grey
    local cached = _wavy_tile_cache[key]
    if cached ~= nil then return cached end

    local template = _load_wavy_template(plugin_path)
    if not template then
        _wavy_tile_cache[key] = false
        return false
    end

    local hex  = string.format("#%02x%02x%02x", grey, grey, grey)
    local svg  = template:gsub('stroke="black"', 'stroke="' .. hex .. '"')
    svg = svg:gsub('stroke="' .. hex .. '"', 'stroke="' .. hex .. '" stroke-width="' .. raw_width .. '"')

    local DataStorage = require("datastorage")
    local sidecar_dir = DataStorage:getDataDir() .. "/xray"
    _ensure_sidecar_dir(sidecar_dir)
    local svg_path = sidecar_dir .. "/wavy_" .. key .. ".svg"
    local fh = io.open(svg_path, "w")
    if fh then fh:write(svg); fh:close() end

    local svg_w = 8
    local svg_h = 4
    local tile_w = Screen:scaleBySize(svg_w)
    local tile_h = math.max(1, math.floor(tile_w * svg_h / svg_w + 0.5))
    local RenderImage = require("ui/renderimage")
    local ok, tile = pcall(function()
        return RenderImage:renderSVGImageFile(svg_path, tile_w, tile_h)
    end)
    if not ok or not tile then
        _wavy_tile_cache[key] = false
        return false
    end
    _wavy_tile_cache[key] = tile
    return tile
end

local function _circle_tile(diameter, grey)
    local key = diameter .. "_" .. grey
    local cached = _circle_tile_cache[key]
    if cached ~= nil then return cached end

    local hex = string.format("#%02x%02x%02x", grey, grey, grey)
    local r = diameter / 2
    local svg = string.format('<svg width="%d" height="%d" viewBox="0 0 %d %d" xmlns="http://www.w3.org/2000/svg"><circle cx="%f" cy="%f" r="%f" fill="%s"/></svg>',
        diameter, diameter, diameter, diameter, r, r, r, hex)

    local DataStorage = require("datastorage")
    local sidecar_dir = DataStorage:getDataDir() .. "/xray"
    _ensure_sidecar_dir(sidecar_dir)
    local svg_path = sidecar_dir .. "/circle_" .. key .. ".svg"
    local fh = io.open(svg_path, "w")
    if fh then
        fh:write(svg)
        fh:close()
    end

    local RenderImage = require("ui/renderimage")
    local ok, tile = pcall(function()
        return RenderImage:renderSVGImageFile(svg_path, diameter, diameter)
    end)
    if not ok or not tile then
        _circle_tile_cache[key] = false
        return false
    end
    _circle_tile_cache[key] = tile
    return tile
end

local function paintFilledCircle(bb, x0, y0, diameter, color)
    if diameter <= 1 then
        bb:paintRect(x0, y0, 1, 1, color)
        return
    elseif diameter == 2 then
        bb:paintRect(x0, y0, 2, 2, color)
        return
    end
    local c = (diameter - 1) / 2
    local r = diameter / 2
    local r_sq = r * r
    for dy = 0, diameter - 1 do
        local dist_y = dy - c
        local dist_y_sq = dist_y * dist_y
        local start_x = nil
        local end_x = nil
        for dx = 0, diameter - 1 do
            local dist_x = dx - c
            if dist_x * dist_x + dist_y_sq <= r_sq then
                if not start_x then
                    start_x = dx
                end
                end_x = dx
            end
        end
        if start_x and end_x then
            bb:paintRect(x0 + start_x, y0 + dy, end_x - start_x + 1, 1, color)
        end
    end
end

local function _draw_underline(bb, box, style, grey, thickness, raw_thickness, plugin_path)
    local y  = box.y + box.h - thickness
    local x0 = box.x
    local x1 = box.x + box.w
    local color_val = Blitbuffer.Color8(grey)

    if style == "invisible" then
        return
    elseif style == "wavy" then
        local tile = _wavy_tile(plugin_path, raw_thickness, grey)
        if tile then
            local tw, th = tile:getWidth(), tile:getHeight()
            local ypos = box.y + box.h - math.floor((th + thickness) / 2 + 0.5)
            local x = x0
            while x < x1 do
                local w = math.min(tw, x1 - x)
                bb:alphablitFrom(tile, x, ypos, 0, 0, w, th)
                x = x + tw
            end
            return
        else
            -- SVG rendering unavailable or failed: fall back gracefully to solid line
            style = "solid"
        end
    end

    if style == "solid" then
        bb:paintRect(x0, y, box.w, thickness, color_val)
    elseif style == "double" then
        local line_h = math.max(1, math.floor(thickness / 2 + 0.5))
        local gap = math.max(1, math.floor(thickness / 2))
        bb:paintRect(x0, y - gap, box.w, line_h, color_val)
        bb:paintRect(x0, y + line_h, box.w, line_h, color_val)
    elseif style == "dotted" then
        local dot_w = thickness
        local gap_w = thickness
        local x = x0
        local tile = _circle_tile(dot_w, grey)
        if tile then
            local tw, th = tile:getWidth(), tile:getHeight()
            while x < x1 do
                local w = math.min(tw, x1 - x)
                bb:alphablitFrom(tile, x, y, 0, 0, w, th)
                x = x + tw + gap_w
            end
        else
            while x < x1 do
                paintFilledCircle(bb, x, y, dot_w, color_val)
                x = x + dot_w + gap_w
            end
        end
    elseif style == "dashed" then
        local dash_w = Screen:scaleBySize(6)
        local gap_w = Screen:scaleBySize(3)
        local x = x0
        while x < x1 do
            local w = math.min(dash_w, x1 - x)
            bb:paintRect(x, y, w, thickness, color_val)
            x = x + dash_w + gap_w
        end
    end
end

local function _checkSettingsChanged(self)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    
    local enabled = settings.unit_converter_enabled ~= false
    local underline_enabled = settings.unit_underline_enabled ~= false
    local direction = settings.unit_conversion_direction or "auto"
    local dim_units = G_reader_settings and G_reader_settings:readSetting("dimension_units") or "mm"
    
    local cat_l = settings.unit_cat_length ~= false
    local cat_w = settings.unit_cat_weight ~= false
    local cat_t = settings.unit_cat_temp ~= false
    local cat_v = settings.unit_cat_volume ~= false
    local cat_s = settings.unit_cat_speed ~= false
    local cat_a = settings.unit_cat_area ~= false
    local book_type = self.getEffectiveBookType and self:getEffectiveBookType() or "unknown"
    local disabled_types = table.concat(settings.unit_disabled_book_types or { "manga", "graphic_novel", "children", "poetry" }, ",")

    if self.last_settings_state == nil then
        self.last_settings_state = {
            enabled = enabled,
            underline_enabled = underline_enabled,
            direction = direction,
            dim_units = dim_units,
            cat_l = cat_l,
            cat_w = cat_w,
            cat_t = cat_t,
            cat_v = cat_v,
            cat_s = cat_s,
            cat_a = cat_a,
            book_type = book_type,
            disabled_types = disabled_types,
        }
        return false, false
    end

    local state = self.last_settings_state
    local scan_changed = (state.direction ~= direction) or
                         (state.dim_units ~= dim_units) or
                         (state.cat_l ~= cat_l) or
                         (state.cat_w ~= cat_w) or
                         (state.cat_t ~= cat_t) or
                         (state.cat_v ~= cat_v) or
                         (state.cat_s ~= cat_s) or
                         (state.cat_a ~= cat_a)

    local draw_changed = (state.enabled ~= enabled) or
                         (state.underline_enabled ~= underline_enabled) or
                         (state.book_type ~= book_type) or
                         (state.disabled_types ~= disabled_types)

    if scan_changed or draw_changed then
        self.last_settings_state = {
            enabled = enabled,
            underline_enabled = underline_enabled,
            direction = direction,
            dim_units = dim_units,
            cat_l = cat_l,
            cat_w = cat_w,
            cat_t = cat_t,
            cat_v = cat_v,
            cat_s = cat_s,
            cat_a = cat_a,
            book_type = book_type,
            disabled_types = disabled_types,
        }
    end

    return scan_changed, draw_changed
end

function M:_drawUnitUnderlines(bb)
    if self.destroyed or not self.ui or not self.ui.document then return end
    local scan_needed, redraw_needed = _checkSettingsChanged(self)
    if scan_needed then
        log("Scanner settings changed, refreshing unit scan")
        UIManager:nextTick(function()
            if not self.destroyed then self:scanBookForUnits() end
        end)
        self._box_cache_sig = nil
    elseif redraw_needed then
        log("Display settings changed, updating underlines state")
        self._box_cache_sig = nil
        
        local settings = self.ai_helper and self.ai_helper.settings or {}
        local enabled = settings.unit_converter_enabled ~= false
        local underline_enabled = settings.unit_underline_enabled ~= false
        
        local book_type = self.getEffectiveBookType and self:getEffectiveBookType() or "unknown"
        local disabled_types = settings.unit_disabled_book_types or { "manga", "graphic_novel", "children", "poetry" }
        local is_disabled = false
        for _, t in ipairs(disabled_types) do
            if t == book_type then
                is_disabled = true
                break
            end
        end
        
        if not enabled or not underline_enabled or is_disabled then
            self:clearUnitUnderlines()
        else
            if not self.unit_xp_matches then
                local cache_loaded = self:loadUnitCache()
                if not cache_loaded and settings.unit_auto_scan_enabled ~= false then
                    UIManager:nextTick(function()
                        if not self.destroyed then self:scanBookForUnits() end
                    end)
                end
            end
        end
    end

    if not self.unit_xp_matches and not self._unit_scan_in_progress and not self._unit_cache_load_attempted then
        local settings = self.ai_helper and self.ai_helper.settings or {}
        if settings.unit_converter_enabled ~= false and settings.unit_underline_enabled ~= false then
            self._unit_cache_load_attempted = true
            self:loadUnitCache()
        end
    end

    self:_resolveHighlightBoxes()
    if not self.unit_conversion_boxes or #self.unit_conversion_boxes == 0 then return end
    
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local underline_style = settings.unit_underline_style or "wavy"
    if underline_style == "invisible" then return end
    
    local raw_thickness = tonumber(settings.unit_underline_thickness) or 2
    local thickness = Screen:scaleBySize(raw_thickness)
    local intensity = settings.unit_underline_intensity or "light"

    local grey = 150
    if intensity == "light" then
        grey = 200
    elseif intensity == "dark" then
        grey = 30
    end

    for _, box in ipairs(self.unit_conversion_boxes) do
        if box.x and box.y and box.w and box.h then
            _draw_underline(bb, box, underline_style, grey, thickness, raw_thickness, self.path)
        end
    end
end


local function extend_span_start(doc, unit_start, num_val)
    if not doc or not unit_start or not num_val then return unit_start end
    local cand = unit_start
    local best_cand = unit_start
    for i = 1, 4 do
        local ok, prev = pcall(function()
            return doc:getPrevVisibleWordStart(cand)
        end)
        if not ok or not prev or prev == cand then break end
        cand = prev
        local ok2, t = pcall(function()
            return doc:getTextFromXPointers(cand, unit_start)
        end)
        if ok2 and t then
            if t:find("[\r\n]") or t:find("%.%s") or t:find("%!%s") or t:find("%?%s") then break end
            t = t:gsub("^%s+", ""):gsub("%s+$", ""):lower()
            local clean_t = t
            for _, sep in ipairs(RANGE_SEPS) do
                clean_t = clean_t:gsub(sep .. "%s*$", "")
            end
            clean_t = clean_t:gsub("[,]%s*$", "")
            local v = xray_units.parseNumberText(clean_t)
            if v and math.abs(v - num_val) < 0.001 then
                best_cand = cand
            elseif not clean_t:match("^%a") then
                local head = clean_t:match("^([a-z%d%.,%-]+)")
                if head then
                    local hv = xray_units.parseNumberText(head)
                    if hv and math.abs(hv - num_val) < 0.001 then
                        best_cand = cand
                    end
                end
            end
        end
    end
    return best_cand
end

-- -- Cache file operations
local DocSettings = require("docsettings")

local function _getResolvedDirection(self)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local direction = settings.unit_conversion_direction or "auto"
    if direction == "auto" then
        local lang = self.loc and self.loc.getLanguage and self.loc:getLanguage() or "en"
        direction = xray_units.getDefaultDirection(lang)
    end
    return direction
end

function M:_getUnitCachePath(resolved_dir)
    if not self.ui or not self.ui.document or not self.ui.document.file then return nil end
    local sidecar = DocSettings:getSidecarDir(self.ui.document.file)
    if not sidecar then return nil end
    resolved_dir = resolved_dir or _getResolvedDirection(self)
    return sidecar .. "/xray_unit_cache_" .. resolved_dir .. ".cache"
end

local function _getEffectiveLang(self)
    local doc = self.ui and self.ui.document
    if doc and doc.getProps then
        local ok, props = pcall(doc.getProps, doc)
        if ok and type(props) == "table" and props.language and props.language ~= "" then
            return tostring(props.language):lower():gsub("_", "-"):match("^[a-z]+") or "en"
        end
    end
    local ui_lang = self.loc and self.loc.getLanguage and self.loc:getLanguage() or "en"
    return tostring(ui_lang):lower():gsub("_", "-"):match("^[a-z]+") or "en"
end

local function _storyYear(self)
    local ok, year = pcall(function() return require(plugin_path .. "xray_person_lookup").storyYear(self) end)
    return ok and tonumber(year) or nil
end

local function _getSettingsSignature(self, settings)
    local cat_l = settings.unit_cat_length ~= false
    local cat_w = settings.unit_cat_weight ~= false
    local cat_t = settings.unit_cat_temp ~= false
    local cat_v = settings.unit_cat_volume ~= false
    local cat_s = settings.unit_cat_speed ~= false
    local cat_a = settings.unit_cat_area ~= false
    local enabled_cats = {
        length = cat_l, weight = cat_w, temp = cat_t,
        volume = cat_v, speed = cat_s, area = cat_a,
    }
    local scan_written = settings.unit_scan_written_numbers ~= false
    local dir = _getResolvedDirection(self)
    local lang = _getEffectiveLang(self)
    local rule_fp = xray_units.getRuleFingerprint and xray_units.getRuleFingerprint(dir, enabled_cats, lang, scan_written) or "u1"
    local dom_fp = xray_utils.getDocumentDomFingerprint and xray_utils:getDocumentDomFingerprint(self.ui and self.ui.document) or "nofp"
    local cat_sig = table.concat({
        tostring(cat_l), tostring(cat_w), tostring(cat_t),
        tostring(cat_v), tostring(cat_s), tostring(cat_a),
    }, "|")
    return table.concat({
        "u3:" .. rule_fp .. (OldUnits.supports(lang) and "|" .. OldUnits.fingerprint(_storyYear(self)) .. "|" .. tostring(settings.unit_cat_money ~= false) or ""),
        cat_sig,
        (scan_written and "w1" or "w0"),
        lang,
        dom_fp,
    }, "|")
end

function M:loadUnitCache(resolved_dir)
    resolved_dir = resolved_dir or _getResolvedDirection(self)
    local cache_file = self:_getUnitCachePath(resolved_dir)
    if not cache_file then return false end

    local settings_now = self.ai_helper and self.ai_helper.settings or {}
    local current_sig_now = _getSettingsSignature(self, settings_now)
    if self.unit_xp_matches and #self.unit_xp_matches > 0
        and self._unit_cache_path == cache_file
        and self._unit_cache_sig == current_sig_now then
        local unchanged = true
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then
            ok_lfs, lfs = pcall(require, "lfs")
        end
        if ok_lfs and lfs and lfs.attributes then
            local attr = lfs.attributes(cache_file)
            local key = attr and (tostring(attr.modification or 0) .. ":" .. tostring(attr.size or 0)) or nil
            unchanged = key ~= nil and key == self._unit_cache_file_key
        end
        if unchanged then
            return true
        end
    end
    
    local f, err = io.open(cache_file, "r")
    if not f then return false end
    
    local signature = f:read("*l")
    if not signature then
        f:close()
        return false
    end
    signature = signature:gsub("%s+$", "") -- strip carriage returns and trailing spaces/newlines
    
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local current_sig = _getSettingsSignature(self, settings)
    local sig_matches = (signature == current_sig)

    -- Backwards-compatibility for legacy signatures (v30, v31, v32):
    if not sig_matches and signature:match("^v%d+|") then
        local leg_ver, leg_cats = signature:match("^(v%d+)|(.+)$")
        local cur_cats = table.concat({
            tostring(settings.unit_cat_length ~= false),
            tostring(settings.unit_cat_weight ~= false),
            tostring(settings.unit_cat_temp ~= false),
            tostring(settings.unit_cat_volume ~= false),
            tostring(settings.unit_cat_speed ~= false),
            tostring(settings.unit_cat_area ~= false),
        }, "|")
        if leg_cats == cur_cats then
            local effective_lang = _getEffectiveLang(self)
            local lang_affected = false
            if leg_ver == "v30" and (effective_lang == "uk" or effective_lang == "pl" or effective_lang == "cs" or effective_lang == "sk" or effective_lang == "hu") then
                lang_affected = true
            elseif leg_ver == "v31" and (effective_lang == "pl" or effective_lang == "cs" or effective_lang == "sk" or effective_lang == "hu") then
                lang_affected = true
            end

            if not lang_affected then
                sig_matches = true
                log("loadUnitCache: Accepting legacy " .. tostring(leg_ver) .. " cache for unaffected language: " .. tostring(effective_lang))
            end
        end
    end

    if not sig_matches then
        log("loadUnitCache: Cache settings signature mismatch. File: [" .. tostring(signature) .. "], Current settings: [" .. tostring(current_sig) .. "]. Ignoring.")
        f:close()
        return false
    end
    
    local matches = {}
    for raw_line in f:lines() do
        local line = raw_line:gsub("\r", "")
        local start_xp, end_xp, original, converted, category, page_str = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)$")
        if not start_xp then
            start_xp, end_xp, original, converted, category = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)$")
        end
        if start_xp then
            table.insert(matches, {
                start_xp = start_xp,
                end_xp = end_xp,
                original = original,
                converted = converted,
                category = category ~= "" and category or nil,
                page = tonumber(page_str),
            })
        end
    end
    f:close()
    
    self.unit_xp_matches = matches
    self:_rebuildUnitPageBuckets()
    self._box_cache_sig = nil
    self._unit_cache_path = cache_file
    self._unit_cache_sig = current_sig
    do
        local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok_lfs or type(lfs) ~= "table" then
            ok_lfs, lfs = pcall(require, "lfs")
        end
        local attr = ok_lfs and lfs and lfs.attributes and lfs.attributes(cache_file)
        self._unit_cache_file_key = attr and (tostring(attr.modification or 0) .. ":" .. tostring(attr.size or 0)) or nil
    end
    log("loadUnitCache: Successfully loaded " .. tostring(#self.unit_xp_matches) .. " matches from cache")
    if self.ui and self.ui.view then
        if self.ui.view.dialog then
            UIManager:setDirty(self.ui.view.dialog, "ui")
        end
        UIManager:setDirty(nil, "ui")
    end
    return true
end

function M:saveUnitCache(resolved_dir, matches, suffix)
    resolved_dir = resolved_dir or _getResolvedDirection(self)
    local cache_file = self:_getUnitCachePath(resolved_dir)
    if not cache_file then return false end
    
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local signature = _getSettingsSignature(self, settings)
    
    -- Ensure sidecar directory exists before writing
    local dir = cache_file:match("^(.+)/[^/]+$")
    if dir then
        local ok_util, util = pcall(require, "util")
        if ok_util and util and util.makePath then
            pcall(util.makePath, dir)
        else
            local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
            if not ok_lfs or not lfs then
                ok_lfs, lfs = pcall(require, "lfs")
            end
            if ok_lfs and lfs then
                if lfs.attributes and lfs.attributes(dir, "mode") ~= "directory" then
                    pcall(function() lfs.mkdir(dir) end)
                end
            end
        end
    end

    local tmp_file = cache_file .. ".tmp." .. tostring(suffix or (os.time() .. "_" .. math.random(100000, 999999)))
    local match_list = matches or self.unit_xp_matches or {}

    local ok, err = pcall(function()
        local f, open_err = io.open(tmp_file, "w")
        if not f then
            log("saveUnitCache: Failed to open temp cache " .. tostring(tmp_file) .. ": " .. tostring(open_err))
            return false
        end
        f:write(signature .. "\n")
        for _, m in ipairs(match_list) do
            local original_clean = (m.original or ""):gsub("\r", " "):gsub("\n", " ")
            local converted_clean = (m.converted or ""):gsub("\r", " "):gsub("\n", " ")
            if m.page ~= nil then
                f:write(string.format("%s\t%s\t%s\t%s\t%s\t%s\n",
                    tostring(m.start_xp or ""),
                    tostring(m.end_xp or ""),
                    original_clean,
                    converted_clean,
                    m.category or "",
                    tostring(m.page)))
            else
                f:write(string.format("%s\t%s\t%s\t%s\t%s\n",
                    tostring(m.start_xp or ""),
                    tostring(m.end_xp or ""),
                    original_clean,
                    converted_clean,
                    m.category or ""))
            end
        end
        f:close()

        local renamed = os.rename(tmp_file, cache_file)
        if not renamed then
            os.remove(cache_file)
            renamed = os.rename(tmp_file, cache_file)
        end
        if not renamed then
            os.remove(tmp_file)
            log("saveUnitCache: atomic rename failed from " .. tostring(tmp_file) .. " to " .. tostring(cache_file))
            return false
        end
        log("saveUnitCache: Saved cache atomically to " .. cache_file)
        return true
    end)
    if not ok then
        log("saveUnitCache: Unexpected error writing cache: " .. tostring(err))
        pcall(os.remove, tmp_file)
        return false
    end
    return ok and err == true
end

-- Pure computation: no UIManager, widgets or setDirty. Safe to run in a forked child.
-- opts.on_progress(pct) optional, opts.yield_fn() optional (called between slices)
-- Old units and money: every place of a unit, then the number written before it
-- KOReader's search can answer with the end of a longer word, "\\b" or not: "acres" in "massacres"
local function starts_mid_word(doc, start_xp)
    local n = tonumber(tostring(start_xp):match("%.(%d+)$"))
    if not n or n == 0 then return false end
    local prev_xp = start_xp:gsub("%.%d+$", "." .. (n - 1))
    local ok, text = pcall(doc.getTextFromXPointers, doc, prev_xp, start_xp)
    return ok and type(text) == "string"
        and (text:find("%a$") or text:find("\195[\128-\150\152-\182\184-\191]$") or text:find("[\208-\211][\128-\191]$")) ~= nil
end

function M:_findOldUnits(enabled_cats)
    local doc = self.ui.document
    local year, out, places = _storyYear(self), {}, 0
    for _, pattern in ipairs(OldUnits.patterns()) do
        local hits = doc:findAllText(pattern, true, 10, 5000, true, 1)
        for _, hit in ipairs(type(hits) == "table" and hits or {}) do
            places = places + 1
            local before = tostring(hit.prev_text or "")
            if before ~= "" and not before:find("%s$") and not before:find("['’%-]$") then before = before .. " " end
            local unit, after = tostring(hit.matched_text or ""), tostring(hit.next_text or "")
            local text = before .. unit .. (after:find("^[%s%p]") and "" or " ") .. after
            local best
            for _, found in ipairs(OldUnits.detect(text, { categories = enabled_cats, year = year })) do
                if found.start_pos <= #before and found.end_pos >= #before + #unit then best = found end
            end
            if best and starts_mid_word(doc, hit.start) then best = nil end
            if best then
                -- Back to the first word of the number, one word after the other
                local start_xp, wanted = hit.start, best.original:gsub("[%s%-]+", "")
                local at = hit.start
                for _ = 1, 12 do
                    local ok, previous = pcall(doc.getPrevVisibleWordStart, doc, at)
                    if not ok or not previous or previous == at then break end
                    at = previous
                    local ok_text, there = pcall(doc.getTextFromXPointers, doc, at, hit["end"])
                    there = ok_text and type(there) == "string" and there:gsub("\194\160", " "):gsub("[%s%-]+", "") or ""
                    if there ~= "" and wanted:sub(1, #there) == there then start_xp = at break end
                    if #there > #wanted + 12 then break end
                end
                local ok_page, page = pcall(doc.getPageFromXPointer, doc, start_xp)
                table.insert(out, { start_xp = start_xp, end_xp = hit["end"], original = best.original, converted = best.converted,
                    category = best.category, page = ok_page and tonumber(page) or nil })
            end
        end
    end
    log("scanBookForUnits: old units, " .. #out .. " found in " .. places .. " places, year " .. tostring(year))
    return out
end

function M:_computeUnitMatches(settings, opts)
    if self.destroyed or not self.ui or not self.ui.document then return {} end
    log("scanBookForUnits: starting whole book scan")
    
    local direction = settings.unit_conversion_direction or "auto"
    log("scanBookForUnits: direction=" .. tostring(direction))
    
    local enabled_cats = {
        length = settings.unit_cat_length ~= false,
        weight = settings.unit_cat_weight ~= false,
        temp = settings.unit_cat_temp ~= false,
        volume = settings.unit_cat_volume ~= false,
        speed = settings.unit_cat_speed ~= false,
        area = settings.unit_cat_area ~= false,
        money = settings.unit_cat_money ~= false,
    }

    local lang = self.loc and self.loc:getLanguage() or "en"
    local xp_matches = {}
    if OldUnits.supports(_getEffectiveLang(self)) and _getResolvedDirection(self) ~= "to_imperial" then
        local ok, found = pcall(self._findOldUnits, self, enabled_cats)
        if ok then xp_matches = found else log("scanBookForUnits: old units failed: " .. tostring(found)) end
    end
    local aliases = xray_units.getScanAliases(direction, enabled_cats, lang)
    if #aliases == 0 then
        return xp_matches
    end

    local slice_start = os.clock()
    local function maybe_yield(force_yield)
        if opts and opts.yield_fn and (force_yield or (os.clock() - slice_start) > UNIT_SCAN_SLICE) then
            opts.yield_fn()
            slice_start = os.clock()
        end
    end

    -- Set of ambiguous unit aliases
    local is_ambig = {
        ["in"] = true, ["m"] = true, ["l"] = true, ["g"] = true, ["f"] = true,
        ["t"] = true, ["c"] = true, ["oc"] = true, ["0c"] = true, ["of"] = true, ["0f"] = true
    }

    -- Sort all aliases descending by length to prevent prefix shadowing
    local sorted_aliases = {}
    for _, alias in ipairs(aliases) do
        table.insert(sorted_aliases, xray_units.utf8Lower(alias))
    end
    table.sort(sorted_aliases, function(a, b)
        return #a > #b
    end)

    local CHUNK_REGEX_LEN = 800

    -- Build pat_digit chunks (bounded to avoid PCRE catastrophic backtracking/freezes on Kobo)
    local digit_alnum = {}
    local digit_symbol = {}
    for _, alias in ipairs(sorted_aliases) do
        local esc = escape_pattern(alias)
        if alias:match("[%w]$") then
            table.insert(digit_alnum, esc)
        else
            table.insert(digit_symbol, esc)
        end
    end

    local digit_patterns = {}
    local cur_alnum, alnum_len = {}, 0
    for _, esc in ipairs(digit_alnum) do
        if alnum_len > 0 and alnum_len + #esc + 1 > CHUNK_REGEX_LEN then
            table.insert(digit_patterns, "(([0-9]+[0-9\\.,]*|\\.[0-9]+)[\\s\194\183]*((" .. table.concat(cur_alnum, "|") .. ")\\b))")
            cur_alnum, alnum_len = {}, 0
        end
        table.insert(cur_alnum, esc)
        alnum_len = alnum_len + #esc + 1
    end
    if #cur_alnum > 0 then
        table.insert(digit_patterns, "(([0-9]+[0-9\\.,]*|\\.[0-9]+)[\\s\194\183]*((" .. table.concat(cur_alnum, "|") .. ")\\b))")
    end

    local cur_sym, sym_len = {}, 0
    for _, esc in ipairs(digit_symbol) do
        if sym_len > 0 and sym_len + #esc + 1 > CHUNK_REGEX_LEN then
            table.insert(digit_patterns, "(([0-9]+[0-9\\.,]*|\\.[0-9]+)[\\s\194\183]*((" .. table.concat(cur_sym, "|") .. ")))")
            cur_sym, sym_len = {}, 0
        end
        table.insert(cur_sym, esc)
        sym_len = sym_len + #esc + 1
    end
    if #cur_sym > 0 then
        table.insert(digit_patterns, "(([0-9]+[0-9\\.,]*|\\.[0-9]+)[\\s\194\183]*((" .. table.concat(cur_sym, "|") .. ")))")
    end

    -- Build word patterns only if unit_scan_written_numbers is enabled (defaulting to enabled on high power, disabled on low power devices)
    local MAX_REGEX_LEN = CHUNK_REGEX_LEN
    local word_chunks = {}
    local split_on_error = false
    local scan_written = settings.unit_scan_written_numbers
    if scan_written == nil then
        scan_written = not xray_utils.isLowPowerForScan()
    end

    local function build_word_pattern(items)
        local boundary_both = {}
        local boundary_none = {}
        for _, item in ipairs(items) do
            table.insert(item.bounded and boundary_both or boundary_none, item.esc)
        end
        local word_parts = {}
        if #boundary_both > 0 then
            table.insert(word_parts, "\\b(" .. table.concat(boundary_both, "|") .. ")\\b")
        end
        if #boundary_none > 0 then
            table.insert(word_parts, "(" .. table.concat(boundary_none, "|") .. ")")
        end
        return "(" .. table.concat(word_parts, "|") .. ")"
    end

    if scan_written then
        -- With a Cyrillic UI, look for written numbers before Cyrillic aliases only
        local base_lang = tostring(lang):lower():match("^%a+") or ""
        local cyrillic_ui = base_lang == "ru" or base_lang == "uk" or base_lang == "sr" or base_lang == "bg" or base_lang == "be"

        local function is_abbreviation(alias)
            local clean = alias:gsub("%s+", "")
            if clean:match("%d") or clean:find("[/%.]") then
                return true
            end
            for _, sym in ipairs({ "°", "º", "²", "³" }) do
                if clean:find(sym, 1, true) then
                    return true
                end
            end
            if not cyrillic_ui and clean:find("[°º]") then
                return true
            end
            if #clean < 4 and clean ~= "cup" then
                return true
            end
            return false
        end

        local word_items = {}
        for _, alias in ipairs(sorted_aliases) do
            if not is_abbreviation(alias) and (not cyrillic_ui or alias:find("[\208\209\210]")) then
                table.insert(word_items, {
                    esc = escape_pattern(alias),
                    bounded = alias:match("^[%w]") ~= nil and alias:match("[%w]$") ~= nil,
                })
            end
        end

        if #word_items > 0 then
            split_on_error = true
            local cur, len = {}, 0
            for _, item in ipairs(word_items) do
                if len > 0 and len + #item.esc + 1 > MAX_REGEX_LEN then
                    table.insert(word_chunks, cur)
                    cur, len = {}, 0
                end
                table.insert(cur, item)
                len = len + #item.esc + 1
            end
            if #cur > 0 then
                table.insert(word_chunks, cur)
            end
        end
    end

    log("scanBookForUnits: checkpoint A — pre findAllText digit, " .. #digit_patterns .. " chunk(s)")
    collectgarbage("collect")
    if opts and opts.on_progress then opts.on_progress(15) end
    local doc = self.ui.document
    local t0 = os.clock()
    local hits1 = {}
    for idx, pat_digit in ipairs(digit_patterns) do
        log("scanBookForUnits: pat_digit chunk " .. idx .. "/" .. #digit_patterns .. "=[" .. tostring(pat_digit) .. "]")
        local ok1, res1 = pcall(function()
            return doc:findAllText(pat_digit, true, 5, 5000, true, 1)
        end)
        if not ok1 then
            log("scanBookForUnits: digit findAllText pcall failed: " .. tostring(res1))
        elseif type(res1) == "table" then
            for _, h in ipairs(res1) do
                table.insert(hits1, h)
            end
        end
        if opts and opts.on_progress then
            opts.on_progress(15 + math.floor(40 * idx / math.max(1, #digit_patterns)))
        end
        maybe_yield(true)
    end
    local t1 = os.clock()
    log(string.format("scanBookForUnits: checkpoint B — post findAllText digit (took %.2fs), %d hits", t1 - t0, #hits1))
    if opts and opts.on_progress then opts.on_progress(55) end

    local function regex_error()
        if not doc.getAndClearRegexSearchError then return 0 end
        local ok, code = pcall(doc.getAndClearRegexSearchError, doc)
        return ok and tonumber(code) or 0
    end

    local hits2 = {}
    local function run_word_chunk(items, depth)
        local pat_word = build_word_pattern(items)
        log("scanBookForUnits: pat_word=[" .. pat_word .. "]")
        regex_error()
        local tp = os.clock()
        local ok, res = pcall(function()
            return doc:findAllText(pat_word, true, 5, 5000, true, 1)
        end)
        local err = regex_error()
        log(string.format("scanBookForUnits: word chunk (%d aliases, %d chars, depth %d) took %.2fs, %d hits, regex_error=%d",
            #items, #pat_word, depth, os.clock() - tp, ok and type(res) == "table" and #res or 0, err))
        if not ok then
            log("scanBookForUnits: word findAllText pcall failed (non-fatal): " .. tostring(res))
        end
        maybe_yield(true)
        if split_on_error and (err ~= 0 or not ok) and #items > 1 then
            local mid = math.floor(#items / 2)
            local left, right = {}, {}
            for i, item in ipairs(items) do
                table.insert(i <= mid and left or right, item)
            end
            run_word_chunk(left, depth + 1)
            run_word_chunk(right, depth + 1)
            return
        end
        if ok and type(res) == "table" then
            for _, h in ipairs(res) do
                table.insert(hits2, h)
            end
        end
    end

    log("scanBookForUnits: checkpoint C — pre findAllText word, " .. #word_chunks .. " chunk(s)")
    for idx, items in ipairs(word_chunks) do
        run_word_chunk(items, 0)
        if opts and opts.on_progress then
            opts.on_progress(55 + math.floor(30 * idx / #word_chunks))
        end
    end
    local t2 = os.clock()
    log(string.format("scanBookForUnits: checkpoint D — post findAllText word (took %.2fs), %d hits", t2 - t1, #hits2))
    if opts and opts.on_progress then opts.on_progress(85) end
    maybe_yield()

    local hits = {}
    for _, h in ipairs(hits1) do
        table.insert(hits, h)
    end
    hits1 = nil
    for _, h in ipairs(hits2) do
        table.insert(hits, h)
    end
    hits2 = nil

    local unique_hits = {}
    for _, hit in ipairs(hits) do
        local end_xp = hit["end"]
        if not unique_hits[end_xp] or #hit.matched_text > #unique_hits[end_xp].matched_text then
            unique_hits[end_xp] = hit
        end
    end
    hits = nil

    local by_start = {}
    for _, hit in pairs(unique_hits) do
        if not by_start[hit.start] or #hit.matched_text > #by_start[hit.start].matched_text then
            by_start[hit.start] = hit
        end
    end

    local deduped_hits = {}
    for _, hit in pairs(by_start) do
        table.insert(deduped_hits, hit)
    end
    unique_hits = nil
    hits = deduped_hits
    collectgarbage("step", 200)

    local t_start_lua = os.clock()
    log(string.format("scanBookForUnits: checkpoint E — dedup took %.2fs, %d hits", t_start_lua - t2, #hits))

    local suffix_map = {}
    for _, alias in ipairs(sorted_aliases) do
        local alias_lower = alias:gsub("\194\160", " "):gsub("\194\183", " "):gsub("%s+", " ")
        suffix_map[alias_lower] = true
    end

    local function continues_word(end_xp)
        local ok, next_xp = pcall(doc.getNextVisibleChar, doc, end_xp)
        if not ok or not next_xp or next_xp:gsub("%.%d+$", "") ~= end_xp:gsub("%.%d+$", "") then
            return false
        end
        local ok_t, text = pcall(doc.getTextFromXPointers, doc, end_xp, next_xp)
        return ok_t and type(text) == "string" and text:find("^[%a\208-\211]") ~= nil
    end

    for _, hit in ipairs(hits) do
        local is_range = false
        local val, num_str
        local val1, val2
        local is_vague = false
        
        local matched_text = (hit.matched_text or "")
        local matched_norm = matched_text:gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\194\183", " "):gsub("%s+", " ")
        local lower_matched = xray_units.utf8Lower(matched_norm)
        
        local matched_alias = nil
        for i = 1, #lower_matched do
            local suffix = lower_matched:sub(i)
            if suffix_map[suffix] then
                matched_alias = suffix
                break
            end
        end
        matched_alias = matched_alias or lower_matched

        local num_part = matched_norm:sub(1, #matched_norm - #matched_alias)

        local inside_word = (matched_alias:find("[\208-\211][\128-\191]$") and continues_word(hit["end"]))
            or (num_part == "" and matched_alias:find("^[%a\208-\211]") and starts_mid_word(doc, hit.start))

        local p = (hit.prev_text or "") .. num_part
        p = p:gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\194\183", " "):gsub("%s+$", "")
        for _, sep in ipairs(RANGE_SEPS) do
            p = p:gsub(sep, "-")
        end
        
        local vague = xray_units.detectVagueQuantifier(p)
        if vague then
            val1 = vague.low
            val2 = vague.high
            is_range = true
            is_vague = true
            num_str = vague.quantifier .. " " .. vague.multiplier
        else
            local lower_p = xray_units.utf8Lower(p)
            local r1, r2 = p:match("([0-9%.%,]+)%s*[%-–toor]+%s*([0-9%.%,]+)$")
            if not r1 then
                for _, conn in ipairs(RANGE_WORD_CONNECTORS) do
                    r1, r2 = lower_p:match("([0-9%.%,]+)%s+" .. conn .. "%s+([0-9%.%,]+)$")
                    if r1 then break end
                end
            end
            if r1 and r2 then
                val1 = xray_units.parseNumberText(r1)
                val2 = xray_units.parseNumberText(r2)
                if val1 and val2 then
                    is_range = true
                    num_str = r1 .. "-" .. r2
                end
            else
                local w1, w2, conn
                for _, c in ipairs(RANGE_WORD_CONNECTORS) do
                    local head, tail = lower_p:match("^(.*)%s+" .. c .. "%s+(.-)$")
                    if tail then
                        local tail_words = {}
                        for w in tail:gmatch(WORD_CHARS .. "+") do
                            table.insert(tail_words, strip_edge_symbols(w))
                        end
                        w2 = table.concat(tail_words, " ")
                        if not xray_units.parseNumberText(w2) then
                            head, w2 = nil, nil
                        end
                    end
                    if head then
                        local head_words = {}
                        for w in head:gmatch(WORD_CHARS .. "+") do
                            table.insert(head_words, strip_edge_symbols(w))
                        end
                        for i = #head_words, 1, -1 do
                            local phrase = table.concat(head_words, " ", i)
                            if not xray_units.parseNumberText(phrase) then break end
                            w1 = phrase
                        end
                        conn = c
                        break
                    end
                end
                if not conn then
                    w1, w2 = lower_p:match("(" .. WORD_CHARS .. "+)%s*%-%s*(" .. WORD_CHARS .. "+)$")
                    if w1 then conn = "-" end
                end
                if w1 and w2 then
                    w1, w2 = strip_edge_symbols(w1), strip_edge_symbols(w2)
                    local is_compound = conn == "-" and xray_units.parseNumberText(w1 .. " " .. w2) ~= nil
                    if not is_compound then
                        val1 = xray_units.parseNumberText(w1)
                        val2 = xray_units.parseNumberText(w2)
                        if val1 and val2 then
                            is_range = true
                            num_str = w1 .. " " .. conn .. " " .. w2
                        end
                    end
                end
            end
            
            if not is_range then
                local single = p:match("([%-−–—]?%s*[0-9%.%,]+)$")
                if single then
                    val = xray_units.parseNumberText(single)
                    if val then
                        num_str = single
                    end
                end
                
                if not val then
                    local words = {}
                    for w in p:gmatch("[%a\128-\255%d%-%.%,']+") do
                        table.insert(words, strip_edge_symbols(w))
                    end
                    
                    local valid_words = {}
                    local i_w = #words
                    local saw_digit = false
                    while i_w >= 1 do
                        local w = words[i_w]
                        local clean_w = w:gsub("[%-,]$", "")
                        if clean_w == "a" and i_w > 1 and words[i_w-1]:gsub("[%-,]$", "") == "half" then
                            if saw_digit then break end
                            table.insert(valid_words, 1, "half a")
                            i_w = i_w - 2
                        else
                            local val_parsed = xray_units.parseNumberText(clean_w)
                            if clean_w == "and" or val_parsed then
                                if saw_digit then break end
                                if clean_w:match("%d") then
                                    saw_digit = true
                                end
                                table.insert(valid_words, 1, clean_w)
                                i_w = i_w - 1
                            else
                                break
                            end
                        end
                    end
                    
                    if i_w >= 1 and words[i_w] == "-" and #valid_words > 0 and saw_digit then
                        valid_words[1] = "-" .. valid_words[1]
                        i_w = i_w - 1
                    end
                    
                    while #valid_words > 0 and valid_words[1] == "and" do
                        table.remove(valid_words, 1)
                    end
                    
                    if #valid_words > 0 then
                        local num_phrase = table.concat(valid_words, " ")
                        val = xray_units.parseNumberText(num_phrase)
                        if val then
                            num_str = num_phrase
                        end
                    end
                end
            end
        end
        
        if not inside_word and (val or (val1 and val2)) then
            local matched_unit = matched_alias
            local u = xray_units.UNIT_LOOKUP and xray_units.UNIT_LOOKUP[matched_unit]
            if not u then
                for _, unit_def in ipairs(xray_units.UNITS or {}) do
                    for _, alias in ipairs(unit_def.aliases) do
                        if xray_units.utf8Lower(alias) == matched_unit then
                            u = unit_def
                            break
                        end
                    end
                    if u then break end
                end
            end
            
            if u and enabled_cats[u.category] then
                local conv_str
                if is_range then
                    local conv_raw1 = xray_units.convert(val1, u.category, u.name, u.std_target)
                    local conv_val1, conv_unit1 = xray_units.applySmartScaling(conv_raw1, u.category, u.std_target)
                    local conv_raw2 = xray_units.convert(val2, u.category, u.name, u.std_target)
                    local conv_val2, conv_unit2 = xray_units.applySmartScaling(conv_raw2, u.category, u.std_target)
                    
                    if conv_unit1 == "c" then conv_unit1 = "°C"
                    elseif conv_unit1 == "f" then conv_unit1 = "°F" end
                    if conv_unit2 == "c" then conv_unit2 = "°C"
                    elseif conv_unit2 == "f" then conv_unit2 = "°F" end
                    
                    local prefix = (is_vague and "≈" or "")
                    if conv_unit1 == conv_unit2 then
                        conv_str = prefix .. xray_units.formatNumber(conv_val1, lang) .. "–" .. xray_units.formatNumber(conv_val2, lang) .. " " .. xray_units.pluralizeUnit(conv_val2, conv_unit2)
                    else
                        conv_str = prefix .. xray_units.formatNumber(conv_val1, lang) .. " " .. xray_units.pluralizeUnit(conv_val1, conv_unit1) .. "–" .. xray_units.formatNumber(conv_val2, lang) .. " " .. xray_units.pluralizeUnit(conv_val2, conv_unit2)
                    end
                else
                    local sign = ""
                    if u.category == "temp" then
                        local before_num = (hit.prev_text or ""):match("([^%d]*)$") or ""
                        if (before_num:match("%-") or before_num:match("−")) and val > 0 then
                            val = -val
                            sign = "-"
                        end
                    end
                    
                    local conv_raw = xray_units.convert(val, u.category, u.name, u.std_target)
                    local conv_val, conv_unit = xray_units.applySmartScaling(conv_raw, u.category, u.std_target)
                    
                    if conv_unit == "c" then conv_unit = "°C"
                    elseif conv_unit == "f" then conv_unit = "°F" end

                    conv_str = xray_units.formatNumber(conv_val, lang) .. " " .. xray_units.pluralizeUnit(conv_val, conv_unit)
                end
                
                local span_start = hit.start
                local num_part_clean = num_part:gsub("%s+", "")
                if num_part_clean == "" or is_range or is_vague then
                    span_start = extend_span_start(doc, hit.start, is_range and val1 or val)
                end
                local ok_t, real_text = pcall(function()
                    return doc:getTextFromXPointers(span_start, hit["end"])
                end)
                
                local valid = false
                local original_text
                if ok_t and real_text then
                    original_text = real_text:gsub("\194\183", " "):gsub("^%s+", ""):gsub("%s+$", "")
                    
                    local has_newline = original_text:find("[\r\n]")
                    if not has_newline or not is_ambig[matched_alias] then
                        if has_newline then
                            original_text = original_text:gsub("[\r\n]+", " "):gsub("%s+", " ")
                        end
                        valid = true
                        if not is_range then
                            local lower_orig = xray_units.utf8Lower(original_text:gsub("−", "-"):gsub("–", "-"):gsub("—", "-")):gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\194\183", " "):gsub("%s+", " ")
                            local lower_num = xray_units.utf8Lower(num_str:gsub("^%s+", ""):gsub("%s+$", "")):gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\194\183", " "):gsub("%s+", " ")
                            local lower_match = xray_units.utf8Lower(hit.matched_text):gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\194\183", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
                            
                            if lower_orig ~= lower_match then
                                if lower_orig:sub(1, #lower_num) == lower_num then
                                    local suffix = lower_orig:sub(#lower_num + 1)
                                    if suffix:sub(-#lower_match) == lower_match then
                                        local middle = suffix:sub(1, #suffix - #lower_match)
                                        if middle:match("[%w]") then
                                            valid = false
                                        end
                                    end
                                else
                                    local first_idx = lower_orig:find(lower_num, 1, true)
                                    if first_idx then
                                        local suffix = lower_orig:sub(first_idx + #lower_num)
                                        if suffix:sub(-#lower_match) == lower_match then
                                            local middle = suffix:sub(1, #suffix - #lower_match)
                                            if middle:match("[%w]") then
                                                valid = false
                                            end
                                        end
                                    else
                                        valid = false
                                    end
                                end
                            end
                        end
                    end
                end
                
                if valid then
                    local match_page = nil
                    if doc and type(doc.getPageFromXPointer) == "function" and span_start then
                        local ok_p, xp_page = pcall(doc.getPageFromXPointer, doc, span_start)
                        if ok_p and type(xp_page) == "number" and xp_page > 0 then
                            match_page = xp_page
                        end
                    end
                    table.insert(xp_matches, {
                        start_xp = span_start,
                        ["end_xp"] = hit["end"],
                        original = original_text,
                        converted = conv_str,
                        category = u.category,
                        page = match_page,
                    })
                end
            end
        end
        maybe_yield()
    end

    hits = nil
    collectgarbage("collect")
    local t3 = os.clock()
    log(string.format("scanBookForUnits: Lua processing took %.2fs, %d unit matches", t3 - t_start_lua, #xp_matches))
    log(string.format("scanBookForUnits: TOTAL %.2fs", t3 - t0))
    if opts and opts.on_progress then opts.on_progress(95) end
    return xp_matches
end

local function _closeUnitScanDialogSafely(self, report_done)
    local dialog = self._unit_scan_dialog
    self._unit_scan_dialog = nil
    self.active_unit_scan_dialog = nil
    if not dialog then return end
    -- Clear dismiss_callback before programmatic close so KOReader's
    -- ProgressbarDialog:onCloseWidget() does not treat completion as user cancel.
    dialog.dismiss_callback = nil
    pcall(function()
        if report_done and dialog.reportProgress then
            dialog:reportProgress(100)
        end
        dialog:close()
    end)
end

local function _releaseUnitScanSlot(self)
    local done_cb = self._unit_scan_slot_done
    self._unit_scan_slot_done = nil
    if type(done_cb) == "function" then
        pcall(done_cb)
    end
end

function M:_cancelUnitScanChild(reason)
    if self._unit_scan_poll_fn then
        UIManager:unschedule(self._unit_scan_poll_fn)
        self._unit_scan_poll_fn = nil
    end
    if self._unit_inproc_step_fn then
        UIManager:unschedule(self._unit_inproc_step_fn)
        self._unit_inproc_step_fn = nil
    end
    _closeUnitScanDialogSafely(self, false)
    local pid, fd = self._unit_scan_pid, self._unit_scan_read_fd
    self._unit_scan_pid, self._unit_scan_read_fd = nil, nil
    self._unit_scan_in_progress = false
    self._unit_scan_manual = nil
    pcall(function() require("device"):enableCPUCores(1) end)
    _releaseUnitScanSlot(self)
    if not pid then return end
    log("Cancelling unit scan child " .. tostring(pid) .. ": " .. tostring(reason))
    local ffiutil = _getFFIUtil()
    if not ffiutil then return end
    pcall(ffiutil.terminateSubProcess, pid)
    local function reap()
        local ok, done = pcall(ffiutil.isSubProcessDone, pid)
        if not ok or done then
            if fd then pcall(ffiutil.readAllFromFD, fd) end
        else
            UIManager:scheduleIn(5, reap)
        end
    end
    UIManager:scheduleIn(1, reap)
end

function M:_onUnitScanFinished(resolved_dir, ok, manual)
    _closeUnitScanDialogSafely(self, true)
    self._unit_scan_in_progress = false
    self._unit_scan_manual = nil
    self._unit_inproc_step_fn = nil

    if self.destroyed or not self.ui or not self.ui.document then
        _releaseUnitScanSlot(self)
        return
    end
    local loaded = ok and self:loadUnitCache(resolved_dir)
    if loaded then
        self._unit_auto_retry_used = false
    else
        log("Unit scan finished without a usable cache (ok=" .. tostring(ok) .. ")")
        if manual and not self._unit_scan_fallback_used and not self.destroyed and self.ui and self.ui.document then
            self._unit_scan_fallback_used = true
            log("Unit scan: attempting in-process fallback scan")
            local settings = self.ai_helper and self.ai_helper.settings or {}
            self:_runUnitScanInProcess(resolved_dir, settings, manual)
            return
        elseif not manual and _getFFIUtil() and not self._unit_auto_retry_used and not self.destroyed and self.ui and self.ui.document then
            self._unit_auto_retry_used = true
            log(string.format("Unit scan: scheduling single background subprocess retry in %ds", UNIT_AUTO_RETRY_DELAY))
            UIManager:scheduleIn(UNIT_AUTO_RETRY_DELAY, function()
                if self.destroyed or not self.ui or not self.ui.document or self._unit_scan_in_progress then return end
                self:scanBookForUnits(false)
            end)
        end
        _releaseUnitScanSlot(self)
        return
    end

    _releaseUnitScanSlot(self)

    if manual then
        local Notification = require("ui/widget/notification")
        UIManager:show(Notification:new{
            text = tostring(#(self.unit_xp_matches or {})) .. " unit conversions found",
            timeout = 3,
            toast = true,
        })
    end

    if self.ui.view and (not self.ui.view.view_modules or not self.ui.view.view_modules["xray_unit_underlines"]) then
        self:mountUnderlineOverlay()
    end
    self._box_cache_sig = nil
    if self.ui.view and self.ui.view.dialog then
        UIManager:setDirty(self.ui.view.dialog, "ui")
    end
    UIManager:setDirty(nil, "ui")
end

function M:_startUnitScanSubprocess(resolved_dir, settings, manual)
    local ffiutil = _getFFIUtil()
    if not ffiutil then return false end
    pcall(function() XRayLogger:flush() end)

    local plugin = self
    local pid, read_fd = ffiutil.runInSubProcess(function(_child_pid, write_fd)
        XRayLogger._buf, XRayLogger._buf_count = {}, 0
        pcall(function()
            if plugin.ui and plugin.ui.document and plugin.ui.document.setCallback then
                plugin.ui.document:setCallback()
            end
        end)
        local result = "err"
        local ok, err = pcall(function()
            local matches = plugin:_computeUnitMatches(settings, {
                on_progress = function(pct)
                    if write_fd then
                        ffiutil.writeToFD(write_fd, string.format("p:%d\n", math.floor(pct or 0)))
                    end
                end,
            })
            local saved = plugin:saveUnitCache(resolved_dir, matches, "child_" .. tostring(_child_pid))
            if saved then
                result = "ok:" .. tostring(#matches) .. "\n"
            end
        end)
        if not ok then
            log("child scan error: " .. tostring(err))
        end
        pcall(function() XRayLogger:flush() end)
        if write_fd then
            ffiutil.writeToFD(write_fd, result, true)
        end
    end, true)

    if not pid then
        log("runInSubProcess failed: " .. tostring(read_fd))
        return false
    end

    self._unit_scan_pid = pid
    self._unit_scan_read_fd = read_fd
    self._unit_scan_started_at = os.time()
    self._unit_scan_manual = manual and true or false
    pcall(function() require("device"):enableCPUCores(2) end)

    local progress_buf, last_pct = "", nil
    local function poll()
        self._unit_scan_poll_fn = nil
        if self.destroyed or not self.ui or not self.ui.document then
            self:_cancelUnitScanChild("document closed")
            return
        end
        if os.time() - self._unit_scan_started_at > UNIT_SCAN_TIMEOUT then
            self:_cancelUnitScanChild("timeout")
            return
        end

        local pct
        progress_buf, pct = xray_utils:readChildProgress(ffiutil, read_fd, progress_buf)
        if pct and pct ~= last_pct then
            last_pct = pct
            if self._unit_scan_dialog and self._unit_scan_dialog.reportProgress then
                self._unit_scan_dialog:reportProgress(pct)
            end
        end

        local ok_done, done = pcall(ffiutil.isSubProcessDone, pid)
        if ok_done and not done then
            self._unit_scan_poll_fn = poll
            UIManager:scheduleIn(UNIT_SCAN_POLL_INTERVAL, poll)
            return
        end

        local out = progress_buf
        if read_fd then
            local ok_r, s = pcall(ffiutil.readAllFromFD, read_fd)
            if ok_r and type(s) == "string" then out = out .. s end
        end
        self._unit_scan_pid, self._unit_scan_read_fd = nil, nil
        pcall(function() require("device"):enableCPUCores(1) end)

        local success = out:find("ok:") ~= nil
        self:_onUnitScanFinished(resolved_dir, success, manual)
    end

    self._unit_scan_poll_fn = poll
    UIManager:scheduleIn(UNIT_SCAN_POLL_INTERVAL, poll)
    return true
end

function M:_runUnitScanInProcess(resolved_dir, settings, manual)
    local co
    local function finish(matches)
        if self.destroyed or not self.ui or not self.ui.document then
            _closeUnitScanDialogSafely(self, false)
            self._unit_scan_in_progress = false
            return
        end
        if matches then
            self.unit_xp_matches = matches
            self:_rebuildUnitPageBuckets()
            self:saveUnitCache(resolved_dir, matches)
            self:_onUnitScanFinished(resolved_dir, true, manual)
        else
            self:_onUnitScanFinished(resolved_dir, false, manual)
        end
    end

    co = coroutine.create(function()
        return self:_computeUnitMatches(settings, {
            on_progress = function(pct)
                if self._unit_scan_dialog and self._unit_scan_dialog.reportProgress then
                    self._unit_scan_dialog:reportProgress(pct)
                end
            end,
            yield_fn = function()
                coroutine.yield()
            end
        })
    end)

    local function step()
        self._unit_inproc_step_fn = nil
        if self.destroyed or not self._unit_scan_in_progress or not self.ui or not self.ui.document then
            finish(nil)
            return
        end
        local ok, res = coroutine.resume(co)
        if not ok then
            log("in-process scan error: " .. tostring(res))
            finish(nil)
            return
        end
        if coroutine.status(co) == "dead" then
            finish(res or {})
        else
            self._unit_inproc_step_fn = step
            UIManager:scheduleIn(UNIT_SCAN_STEP_DELAY, step)
        end
    end
    self._unit_inproc_step_fn = step
    UIManager:scheduleIn(UNIT_SCAN_STEP_DELAY, step)
end

-- Compatibility alias: apply cached unit underlines or load cache if present
function M:applyUnitUnderlines()
    return self:scanBookForUnits(false)
end

-- Scan the entire book and cache matches
function M:scanBookForUnits(force)
    if not self.ui or not self.ui.document then return end
    if self.ui.paging and not self.ui.rolling and (self.ui.document.isReflowable and not self.ui.document:isReflowable()) then
        log("scanBookForUnits: skipped for page-based document")
        return
    end
    
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.unit_converter_enabled == false or settings.unit_underline_enabled == false then
        self:clearUnitUnderlines()
        return
    end

    -- Book Type Filtering Gate
    if self.getEffectiveBookType then
        local book_type = self:getEffectiveBookType()
        local disabled_types = settings.unit_disabled_book_types or { "manga", "graphic_novel", "children", "poetry" }
        local is_disabled = false
        for _, t in ipairs(disabled_types) do
            if t == book_type then
                is_disabled = true
                break
            end
        end
        if is_disabled then
            self:clearUnitUnderlines()
            log("scanBookForUnits: skipped scan since effective book type '" .. book_type .. "' is disabled.")
            return
        end
    end

    log("scanBookForUnits starting. Force=" .. tostring(force))
    local resolved_dir = _getResolvedDirection(self)
    local cache_loaded = self:loadUnitCache(resolved_dir)
    log("loadUnitCache returned " .. tostring(cache_loaded))
    if not force and cache_loaded then
        log("scanBookForUnits: returning early due to cached hits")
        return
    end

    if not force and settings.unit_auto_scan_enabled == false then
        log("scanBookForUnits: skipped scan because unit_auto_scan_enabled is false.")
        return
    end

    if not force then
        local ok_dev, Device = pcall(require, "device")
        local is_k = ok_dev and Device and Device.isKindle and Device:isKindle()
        local threshold = is_k and (65 * 1024) or (35 * 1024)
        local is_low, avail_kb = xray_utils:isLowMemory(threshold)
        if is_low then
            log(string.format("scanBookForUnits: skipped auto scan because available memory is critically low (%d KB < %d KB)", avail_kb or 0, threshold))
            return
        end
    end

    -- Wait and defer if an active background AI fetch is running (never cancel AI fetch)
    if self.ai_helper and self.ai_helper._async_child_pid then
        self._unit_scan_fetch_retries = (self._unit_scan_fetch_retries or 0) + 1
        if self._unit_scan_fetch_retries <= UNIT_SCAN_FETCH_MAX_RETRIES then
            log("scanBookForUnits: active background AI process detected; deferring scan (retry " .. tostring(self._unit_scan_fetch_retries) .. ")")
            if force then
                local Notification = require("ui/widget/notification")
                UIManager:show(Notification:new{
                    text = self.loc:t("unit_scan_waiting_fetch") or "Unit scan will start after the X-Ray fetch finishes.",
                    timeout = 3,
                    toast = true
                })
            end
            UIManager:scheduleIn(UNIT_SCAN_FETCH_RETRY_DELAY, function()
                if self.destroyed then return end
                self:scanBookForUnits(force)
            end)
        else
            log("scanBookForUnits: reached max retries waiting for AI fetch to finish")
        end
        return
    end
    self._unit_scan_fetch_retries = 0

    -- Serialize heavy scans with entity scanner so CREngine/memory aren't contended
    if self._entity_scan_in_progress or (self._entity_scan_pid and self._entity_scan_pid > 0) or self._gate_refine_pid or self._mention_scan_pid then
        self._unit_scan_entity_retries = (self._unit_scan_entity_retries or 0) + 1
        if self._unit_scan_entity_retries <= UNIT_SCAN_FETCH_MAX_RETRIES then
            log("scanBookForUnits: active entity scan detected; deferring scan (retry " .. tostring(self._unit_scan_entity_retries) .. ")")
            UIManager:scheduleIn(5, function()
                if self.destroyed then return end
                self:scanBookForUnits(force)
            end)
        else
            log("scanBookForUnits: reached max retries waiting for entity scan to finish")
        end
        return
    end
    self._unit_scan_entity_retries = 0

    if self._unit_scan_in_progress then
        if force and self._unit_scan_pid then
            self:_cancelUnitScanChild("restart for manual rescan")
        else
            log("scanBookForUnits: scan already in progress, skipping duplicate request")
            return
        end
    end

    local manual = force and true or false
    local ok_dev_c, Device_c = pcall(require, "device")
    local is_k_c = ok_dev_c and Device_c and Device_c.isKindle and Device_c:isKindle()
    local slot_min_free_kb = (not manual) and (is_k_c and (65 * 1024) or (35 * 1024)) or nil
    local doc = self.ui and self.ui.document

    conductor.runSlot(self, {
        task = manual and "unit_scan_manual" or "unit_scan_auto",
        priority = manual and "foreground" or "idle_bg",
        min_free_kb = slot_min_free_kb,
        dedupe_key = (not manual) and "xray:unit_scan_auto" or nil,
        lease_s = 120,
        subprocess = true,
        document = doc,
        run = function(done)
            if self.destroyed or not self.ui or self.ui.document ~= doc then
                done()
                return
            end
            if self.ui and self.ui.doc_settings and type(self.ui.doc_settings.flush) == "function" then
                pcall(self.ui.doc_settings.flush, self.ui.doc_settings)
            end

            self._unit_scan_slot_done = done
            self._unit_scan_in_progress = true
            self._unit_scan_manual = manual

            if manual then
                -- Temporarily redirect smallffont to ffont during dialog init to make subtitle slightly larger
                local old_getFace = Font.getFace
                Font.getFace = function(self_font, name)
                    if name == "smallffont" then
                        return old_getFace(self_font, "ffont")
                    end
                    return old_getFace(self_font, name)
                end

                local progress_msg = ProgressBarDialog:new{
                    title = self.loc:t("unit_scanning_title") or "X-Ray: Unit Converter",
                    subtitle = self.loc:t("unit_scanning_book") or "Scanning book for units...",
                    progress_max = 100,
                    dismissable = true,
                    refresh_time_seconds = 0.05,
                }
                Font.getFace = old_getFace

                local AlphaContainer = require("ui/widget/container/alphacontainer")
                local sw, sh = Screen:getWidth(), Screen:getHeight()
                local dim_child = {
                    getSize = function() return Geom:new{ w = sw, h = sh } end,
                    paintTo = function(this, bb, x, y) bb:paintRoundedRect(x, y, sw, sh, Blitbuffer.COLOR_BLACK, 0) end
                }
                local dim_bg = AlphaContainer:new{ alpha = 0.4, dim_child }

                local orig_paintTo = progress_msg.paintTo
                progress_msg.paintTo = function(this, bb, x, y)
                    dim_bg:paintTo(bb, 0, 0)
                    orig_paintTo(this, bb, x, y)
                end

                local orig_onCloseWidget = progress_msg.onCloseWidget
                progress_msg.onCloseWidget = function(this)
                    dim_bg:onCloseWidget()
                    if orig_onCloseWidget then orig_onCloseWidget(this) end
                end

                local plugin_self = self
                progress_msg.dismiss_callback = function()
                    progress_msg.dismiss_callback = nil
                    if plugin_self._unit_scan_dialog == progress_msg then
                        plugin_self._unit_scan_dialog = nil
                        plugin_self.active_unit_scan_dialog = nil
                    end
                    log("Manual unit scan progress dialog dismissed by user")
                    plugin_self:_cancelUnitScanChild("user dismissed")
                    local Notification = require("ui/widget/notification")
                    UIManager:show(Notification:new{
                        text = plugin_self.loc:t("unit_scan_cancelled") or "Unit scan cancelled",
                        timeout = 2,
                        toast = true
                    })
                end

                self._unit_scan_dialog = progress_msg
                self.active_unit_scan_dialog = progress_msg
                progress_msg:show()
                UIManager:forceRePaint()
            end

            if self:_startUnitScanSubprocess(resolved_dir, settings, manual) then
                return
            end

            if _getFFIUtil() and not manual then
                -- Fork failed at runtime on auto scan: skip silently without blocking UI
                self._unit_scan_in_progress = false
                self._unit_scan_manual = nil
                _releaseUnitScanSlot(self)
                log("scanBookForUnits: fork failed, auto scan skipped silently")
                return
            end

            self:_runUnitScanInProcess(resolved_dir, settings, manual)
        end,
        cancel = function()
            self:_cancelUnitScanChild("conductor cancelled")
        end,
        on_rejected = function(reason)
            log("scanBookForUnits: deferred by Conductor (" .. tostring(reason) .. ")")
        end,
    })
end

-- Find matched unit box at touch coordinate
function M:findUnitBoxAtPoint(x, y)
    if not self.unit_conversion_boxes then return nil end
    local tolerance = 12
    for _, box in ipairs(self.unit_conversion_boxes) do
        if x >= box.x - tolerance and x <= box.x + box.w + tolerance and
           y >= box.y - tolerance and y <= box.y + box.h + tolerance then
            return box
        end
    end
    return nil
end

local function _getPopupFontSize(plugin)
    local size
    if plugin and plugin.ui and plugin.ui.font and plugin.ui.font.configurable then
        size = plugin.ui.font.configurable.font_size
    elseif G_reader_settings then
        size = G_reader_settings:readSetting("cre_font_size")
              or G_reader_settings:readSetting("kopt_font_size")
    end
    if size then return size end
    if Screen.scaleBySize then
        return Screen:scaleBySize(22)
    end
    return 22
end

local function getFontSafe(preferred_family, size)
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

local Widget = require("ui/widget/widget")
local _PointerArrow = Widget:extend{
    width        = 0,
    height       = 0,
    direction    = "up",   -- "up": apex on top, base on bottom; "down": reverse
    apex_offset  = 0,      -- apex x position, relative to the widget's left edge
    border_size  = 1,
    border_color = Blitbuffer.COLOR_DARK_GRAY,
    fill_color   = Blitbuffer.COLOR_WHITE,
}

function _PointerArrow:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function _PointerArrow:paintTo(bb, x, y)
    local w, h  = self.width, self.height
    local apex  = self.apex_offset
    local bw    = self.border_size
    for row = 0, h - 1 do
        local frac = (self.direction == "up") and ((row + 1) / h) or ((h - row) / h)
        local half  = (w * frac) / 2
        local left  = math.floor(apex - half + 0.5)
        local right = math.ceil(apex + half - 0.5)
        bb:paintRect(x + left, y + row, math.max(1, right - left + 1), 1, self.border_color)

        local inner_half = half - bw
        if inner_half > 0 then
            local ileft  = math.floor(apex - inner_half + 0.5)
            local iright = math.ceil(apex + inner_half - 0.5)
            if iright >= ileft then
                bb:paintRect(x + ileft, y + row, iright - ileft + 1, 1, self.fill_color)
            end
        end
    end
end

-- Tooltip Dialog Widget with Dual Dismissal
local UnitTooltip = InputContainer:extend{
    conversion = nil,
    plugin = nil,
    timeout = 4,
    timer_handle = nil,
    _closed = false,
}

function UnitTooltip:init()
    local sw = Screen:getWidth()
    local sh = Screen:getHeight()
    local sc = function(n) return Screen:scaleBySize(n) end
    
    local c = self.conversion
    local text = c.converted
    
    local metrics = (self.plugin and self.plugin.calculatePopupFontMetrics and self.plugin:calculatePopupFontMetrics(text))
    local fs = metrics and metrics.fs or _getPopupFontSize(self.plugin)
    local doc_family = metrics and metrics.doc_family
    if not doc_family then
        if self.plugin and self.plugin.ui and self.plugin.ui.font then
            doc_family = self.plugin.ui.font.font_face
        end
        if not doc_family and G_reader_settings then
            doc_family = G_reader_settings:readSetting("cre_font_family")
        end
    end
    local face = getFontSafe(doc_family, fs)
    
    local pad_h = 28
    local pad_v = math.floor(fs * 0.55)
    
    -- A sum has two readings, one on each line: a page can be half a screen wide
    local lines, text_w = {}, 0
    for line in (text .. " · "):gmatch("(.-) · ") do lines[#lines + 1] = line end
    for _, line in ipairs(lines) do text_w = math.max(text_w, RenderText:sizeUtf8Text(0, 9999, face, line, false, false).x) end
    local card_w = text_w + pad_h * 2
    
    local TextWidget = require("ui/widget/textwidget")
    local tb
    if #lines > 1 then
        tb = require("ui/widget/verticalgroup"):new{ align = "center" }
        for _, line in ipairs(lines) do table.insert(tb, TextWidget:new{ text = line, face = face }) end
    else
        tb = TextWidget:new{
            text = text,
            face = face,
        }
    end
    
    local card = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = sc(2),
        color = Blitbuffer.COLOR_DARK_GRAY,
        radius = 0,
        padding_top = pad_v,
        padding_bottom = pad_v,
        padding_left = pad_h,
        padding_right = pad_h,
        width = card_w,
        tb
    }
    
    local card_size = card:getSize()
    local card_w = card_size.w
    local card_h = card_size.h
    
    local margin = sc(10)
    local box = c
    local ref_x = box.x + box.w / 2
    local ref_bottom = box.y + box.h
    local ref_top = box.y
    
    local arrow_w = sc(16)
    local arrow_h = sc(8)
    local border_px = sc(2)

    local popup_x = math.max(0, math.min(sw - card_w, math.floor(ref_x - card_w / 2)))
    local popup_y
    local popup_below_word
    
    if ref_bottom + margin + card_h <= sh then
        popup_y = ref_bottom + margin
        popup_below_word = true
    else
        popup_y = ref_top - margin - card_h - arrow_h + border_px
        popup_below_word = false
    end

    if popup_below_word then
        popup_y = math.max(arrow_h - border_px, math.min(sh - card_h, popup_y))
    else
        popup_y = math.max(0, math.min(sh - card_h - arrow_h + border_px, popup_y))
    end
    card.overlap_offset = { popup_x, popup_y }
    
    local apex_min = popup_x + arrow_w / 2 + sc(4)
    local apex_max = popup_x + card_w - arrow_w / 2 - sc(4)
    local apex_x
    if apex_min <= apex_max then
        apex_x = math.max(apex_min, math.min(apex_max, ref_x))
    else
        apex_x = popup_x + card_w / 2
    end
    
    local arrow_x = math.floor(apex_x - arrow_w / 2)
    local arrow_y
    local arrow_dir
    if popup_below_word then
        arrow_dir = "up"
        arrow_y = popup_y - arrow_h + border_px
    else
        arrow_dir = "down"
        arrow_y = popup_y + card_h - border_px
    end
    
    local arrow = _PointerArrow:new{
        width = arrow_w,
        height = arrow_h,
        direction = arrow_dir,
        apex_offset = arrow_w / 2,
        border_size = border_px,
        border_color = Blitbuffer.COLOR_DARK_GRAY,
        fill_color = Blitbuffer.COLOR_WHITE,
    }
    arrow.overlap_offset = { arrow_x, arrow_y }
    
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.ges_events = {
        TapOutside = {
            GestureRange:new{
                ges = "tap",
                range = Geom:new{ x = 0, y = 0, w = sw, h = sh }
            }
        }
    }
    self.key_events = {
        Close = {
            { "Escape" },
            { "Back" },
            { "q" },
            { "Q" },
            { "Return" },
            { "Press" },
            { "KP_Enter" },
            { "Select" },
            { "Space" },
        }
    }
    local Device = require("device")
    if Device.hasKeys and Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
        table.insert(self.key_events.Close, { Device.input.group.Back })
    end
    
    local OverlapGroup = require("ui/widget/overlapgroup")
    self[1] = OverlapGroup:new{
        dimen = Geom:new{ w = sw, h = sh },
        card,
        arrow,
    }
end

function UnitTooltip:onTapOutside()
    self:dismiss()
    return true
end

function UnitTooltip:onClose()
    self:dismiss()
    return true
end

function UnitTooltip:dismiss()
    if self.timer_handle then
        pcall(function() UIManager:unschedule(self.timer_handle) end)
        self.timer_handle = nil
    end
    if not self._closed then
        self._closed = true
        UIManager:close(self)
    end
end

function UnitTooltip:onShow()
    if self.timeout and self.timeout > 0 then
        local this = self
        self.timer_handle = UIManager:scheduleIn(self.timeout, function()
            if not this._closed then
                this:dismiss()
            end
        end)
    end
    UIManager:setDirty(self, "ui")
    return true
end

-- Show tooltip at tapped coordinate
function M:showUnitTooltip(box)
    if not box then return end
    
    local settings = self.ai_helper and self.ai_helper.settings or {}
    local timeout = tonumber(settings.unit_tooltip_timeout) or 4
    
    local tooltip = UnitTooltip:new{
        conversion = box,
        plugin = self,
        timeout = timeout
    }
    UIManager:show(tooltip)
end

-- Mount tap handler via monkey patching self.ui.highlight.onTap
function M:mountTapHandler()
    if self._tapHandler_wrapped then return end
    local plugin = self
    local hl = self.ui and self.ui.highlight
    if not hl then return end
    local orig_tap = hl.onTap
    hl.onTap = function(hl_self, _, ges)
        if ges and plugin:_handleUnitTap(ges) then return true end
        if orig_tap then return orig_tap(hl_self, _, ges) end
    end
    self._tapHandler_wrapped = true
end

-- The measure drawn under a point of the page
function M:unitBoxAt(x, y)
    local settings = self.ai_helper and self.ai_helper.settings or {}
    if settings.unit_converter_enabled == false then return nil end
    for _, box in ipairs(self.unit_conversion_boxes or {}) do
        if x >= box.x and x <= box.x + box.w and y >= box.y - 6 and y <= box.y + box.h + 6 then return box end
    end
end

-- The same measure in words, for a sheet: "une demi-lieue" and what it is worth, a line for each
function M:conversionText(box)
    if not box or not box.converted then return nil end
    return tostring(box.original or "") .. "\n" .. (tostring(box.converted):gsub(" · ", "\n"))
end

function M:_handleUnitTap(ges)
    local box = self:unitBoxAt(ges.pos.x, ges.pos.y)
    if not box then return false end
    self:showUnitTooltip(box)
    return true
end

M._PointerArrow = _PointerArrow
M._draw_underline = _draw_underline
M.UnitTooltip = UnitTooltip
return M
