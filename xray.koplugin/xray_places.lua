--[[
    xray_places.lua
    Looks up real-world places on Wikipedia: coordinates and the article
    in the plugin language. Fictional places stay unresolved.
]]

local json = require("json")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""

local M = {}

local WIKI_LANG = {
    en = "en", fr = "fr", es = "es", de = "de", it = "it", pt = "pt", pt_br = "pt",
    nl = "nl", pl = "pl", ru = "ru", ja = "ja", zh = "zh", zh_CN = "zh",
    ar = "ar", tr = "tr", cs = "cs", hu = "hu", sk = "sk", sr = "sr",
    uk = "uk", id = "id", ms = "ms",
}

local ACCENTS = {
    ["à"] = "a", ["â"] = "a", ["ä"] = "a", ["á"] = "a",
    ["ç"] = "c",
    ["é"] = "e", ["è"] = "e", ["ê"] = "e", ["ë"] = "e",
    ["î"] = "i", ["ï"] = "i", ["í"] = "i",
    ["ô"] = "o", ["ö"] = "o", ["ó"] = "o",
    ["ù"] = "u", ["û"] = "u", ["ü"] = "u", ["ú"] = "u",
    ["ÿ"] = "y", ["ñ"] = "n",
    ["À"] = "a", ["Â"] = "a", ["Ä"] = "a", ["Á"] = "a",
    ["Ç"] = "c",
    ["É"] = "e", ["È"] = "e", ["Ê"] = "e", ["Ë"] = "e",
    ["Î"] = "i", ["Ï"] = "i",
    ["Ô"] = "o", ["Ö"] = "o",
    ["Ù"] = "u", ["Û"] = "u", ["Ü"] = "u",
}

function M.wikiLang(code)
    code = tostring(code or "en")
    return WIKI_LANG[code] or WIKI_LANG[code:match("^(%a+)")] or "en"
end

function M.fold(text)
    text = tostring(text or ""):lower()
    for accent, plain in pairs(ACCENTS) do
        text = text:gsub(accent, plain)
    end
    text = text:gsub("[^%w%s]", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
    return text or ""
end

function M.urlencode(text)
    return (tostring(text or ""):gsub("\n", "\r\n"):gsub("([^%w%-_%.~])", function(ch)
        return string.format("%%%02X", string.byte(ch))
    end))
end

local function tokens(text)
    local out = {}
    for token in tostring(text or ""):gmatch("%S+") do
        if #token > 1 then out[#out + 1] = token end
    end
    return out
end

function M.titleScore(query, title)
    local q = M.fold(query)
    local t = M.fold(title)
    if q == "" or t == "" then return 0 end
    if q == t then return 100 end
    if t:find(q, 1, true) or q:find(t, 1, true) then
        local shorter = math.min(#q, #t)
        local longer = math.max(#q, #t)
        if shorter >= 4 and shorter / longer >= 0.55 then return 80 end
    end
    local q_tokens = tokens(q)
    if #q_tokens == 0 then return 0 end
    local hit = 0
    for _, token in ipairs(q_tokens) do
        if t:find(token, 1, true) then hit = hit + 1 end
    end
    if hit == #q_tokens and #q_tokens >= 2 then return 70 end
    return 0
end

function M.searchUrl(name, lang)
    local wiki = M.wikiLang(lang)
    return "https://" .. wiki .. ".wikipedia.org/w/api.php?action=query&format=json&redirects=1"
        .. "&generator=search&gsrlimit=5&gsrsearch=" .. M.urlencode(name)
        .. "&prop=coordinates%7Cinfo%7Cpageprops&inprop=url&ppprop=disambiguation"
end

function M.langLinkUrl(title, from_lang, to_lang)
    local wiki = M.wikiLang(from_lang)
    return "https://" .. wiki .. ".wikipedia.org/w/api.php?action=query&format=json&redirects=1"
        .. "&prop=langlinks%7Ccoordinates%7Cinfo&inprop=url&lllang=" .. M.urlencode(M.wikiLang(to_lang))
        .. "&titles=" .. M.urlencode(title)
end

local function pages_of(payload)
    local query = payload and payload.query
    local pages = query and query.pages
    if type(pages) ~= "table" then return {} end
    local list = {}
    for _, page in pairs(pages) do
        if type(page) == "table" then list[#list + 1] = page end
    end
    return list
end

local function coords_of(page)
    local coords = page and page.coordinates and page.coordinates[1]
    local lat = coords and tonumber(coords.lat)
    local lon = coords and tonumber(coords.lon)
    if not lat or not lon then return nil end
    if lat < -90 or lat > 90 or lon < -180 or lon > 180 then return nil end
    return lat, lon
end

function M.pickSearchHit(payload, query, lang)
    local best, best_score
    for _, page in ipairs(pages_of(payload)) do
        local props = page.pageprops or {}
        local lat, lon = coords_of(page)
        local score = M.titleScore(query, page.title)
        if lat and not props.disambiguation and score >= 70 then
            if not best_score or score > best_score then
                best_score = score
                best = {
                    name = query,
                    lat = lat,
                    lon = lon,
                    wikipedia_title = page.title,
                    wikipedia_url = page.fullurl,
                    wikipedia_lang = M.wikiLang(lang),
                    geo_status = "found",
                }
            end
        end
    end
    return best
end

function M.defaultHttpGet(url)
    local ok_https, https = pcall(require, "ssl.https")
    local ltn12 = require("ltn12")
    local ok_util, socketutil = pcall(require, "socketutil")
    if not ok_https or not https then return nil, "https unavailable" end
    if ok_util and socketutil then socketutil:set_timeout(12, 20) end
    https.cert_verify = false
    local body = {}
    local _, code = https.request({
        url = url,
        method = "GET",
        headers = {
            ["User-Agent"] = "XRayPlaces/1.0 (KOReader; personal reading companion)",
            ["Accept"] = "application/json",
        },
        sink = ltn12.sink.table(body),
    })
    if ok_util and socketutil then socketutil:reset_timeout() end
    if tonumber(code) ~= 200 then return nil, "http " .. tostring(code) end
    return table.concat(body)
end

local function decode(raw)
    if type(raw) ~= "string" or raw == "" then return nil end
    local ok, payload = pcall(json.decode, raw)
    if ok and type(payload) == "table" then return payload end
    return nil
end

function M.lookupName(name, lang, http_get)
    name = tostring(name or ""):match("^%s*(.-)%s*$")
    if name == "" then return nil end
    http_get = http_get or M.defaultHttpGet
    local raw = http_get(M.searchUrl(name, lang))
    local hit = M.pickSearchHit(decode(raw), name, lang)
    if hit then return hit end
    if M.wikiLang(lang) == "en" then return nil end
    raw = http_get(M.searchUrl(name, "en"))
    local english = M.pickSearchHit(decode(raw), name, "en")
    if not english then return nil end
    local link_raw = http_get(M.langLinkUrl(english.wikipedia_title, "en", lang))
    local link_payload = decode(link_raw)
    for _, page in ipairs(pages_of(link_payload)) do
        local langlink = page.langlinks and page.langlinks[1]
        if langlink and langlink["*"] then
            english.wikipedia_title = langlink["*"]
            english.wikipedia_lang = M.wikiLang(lang)
            english.wikipedia_url = "https://" .. M.wikiLang(lang) .. ".wikipedia.org/wiki/"
                .. M.urlencode(langlink["*"]:gsub(" ", "_"))
            break
        end
    end
    return english
end

function M.lookupLocation(location, lang, http_get)
    if type(location) ~= "table" then return nil end
    local hit = M.lookupName(location.name, lang, http_get)
    if hit then return hit end
    local aliases = location.aliases
    if type(aliases) == "string" then aliases = { aliases } end
    if type(aliases) ~= "table" then return nil end
    for _, alias in ipairs(aliases) do
        hit = M.lookupName(alias, lang, http_get)
        if hit then return hit end
    end
    return nil
end

function M.alreadyResolved(location)
    return type(location) == "table"
        and tonumber(location.lat) ~= nil
        and tonumber(location.lon) ~= nil
end

function M.accuracyKm(location)
    local km = type(location) == "table" and tonumber(location.geo_accuracy_km) or nil
    if not km or km <= 0 then return nil end
    return km
end

function M.wikipediaUrl(title, lang)
    title = tostring(title or ""):match("^%s*(.-)%s*$")
    if title == "" then return nil end
    return "https://" .. M.wikiLang(lang) .. ".wikipedia.org/wiki/" .. M.urlencode(title:gsub(" ", "_"))
end

local function as_list(value)
    if type(value) ~= "table" then return {} end
    if #value > 0 then return value end
    local list = {}
    for _, item in pairs(value) do
        if type(item) == "table" then list[#list + 1] = item end
    end
    return list
end

function M.parseAiPlaces(result, lang)
    if type(result) == "string" then
        local ok, decoded = pcall(require("json").decode, result)
        result = ok and decoded or nil
    end
    if type(result) ~= "table" then return {} end
    local rows = result.places or result.locations or result
    local found = {}
    for _, row in ipairs(as_list(rows)) do
        local name = tostring(row.name or ""):match("^%s*(.-)%s*$")
        local lat = tonumber(row.lat or row.latitude)
        local lon = tonumber(row.lon or row.lng or row.longitude)
        local real = row.real
        if real == nil then real = row.is_real end
        local accuracy = tonumber(row.accuracy_km or row.geo_accuracy_km or row.error_km)
        local approximate = row.approximate == true or row.geo_status == "approximate"
            or (accuracy ~= nil and accuracy > 0)
        -- A fictional building can still be placed when the story makes the area clear.
        if name ~= "" and lat and lon and lat >= -90 and lat <= 90 and lon >= -180 and lon <= 180
            and (real ~= false or approximate) then
            local title = row.wikipedia_title or row.wikipedia or row.wiki_title
            if approximate and (not accuracy or accuracy <= 0) then accuracy = 10 end
            found[M.fold(name)] = {
                name = name,
                lat = lat,
                lon = lon,
                wikipedia_title = title,
                wikipedia_url = row.wikipedia_url or M.wikipediaUrl(title, lang),
                wikipedia_lang = title and M.wikiLang(lang) or nil,
                geo_status = approximate and "approximate" or "found",
                geo_accuracy_km = approximate and accuracy or nil,
            }
        elseif name ~= "" then
            found[M.fold(name)] = { name = name, geo_status = "unresolved" }
        end
    end
    return found
end

function M.buildLocatePrompt(locations, context)
    context = context or {}
    local lang = M.wikiLang(context.lang or "fr")
    local lines = {
        "You locate places named in a historical novel.",
        "Series: " .. tostring(context.series_name or ""),
        "Book: " .. tostring(context.book_title or ""),
        "Use the story context when a short name is ambiguous.",
        "A place is real only if it exists or existed in the real world.",
        "For each real place, give decimal latitude and longitude, and the Wikipedia article title in language '" .. lang .. "'.",
        "If the exact spot is unknown but the story makes the area clear, still give the best latitude and longitude, set approximate to true, and set accuracy_km to the radius in kilometres within which the place is likely to be.",
        "If the place cannot be placed even approximately, set real to false and omit coordinates.",
        "Return only JSON: {\"places\":[{\"name\":\"...\",\"real\":true,\"lat\":0,\"lon\":0,\"approximate\":false,\"accuracy_km\":0,\"wikipedia_title\":\"...\"}]}",
        "Places:",
    }
    for _, location in ipairs(locations or {}) do
        local aliases = location.aliases
        if type(aliases) == "table" then aliases = table.concat(aliases, ", ") end
        local desc = tostring(location.description or ""):gsub("%s+", " "):sub(1, 180)
        lines[#lines + 1] = string.format(
            "- name: %s | aliases: %s | description: %s",
            tostring(location.name or ""),
            tostring(aliases or ""),
            desc
        )
    end
    return table.concat(lines, "\n")
end

function M.applyResult(location, result)
    if type(location) ~= "table" then return end
    if result and result.lat and result.lon then
        location.lat = result.lat
        location.lon = result.lon
        location.wikipedia_title = result.wikipedia_title
        location.wikipedia_url = result.wikipedia_url
        location.wikipedia_lang = result.wikipedia_lang
        location.geo_accuracy_km = M.accuracyKm(result)
        location.geo_status = location.geo_accuracy_km and "approximate" or (result.geo_status or "found")
        if location.geo_status ~= "approximate" then
            location.geo_status = "found"
            location.geo_accuracy_km = nil
        end
    else
        location.lat = nil
        location.lon = nil
        location.geo_accuracy_km = nil
        location.geo_status = "unresolved"
    end
    location.geo_approx_checked = true
    location.geo_checked_at = os.time()
end

local function plugin_lang(plugin)
    if plugin and plugin.loc and plugin.loc.getLanguage then
        return plugin.loc:getLanguage() or "en"
    end
    return "en"
end

local function find_location(locations, name)
    local want = M.fold(name)
    if want == "" then return nil end
    for _, location in ipairs(locations or {}) do
        if M.fold(location.name) == want then return location end
        for _, alias in ipairs(location.aliases or {}) do
            if M.fold(alias) == want then return location end
        end
    end
    return nil
end

function M.applyChapterPlaces(plugin, delta)
    if type(plugin) ~= "table" or type(delta) ~= "table" then return 0 end
    local lang = plugin_lang(plugin)
    local applied = 0
    local rows = {}
    for _, row in ipairs(delta.new_locations or {}) do rows[#rows + 1] = row end
    for _, row in ipairs(delta.location_state_updates or {}) do rows[#rows + 1] = row end
    for _, row in ipairs(delta.locations or {}) do rows[#rows + 1] = row end
    for _, row in ipairs(rows) do
        if type(row) == "table" then
            local location = find_location(plugin.locations, row.name)
            local parsed = M.parseAiPlaces({ places = { row } }, lang)
            local hit = parsed[M.fold(row.name or "")]
            if location and hit and hit.lat and hit.lon then
                M.applyResult(location, hit)
                applied = applied + 1
            end
        end
    end
    return applied
end

function M:applyChapterPlacesFromDelta(delta)
    return M.applyChapterPlaces(self, delta)
end

function M.needsLookup(location, force)
    if type(location) ~= "table" or not location.name or location.name == "" then return false end
    if force then return true end
    if M.alreadyResolved(location) then return false end
    -- Places checked before approximate placement existed get one more pass.
    if location.geo_status == "unresolved" and location.geo_approx_checked then return false end
    return true
end

function M.placeRecord(location)
    if not M.alreadyResolved(location) then return nil end
    return {
        name = location.name,
        -- Left out when there is none: an empty Lua table is written {} in JSON, and the page expects a list
        aliases = type(location.aliases) == "table" and #location.aliases > 0 and location.aliases or nil,
        description = location.description,
        lat = tonumber(location.lat),
        lon = tonumber(location.lon),
        geo_accuracy_km = M.accuracyKm(location),
        geo_status = M.accuracyKm(location) and "approximate" or (location.geo_status or "found"),
        wikipedia_title = location.wikipedia_title,
        wikipedia_url = location.wikipedia_url,
        wikipedia_lang = location.wikipedia_lang,
        source_book = location.source_book,
    }
end

-- Whether the reader has come to `gate`. Its page was counted in the layout of that day: only the
-- reader's own context knows how to compare it with the page of now.
local function gate_reached(ctx, gate)
    if ctx.is_gate_unlocked then return ctx.is_gate_unlocked(gate) and true or false end
    local gate_chap, cur_chap = tonumber(gate.chapter_index), tonumber(ctx.chapter_index)
    if gate_chap and cur_chap and cur_chap ~= gate_chap then return cur_chap > gate_chap end
    local hint, page = tonumber(gate.page_hint or gate.page), tonumber(ctx.page) or 0
    return not hint or page <= 0 or page >= hint
end

-- Places of the chapter being read whose passage is still ahead: folded name -> true
function M:unreachedPlaces(ctx)
    local out = {}
    local chapter = tonumber(ctx and ctx.chapter_index)
    for _, location in ipairs(chapter and self.locations or {}) do
        local gate = location.visible_from
        if type(gate) == "table" and tonumber(gate.chapter_index) == chapter and not gate_reached(ctx, gate) then
            out[M.fold(location.name)] = true
        end
    end
    return out
end

-- How many places of the chapter being read are on the map by now
function M:placesReached(ctx)
    local count, chapter = 0, tonumber(ctx and ctx.chapter_index)
    for _, location in ipairs(chapter and self.locations or {}) do
        local gate = location.visible_from
        if type(gate) == "table" and tonumber(gate.chapter_index) == chapter and M.alreadyResolved(location)
            and gate_reached(ctx, gate) then
            count = count + 1
        end
    end
    return count
end

local function cache_manager(plugin)
    if plugin.cache_manager then return plugin.cache_manager end
    plugin.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
    return plugin.cache_manager
end

function M:collectCompanionPlaces(ctx)
    ctx = ctx or (self.getSeriesGraphContext and self:getSeriesGraphContext()) or {}
    local current_book = tonumber(ctx.book_index) or 1
    local current_page = tonumber(ctx.page) or 0
    local by_name = {}
    -- `volume`: where the entry was read. Without it, a place of an earlier volume was taken for one of
    -- the open book, and kept off the map until that chapter number was reached here.
    local function consider(location, volume)
        local record = M.placeRecord(location)
        if not record then return end
        local book = tonumber(location.source_book) or tonumber(volume) or current_book
        if book > current_book then return end
        -- The entries of an earlier volume no longer say it themselves
        if book < current_book then record.source_book = record.source_book or book end
        -- A prefetched later chapter must not put its places on the companion map yet.
        if book == current_book and type(location.visible_from) == "table" then
            if not gate_reached(ctx, location.visible_from) then return end
        end
        if book == current_book and current_page > 0 and type(location.history) == "table" then
            local earliest
            for _, item in ipairs(location.history) do
                local page = tonumber(item and item.page)
                if page and self.livePageOfHistory then page = tonumber(self:livePageOfHistory(item)) or page end
                if page and (not earliest or page < earliest) then earliest = page end
            end
            if earliest and earliest > current_page then return end
        end
        local key = M.fold(record.name)
        local previous = by_name[key]
        if not previous then by_name[key] = record end
    end

    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    local manager = cache_manager(self)
    if #books == 0 then
        for _, location in ipairs(self.locations or {}) do consider(location) end
    else
        for _, book in ipairs(books) do
            local cache = book.path and manager:loadCache(book.path) or nil
            for _, location in ipairs((cache and cache.locations) or {}) do
                consider(location, book.index)
            end
        end
        for _, location in ipairs(self.locations or {}) do consider(location) end
    end

    local places = {}
    for _, record in pairs(by_name) do places[#places + 1] = record end
    table.sort(places, function(a, b) return tostring(a.name) < tostring(b.name) end)
    return places
end

-- Background coordinate lookup. The silent path must not call the blocking
-- request, because that froze page turns.
function M:scheduleSilentPlaceLookup(delay)
    local UIManager = require("ui/uimanager")
    if self.destroyed then return end
    if self._place_lookup_cb and UIManager.unschedule then
        UIManager:unschedule(self._place_lookup_cb)
    end
    local cb
    cb = function()
        if self._place_lookup_cb ~= cb then return end
        self._place_lookup_cb = nil
        if self.destroyed or not self.ui or not self.ui.document then return end
        if self.is_sequential_scan_active or self.bg_fetch_active or self.bg_fetch_pending or self._place_lookup_running then
            self:scheduleSilentPlaceLookup(4)
            return
        end
        local pending = {}
        for _, location in ipairs(self.locations or {}) do
            if M.needsLookup(location, false) then
                pending[#pending + 1] = location
                if #pending >= 15 then break end
            end
        end
        if #pending == 0 then return end
        if not self.ai_helper or not self.ai_helper.makeRequestAsync or not self.ai_helper.buildComprehensiveRequest then
            return
        end
        if self.ai_helper.hasApiKey and not self.ai_helper:hasApiKey() then return end

        local props = self.ui.document.getProps and self.ui.document:getProps() or {}
        local prompt = M.buildLocatePrompt(pending, {
            lang = plugin_lang(self),
            series_name = (self.book_data and self.book_data.series_name) or "",
            book_title = props.title or (self.book_data and self.book_data.title) or "",
        })
        local requests = self.ai_helper:buildComprehensiveRequest(nil, nil, nil, prompt)
        if not requests then return end

        local DataStorage = require("datastorage")
        local result_file = DataStorage:getSettingsDir() .. "/xray/bg_places_" .. tostring(os.time()) .. ".json"
        local pid = self.ai_helper:makeRequestAsync(requests, result_file, { wait = true })
        if not pid then
            self:scheduleSilentPlaceLookup(4)
            return
        end
        self._place_lookup_running = true
        local started = os.time()
        local function poll()
            if self.destroyed then
                self._place_lookup_running = false
                return
            end
            local data = self.ai_helper.checkAsyncResult and self.ai_helper:checkAsyncResult(result_file, pid)
            if data == nil and os.time() - started < 90 then
                UIManager:scheduleIn(2, poll)
                return
            end
            self._place_lookup_running = false
            pcall(function() os.remove(result_file) end)
            if type(data) ~= "table" then
                self._place_lookup_failures = (self._place_lookup_failures or 0) + 1
            else
                self._place_lookup_failures = 0
                local parsed = M.parseAiPlaces(data, plugin_lang(self))
                for _, location in ipairs(pending) do
                    local hit = parsed[M.fold(location.name)]
                    if hit and hit.lat and hit.lon then
                        M.applyResult(location, hit)
                    else
                        M.applyResult(location, nil)
                    end
                end
                if self.book_data then self.book_data.locations = self.locations end
                if self.checkpointHorizonScan then
                    pcall(function() self:checkpointHorizonScan() end)
                elseif self.saveCurrentBookCache and self.book_data then
                    pcall(function() self:saveCurrentBookCache(self.book_data) end)
                end
                if self.scheduleCompanionSync then
                    pcall(function() self:scheduleCompanionSync() end)
                end
            end
            local still = false
            for _, location in ipairs(self.locations or {}) do
                if M.needsLookup(location, false) then still = true; break end
            end
            if still and (self._place_lookup_failures or 0) < 3 then
                self:scheduleSilentPlaceLookup(2)
            end
        end
        UIManager:scheduleIn(2, poll)
    end
    self._place_lookup_cb = cb
    UIManager:scheduleIn(delay or 1, cb)
end

-- ── "Show on the map" ─────────────────────────────────────────────────────────

local function say(self, key, fallback, ...)
    local text = self.loc and self.loc.t and self.loc:t(key)
    text = text and text ~= "" and text ~= key and text or fallback
    return select("#", ...) > 0 and text:format(...) or text
end

function M:canShowPlaceOnMap(location)
    return type(location) == "table" and type(location.name) == "string" and location.name ~= ""
        and self.companionConfigured ~= nil and self:companionConfigured() and self.httpRequestAsync ~= nil
end

-- Send this very place to the page of the companion that is open. It holds everything the map
-- needs, so it works even when the place is missing from what the page has.
function M:showPlaceOnMap(location)
    local UIManager = require("ui/uimanager")
    local InfoMessage = require("ui/widget/infomessage")
    local function tell(text) UIManager:show(InfoMessage:new{ text = text, timeout = 5 }) end
    if not M.alreadyResolved(location) then
        self:locateRealPlacesInBackground({ only = location }, function()
            if M.alreadyResolved(location) then self:showPlaceOnMap(location) end -- else the lookup has said why
        end)
        return
    end
    local cfg = self:companionSettings()
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local body = json.encode({ series_slug = ctx.slug, series_name = ctx.series_name, place = M.placeRecord(location) })
    self:httpRequestAsync("POST", cfg.url:gsub("/+$", "") .. "/api/live/show-place", body, cfg.token, function(code, response)
        if self.destroyed or (self.SUPERSEDED and response == self.SUPERSEDED) then return end -- tapped twice
        if code ~= 200 then
            if self.log then self:log("XRayPlugin: show-place failed: " .. tostring(code)) end
            tell(code == 404 and say(self, "place_map_old_server", "X-Ray: the companion does not know this book yet, or it needs an update.")
                or say(self, "place_map_failed", "X-Ray: the companion does not answer."))
            return
        end
        local answer = response
        if type(answer) == "string" then
            local ok, decoded = pcall(json.decode, answer)
            answer = ok and decoded or nil
        end
        if type(answer) ~= "table" or answer.page_open ~= false then
            tell(say(self, "place_map_shown", "X-Ray: « %s » is on the companion's map.", location.name))
            return
        end
        local dialog
        dialog = require("ui/widget/buttondialog"):new{ modal = true,
            title = say(self, "place_map_no_page", "X-Ray: no page of the companion is open. Open it now to see « %s »?", location.name),
            buttons = { {
                { text = say(self, "close", "Close"), callback = function() UIManager:close(dialog) end },
                { text = say(self, "companion_open_site", "Open the website on this device"), callback = function()
                    UIManager:close(dialog)
                    self:openCompanionSite((self:companionAddress()))
                end },
            } },
        }
        UIManager:show(dialog)
    end, "show_place")
end

-- Asked by the reader: the pages can be turned while the AI answers. `after()` when it is over.
function M:locateRealPlacesInBackground(opts, after)
    opts = opts or {}
    local UIManager = require("ui/uimanager")
    local ai = self.ai_helper
    if not ai or not ai.askInBackground then
        self:locateRealPlaces(opts)
        if after then after() end
        return
    end
    if self._locating_places then return end
    self._locating_places = true
    local file = require("datastorage"):getSettingsDir() .. "/xray/places_answer.json"
    opts.ask = function(prompt)
        return ai:askInBackground(prompt, file, coroutine.yield, function() return self.destroyed end)
    end
    local thread = coroutine.create(function() self:locateRealPlaces(opts) end)
    local function step()
        local ok, err = coroutine.resume(thread)
        if ok and coroutine.status(thread) ~= "dead" then
            UIManager:scheduleIn(0.5, step)
            return
        end
        self._locating_places = nil
        if not ok and self.log then self:log("XRayPlugin: places not located: " .. tostring(err)) end
        if after and not self.destroyed then after() end
    end
    step()
end

function M:locateRealPlaces(opts)
    opts = opts or {}
    local UIManager = require("ui/uimanager")
    local InfoMessage = require("ui/widget/infomessage")
    local lang = plugin_lang(self)
    local locations = self.locations or {}
    local pending = {}
    for _, location in ipairs(opts.only and { opts.only } or locations) do
        -- Asked by hand: those the AI could not place before get another try
        if M.needsLookup(location, opts.force or (not opts.silent and not M.alreadyResolved(location))) then
            pending[#pending + 1] = location
        end
    end
    if #pending == 0 then
        if not opts.silent then
            UIManager:show(InfoMessage:new{
                text = (self.loc and self.loc:t("places_locate_none")) or "Every place has already been checked.",
                timeout = 3,
            })
        end
        return 0, 0
    end
    -- Silent enrichment runs after reading starts. A blocking AI call here
    -- froze page turns, so background lookup stays on the manual action.
    if opts.silent then
        return 0, #pending
    end
    if not self.ai_helper or not self.ai_helper.executeUnifiedRequest then
        if not opts.silent then
            UIManager:show(InfoMessage:new{
                text = (self.loc and self.loc:t("places_locate_no_ai")) or "AI is not available to locate places.",
                timeout = 4,
            })
        end
        return 0, 0
    end
    if self.ai_helper.hasApiKey and not self.ai_helper:hasApiKey() then
        if not opts.silent then
            UIManager:show(InfoMessage:new{
                text = (self.loc and self.loc:t("places_locate_no_ai")) or "AI is not available to locate places.",
                timeout = 4,
            })
        end
        return 0, 0
    end

    local props = self.ui and self.ui.document and self.ui.document.getProps and self.ui.document:getProps() or {}
    local context = {
        lang = lang,
        series_name = (self.book_data and self.book_data.series_name) or "",
        book_title = props.title or (self.book_data and self.book_data.title) or "",
    }
    local found, checked = 0, 0
    local batch_size = 20
    local progress
    if not opts.silent then
        progress = InfoMessage:new{
            text = ((self.loc and self.loc:t("places_locate_progress")) or "Looking up places… %d / %d"):format(0, #pending),
        }
        UIManager:show(progress)
        UIManager:forceRePaint()
    end

    for start = 1, #pending, batch_size do
        local batch = {}
        for i = start, math.min(start + batch_size - 1, #pending) do
            batch[#batch + 1] = pending[i]
        end
        local prompt = M.buildLocatePrompt(batch, context)
        local result, err
        if opts.ask then
            local code
            result, code, err = opts.ask(prompt)
            if self.destroyed then return found, checked end
            err = err or code
        else
            result, err = self.ai_helper:executeUnifiedRequest(prompt)
        end
        if not result then
            if progress then UIManager:close(progress) end
            if not opts.silent then
                UIManager:show(InfoMessage:new{
                    text = ((self.loc and self.loc:t("places_locate_failed")) or "Place lookup failed: %s"):format(tostring(err or "")),
                    timeout = 5,
                })
            end
            break
        end
        local parsed = M.parseAiPlaces(result, lang)
        for _, location in ipairs(batch) do
            local hit = parsed[M.fold(location.name)]
            if hit and hit.lat and hit.lon then
                M.applyResult(location, hit)
                found = found + 1
            else
                M.applyResult(location, nil)
            end
            checked = checked + 1
        end
        if progress then
            progress.text = ((self.loc and self.loc:t("places_locate_progress")) or "Looking up places… %d / %d"):format(checked, #pending)
            UIManager:show(progress)
            UIManager:forceRePaint()
        end
    end
    if progress then UIManager:close(progress) end

    if self.book_data then self.book_data.locations = self.locations end
    if self.saveCurrentBookCache then self:saveCurrentBookCache(self.book_data) end

    -- Keep the same coordinates on the other volumes of the series.
    local books = self.seriesBookCaches and self:seriesBookCaches() or {}
    local manager = cache_manager(self)
    local current = self.ui and self.ui.document and self.ui.document.file
    local resolved = {}
    for _, location in ipairs(locations) do
        if M.alreadyResolved(location) or location.geo_status == "unresolved" then
            resolved[M.fold(location.name)] = location
        end
    end
    for _, book in ipairs(books) do
        if book.path and book.path ~= current then
            local cache = manager:loadCache(book.path)
            local changed = false
            for _, location in ipairs((cache and cache.locations) or {}) do
                local source = resolved[M.fold(location.name)]
                if source and (M.needsLookup(location, false) or (M.alreadyResolved(source) and not M.alreadyResolved(location))) then
                    M.applyResult(location, M.alreadyResolved(source) and source or nil)
                    changed = true
                end
            end
            if changed then manager:saveCache(book.path, cache) end
        end
    end

    if self.syncCompanionNow then pcall(function() self:syncCompanionNow({ force = true }) end) end

    if not opts.silent then
        UIManager:show(InfoMessage:new{
            text = ((self.loc and self.loc:t("places_locate_done")) or "Places located: %d of %d."):format(found, checked),
            timeout = 4,
        })
    end
    return found, checked
end

local function trim_text(value)
    return tostring(value or ""):match("^%s*(.-)%s*$") or ""
end

local function urldecode(text)
    text = tostring(text or ""):gsub("+", " ")
    return (text:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

local function parse_wikipedia_url(url)
    url = trim_text(url)
    if url == "" then return nil end
    local lang, page = url:match("^https?://([%w%-]+)%.m%.wikipedia%.org/wiki/([^%?#]+)")
    if not lang then
        lang, page = url:match("^https?://([%w%-]+)%.wikipedia%.org/wiki/([^%?#]+)")
    end
    if not lang or not page or page == "" then return nil end
    page = urldecode(page):gsub("_", " ")
    page = trim_text(page)
    if page == "" then return nil end
    return lang, page
end

-- Title, language and URL of the Wikipedia page stored on a place, if any.
function M.wikipediaTarget(location, fallback_lang)
    if type(location) ~= "table" then return nil end
    local title = trim_text(location.wikipedia_title)
    local lang = trim_text(location.wikipedia_lang)
    local url = trim_text(location.wikipedia_url)
    local url_lang, url_title = parse_wikipedia_url(url)
    if title == "" then title = url_title or "" end
    if lang == "" then lang = url_lang or "" end
    if title == "" then return nil end
    if lang == "" then lang = M.wikiLang(fallback_lang) end
    lang = M.wikiLang(lang)
    if url == "" then url = M.wikipediaUrl(title, lang) end
    return { title = title, lang = lang, url = url }
end

local function wikipedia_module(plugin)
    local wiki = plugin and plugin.ui and plugin.ui.wikipedia
    if wiki and type(wiki.onLookupWikipedia) == "function" then
        return wiki
    end
    return nil
end

local function browser_device()
    local ok, Device = pcall(require, "device")
    if ok and Device and Device.canOpenLink and Device:canOpenLink() and Device.openLink then
        return Device
    end
    return nil
end

-- "wiki" when KOReader's Wikipedia reader is available, "browser" when the
-- device can open a link, otherwise "companion".
function M.wikipediaOpener(plugin)
    if wikipedia_module(plugin) then return "wiki" end
    if browser_device() then return "browser" end
    return "companion"
end

-- "button" when the associated page can be opened, "message" when the reader
-- needs the companion, or nil when the place has no Wikipedia page.
function M.placeWikipediaAction(plugin, location)
    local lang = plugin_lang(plugin)
    if not M.wikipediaTarget(location, lang) then return nil end
    if M.wikipediaOpener(plugin) == "companion" then return "message" end
    return "button"
end

-- KOReader stacks non-modal windows under modal ones. The Wikipedia reader is
-- not modal, so a full-screen X-Ray list would hide it unless the list is closed.
local function close_covering_menus(plugin)
    local UIManager = require("ui/uimanager")
    local menus = {
        "loc_menu", "char_menu", "terms_menu", "timeline_menu", "hf_menu",
        "active_related_menu", "active_evolution_menu", "active_details_dialog",
    }
    for _, key in ipairs(menus) do
        local widget = plugin[key]
        if widget then
            UIManager:close(widget)
            plugin[key] = nil
        end
    end
end

function M:openPlaceWikipedia(location)
    local target = M.wikipediaTarget(location, plugin_lang(self))
    if not target then return false end
    local opener = M.wikipediaOpener(self)
    if opener == "wiki" then
        close_covering_menus(self)
        local wiki = wikipedia_module(self)
        local ok_event, Event = pcall(require, "ui/event")
        if ok_event and Event and self.ui and self.ui.handleEvent then
            self.ui:handleEvent(Event:new("LookupWikipedia", target.title, true, nil, true, target.lang))
            return true
        end
        wiki:onLookupWikipedia(target.title, true, nil, true, target.lang)
        return true
    end
    if opener == "browser" then
        local Device = browser_device()
        if Device then
            Device:openLink(target.url)
            return true
        end
    end
    local UIManager = require("ui/uimanager")
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{
        text = (self.loc and self.loc:t("places_start_companion"))
            or "Start the companion to see more details.",
        timeout = 4,
    })
    return false
end

return M
