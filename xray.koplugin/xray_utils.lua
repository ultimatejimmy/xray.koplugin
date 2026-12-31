-- X-Ray Utility Functions
local Device = require("device")
local util = require("util")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Memory = require(plugin_path .. "xray_memory")
local M = {}

function M:isLowPowerDevice()
    -- PW1 (Kindle 5), Touch (Kindle 4), and older are considered low power.
    -- Most of these report as Kindle 5 or lower in the model string.
    -- PW2/3 are significantly faster but still benefit from some optimizations.
    local get_model = Device.getModel
    local model = get_model and Device:getModel() or Device.model or ""
    if Device:isKindle() then
        -- PW1 (K5), Touch (K4), etc.
        if model:find("K5") or model:find("K4") or model:find("K3") then
            return true
        end
    end
    -- PocketBook and older Kobo devices can also be slow
    if Device:isPocketBook() or (Device:isKobo() and not Device:isKoboV2()) then
        return true
    end
    -- Android e-ink devices are also low-powered/low-memory
    if Device:isAndroid() then
        local model_lower = model:lower()
        if model_lower:find("supernote") or model_lower:find("nomad") or model_lower:find("boox") or model_lower:find("likebook") then
            return true
        end
    end
    return false
end

function M:isLowPowerForScan()
    if Device:isKindle() or Device:isKobo() or Device:isPocketBook() then
        return true
    end
    -- Android e-ink devices are also low-powered/low-memory
    if Device:isAndroid() then
        local get_model = Device.getModel
        local model = get_model and Device:getModel() or Device.model or ""
        local model_lower = model:lower()
        if model_lower:find("supernote") or model_lower:find("nomad") or model_lower:find("boox") or model_lower:find("likebook") then
            return true
        end
    end
    return false
end

function M:isTouchDevice()
    local ok, Dev = pcall(require, "device")
    if ok and Dev then
        if type(Dev.isTouchDevice) == "function" then
            local ok2, res = pcall(Dev.isTouchDevice, Dev)
            if ok2 and res ~= nil then return res == true end
        end
        if Dev.isTouchDevice ~= nil then
            return Dev.isTouchDevice == true
        end
        if type(Dev.hasTouchScreen) == "function" then
            local ok2, res = pcall(Dev.hasTouchScreen, Dev)
            if ok2 and res ~= nil then return res == true end
        end
    end
    return true
end

function M:getFriendlyError(error_code, error_msg, loc)
    local title_key = "error_unknown_title"
    local desc_key = "error_unknown_desc"
    local desc_arg = error_msg or "Unknown"

    if error_code == "error_busy" then
        title_key = "error_busy_title"
        desc_key = "error_busy_desc"
        desc_arg = nil
    elseif error_code == "error_quota" then
        title_key = "error_quota_title"
        desc_key = "error_quota_desc"
        desc_arg = nil
    elseif error_code == "error_timeout" then
        title_key = "error_timeout_title"
        desc_key = "error_timeout_desc"
        desc_arg = nil
    elseif error_code == "error_parse" then
        title_key = "error_parse_title"
        desc_key = "error_parse_desc"
        desc_arg = nil
    elseif error_code == "error_api" then
        local msg = tostring(error_msg or ""):lower()
        if msg:find("401") or msg:find("unauthorized") or msg:find("invalid api key") then
            title_key = "error_api_key_title"
            desc_key = "error_api_key_desc"
            desc_arg = nil
        elseif msg:find("403") or msg:find("forbidden") then
            title_key = "error_model_access_title"
            desc_key = "error_model_access_desc"
            desc_arg = nil
        elseif msg:find("404") or msg:find("not found") then
            title_key = "error_model_not_found_title"
            desc_key = "error_model_not_found_desc"
            desc_arg = nil
        elseif msg:find("429") or msg:find("quota") or msg:find("rate limit") then
            title_key = "error_quota_title"
            desc_key = "error_quota_desc"
            desc_arg = nil
        elseif msg:find("500") or msg:find("503") or msg:find("504") or msg:find("unavailable") or msg:find("overloaded") then
            title_key = "error_service_down_title"
            desc_key = "error_service_down_desc"
            desc_arg = nil
        end
    end

    return loc:t(title_key), loc:t(desc_key, desc_arg)
end

-- Fast UTF-8 lowercasing in pure Lua covering ASCII, Cyrillic (ru, uk, sr, bg, mk, be),
-- Latin-1 Supplement & Extended (de, fr, es, it, pt, pl, tr, hu, nl, etc.), and Greek.
-- Books print "O’Brien" and AI answers often say "O'Brien": one name, two apostrophes.
function M.foldApostrophes(text)
    if type(text) ~= "string" then return text end
    return (text:gsub("\226\128[\152\153]", "'"):gsub("\202\188", "'"))
end

-- Key for comparing names.
function M.nameKey(name)
    if type(name) ~= "string" then return "" end
    return (M.foldApostrophes(name):lower():gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- Kings and popes: "edric" and "iv" for "Edric IV of Northmarch", nil for a name without a number.
local function regnal(name)
    local words = {}
    for word in M.nameKey(name):gmatch("[^%s,%(%)]+") do table.insert(words, word) end
    for i = 2, #words do
        local number = words[i] == "ier" and "i" or words[i]
        if number:match("^[ivx]+$") then return words[i - 1], number end
    end
    return nil
end

-- True when two names cannot be one person: Edric III and Edric IV.
function M.isOtherNumber(a, b)
    local given_a, number_a = regnal(a)
    local given_b, number_b = regnal(b)
    return given_a ~= nil and given_a == given_b and number_a ~= nil and number_b ~= nil and number_a ~= number_b
end

-- pairs() in a fixed order, numbers by value ("4:9" before "4:10"). Plain pairs() may give
-- another order each time, and the first quote or label found is often the one that is kept.
function M.sortedPairs(t)
    local keys, rank = {}, {}
    for key in pairs(t or {}) do
        keys[#keys + 1] = key
        rank[key] = tostring(key):gsub("%d+", function(n) return ("0"):rep(8 - #n) .. n end)
    end
    table.sort(keys, function(a, b)
        if rank[a] ~= rank[b] then return rank[a] < rank[b] end
        return tostring(a) < tostring(b)
    end)
    local i = 0
    return function()
        while true do
            i = i + 1
            local key = keys[i]
            if key == nil then return nil end
            if t[key] ~= nil then return key, t[key] end -- skip what the loop removed
        end
    end
end

-- `text` written with each apostrophe; just `text` when it has none.
function M.apostropheVariants(text)
    local straight = M.foldApostrophes(text)
    if type(straight) ~= "string" or not straight:find("'", 1, true) then return { text } end
    return { straight, (straight:gsub("'", "\226\128\153")) }
end

-- One key per meaning: AI answers use "dead", "Deceased", "masculin", "Male"...
local STATUS_KEYS = {
    alive = "alive", living = "alive", vivant = "alive", vivante = "alive",
    dead = "dead", deceased = "dead", mort = "dead", morte = "dead",
    ["décédé"] = "dead", ["décédée"] = "dead", ["Décédé"] = "dead", ["Décédée"] = "dead",
}
local GENDER_KEYS = {
    f = "female", female = "female", woman = "female", femme = "female", feminin = "female", ["féminin"] = "female",
    m = "male", male = "male", man = "male", homme = "male", masculin = "male",
}

local function fixedKey(keys, value)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    return keys[value:lower()] or keys[value]
end

-- "alive", "dead", or nil for anything else
function M.statusKey(value) return fixedKey(STATUS_KEYS, value) end
-- "female", "male", or nil for anything else
function M.genderKey(value) return fixedKey(GENDER_KEYS, value) end

function M:utf8Lower(str)
    if not str then return "" end
    local res = str:lower()
    if not res:find("[\128-\255]") then return res end -- plain letters only: nothing below applies
    if not res:find("[\196-\255]") then -- accents of western languages only, "É": the two lines below that change them
        return (res:gsub("\195([\128-\150\152-\158])", function(b) return "\195" .. string.char(string.byte(b) + 32) end))
    end

    -- Cyrillic UTF-8:
    -- А-П: \xD0\x90-\xD0\x9F -> \xD0\xB0-\xD0\xBF
    -- Р-Я: \xD0\xA0-\xD0\xAF -> \xD1\x80-\xD1\x8F
    res = res:gsub("\208([\144-\159])", function(b)
        return "\208" .. string.char(string.byte(b) + 32)
    end)
    res = res:gsub("\208([\160-\175])", function(b)
        return "\209" .. string.char(string.byte(b) - 32)
    end)
    res = res:gsub("\208\129", "\209\145") -- Ё -> ё
    res = res:gsub("\208\130", "\209\146") -- Ђ -> ђ (sr)
    res = res:gsub("\208\131", "\209\147") -- Ѓ -> ѓ (mk)
    res = res:gsub("\208\132", "\209\148") -- Є -> є (uk)
    res = res:gsub("\208\133", "\209\149") -- Ѕ -> ѕ (mk)
    res = res:gsub("\208\134", "\209\150") -- І -> і (uk/be)
    res = res:gsub("\208\135", "\209\151") -- Ї -> ї (uk)
    res = res:gsub("\208\136", "\209\152") -- Ј -> ј (sr/mk)
    res = res:gsub("\208\137", "\209\153") -- Љ -> љ (sr/mk)
    res = res:gsub("\208\138", "\209\154") -- Њ -> њ (sr/mk)
    res = res:gsub("\208\139", "\209\155") -- Ћ -> ћ (sr)
    res = res:gsub("\208\140", "\209\156") -- Ќ -> ќ (mk)
    res = res:gsub("\208\142", "\209\158") -- Ў -> ў (be)
    res = res:gsub("\208\143", "\209\159") -- Џ -> џ (sr/mk)
    res = res:gsub("\210\144", "\210\145") -- Ґ -> ґ (uk)

    -- Latin-1 Supplement accented characters (À-Ö, Ø-Þ -> à-ö, ø-þ)
    -- \xC3\x80-\x96 -> \xC3\xA0-\xB6
    -- \xC3\x98-\x9E -> \xC3\xB8-\xBE
    res = res:gsub("\195([\128-\150])", function(b)
        return "\195" .. string.char(string.byte(b) + 32)
    end)
    res = res:gsub("\195([\152-\158])", function(b)
        return "\195" .. string.char(string.byte(b) + 32)
    end)
    
    -- Latin Extended:
    res = res:gsub("\196\176", "i")          -- İ -> i (Turkish dotted capital I)
    res = res:gsub("\197\129", "\197\130")   -- Ł -> ł (Polish)
    res = res:gsub("\196\132", "\196\133")   -- Ą -> ą (Polish)
    res = res:gsub("\196\134", "\196\135")   -- Ć -> ć (Polish)
    res = res:gsub("\196\152", "\196\153")   -- Ę -> ę (Polish)
    res = res:gsub("\197\131", "\197\132")   -- Ń -> ń (Polish)
    res = res:gsub("\197\154", "\197\155")   -- Ś -> ś (Polish)
    res = res:gsub("\197\185", "\197\186")   -- Ź -> ź (Polish)
    res = res:gsub("\197\187", "\197\188")   -- Ż -> ż (Polish)
    res = res:gsub("\197\144", "\197\145")   -- Ő -> ő (Hungarian)
    res = res:gsub("\197\176", "\197\177")   -- Ű -> ű (Hungarian)
    res = res:gsub("\196\140", "\196\141")   -- Č -> č (Serbian/Czech)
    res = res:gsub("\197\160", "\197\161")   -- Š -> š (Serbian/Czech)
    res = res:gsub("\197\189", "\197\190")   -- Ž -> ž (Serbian/Czech)
    res = res:gsub("\196\144", "\196\145")   -- Đ -> đ (Serbian)
    res = res:gsub("\196\142", "\196\143")   -- Ď -> ď (Czech/Slovak)
    res = res:gsub("\197\164", "\197\165")   -- Ť -> ť (Czech/Slovak)
    res = res:gsub("\197\135", "\197\136")   -- Ň -> ň (Czech/Slovak)
    res = res:gsub("\196\189", "\196\190")   -- Ľ -> ľ (Slovak)
    res = res:gsub("\196\185", "\196\186")   -- Ĺ -> ĺ (Slovak)
    res = res:gsub("\197\148", "\197\149")   -- Ŕ -> ŕ (Slovak)
    res = res:gsub("\197\152", "\197\153")   -- Ř -> ř (Czech)
    res = res:gsub("\197\174", "\197\175")   -- Ů -> ů (Czech)
    res = res:gsub("\196\154", "\196\155")   -- Ě -> ě (Czech)
    res = res:gsub("\196\130", "\196\131")   -- Ă -> ă (Romanian)
    res = res:gsub("\197\158", "\197\159")   -- Ş -> ş (Romanian/Turkish)
    res = res:gsub("\197\162", "\197\163")   -- Ţ -> ţ (Romanian)
    res = res:gsub("\200\152", "\200\153")   -- Ș -> ș (Romanian)
    res = res:gsub("\200\154", "\200\155")   -- Ț -> ț (Romanian)
    
    -- Greek:
    -- Α-Ο: \xCE\x91-\xCE\x9F -> \xCE\xB1-\xCE\xBF
    -- Π-Ω: \xCE\xA0-\xCE\xA9 -> \xCF\x80-\xCF\x89
    res = res:gsub("\206([\145-\159])", function(b)
        return "\206" .. string.char(string.byte(b) + 32)
    end)
    res = res:gsub("\206([\160-\169])", function(b)
        return "\207" .. string.char(string.byte(b) - 32)
    end)
    res = res:gsub("\206\134", "\206\172") -- Ά -> ά
    res = res:gsub("\206\136", "\206\173") -- Έ -> έ
    res = res:gsub("\206\137", "\206\174") -- Ή -> ή
    res = res:gsub("\206\138", "\206\175") -- Ί -> ί
    res = res:gsub("\206\140", "\207\140") -- Ό -> ό
    res = res:gsub("\206\142", "\207\141") -- Ύ -> ύ
    res = res:gsub("\206\143", "\207\142") -- Ώ -> ώ
    
    return res
end

-- Safely trims leading and trailing punctuation, quotes (ASCII and Unicode),
-- brackets, dashes, and whitespace without stripping multibyte word characters.
function M:trimPunctuation(text)
    if type(text) ~= "string" or text == "" then return "" end
    local s = text
    
    -- Normalize Unicode whitespace, non-breaking spaces, and BOM
    s = s:gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\226\128\139", ""):gsub("\239\187\191", "")
    
    local changed = true
    while changed do
        local prev = s
        -- Strip ASCII whitespace and ASCII punctuation from start and end
        s = s:gsub("^[%s%p]+", ""):gsub("[%s%p]+$", "")
        
        -- Strip common Unicode punctuation / quotes / dashes from start
        s = s:gsub("^\194\171", "") -- «
        s = s:gsub("^\194\187", "") -- »
        s = s:gsub("^\194\191", "") -- ¿
        s = s:gsub("^\194\161", "") -- ¡
        s = s:gsub("^\194\183", "") -- ·
        s = s:gsub("^\226\128[\144-\191]", "") -- General Punctuation U+2000-U+206F (quotes “ ” ‘ ’ „ ‚ dashes — – … etc.)
        s = s:gsub("^\226\136\146", "") -- − (minus)
        s = s:gsub("^\227\128[\128-\191]", "") -- CJK symbols and punctuation (、 。 「 」 『 』 【 】 《 》 etc.)
        s = s:gsub("^\239\188[\128-\191]", "") -- Fullwidth ASCII variants (！（），： etc.)
        
        -- Strip common Unicode punctuation / quotes / dashes from end
        s = s:gsub("\194\171$", "") -- «
        s = s:gsub("\194\187$", "") -- »
        s = s:gsub("\194\191$", "") -- ¿
        s = s:gsub("\194\161$", "") -- ¡
        s = s:gsub("\194\183$", "") -- ·
        s = s:gsub("\226\128[\144-\191]$", "") -- General Punctuation
        s = s:gsub("\226\136\146$", "") -- − (minus)
        s = s:gsub("\227\128[\128-\191]$", "") -- CJK symbols and punctuation
        s = s:gsub("\239\188[\128-\191]$", "") -- Fullwidth ASCII variants
        
        changed = (s ~= prev)
    end
    return s
end

-- Returns true if the text contains CJK characters (U+3000–U+9FFF, etc.)
function M:textHasCJK(text)
    if type(text) ~= "string" then return false end
    return text:find("[\227-\234][\128-\191][\128-\191]") ~= nil
end

-- Returns true if the text contains Arabic script characters (U+0600–U+06FF, U+0750–U+077F, U+08A0–U+08FF, U+FB50–U+FDFF, U+FE70–U+FEFF)
function M:textHasArabic(text)
    if type(text) ~= "string" or text == "" then return false end
    return text:find("[\216-\219][\128-\191]") ~= nil
        or text:find("\221[\144-\191]") ~= nil
        or text:find("\224[\162-\163][\128-\191]") ~= nil
        or text:find("\239[\173-\187][\128-\191]") ~= nil
end

-- Returns true if the font family name looks like an Arabic font
function M:isArabicFontFamily(family)
    if not family or type(family) ~= "string" then return false end
    local fl = family:lower()
    return fl:find("arabic") ~= nil or fl:find("amiri") ~= nil or fl:find("scheherazade") ~= nil
        or fl:find("naskh") ~= nil or fl:find("kufi") ~= nil or fl:find("ruq") ~= nil
        or fl:find("lateef") ~= nil or fl:find("harmattan") ~= nil or fl:find("almarai") ~= nil
        or fl:find("tajawal") ~= nil or fl:find("aref") ~= nil or fl:find("cairo") ~= nil
        or fl:find("dubai") ~= nil or fl:find("noto.*ar") ~= nil
end

-- Returns true if an entity contains Arabic text in any of its fields
function M:entityHasArabic(entity)
    if not entity or type(entity) ~= "table" then return false end
    return self:textHasArabic(entity.name)
        or self:textHasArabic(entity.description)
        or self:textHasArabic(entity.biography)
        or self:textHasArabic(entity.definition)
        or self:textHasArabic(entity.desc)
        or self:textHasArabic(entity.event)
        or (type(entity.aliases) == "table" and self:textHasArabic(table.concat(entity.aliases, " ")))
        or (type(entity.aliases) == "string" and self:textHasArabic(entity.aliases))
end

-- Returns true if an entity contains CJK text in any of its fields
function M:entityHasCJK(entity)
    if not entity or type(entity) ~= "table" then return false end
    return self:textHasCJK(entity.name)
        or self:textHasCJK(entity.description)
        or self:textHasCJK(entity.biography)
        or self:textHasCJK(entity.definition)
        or self:textHasCJK(entity.desc)
        or self:textHasCJK(entity.event)
        or (type(entity.aliases) == "table" and self:textHasCJK(table.concat(entity.aliases, " ")))
        or (type(entity.aliases) == "string" and self:textHasCJK(entity.aliases))
end

-- Truncates a string to limit_en characters (scaled down to limit_en/3 if CJK)
-- only if the total length exceeds threshold_en (scaled down to threshold_en/3 if CJK).
-- Returns: truncated_text, is_truncated
function M:getTruncatedText(text, limit_en, threshold_en)
    if type(text) ~= "string" or text == "" then
        return "", false
    end
    local is_cjk = self:textHasCJK(text)
    
    local limit = is_cjk and math.floor(limit_en / 2) or limit_en
    local threshold = is_cjk and math.floor((threshold_en or limit_en) / 2) or (threshold_en or limit_en)
    
    local chars = util.splitToChars(text)
    if #chars > threshold then
        return table.concat(chars, "", 1, limit), true
    else
        return text, false
    end
end

-- Recursively flattens KOReader's nested TOC tree structure into a flat array
function M:flattenTOC(nodes, flat_list, current_depth)
    flat_list = flat_list or {}
    current_depth = current_depth or 1
    if not nodes then return flat_list end
    
    for _, node in ipairs(nodes) do
        if type(node) == "table" then
            if node.depth == nil then
                node.depth = current_depth
            end
            table.insert(flat_list, node)
            local next_depth = (node.depth or current_depth) + 1
            if #node > 0 then
                M:flattenTOC(node, flat_list, next_depth)
            elseif node.sub_item_table then
                M:flattenTOC(node.sub_item_table, flat_list, next_depth)
            elseif node.children then
                M:flattenTOC(node.children, flat_list, next_depth)
            end
        else
            table.insert(flat_list, node)
        end
    end
    return flat_list
end

-- Detect AI provider from key format (supports modern AQ.*, AIza*, sk-ant-*, sk-or-*, sk-proj-*, sk-*)
function M:detectProviderFromKey(raw_key)
    if type(raw_key) ~= "string" then return nil, nil end
    local key = raw_key:match("^%s*(.-)%s*$")
    if not key or #key < 8 then return nil, nil end
    -- Strip optional surrounding quotes
    key = key:match('^["\']?(.-)["\']?$')
    if key:match("^AQ%.") or key:match("^AIza") or key:match("^gm%-") then
        return "gemini", key
    elseif key:match("^sk%-ant") then
        return "claude", key
    elseif key:match("^sk%-or") then
        return "custom1", key
    elseif key:match("^sk%-proj") or key:match("^sk%-[%w%-_]+") then
        return "chatgpt", key
    end
    return nil, key
end

-- Get current clipboard text and detect if it looks like an API key
function M:getClipboardKey()
    if not Device.hasClipboard or not Device:hasClipboard() then return nil, nil end
    local ok, text = pcall(function() return Device:getClipboardText() end)
    if not ok or type(text) ~= "string" or #text == 0 then return nil, nil end
    local provider, key = self:detectProviderFromKey(text)
    return provider, key or text:match("^%s*(.-)%s*$")
end

-- Get local network IP address of the e-reader
function M:getLocalIP()
    local sock_ip = nil

    -- 1. Try UDP socket trick (native Linux, Android, Kindle, Kobo, PocketBook)
    local ok_sock, socket = pcall(require, "socket")
    if ok_sock and socket and socket.udp then
        local s = socket.udp()
        if s then
            s:settimeout(0.5)
            pcall(function() s:setpeername("8.8.8.8", 80) end)
            local ip = s:getsockname()
            s:close()
            if ip and ip ~= "0.0.0.0" and ip ~= "127.0.0.1" then
                if not ip:match("^172%.") then
                    return ip
                end
                sock_ip = ip
            end
        end
    end

    -- 2. Try KOReader NetworkMgr
    local ok_net, NetworkMgr = pcall(require, "ui/network/manager")
    if ok_net and NetworkMgr and NetworkMgr.getIP then
        local ok, ip = pcall(function() return NetworkMgr:getIP() end)
        if ok and ip and ip ~= "" and ip ~= "127.0.0.1" then
            if not ip:match("^172%.") then
                return ip
            end
            if not sock_ip then sock_ip = ip end
        end
    end

    -- 3. If running inside WSL / VM (detected virtual 172.x IP), check host Windows Wi-Fi IP
    if sock_ip and sock_ip:match("^172%.") then
        local f = io.popen("/mnt/c/Windows/System32/ipconfig.exe 2>/dev/null")
        if f then
            local content = f:read("*a")
            f:close()
            if content then
                for ip in content:gmatch("IPv4 Address[%. ]*:%s*([%d%.]+)") do
                    if ip and not ip:match("^127%.") and not ip:match("^172%.") and not ip:match("^169%.254") then
                        return ip
                    end
                end
            end
        end
    end

    return sock_ip or "127.0.0.1"
end

-- Declension support for languages that inflect names by suffix (Slovak, Czech):
-- "Peter" appears in text as "Petra"/"Petrovi", "Bratislava" as "Bratislave".
local INFLECTED_LANGS = { sk = true, cs = true }

local INFLECTION_VOWELS = {
    ["a"] = true, ["e"] = true, ["i"] = true, ["o"] = true, ["u"] = true, ["y"] = true,
    ["á"] = true, ["é"] = true, ["í"] = true, ["ó"] = true, ["ú"] = true, ["ý"] = true,
    ["ä"] = true, ["ô"] = true, ["ě"] = true, ["ů"] = true,
}

-- Maximum number of bytes a declension suffix may add to a stem ("ovcov", "ovou", "ách").
M.INFLECTION_MAX_SUFFIX = 5
-- 3-letter stems ("jan" of "jana") only take short endings ("jany", "janou"), so that
-- e.g. "január" is not matched as a form of "Jana".
local SHORT_STEM_MAX_SUFFIX = 3

-- ISO 639-2 (3-letter) codes used in EPUB metadata, mapped to X-Ray language codes.
local ISO639_2 = {
    eng = "en", deu = "de", ger = "de", fra = "fr", fre = "fr", rus = "ru",
    zho = "zh_CN", chi = "zh_CN", jpn = "ja", tur = "tr", por = "pt_br", spa = "es",
    ukr = "uk", hun = "hu", nld = "nl", dut = "nl", pol = "pl", ind = "id",
    msa = "ms", may = "ms", zsm = "ms",
    ara = "ar", ita = "it", srp = "sr", slk = "sk", slo = "sk", ces = "cs", cze = "cs",
}

-- Maps a 3-letter language tag ("slk", "ces-CZ") to the X-Ray language code, or nil.
function M:languageFromIso639_2(lang)
    if type(lang) ~= "string" then return nil end
    local code = lang:lower():match("^(%a%a%a)$") or lang:lower():match("^(%a%a%a)[-_]")
    return code and ISO639_2[code] or nil
end

local function normalizeLangCode(lang)
    if type(lang) ~= "string" or lang == "" then return nil end
    local l = lang:lower()
    local iso = M:languageFromIso639_2(l)
    if iso then return iso end
    if l:find("^slovak") then return "sk" end
    if l:find("^czech") then return "cs" end
    return l:sub(1, 2)
end

local function splitUtf8(str)
    local chars = {}
    for ch in str:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        table.insert(chars, ch)
    end
    return chars
end

-- True when either the X-Ray language or the book language declines names by suffix.
function M:usesInflection(plugin)
    if type(plugin) ~= "table" then return false end
    local ai = plugin.ai_helper
    if type(ai) == "table" and INFLECTED_LANGS[normalizeLangCode(ai.current_language)] then
        return true
    end
    local doc = plugin.ui and plugin.ui.document
    if type(doc) == "table" and doc.getProps then
        local ok, props = pcall(doc.getProps, doc)
        if ok and type(props) == "table" and INFLECTED_LANGS[normalizeLangCode(props.language)] then
            return true
        end
    end
    return false
end

-- Returns the stems under which a single lowercase word can appear once declined,
-- as { s = stem, vowel = bool, max = bytes|nil } where `vowel` means the suffix must start
-- with a vowel and `max` overrides the maximum suffix length:
--   the word itself ("harry" -> "harryho", "tomáš" -> "tomášovi"),
--   the word without its final vowel ("bratislava" -> "bratislave", "jana" -> "janou"),
--   the elided form for a trailing -e-/-o- + consonant ("peter" -> "petra", "pavol" -> "pavlom").
-- Words shorter than 4 characters return no stems.
function M:inflectionStems(word)
    if type(word) ~= "string" then return {} end
    local chars = splitUtf8(word)
    local n = #chars
    if n < 4 then return {} end

    local stems = { { s = word, vowel = false } }
    local last = chars[n]
    if INFLECTION_VOWELS[last] then
        if n - 1 >= 4 then
            table.insert(stems, { s = table.concat(chars, "", 1, n - 1), vowel = true })
        elseif n - 1 == 3 then
            table.insert(stems, { s = table.concat(chars, "", 1, n - 1), vowel = true, max = SHORT_STEM_MAX_SUFFIX })
        end
    elseif n >= 5 and (chars[n - 1] == "e" or chars[n - 1] == "o") and not INFLECTION_VOWELS[chars[n - 2]] then
        table.insert(stems, { s = table.concat(chars, "", 1, n - 2) .. last, vowel = true })
    end
    return stems
end

-- True when `suffix` (the text following `stem` inside a word) is a plausible declension ending.
function M:isInflectionSuffix(stem, suffix)
    if #suffix > (stem.max or M.INFLECTION_MAX_SUFFIX) then return false end
    if suffix:find("[^%a\128-\255]") then return false end
    if suffix == "" or not stem.vowel then return true end
    local first = suffix:match("^[%z\1-\127\194-\244][\128-\191]*")
    return INFLECTION_VOWELS[first] == true
end

-- True when lowercase `word` is a declined form of lowercase `base` (e.g. "petrovi" of "peter").
function M:isInflectedForm(base, word)
    if type(base) ~= "string" or type(word) ~= "string" then return false end
    if base == word then return true end
    for _, stem in ipairs(self:inflectionStems(base)) do
        if word:sub(1, #stem.s) == stem.s and self:isInflectionSuffix(stem, word:sub(#stem.s + 1)) then
            return true
        end
    end
    return false
end

function M:getMemoryInfo(meminfo_path)
    local path = meminfo_path or "/proc/meminfo"
    local f = io.open(path, "r")
    if not f then return nil end
    local info = {}
    for line in f:lines() do
        local key, val = line:match("^(%w+):%s+(%d+)%s+kB")
        if key and val then
            info[key] = tonumber(val)
        end
    end
    f:close()
    local total_kb = info["MemTotal"] or 0
    local free_kb = info["MemFree"] or 0
    local buffers_kb = info["Buffers"] or 0
    local cached_kb = info["Cached"] or 0
    local shmem_kb = info["Shmem"] or 0
    local sreclaimable_kb = info["SReclaimable"] or 0

    local available_kb
    if info["MemAvailable"] then
        available_kb = info["MemAvailable"]
    else
        -- Fallback for legacy Linux kernels (< 3.14, e.g. Kindle 2.6 / 3.0.35):
        -- Shmem is accounted under Cached in /proc/meminfo, but cannot be evicted
        -- without swap (Kindle has no swap). Subtract Shmem to find true reclaimable
        -- file cache, and discount by 50% to prevent pushing the system into thrashing/OOM.
        local reclaimable_cache = math.max(0, cached_kb - shmem_kb) + sreclaimable_kb
        available_kb = free_kb + math.floor(0.5 * (buffers_kb + reclaimable_cache))
    end

    return {
        total_kb = total_kb,
        free_kb = free_kb,
        available_kb = available_kb,
        buffers_kb = buffers_kb,
        cached_kb = cached_kb,
        shmem_kb = shmem_kb,
        sreclaimable_kb = sreclaimable_kb,
    }
end

-- Reads up to `size` bytes already waiting on a pipe fd, without blocking.
-- KOReader's ffi/util has no bounded read (only readAllFromFD, which waits for EOF), so
-- call read(2) directly. Replaceable in specs, which use fake fds.
function M._readFD(fd, size)
    local ok, data = pcall(function()
        local ffi = require("ffi")
        local buf = ffi.new("char[?]", size)
        local n = tonumber(ffi.C.read(fd, ffi.cast("void*", buf), size))
        return (n and n > 0) and ffi.string(buf, n) or ""
    end)
    return ok and data or ""
end

-- Appends whatever a scan child has written so far to `buf` and returns the new buffer
-- plus the latest "p:<pct>\n" progress value in it (nil if none yet).
function M:readChildProgress(ffiutil, fd, buf)
    buf = buf or ""
    if fd and ffiutil and ffiutil.getNonBlockingReadSize then
        local size = ffiutil.getNonBlockingReadSize(fd)
        if size and size > 0 then
            buf = buf .. M._readFD(fd, size)
        end
    end
    local pct
    for p_str in buf:gmatch("p:(%d+)\n") do pct = tonumber(p_str) end
    return buf, pct
end

function M:isLowMemory(threshold_kb, meminfo_path)
    if not threshold_kb then
        local is_k = Device and Device.isKindle and Device:isKindle()
        threshold_kb = is_k and (65 * 1024) or (30 * 1024)
    end
    local mem = self:getMemoryInfo(meminfo_path)
    if not mem or mem.available_kb <= 0 then
        return false, nil, nil
    end
    return mem.available_kb < threshold_kb, mem.available_kb, mem.total_kb
end

function M:isSilentNetworkAvailable()
    local ok_net, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok_net or not NetworkMgr then
        return false
    end
    if NetworkMgr.isConnected then
        local ok_conn, connected = pcall(NetworkMgr.isConnected, NetworkMgr)
        if not ok_conn or not connected then
            return false
        end
    end
    if NetworkMgr.hasDefaultRoute then
        local ok_route, has_route = pcall(NetworkMgr.hasDefaultRoute, NetworkMgr)
        if ok_route and has_route ~= nil then
            return has_route == true
        end
    end
    if Device and Device.hasWifiToggle and not Device:hasWifiToggle() then
        return true
    end
    if NetworkMgr.isOnline then
        local ok_online, online = pcall(NetworkMgr.isOnline, NetworkMgr)
        if ok_online then
            return online == true
        end
    end
    return false
end

function M:atomicRename(temp_file, target_file)
    local ren_ok, ren_err = os.rename(temp_file, target_file)
    if not ren_ok then
        -- Fallback for platforms where os.rename cannot overwrite an existing destination (e.g. Windows CRT)
        pcall(os.remove, target_file)
        ren_ok, ren_err = os.rename(temp_file, target_file)
    end
    return ren_ok, ren_err
end

function M:atomicWriteFile(filepath, content)
    if not filepath or not content then
        return false, "invalid arguments"
    end
    local temp_file = filepath .. ".tmp." .. tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999))
    local f, open_err = io.open(temp_file, "w")
    if not f then
        return false, "failed to open temp file: " .. tostring(open_err)
    end
    local write_ok, write_err = f:write(content)
    if type(f.flush) == "function" then
        pcall(f.flush, f)
    end
    if type(f.close) == "function" then
        pcall(f.close, f)
    end
    if write_ok == false then
        pcall(os.remove, temp_file)
        return false, "failed to write to temp file: " .. tostring(write_err)
    end
    local ren_ok, ren_err = self:atomicRename(temp_file, filepath)
    if not ren_ok then
        pcall(os.remove, temp_file)
        return false, "failed to rename temp file to target: " .. tostring(ren_err)
    end
    return true
end

-- Resolve the current document page number safely across reader interfaces
function M:getCurrentPage(plugin)
    if not plugin or not plugin.ui then return 1 end
    if plugin.ui.getCurrentPage then
        local ok, p = pcall(function() return plugin.ui:getCurrentPage() end)
        if ok and type(p) == "number" then return p end
    end
    if plugin.ui.paging and plugin.ui.paging.getCurrentPage then
        local ok, p = pcall(function() return plugin.ui.paging:getCurrentPage() end)
        if ok and type(p) == "number" then return p end
    end
    if plugin.ui.document and plugin.ui.document.getCurrentPage then
        local ok, p = pcall(function() return plugin.ui.document:getCurrentPage() end)
        if ok and type(p) == "number" then return p end
    end
    if plugin.ui.pageno and type(plugin.ui.pageno) == "number" then
        return plugin.ui.pageno
    end
    return 1
end

-- Normalize and format metadata (title, author) strings or string tables safely
function M:sanitizeMetadata(val)
    if type(val) == "string" then return val
    elseif type(val) == "table" then return table.concat(val, ", ")
    else return "Unknown" end
end

-- Fast binary header parser for PNG, JPEG, GIF dimensions without loading native decode buffers
function M:getImageDimensions(file_path)
    if not file_path then return nil, nil end
    local f = io.open(file_path, "rb")
    if not f then return nil, nil end
    local header = f:read(32)
    if not header or #header < 8 then
        f:close()
        return nil, nil
    end

    -- PNG: bytes 17-24 (width, height in big-endian)
    if header:sub(1, 8) == "\137PNG\r\n\26\n" then
        local w1, w2, w3, w4, h1, h2, h3, h4 = header:byte(17, 24)
        f:close()
        if w1 and h4 then
            local w = (w1 * 16777216) + (w2 * 65536) + (w3 * 256) + w4
            local h = (h1 * 16777216) + (h2 * 65536) + (h3 * 256) + h4
            return w, h
        end
        return nil, nil
    end

    -- GIF: bytes 7-10 (width, height in little-endian)
    if header:sub(1, 3) == "GIF" then
        local w1, w2, h1, h2 = header:byte(7, 10)
        f:close()
        if w1 and h2 then
            local w = w1 + (w2 * 256)
            local h = h1 + (h2 * 256)
            return w, h
        end
        return nil, nil
    end

    -- JPEG: scan for SOF0/SOF2 marker
    if header:sub(1, 2) == "\255\216" then
        f:seek("set", 2)
        local buf = f:read(65536)
        f:close()
        if not buf then return nil, nil end

        local pos = 1
        local len = #buf
        while pos < len do
            local byte = buf:byte(pos)
            if byte == 0xFF then
                local marker = buf:byte(pos + 1)
                if marker and marker ~= 0xFF and marker ~= 0x00 then
                    -- SOF0 (0xC0), SOF1 (0xC1), SOF2 (0xC2)
                    if marker == 0xC0 or marker == 0xC1 or marker == 0xC2 then
                        if pos + 8 <= len then
                            local h_hi, h_lo, w_hi, w_lo = buf:byte(pos + 5, pos + 8)
                            if h_hi and w_lo then
                                local h = (h_hi * 256) + h_lo
                                local w = (w_hi * 256) + w_lo
                                return w, h
                            end
                        end
                        break
                    end
                    -- Skip this segment
                    if pos + 3 <= len then
                        local len_hi, len_lo = buf:byte(pos + 2, pos + 3)
                        if len_hi and len_lo then
                            local seg_len = (len_hi * 256) + len_lo
                            pos = pos + 2 + seg_len
                        else
                            break
                        end
                    else
                        break
                    end
                else
                    pos = pos + 1
                end
            else
                pos = pos + 1
            end
        end
        return nil, nil
    end

    f:close()
    return nil, nil
end

function M:getDocumentDomFingerprint(doc)
    if not doc or type(doc.file) ~= "string" or doc.file == "" then
        return "nofp"
    end
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok_lfs or not lfs then
        ok_lfs, lfs = pcall(require, "lfs")
    end
    if not ok_lfs or not lfs or type(lfs.attributes) ~= "function" then
        return "nofp"
    end
    local ok_attr, attr = pcall(lfs.attributes, doc.file)
    local size = (ok_attr and type(attr) == "table" and attr.size) or 0
    local mtime = (ok_attr and type(attr) == "table" and attr.modification) or 0
    return string.format("%s:%s", tostring(size), tostring(mtime))
end

-- ── Name words ──────────────────────────────────────────────────────────────
-- Words that must never stand for a person on their own when a name or alias is
-- split into parts ("His Majesty" must not underline every "His").

local function wordSet(list)
    local set = {}
    for word in list:gmatch("%S+") do set[word] = true end
    return set
end

M.PERSON_HONORIFICS = wordSet([[
    mr mrs ms miss master dr sir lady lord dame captain capt general colonel col major
    father mother brother sister uncle aunt cousin king queen prince princess
    professor prof reverend rev saint st majesty highness excellency lordship ladyship
    madam madame mistress monsieur herr frau
]])

-- Titles that name nobody alone either. Kept apart: a "Countess of X" still competes for the
-- family name X (see _aliasClaimedByAnother), which a mere "Mrs X" does not.
M.PERSON_TITLES = wordSet([[
    duke duchess count countess viscount viscountess marquess marchioness baron baroness
    emperor empress regent pope cardinal archbishop bishop abbot abbess chancellor consul
    roi reine princesse duc duchesse comte comtesse vicomte vicomtesse marquis marquise
    baronne empereur impératrice régent régente dauphin dauphine connétable chancelier
    pape archevêque évêque abbé abbesse chevalier écuyer sire seigneur messire
    monseigneur mademoiselle maître maîtresse frère sœur père mère oncle tante cousine
    docteur capitaine colonel général
    rey reina príncipe princesa duque duquesa conde condesa marqués marquesa señor señora
    könig königin prinz prinzessin herzog herzogin graf gräfin kaiser kaiserin freiherr
    principe principessa duca duchessa conte contessa marchese signor signore signora
]])

M.PERSON_STOP_WORDS = wordSet([[
    the of and in at to for from with by on old young little great first second third
    ghost spirit man woman boy girl child yet come present past future
    his her hers him she they them you your yours our ours their theirs its mine
    one ones two three four five six seven eight nine ten some any other another
    this that these those big small tiny dear poor
    der die das ein eine sein seine ihre ihr euer unser mein dein
    les des une son ses leur mon ton notre votre petit petite grand grande
    los las una sus mis tus pequeño
    gli suo sua uno uma seu het een zijn haar hun
]])

local ARTICLES = wordSet("the le la les el los las il lo der die das")

-- True for a lone word that is a title, pronoun, number or similar filler
function M:isGenericNameWord(word)
    if type(word) ~= "string" then return true end
    local low = M:utf8Lower(word:gsub("['’][sS]$", ""):gsub("^%p+", ""):gsub("%p+$", ""))
    low = low:gsub("^[ld]'", ""):gsub("^[ld]’", "") -- "l'abbesse"
    return low == "" or M.PERSON_HONORIFICS[low] == true or M.PERSON_TITLES[low] == true or M.PERSON_STOP_WORDS[low] == true
end

-- True for a title that names nobody by itself, with or without its article: "la reine"
function M:isTitleAlone(text)
    if type(text) ~= "string" then return true end
    local word = text:match("^%s*(%S+)%s*$")
    if not word then
        local article
        article, word = text:match("^%s*(%a+)%s+(%S+)%s*$")
        if not article or not ARTICLES[article:lower()] then return false end
    end
    return self:isGenericNameWord(word)
end

-- True when `word` was written in lower case: such a part of a name ("one" in
-- "Little one") is a common word, never a name of its own
function M:isLowerCaseWord(word)
    local first = type(word) == "string" and word:gsub("^%p+", ""):sub(1, 1) or ""
    return first:match("%l") ~= nil
end

local LUA_RESERVED = {
    ["and"] = true, ["break"] = true, ["do"] = true, ["else"] = true, ["elseif"] = true,
    ["end"] = true, ["false"] = true, ["for"] = true, ["function"] = true, ["goto"] = true,
    ["if"] = true, ["in"] = true, ["local"] = true, ["nil"] = true, ["not"] = true,
    ["or"] = true, ["repeat"] = true, ["return"] = true, ["then"] = true, ["true"] = true,
    ["until"] = true, ["while"] = true,
}

function M.isSafeLuaKey(key)
    return type(key) == "string" and key:match("^[%a_][%w_]*$") ~= nil and not LUA_RESERVED[key]
end

function M.luaKeyLiteral(key)
    if type(key) == "number" then
        return "[" .. tostring(key) .. "]"
    end
    if M.isSafeLuaKey(key) then
        return tostring(key)
    end
    return "[" .. string.format("%q", tostring(key)) .. "]"
end

function M.repairLuaReservedKeys(text)
    if type(text) ~= "string" or text == "" then return text, false end
    local changed = false
    local function quote_if_reserved(prefix, key, eq)
        if LUA_RESERVED[key] then
            changed = true
            return prefix .. "[" .. string.format("%q", key) .. "]" .. eq
        end
        return prefix .. key .. eq
    end
    local repaired = text:gsub("([\r\n])([ \t]*)([%a_][%w_]*)([ \t]*=)", function(nl, indent, key, eq)
        return quote_if_reserved(nl .. indent, key, eq)
    end)
    repaired = repaired:gsub("([,{])([ \t]*)([%a_][%w_]*)([ \t]*=)", function(sep, indent, key, eq)
        return quote_if_reserved(sep .. indent, key, eq)
    end)
    return repaired, changed
end

local function load_lua_table_text(text)
    if type(text) ~= "string" or text == "" then
        return nil, "empty lua"
    end
    local chunk, err
    if loadstring then
        chunk, err = loadstring(text)
    elseif load then
        chunk, err = load(text)
    end
    if not chunk then
        return nil, err or "invalid lua"
    end
    local ok, data = pcall(chunk)
    if ok and type(data) == "table" then
        return data
    end
    return nil, data or "invalid lua"
end

function M.loadLuaTableText(text)
    local data, err = load_lua_table_text(text)
    if data then return data end
    local repaired, changed = M.repairLuaReservedKeys(text)
    if not changed then
        return nil, err or "invalid lua"
    end
    return load_lua_table_text(repaired)
end

function M.loadLuaTableFile(path)
    if not path then return nil, "missing path" end
    local f = io.open(path, "r")
    if not f then return nil, "unreadable" end
    local text = f:read("*a")
    f:close()

    local data, err = load_lua_table_text(text)
    if data then
        local size = #text
        text = nil
        Memory.swept(size)
        return data
    end

    local repaired, changed = M.repairLuaReservedKeys(text)
    if not changed then
        return nil, err or "invalid lua"
    end

    local repaired_data, repair_err = load_lua_table_text(repaired)
    if not repaired_data then
        return nil, repair_err or err or "repair failed"
    end

    -- Persist the readable form when possible, but still return the loaded
    -- table if the rewrite cannot replace the original file.
    local tmp = path .. ".repair"
    local out = io.open(tmp, "w")
    if out then
        out:write(repaired)
        out:close()
        os.remove(path)
        local renamed = os.rename(tmp, path)
        if not renamed then
            os.remove(tmp)
        end
    end
    return repaired_data
end

return M
