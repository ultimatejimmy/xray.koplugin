--[[
    xray_old_units.lua
    Old French units and money: leagues, toises, aunes, setiers, livres, sols, deniers…, with
    numbers written in words ("dix à douze mille livres", "une demi-lieue", "quatre-vingts toises").

    Lengths and weights have a known size. Money has none that holds: a sum is told as the time a
    skilled craftsman of that century had to work for it, and as what that work would be paid now.
    It is an order of magnitude, and always shown as one.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

M.VERSION = 3

-- —— Numbers ————————————————————————————————————————————————————————

local NUMBERS = { un = 1, une = 1, deux = 2, trois = 3, quatre = 4, cinq = 5, six = 6, sept = 7, huit = 8, neuf = 9,
    dix = 10, onze = 11, douze = 12, treize = 13, quatorze = 14, quinze = 15, seize = 16, vingt = 20, vingts = 20,
    trente = 30, quarante = 40, cinquante = 50, soixante = 60, septante = 70, octante = 80, huitante = 80, nonante = 90 }
local TIMES = { cent = 100, cents = 100, mille = 1000, millier = 1000, milliers = 1000, million = 1e6, millions = 1e6,
    dizaine = 10, dizaines = 10, douzaine = 12, douzaines = 12, quinzaine = 15, vingtaine = 20, trentaine = 30,
    quarantaine = 40, cinquantaine = 50, soixantaine = 60, centaine = 100, centaines = 100 }
local PARTS = { demi = 0.5, demie = 0.5, quart = 0.25, quarts = 0.25, tiers = 1 / 3 }
local SOME = { quelques = { 3, 6 }, plusieurs = { 3, 8 } }
local PLURAL_TIMES = { dizaines = true, douzaines = true, centaines = true, milliers = true, millions = true }
local LINKS = { ["à"] = "to", ou = "to", et = "and", de = "of", d = "of" }

local function is_number_word(word)
    return NUMBERS[word] or TIMES[word] or PARTS[word] or SOME[word] or word:find("^%d") ~= nil
end

local function digits(word)
    word = word:gsub("[%.,](%d%d%d)%f[%D]", "%1")
    return tonumber((word:gsub(",", ".")))
end

-- One number, without "à" or "ou". Returns low, high, and the last factor that was said.
local function read_one(words)
    local total, now, last, factor, some, seen = 0, 0, nil, nil, nil, false
    for index, word in ipairs(words) do
        local value = NUMBERS[word]
        if value then
            if value == 20 and last == 4 then now = now - 4 + 80 else now = now + value end
            last, seen = value, true
        elseif TIMES[word] then
            local times = TIMES[word]
            if PLURAL_TIMES[word] and not seen and not some then some = { 2, 9 } end -- "des milliers"
            factor = times
            if now == 0 and total > 0 and index > 1 and TIMES[words[index - 1]] and words[index - 1] ~= "mille" then
                total = total * times -- "dizaines de milliers"
            elseif times == 100 then
                now = math.max(now, 1) * 100
            else
                total = total + math.max(now, 1) * times
                now = 0
            end
            last, seen = times, true
        elseif PARTS[word] then
            if (word == "demi" or word == "demie") and now + total > 1 then now = now + 0.5
            elseif now >= 1 then now = now * PARTS[word]
            else now = now + PARTS[word] end
            last, seen = nil, true
        elseif SOME[word] then
            some = SOME[word]
        elseif word:find("^%d") then
            local number = digits(word)
            if not number then return nil end
            if last == "digits" and word:find("^%d%d%d$") then now = now * 1000 + number else now = now + number end
            last, seen = "digits", true
        end
    end
    local value = total + now
    if some then
        if not seen then return some[1], some[2] end
        return value * some[1], value * some[2], factor
    end
    if not seen or value <= 0 then return nil end
    return value, value, factor
end

function M.readNumber(words)
    local left, right = {}, nil
    for _, word in ipairs(words) do
        if LINKS[word] == "to" and #left > 0 and not right then right = {}
        elseif not LINKS[word] then table.insert(right or left, word) end
    end
    local low, high, factor = read_one(left)
    if not low then return nil end
    if right and #right > 0 then
        local low2, high2, factor2 = read_one(right)
        if low2 then
            -- "dix à douze mille": the thousands count for both
            if factor2 and factor2 >= 100 and not factor and low < low2 / factor2 + 0.001 then low = low * factor2 end
            if high2 < low then return nil end
            return low, high2
        end
    end
    return low, high
end

-- —— Units ——————————————————————————————————————————————————————————

-- size: in metres, kilograms, litres, square metres or deniers. modern: from 1800 on, or when the
-- time of the story is not known, where "pied" translates "foot".
local UNITS = {
    { "length", { "lieue", "lieues" }, 4000, rough = true },
    { "length", { "toise", "toises" }, 1.949 },
    { "length", { "aune", "aunes" }, 1.188 },
    { "length", { "pied", "pieds" }, 0.3248, modern = 0.3048, limb = true },
    { "length", { "pouce", "pouces" }, 0.02707, modern = 0.0254, limb = true },
    { "length", { "brasse", "brasses" }, 1.624, modern = 1.8288 },
    { "length", { "coudée", "coudées" }, 0.5, rough = true },
    { "length", { "empan", "empans" }, 0.2, rough = true },
    { "length", { "encablure", "encablures" }, 195, rough = true },
    { "length", { "perche", "perches" }, 5.85, rough = true },
    { "length", { "pas" }, 0.75, rough = true, least = 10 },
    { "area", { "arpent", "arpents" }, 3419, rough = true },
    { "volume", { "muid", "muids" }, 1873, rough = true, wine = 268 },
    { "volume", { "setier", "setiers" }, 156, rough = true, wine = 7.45 },
    { "volume", { "boisseau", "boisseaux" }, 13, rough = true },
    { "volume", { "tonneau", "tonneaux" }, 900, rough = true, only_wine = true },
    { "volume", { "barrique", "barriques" }, 225, rough = true },
    { "volume", { "pinte", "pintes" }, 0.93 },
    { "volume", { "chopine", "chopines" }, 0.47 },
    { "weight", { "quintal", "quintaux" }, 48.95, modern = 100 },
    { "weight", { "once", "onces" }, 0.0306, modern = 0.02835 },
    { "weight", { "marc", "marcs" }, 0.24475, metal = true },
    { "money", { "livre", "livres" }, 240 },
    { "money", { "sol", "sols", "sou", "sous" }, 12 },
    { "money", { "denier", "deniers" }, 1 },
    { "money", { "obole", "oboles" }, 0.5 },
    { "money", { "maille", "mailles" }, 0.5 },
    { "money", { "liard", "liards" }, 3 },
    { "money", { "franc", "francs" }, 240 },
    { "money", { "agnel", "agnels" }, 240 },
    { "money", { "pistole", "pistoles" }, 2400 },
    { "money", { "florin", "florins", "ducat", "ducats" }, { { 1300, 130 }, { 1350, 180 }, { 1400, 290 }, { 1500, 480 }, { 1600, 700 } } },
    { "money", { "écu", "écus" }, { { 1340, 240 }, { 1450, 320 }, { 1500, 430 }, { 1600, 720 } } },
}
local POUND = 0.4895 -- kg, the Paris livre as a weight

local UNIT_OF = {}
M.REPLACES = { mille = true } -- "cent mille hommes" is no distance; the rest is told better here
for _, unit in ipairs(UNITS) do
    for _, word in ipairs(unit[2]) do UNIT_OF[word], M.REPLACES[word] = unit, true end
end

function M.supports(lang)
    return tostring(lang or ""):lower():sub(1, 2) == "fr"
end

-- —— What a day of work was paid ————————————————————————————————————

-- A day labourer, in deniers tournois. 1240 and 1610 are given by d'Avenel (Paysans et ouvriers depuis
-- sept siècles); between them the figures are rounded estimates. A mason was paid about twice as
-- much (Baulant: 1.7 to 2.5 times, from 1400 to 1726).
local DAY = { { 1200, 5 }, { 1240, 6 }, { 1313, 10 }, { 1350, 18 }, { 1400, 24 }, { 1500, 32 }, { 1560, 48 }, { 1610, 78 }, { 1700, 120 }, { 1790, 200 } }
local CRAFTSMAN = 2
local EUROS_A_DAY = 110 -- a skilled building worker now, before tax
-- Historians who compare prices put the livre of the early 14th century near 100 francs of 1965, give
-- or take a factor of two: some 150 euros, against 1,200 when wages are compared.
local PRICES = 8
local DAYS_A_YEAR = 250 -- Sundays and the many feasts were not worked
local FIRST_YEAR, LAST_YEAR = 1150, 1795

local function at_year(list, year)
    if year <= list[1][1] then return list[1][2] end
    for i = 2, #list do
        if year <= list[i][1] then
            local a, b = list[i - 1], list[i]
            return a[2] * (b[2] / a[2]) ^ ((year - a[1]) / (b[1] - a[1]))
        end
    end
    return list[#list][2]
end

local function has_money(year)
    year = tonumber(year)
    return year ~= nil and year >= FIRST_YEAR and year <= LAST_YEAR
end

-- Ten years make no difference: what is shown stays the same from chapter to chapter
local function decade(year)
    year = tonumber(year)
    return year and math.floor(year / 10 + 0.5) * 10 or nil
end

function M.fingerprint(year)
    return "old" .. M.VERSION .. ":" .. (has_money(year) and decade(year) or (tonumber(year) and year > LAST_YEAR and "new" or "none"))
end

-- —— Text ———————————————————————————————————————————————————————————

local function round(value, figures)
    if value <= 0 then return 0 end
    local step = 10 ^ (math.floor(math.log(value) / math.log(10) + 1e-9) - figures + 1)
    if step >= 1 then return math.floor(value / step + 0.5) * step end
    local parts = math.floor(1 / step + 0.5)
    return math.floor(value * parts + 0.5) / parts
end

local function number_text(value)
    local text = value >= 100 and string.format("%d", math.floor(value + 0.5)) or (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
    local whole, rest = text:match("^(%d+)(.*)$")
    whole = whole:reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")
    return whole .. rest:gsub("%.", ",")
end

local function span(low, high, unit)
    local a, b = number_text(low), number_text(high)
    return (a == b and a or a .. "–" .. b) .. " " .. unit
end

local SCALES = {
    length = { { 1000, 1000, "km" }, { 1, 1, "m" }, { 0, 0.01, "cm" } },
    weight = { { 1000, 1000, "t" }, { 1, 1, "kg" }, { 0, 0.001, "g" } },
    volume = { { 1000, 1000, "m³" }, { 0, 1, "l" } },
    area = { { 10000, 10000, "ha" }, { 0, 1, "m²" } },
}

local function measure_text(category, low, high, figures, rough)
    for _, scale in ipairs(SCALES[category]) do
        if high >= scale[1] then
            return (rough and "≈ " or "") .. span(round(low / scale[2], figures), round(high / scale[2], figures), scale[3])
        end
    end
end

local function money_text(low, high, year)
    local wage = at_year(DAY, decade(year)) * CRAFTSMAN
    local d1, d2 = low / wage, high / wage
    local e1, e2 = round(d1 * EUROS_A_DAY, 2), round(d2 * EUROS_A_DAY, 2)
    local euros
    if e2 >= 1e9 then euros = span(e1 / 1e9, e2 / 1e9, e2 >= 2e9 and "milliards €" or "milliard €")
    elseif e2 >= 1e6 then euros = span(e1 / 1e6, e2 / 1e6, e2 >= 2e6 and "millions €" or "million €")
    else euros = span(e1, e2, "€") end
    local function many(first, last, one, more) return span(first, last, last >= 1.5 and more or one) end
    local work
    if d2 < 1 then
        work = many(math.max(1, round(d1 * 10, 1)), math.max(1, round(d2 * 10, 1)), "heure", "heures")
    elseif d2 < 60 then
        work = many(round(d1, 2), round(d2, 2), "jour", "jours")
    elseif d2 < 1.5 * DAYS_A_YEAR then
        work = span(round(d1 * 12 / DAYS_A_YEAR, 2), round(d2 * 12 / DAYS_A_YEAR, 2), "mois")
    else
        work = many(round(d1 / DAYS_A_YEAR, 2), round(d2 / DAYS_A_YEAR, 2), "an", "ans")
    end
    local text = "≈ " .. work .. " de salaire d'artisan · ≈ " .. euros .. " en salaires d'aujourd'hui"
    local detail = ("Ordre de grandeur, pas un taux de change. Vers %d, un artisan qualifié, un maçon par exemple, gagnait autour de %d deniers par jour, "
        .. "et une livre faisait 20 sols ou 240 deniers : à peu près %s jours de son travail. Un an compte %d jours travaillés. "
        .. "Les euros disent ce qu'on paierait ces journées aujourd'hui, à %d € l'une. Le travail était alors très mal payé : "
        .. "d'après ce qu'elle permettait d'acheter, la somme vaudrait plutôt %d fois moins.")
        :format(decade(year), math.floor(wage + 0.5), number_text(round(240 / wage, 2)), DAYS_A_YEAR, EUROS_A_DAY, PRICES)
    return text, detail
end

-- —— Reading a passage —————————————————————————————————————————————

local FOODS = {}
for word in ([[châtaignes cire viande pain beurre farine sucre poudre plomb fer chair laine poisson fromage sel épices poivre
    chandelle chandelles lard graisse café tabac coton cuivre pierre pierres foin blé riz miel muscles os chanvre suif bacon]]):gmatch("%S+") do FOODS[word] = true end
local WEIGHT_BEFORE = { "maigri", "grossi", "pesai", "pèse", "peser", "pesant", "pesé", "poids", "lourd" }
local MONEY_NEAR = { "pay", "prix", "coût", "vaut", "valai", "valoir", "somme", "donn", "vend", "vent", "achet", "tournois", "parisis", " sols", " sous",
    "denier", "d'or", "d'argent", "dette", "dev", "bailler", "prêt", "reçu", "recev", "offr", "créance", "rente", "revenu", "amende", "rançon", "taille", "dépens" }
local SIZE_AFTER = { "de haut", "de long", "de large", "de profond", "de diam", "d'épais", "de circon", "du sol", "de terre", "au-dessus", "au-dessous", "sous terre", "sous l'eau" }
-- "cinq sols" is money, "cinq … sous la table" is a place
local PLACE_AFTER = {}
for word in ("la les l un une son sa ses mon ma mes ton ta tes leur leurs notre votre ce cet cette ces des aucun chaque"):gmatch("%S+") do PLACE_AFTER[word] = true end

local function any(text, list)
    for _, word in ipairs(list) do if text:find(word, 1, true) then return true end end
    return false
end

-- words: { text, from, to }. A number with its separators is one word: "10.000", "3,5"
local function words_of(text)
    local out, at = {}, 1
    while at <= #text do
        local from, to = text:find("^%d+", at)
        if from then
            local _, more = text:find("^[%.,]%d+", to + 1)
            while more do to = more _, more = text:find("^[%.,]%d+", to + 1) end
        else
            from, to = text:find("^[%a\195\197\199][\128-\191]?[%a\128-\191\195\197]*", at)
        end
        if from then
            out[#out + 1] = { text = text:sub(from, to), from = from, to = to }
            at = to + 1
        else
            at = at + 1
        end
    end
    return out
end

local function joined(gap)
    gap = gap:gsub("\194\160", " "):gsub("\226\128\175", " "):gsub("\226\128\153", "'"):gsub("\226\128\144", "-"):gsub("\226\128\145", "-"):gsub("\194\173", "")
    return gap:find("^[%s%-']*$") ~= nil and not gap:find("\n%s*\n")
end

-- Everything found in `text`: { start_pos, end_pos, original, converted, category, detail }.
-- opts: year (of the story), categories, asked (the reader pointed at it: fewer doubts)
function M.detect(text, opts)
    opts = opts or {}
    local found = {}
    if type(text) ~= "string" or text == "" then return found end
    local lower = utils:utf8Lower(text)
    if #lower ~= #text then return found end
    local words = words_of(lower)
    local old = has_money(opts.year)
    for index, word in ipairs(words) do
        local unit = UNIT_OF[word.text]
        if unit and (not opts.categories or opts.categories[unit[1]] ~= false) then
            local first = index
            while first > 1 and joined(lower:sub(words[first - 1].to + 1, words[first].from - 1))
                and (is_number_word(words[first - 1].text) or LINKS[words[first - 1].text]) do first = first - 1 end
            while first < index and LINKS[words[first].text] do first = first + 1 end
            local said = {}
            for i = first, index - 1 do said[#said + 1] = words[i].text end
            local low, high = nil, nil
            -- "2-100-20300-1 livre": a printed code, not a sum. "10-12 livres" is a range.
            local dashes = 0
            for i = first + 1, index - 1 do
                if words[i - 1].text:find("^%d") and words[i].text:find("^%d") and lower:sub(words[i - 1].to + 1, words[i].from - 1):find("%S") then
                    dashes = dashes + 1
                end
            end
            if dashes == 1 and #said == 2 then table.insert(said, 2, "à") end
            if #said > 0 and dashes < 2 then low, high = M.readNumber(said) end
            local category, size, last = unit[1], unit[3], word.to
            local before = lower:sub(math.max(1, words[first].from - 60), words[first].from - 1):gsub("’", "'")
            local after = lower:sub(word.to + 1, word.to + 70):gsub("’", "'"):gsub("^[%s]+", "")
            local next_word = words[index + 1]
            if next_word and not joined(lower:sub(word.to + 1, next_word.from - 1)) then next_word = nil end

            if low and unit.limb and not any(after, SIZE_AFTER) then
                -- "ses deux pieds", "les deux pouces": parts of the body
                local least = word.text:find("^pied") and 5 or 3
                if high < least and not (word.text:find("^pouce") and before:find("de $")) then low = nil end
            end
            if low and unit.least and high < unit.least then low = nil end
            if low and unit.metal and not after:find("^d'") then low = nil end
            if low and type(size) == "table" then size = at_year(size, tonumber(opts.year) or 0) end
            if low and unit.modern and not old then size = unit.modern end
            local wine = after:find("^de vin") or after:find("^de bière") or after:find("^de cidre")
            if low and unit.wine and wine then size = unit.wine end
            if low and unit.only_wine and not wine then low = nil end

            local parisis = false
            if low and category == "money" then
                if word.text:find("^livre") and not old and said[#said]:find("^%d") then
                    category, size = "weight", 0.45359237 -- "10 livres" in a book of our time
                elseif word.text:find("^livre") then
                    local good = after:match("^de ([%a\128-\255]+)") or after:match("^d'([%a\128-\255]+)")
                    if (good and FOODS[good]) or any(before:sub(-40), WEIGHT_BEFORE) then
                        category, size = "weight", old and POUND or 0.5
                    elseif words[index - 1].text == "un" then low = nil -- a book
                    elseif high <= 12 and not opts.asked and not any(before .. " | " .. after, MONEY_NEAR) then low = nil end
                elseif word.text == "sous" then
                    if high >= 1000 or (next_word and PLACE_AFTER[next_word.text]) or (next_word and next_word.text == "le" and not after:find("^le cent") and not after:find("^le b")) then low = nil end
                elseif word.text == "sol" or word.text:find("^maille") then
                    if not any(before .. " | " .. after, MONEY_NEAR) then low = nil end
                end
                if low and category == "money" then
                    if not old then low = nil end
                    if next_word and (next_word.text == "tournois" or next_word.text == "parisis") then
                        last, parisis = next_word.to, next_word.text == "parisis"
                    end
                elseif low and opts.categories and opts.categories.weight == false then
                    low = nil
                end
            end

            if low then
                local half = lower:sub(last + 1, last + 14):match("^%s+et%s+demie?")
                if half and not lower:sub(last + #half + 1, last + #half + 1):find("[%a\128-\255]") then
                    low, high, last = low + 0.5, high + 0.5, last + #half
                end
                local converted, detail
                if category == "money" then
                    converted, detail = money_text(low * size * (parisis and 1.25 or 1), high * size * (parisis and 1.25 or 1), opts.year)
                else
                    converted = measure_text(category, low * size, high * size, (unit.rough or low ~= high) and 2 or 3, unit.rough or low ~= high)
                end
                found[#found + 1] = { start_pos = words[first].from, end_pos = last, original = text:sub(words[first].from, last):gsub("%s+", " "),
                    converted = converted, category = category, detail = detail }
            end
        end
    end
    return found
end

-- What to look for in a whole book: the units only. detect() then reads the words before each. Asking
-- for the numbers too makes a formula KOReader's search gives up on at once, without a word.
function M.patterns()
    local plain, accented = {}, {}
    for word in pairs(UNIT_OF) do table.insert(word:find("^%a") and word:find("%a$") and plain or accented, word) end
    local function longest_first(a, b) if #a ~= #b then return #a > #b end return a < b end
    table.sort(plain, longest_first)
    table.sort(accented, longest_first)
    -- "\\b" does not see a word that begins with an accent
    return { "\\b(" .. table.concat(plain, "|") .. ")\\b", "(" .. table.concat(accented, "|") .. ")\\b" }
end

return M
