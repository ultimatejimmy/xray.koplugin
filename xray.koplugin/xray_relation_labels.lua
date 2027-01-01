--[[
    xray_relation_labels.lua
    Human-readable FAM/ASSO labels follow the plugin language.
    Machine kinship codes stay language-neutral; stored rela text does not.
]]

local M = {}

local ACCENT_FOLD = {
    ["à"] = "a", ["á"] = "a", ["â"] = "a", ["ã"] = "a", ["ä"] = "a", ["å"] = "a",
    ["À"] = "a", ["Á"] = "a", ["Â"] = "a", ["Ã"] = "a", ["Ä"] = "a", ["Å"] = "a",
    ["è"] = "e", ["é"] = "e", ["ê"] = "e", ["ë"] = "e",
    ["È"] = "e", ["É"] = "e", ["Ê"] = "e", ["Ë"] = "e",
    ["ì"] = "i", ["í"] = "i", ["î"] = "i", ["ï"] = "i",
    ["Ì"] = "i", ["Í"] = "i", ["Î"] = "i", ["Ï"] = "i",
    ["ò"] = "o", ["ó"] = "o", ["ô"] = "o", ["õ"] = "o", ["ö"] = "o",
    ["Ò"] = "o", ["Ó"] = "o", ["Ô"] = "o", ["Õ"] = "o", ["Ö"] = "o",
    ["ù"] = "u", ["ú"] = "u", ["û"] = "u", ["ü"] = "u",
    ["Ù"] = "u", ["Ú"] = "u", ["Û"] = "u", ["Ü"] = "u",
    ["ý"] = "y", ["ÿ"] = "y", ["Ý"] = "y",
    ["ç"] = "c", ["Ç"] = "c", ["ñ"] = "n", ["Ñ"] = "n",
    ["œ"] = "oe", ["Œ"] = "oe", ["æ"] = "ae", ["Æ"] = "ae",
    ["ß"] = "ss",
}

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function fold(s)
    s = trim(s)
    s = s:gsub("’", "'"):gsub("‘", "'")
    for accent, plain in pairs(ACCENT_FOLD) do
        s = s:gsub(accent, plain)
    end
    s = s:lower()
    s = s:gsub("%s+", " ")
    s = s:gsub("%-", " ")
    return s
end

local LANG_ALIAS = {
    zh = "zh_CN",
    ["zh-cn"] = "zh_CN",
    pt = "pt_br",
    ["pt-br"] = "pt_br",
    nb = "no",
}

function M.normalizeLang(lang)
    lang = trim(tostring(lang or "")):gsub("_", "-")
    if lang == "" then return "en" end
    local alias = LANG_ALIAS[lang] or LANG_ALIAS[lang:lower()]
    if alias then return alias end
    if lang == "zh-CN" or lang == "zh-cn" then return "zh_CN" end
    if lang == "pt-BR" or lang == "pt-br" then return "pt_br" end
    local short = lang:match("^(%a%a)")
    if lang == "zh_CN" or lang == "pt_br" then return lang end
    return (short or lang):lower()
end

-- Each entry: canonical key, optional source gender, and labels by language.
-- Gendered source words keep their gender. Generic English kinship words use
-- the holder's sex when the graph knows it.
local ENTRIES = {
    { key = "uncle", gender = "m", labels = {
        en = "Uncle", fr = "Oncle", de = "Onkel", es = "Tío", it = "Zio", pt_br = "Tio",
        nl = "Oom", ru = "Дядя", pl = "Wujek", cs = "Strýc", sk = "Strýko", tr = "Amca",
        hu = "Nagybácsi", ro = "Unchi", uk = "Дядько", ja = "叔父", zh_CN = "伯父",
        ar = "عم", id = "Paman", ms = "Bapa saudara", sr = "Ujak",
    } },
    { key = "aunt", gender = "f", labels = {
        en = "Aunt", fr = "Tante", de = "Tante", es = "Tía", it = "Zia", pt_br = "Tia",
        nl = "Tante", ru = "Тётя", pl = "Ciotka", cs = "Teta", sk = "Teta", tr = "Teyze",
        hu = "Nagynéni", ro = "Mătușă", uk = "Тітка", ja = "叔母", zh_CN = "姑母",
        ar = "عمة", id = "Bibi", ms = "Ibu saudara", sr = "Tetka",
    } },
    { key = "nephew", gender = "m", labels = {
        en = "Nephew", fr = "Neveu", de = "Neffe", es = "Sobrino", it = "Nipote", pt_br = "Sobrinho",
        nl = "Neef", ru = "Племянник", pl = "Bratanek", cs = "Synovec", sk = "Synovec", tr = "Yeğen",
        hu = "Unokaöcs", ro = "Nepot", uk = "Племінник", ja = "甥", zh_CN = "侄子",
        ar = "ابن الأخ", id = "Keponakan", ms = "Anak saudara", sr = "Nećak",
    } },
    { key = "niece", gender = "f", labels = {
        en = "Niece", fr = "Nièce", de = "Nichte", es = "Sobrina", it = "Nipote", pt_br = "Sobrinha",
        nl = "Nicht", ru = "Племянница", pl = "Bratanica", cs = "Neteř", sk = "Neter", tr = "Yeğen",
        hu = "Unokahúg", ro = "Nepoată", uk = "Племінниця", ja = "姪", zh_CN = "侄女",
        ar = "ابنة الأخ", id = "Keponakan", ms = "Anak saudara", sr = "Nećaka",
    } },
    { key = "cousin", gender = "m", labels = {
        en = "Cousin", fr = "Cousin", de = "Cousin", es = "Primo", it = "Cugino", pt_br = "Primo",
        nl = "Neef", ru = "Двоюродный брат", pl = "Kuzyn", cs = "Bratranec", sk = "Bratranec", tr = "Kuzen",
        hu = "Unokatestvér", ro = "Văr", uk = "Двоюрідний брат", ja = "いとこ", zh_CN = "堂兄弟",
        ar = "ابن العم", id = "Sepupu", ms = "Sepupu", sr = "Brat od tetke",
    } },
    { key = "cousine", gender = "f", labels = {
        en = "Cousin", fr = "Cousine", de = "Cousine", es = "Prima", it = "Cugina", pt_br = "Prima",
        nl = "Nicht", ru = "Двоюродная сестра", pl = "Kuzynka", cs = "Sestřenice", sk = "Sesternica", tr = "Kuzen",
        hu = "Unokatestvér", ro = "Vară", uk = "Двоюрідна сестра", ja = "いとこ", zh_CN = "堂姐妹",
        ar = "ابنة العم", id = "Sepupu", ms = "Sepupu", sr = "Sestra od tetke",
    } },
    { key = "father_in_law", gender = "m", labels = {
        en = "Father-in-law", fr = "Beau-père", de = "Schwiegervater", es = "Suegro", it = "Suocero", pt_br = "Sogro", nl = "Schoonvader",
    } },
    { key = "mother_in_law", gender = "f", labels = {
        en = "Mother-in-law", fr = "Belle-mère", de = "Schwiegermutter", es = "Suegra", it = "Suocera", pt_br = "Sogra", nl = "Schoonmoeder",
    } },
    { key = "son_in_law", gender = "m", labels = {
        en = "Son-in-law", fr = "Gendre", de = "Schwiegersohn", es = "Yerno", it = "Genero", pt_br = "Genro", nl = "Schoonzoon",
    } },
    { key = "daughter_in_law", gender = "f", labels = {
        en = "Daughter-in-law", fr = "Belle-fille", de = "Schwiegertochter", es = "Nuera", it = "Nuora", pt_br = "Nora", nl = "Schoondochter",
    } },
    { key = "brother_in_law", gender = "m", labels = {
        en = "Brother-in-law", fr = "Beau-frère", de = "Schwager", es = "Cuñado", it = "Cognato", pt_br = "Cunhado", nl = "Zwager",
    } },
    { key = "sister_in_law", gender = "f", labels = {
        en = "Sister-in-law", fr = "Belle-sœur", de = "Schwägerin", es = "Cuñada", it = "Cognata", pt_br = "Cunhada", nl = "Schoonzus",
    } },
    { key = "grandfather", gender = "m", labels = {
        en = "Grandfather", fr = "Grand-père", de = "Großvater", es = "Abuelo", it = "Nonno", pt_br = "Avô",
        nl = "Grootvader", ru = "Дед", pl = "Dziadek", cs = "Dědeček", sk = "Dedko", tr = "Büyükbaba",
        hu = "Nagyapa", ro = "Bunic", uk = "Дід", ja = "祖父", zh_CN = "祖父",
        ar = "جد", id = "Kakek", ms = "Datuk", sr = "Deda",
    } },
    { key = "grandmother", gender = "f", labels = {
        en = "Grandmother", fr = "Grand-mère", de = "Großmutter", es = "Abuela", it = "Nonna", pt_br = "Avó",
        nl = "Grootmoeder", ru = "Бабушка", pl = "Babcia", cs = "Babička", sk = "Babka", tr = "Büyükanne",
        hu = "Nagymama", ro = "Bunică", uk = "Бабуся", ja = "祖母", zh_CN = "祖母",
        ar = "جدة", id = "Nenek", ms = "Nenek", sr = "Baba",
    } },
    { key = "grandparent", labels = {
        en = "Grandparent", fr = "Grand-parent", de = "Großelternteil", es = "Abuelo", it = "Nonno", pt_br = "Avô",
        nl = "Grootouder", ru = "Дед", pl = "Dziadek", cs = "Prarodič", sk = "Starý rodič", tr = "Büyükanne veya büyükbaba",
        hu = "Nagyszülő", ro = "Bunic", uk = "Дід", ja = "祖父母", zh_CN = "祖父母",
        ar = "جد", id = "Kakek atau nenek", ms = "Datuk atau nenek", sr = "Deda ili baba",
    } },
    { key = "grandson", gender = "m", labels = {
        en = "Grandson", fr = "Petit-fils", de = "Enkel", es = "Nieto", it = "Nipote", pt_br = "Neto",
        nl = "Kleinzoon", ru = "Внук", pl = "Wnuk", cs = "Vnuk", sk = "Vnuk", tr = "Torun",
        hu = "Unoka", ro = "Nepot", uk = "Онук", ja = "孫息子", zh_CN = "孙子",
        ar = "حفيد", id = "Cucu", ms = "Cucu", sr = "Unuk",
    } },
    { key = "granddaughter", gender = "f", labels = {
        en = "Granddaughter", fr = "Petite-fille", de = "Enkelin", es = "Nieta", it = "Nipote", pt_br = "Neta",
        nl = "Kleindochter", ru = "Внучка", pl = "Wnuczka", cs = "Vnučka", sk = "Vnučka", tr = "Torun",
        hu = "Unoka", ro = "Nepoată", uk = "Онука", ja = "孫娘", zh_CN = "孙女",
        ar = "حفيدة", id = "Cucu", ms = "Cucu", sr = "Unuka",
    } },
    { key = "grandchild", labels = {
        en = "Grandchild", fr = "Petit-enfant", de = "Enkelkind", es = "Nieto", it = "Nipote", pt_br = "Neto",
        nl = "Kleinkind", ru = "Внук", pl = "Wnuk", cs = "Vnouče", sk = "Vnúča", tr = "Torun",
        hu = "Unoka", ro = "Nepot", uk = "Онук", ja = "孫", zh_CN = "孙辈",
        ar = "حفيد", id = "Cucu", ms = "Cucu", sr = "Unuče",
    } },
    { key = "ally", labels = {
        en = "Ally", fr = "Allié", de = "Verbündeter", es = "Aliado", it = "Alleato", pt_br = "Aliado",
        nl = "Bondgenoot", ru = "Союзник", pl = "Sojusznik", cs = "Spojenec", sk = "Spojenec", tr = "Müttefik",
        hu = "Szövetséges", ro = "Aliat", uk = "Союзник", ja = "同盟者", zh_CN = "盟友",
        ar = "حليف", id = "Sekutu", ms = "Sekutu", sr = "Saveznik",
    } },
    { key = "ally_f", gender = "f", labels = {
        en = "Ally", fr = "Alliée", de = "Verbündete", es = "Aliada", it = "Alleata", pt_br = "Aliada",
        nl = "Bondgenote", ru = "Союзница", pl = "Sojuszniczka", cs = "Spojenkyně", sk = "Spojenkyňa", tr = "Müttefik",
        hu = "Szövetséges", ro = "Aliată", uk = "Союзниця", ja = "同盟者", zh_CN = "盟友",
        ar = "حليفة", id = "Sekutu", ms = "Sekutu", sr = "Saveznica",
    } },
    { key = "allies", labels = {
        en = "Allies", fr = "Alliés", de = "Verbündete", es = "Aliados", it = "Alleati", pt_br = "Aliados",
        nl = "Bondgenoten", ru = "Союзники", pl = "Sojusznicy", cs = "Spojenci", sk = "Spojenci", tr = "Müttefikler",
        hu = "Szövetségesek", ro = "Aliați", uk = "Союзники", ja = "同盟者", zh_CN = "盟友",
        ar = "حلفاء", id = "Sekutu", ms = "Sekutu", sr = "Saveznici",
    } },
    { key = "rival", labels = {
        en = "Rival", fr = "Rival", de = "Rivale", es = "Rival", it = "Rivale", pt_br = "Rival",
        nl = "Rivaal", ru = "Соперник", pl = "Rywal", cs = "Rival", sk = "Rival", tr = "Rakip",
        hu = "Rivális", ro = "Rival", uk = "Суперник", ja = "ライバル", zh_CN = "对手",
        ar = "منافس", id = "Saingan", ms = "Saingan", sr = "Rival",
    } },
    { key = "mentor", labels = {
        en = "Mentor", fr = "Mentor", de = "Mentor", es = "Mentor", it = "Mentore", pt_br = "Mentor",
        nl = "Mentor", ru = "Наставник", pl = "Mentor", cs = "Mentor", sk = "Mentor", tr = "Akıl hocası",
        hu = "Mentor", ro = "Mentor", uk = "Наставник", ja = "師", zh_CN = "导师",
        ar = "معلم", id = "Mentor", ms = "Mentor", sr = "Mentor",
    } },
    { key = "servant", gender = "m", labels = {
        en = "Servant", fr = "Serviteur", de = "Diener", es = "Sirviente", it = "Servo", pt_br = "Servo",
        nl = "Dienaar", ru = "Слуга", pl = "Sługa", cs = "Sluha", sk = "Sluha", tr = "Hizmetkâr",
        hu = "Szolga", ro = "Servitor", uk = "Слуга", ja = "従者", zh_CN = "仆人",
        ar = "خادم", id = "Pelayan", ms = "Pelayan", sr = "Sluga",
    } },
    { key = "servant_f", gender = "f", labels = {
        en = "Servant", fr = "Servante", de = "Dienerin", es = "Sirvienta", it = "Serva", pt_br = "Serva",
        nl = "Dienares", ru = "Служанка", pl = "Służąca", cs = "Služka", sk = "Slúžka", tr = "Hizmetçi",
        hu = "Szolgáló", ro = "Servitoare", uk = "Служниця", ja = "侍女", zh_CN = "女仆",
        ar = "خادمة", id = "Pelayan", ms = "Pelayan", sr = "Sluškinja",
    } },
    { key = "disciple", labels = {
        en = "Disciple", fr = "Disciple", de = "Schüler", es = "Discípulo", it = "Discepolo", pt_br = "Discípulo",
        nl = "Leerling", ru = "Ученик", pl = "Uczeń", cs = "Žák", sk = "Žiak", tr = "Mürit",
        hu = "Tanítvány", ro = "Discipol", uk = "Учень", ja = "弟子", zh_CN = "弟子",
        ar = "تلميذ", id = "Murid", ms = "Murid", sr = "Učenik",
    } },
    { key = "master", labels = {
        en = "Master", fr = "Maître", de = "Meister", es = "Maestro", it = "Maestro", pt_br = "Mestre",
        nl = "Meester", ru = "Господин", pl = "Pan", cs = "Pán", sk = "Pán", tr = "Efendi",
        hu = "Gazda", ro = "Stăpân", uk = "Пан", ja = "主人", zh_CN = "主人",
        ar = "سيد", id = "Tuan", ms = "Tuan", sr = "Gospodar",
    } },
    { key = "associated", labels = {
        en = "Associated", fr = "Associé", de = "Verbunden", es = "Asociado", it = "Associato", pt_br = "Associado",
        nl = "Geassocieerd", ru = "Связан", pl = "Powiązany", cs = "Spojený", sk = "Spojený", tr = "İlişkili",
        hu = "Kapcsolódó", ro = "Asociat", uk = "Пов'язаний", ja = "関係者", zh_CN = "相关",
        ar = "مرتبط", id = "Terkait", ms = "Berkaitan", sr = "Povezan",
    } },
    { key = "friend", labels = {
        en = "Friend", fr = "Ami", de = "Freund", es = "Amigo", it = "Amico", pt_br = "Amigo",
        nl = "Vriend", ru = "Друг", pl = "Przyjaciel", cs = "Přítel", sk = "Priateľ", tr = "Arkadaş",
        hu = "Barát", ro = "Prieten", uk = "Друг", ja = "友人", zh_CN = "朋友",
        ar = "صديق", id = "Teman", ms = "Kawan", sr = "Prijatelj",
    } },
    { key = "protector", labels = {
        en = "Protector", fr = "Protecteur", de = "Beschützer", es = "Protector", it = "Protettore", pt_br = "Protetor",
        nl = "Beschermer", ru = "Покровитель", pl = "Opiekun", cs = "Ochránce", sk = "Ochranca", tr = "Koruyucu",
        hu = "Oltalmazó", ro = "Protector", uk = "Покровитель", ja = "庇護者", zh_CN = "保护人",
        ar = "حام", id = "Pelindung", ms = "Pelindung", sr = "Zaštitnik",
    } },
    { key = "enemy", labels = {
        en = "Enemy", fr = "Ennemi", de = "Feind", es = "Enemigo", it = "Nemico", pt_br = "Inimigo",
        nl = "Vijand", ru = "Враг", pl = "Wróg", cs = "Nepřítel", sk = "Nepriateľ", tr = "Düşman",
        hu = "Ellenség", ro = "Dușman", uk = "Ворог", ja = "敵", zh_CN = "敌人",
        ar = "عدو", id = "Musuh", ms = "Musuh", sr = "Neprijatelj",
    } },
    { key = "advisor", labels = {
        en = "Advisor", fr = "Conseiller", de = "Berater", es = "Consejero", it = "Consigliere", pt_br = "Conselheiro",
        nl = "Adviseur", ru = "Советник", pl = "Doradca", cs = "Rádce", sk = "Radca", tr = "Danışman",
        hu = "Tanácsadó", ro = "Consilier", uk = "Радник", ja = "顧問", zh_CN = "顾问",
        ar = "مستشار", id = "Penasihat", ms = "Penasihat", sr = "Savetnik",
    } },
}

-- Extra spellings that should resolve to a canonical entry.
local ALIASES = {
    uncles = "uncle",
    aunts = "aunt",
    ["grand parent"] = "grandparent",
    ["grand parents"] = "grandparent",
    ["petit fils"] = "grandson",
    ["petite fille"] = "granddaughter",
    ["petit enfant"] = "grandchild",
    alliee = "ally_f",
    allies = "allies",
    servante = "servant_f",
    adviser = "advisor",
    conseillere = "advisor",
}

local INDEX = {}
local BY_KEY = {}

-- Plugin code stored these English words for both sexes.
local GENERIC_SOURCE = {
    uncle = true,
    grandparent = true,
    grandchild = true,
    cousin = true,
}

local function remember(spelling, key, gender)
    local folded = fold(spelling)
    if folded == "" or INDEX[folded] then return end
    INDEX[folded] = { key = key, gender = gender }
end

for _, entry in ipairs(ENTRIES) do
    BY_KEY[entry.key] = entry
    local source_gender = entry.gender
    if GENERIC_SOURCE[entry.key] then source_gender = nil end
    remember(entry.key, entry.key, source_gender)
    remember(entry.labels.en, entry.key, source_gender)
    for lang, label in pairs(entry.labels) do
        if lang ~= "en" then
            remember(label, entry.key, entry.gender)
        end
    end
end
for spelling, key in pairs(ALIASES) do
    local entry = BY_KEY[key]
    remember(spelling, key, entry and entry.gender or nil)
end

local GENERIC_BY_SEX = {
    uncle = { M = "uncle", F = "aunt" },
    aunt = { M = "uncle", F = "aunt" },
    nephew = { M = "nephew", F = "niece" },
    niece = { M = "nephew", F = "niece" },
    cousin = { M = "cousin", F = "cousine" },
    cousine = { M = "cousin", F = "cousine" },
    grandparent = { M = "grandfather", F = "grandmother" },
    grandfather = { M = "grandfather", F = "grandmother" },
    grandmother = { M = "grandfather", F = "grandmother" },
    grandchild = { M = "grandson", F = "granddaughter" },
    grandson = { M = "grandson", F = "granddaughter" },
    granddaughter = { M = "grandson", F = "granddaughter" },
}

local function lookup(text)
    return INDEX[fold(text)]
end

M.fold = fold

local KIN_KEYS = { uncle = true, aunt = true, nephew = true, niece = true, cousin = true, cousine = true,
    grandfather = true, grandmother = true, grandparent = true, grandson = true, granddaughter = true, grandchild = true }
local KIN_WORDS = {}
for word in ("pere mere fils fille frere soeur freres soeurs cousins cousines epoux epouse mari femme "
    .. "father mother son daughter brother sister brothers sisters husband wife"):gmatch("%S+") do KIN_WORDS[word] = true end

-- A family tie, said in one word: "Uncle", "Brother-in-law", "sisters"
function M.isKinship(text)
    local hit = lookup(text)
    return (hit and KIN_KEYS[hit.key] or KIN_WORDS[fold(text)] or M.inLawKind(text) ~= nil) and true or false
end

function M.canonical(text)
    local hit = lookup(text)
    return hit and hit.key or nil
end

local function label_for(key, lang)
    local entry = BY_KEY[key]
    if not entry then return nil end
    return entry.labels[lang] or entry.labels.en
end

function M.localizeAspect(text, lang, sex)
    text = trim(text)
    if text == "" then return text end
    lang = M.normalizeLang(lang)
    local hit = lookup(text)
    if not hit then return text end
    local key = hit.key
    -- A generic stored word such as "Uncle" was used for both sexes.
    -- Keep an already gendered word, and only use sex for the generic form.
    if not hit.gender and GENERIC_BY_SEX[key] and (sex == "M" or sex == "F") then
        key = GENERIC_BY_SEX[key][sex] or key
    end
    return label_for(key, lang) or text
end

-- The same few hundred labels come back for every link, several times for each update of the website
local localized_labels, localized_count = {}, 0
local LABELS_KEPT = 800

function M.localize(text, lang, sex)
    if type(text) ~= "string" then return text end
    local key = tostring(lang) .. "|" .. tostring(sex) .. "|" .. text
    local known = localized_labels[key]
    if known then return known end
    if localized_count >= LABELS_KEPT then localized_labels, localized_count = {}, 0 end
    known = M.localizeNow(text, lang, sex)
    localized_labels[key], localized_count = known, localized_count + 1
    return known
end

function M.localizeNow(text, lang, sex)
    local parts, seen, out = {}, {}, {}
    for part in text:gmatch("[^/]+") do
        local aspect = trim(part)
        if aspect ~= "" then table.insert(parts, aspect) end
    end
    if #parts == 0 then return trim(text) end
    for _, aspect in ipairs(parts) do
        local localized = M.localizeAspect(aspect, lang, sex)
        local stamp = fold(localized)
        if stamp ~= "" and not seen[stamp] then
            seen[stamp] = true
            table.insert(out, localized)
        end
    end
    return table.concat(out, " / ")
end

function M.needsLanguage(text, lang)
    if type(text) ~= "string" or trim(text) == "" then return false end
    local localized = M.localize(text, lang)
    return fold(localized) ~= fold(text)
end

function M.sameRole(a, b)
    local left, right = M.canonical(a), M.canonical(b)
    if left and right then
        if left == right then return true end
        local pair = {
            cousin = "cousine", cousine = "cousin",
            ally = "ally_f", ally_f = "ally",
            servant = "servant_f", servant_f = "servant",
        }
        return pair[left] == right
    end
    return false
end

function M.kinshipLabel(kind, lang, sex)
    kind = tostring(kind or "")
    if kind == "aunt" then kind = "uncle" end
    if kind == "niece" then kind = "nephew" end
    if kind == "grandchild" then kind = "grandparent" end
    local generic = {
        uncle = "Uncle",
        cousin = "Cousin",
        grandparent = "Grandparent",
    }
    local source = generic[kind]
    if not source then return nil end
    return M.localizeAspect(source, lang, sex)
end

-- Relatives by marriage, by the blood relation they are often mistaken for.
local IN_LAW_KEYS = {
    parent = { M = "father_in_law", F = "mother_in_law" },
    child = { M = "son_in_law", F = "daughter_in_law" },
    sibling = { M = "brother_in_law", F = "sister_in_law" },
}

local IN_LAW_WORDS = {
    parent = { "beaux parents", "parent in law", "parents in law" },
    child = { "beau fils", "bru", "child in law" },
    sibling = { "beaux freres", "belles soeurs", "brothers in law", "sisters in law", "siblings in law" },
}
for kind, keys in pairs(IN_LAW_KEYS) do
    for _, key in pairs(keys) do
        for _, label in pairs(BY_KEY[key].labels) do table.insert(IN_LAW_WORDS[kind], fold(label)) end
    end
end

-- "parent" for a mother- or father-in-law, "child" for a son- or daughter-in-law,
-- "sibling" for a brother- or sister-in-law; nil when `text` names no relative by marriage.
function M.inLawKind(text)
    if type(text) ~= "string" or trim(text) == "" then return nil end
    local folded = " " .. fold((text:gsub("_", " "))):gsub("[^%w\128-\255]+", " ") .. " "
    for kind, words in pairs(IN_LAW_WORDS) do
        for _, word in ipairs(words) do
            if folded:find(" " .. word .. " ", 1, true) then return kind end
        end
    end
    return nil
end

function M.inLawLabel(kind, lang, sex)
    local keys = IN_LAW_KEYS[kind]
    if not keys then return nil end
    lang = M.normalizeLang(lang)
    if sex == "M" or sex == "F" then return label_for(keys[sex], lang) end
    return label_for(keys.M, lang) .. " / " .. label_for(keys.F, lang)
end

function M.associatedLabel(lang)
    return M.localizeAspect("Associated", lang)
end

return M
