--[[
    xray_term_category.lua
    The category of a term, in the reader's language. The AI writes it in English or in the language of
    the book, and earlier chapter scans did not ask for it: those terms are sorted once, in the background.
]]

local M = {}

-- key, English label, what the AI may have written
local CATEGORIES = {
    { "faction", "Faction or family", { "faction", "factions" } },
    { "organization", "Organisation", { "organization", "organisation", "institution" } },
    { "title", "Title or office", { "title", "office", "titre", "fonction", "titre ou fonction" } },
    { "object", "Object or technique", { "object", "technology", "technologie", "objet", "système technique" } },
    { "measure", "Money or measure", { "measure", "money", "unit", "currency", "monnaie", "mesure", "unité de mesure" } },
    { "custom", "Custom or law", { "custom", "law", "coutume", "droit" } },
    { "event", "Event or feast", { "event", "événement", "evenement" } },
    { "creature", "Animal or creature", { "creature", "créature", "animal" } },
    { "magic", "Magic", { "magic", "magic system", "magie", "système de magie" } },
    { "language", "Language", { "language", "langue" } },
    { "acronym", "Acronym", { "acronym", "acronyme", "sigle" } },
    { "technical", "Technical term", { "technical", "technical term", "terme technique" } },
    { "concept", "Concept", { "concept" } },
    { "jargon", "Vocabulary", { "jargon", "vocabulary", "vocabulaire" } },
    { "lore", "History and traditions", { "lore", "légende" } },
}

local KEY_OF, LABEL_OF, KEYS = {}, {}, {}
for _, one in ipairs(CATEGORIES) do
    LABEL_OF[one[1]] = one[2]
    if one[1] ~= "lore" then KEYS[#KEYS + 1] = one[1] end
    for _, word in ipairs(one[3]) do KEY_OF[word] = one[1] end
end
M.KEYS = KEYS

local PER_REQUEST = 200

local function clean(text)
    return (tostring(text or ""):lower():gsub("É", "é"):gsub("%s+", " "):match("^%s*(.-)%s*$"))
end

local function sorted_ones(plugin)
    return plugin and plugin.book_data and plugin.book_data.term_categories or nil
end

-- "Lore" is said of anything: a league, a court room, a nickname
local function says_little(key, raw)
    return raw == "" or key == "lore"
end

function M.keyOf(plugin, term)
    local raw = clean(term and term.category)
    local key = KEY_OF[raw]
    if says_little(key, raw) then
        local ones = sorted_ones(plugin)
        local sorted = ones and ones[clean(term and term.name)]
        if sorted and LABEL_OF[sorted] then return sorted end
    end
    return key, raw
end

-- What the sheet shows, nil when nothing is known. Words outside the list are shown as they are.
function M.shown(plugin, term)
    local key, raw = M.keyOf(plugin, term)
    if not key then return raw ~= "" and term.category or nil end
    local id = "term_category_" .. key
    local text = plugin and plugin.loc and plugin.loc.t and plugin.loc:t(id)
    return text and text ~= "" and text ~= id and text or LABEL_OF[key]
end

-- Terms the AI never sorted, or called "Lore"
function M.unsorted(plugin)
    local out, seen, ones = {}, {}, sorted_ones(plugin) or {}
    for _, term in ipairs(plugin and plugin.terms or {}) do
        local name, raw = clean(term.name), clean(term.category)
        local about = term.definition or term.description
        if name ~= "" and not seen[name] and ones[name] == nil and type(about) == "string" and about ~= ""
            and says_little(KEY_OF[raw], raw) then
            seen[name] = true
            out[#out + 1] = { name = term.name, key = name, about = about }
        end
    end
    return out
end

local function first_words(text, limit)
    text = text:gsub("%s+", " ")
    if #text <= limit then return text end
    return (text:sub(1, limit):gsub("%s+%S*$", ""))
end

function M.prompt(terms)
    local lines = {
        "Sort each glossary entry of a book into one category, from its definition only.",
        "Categories: " .. table.concat(KEYS, ", ") .. ".",
        "title = rank, office or trade. object = clothing, tool, weapon, building part. measure = money, weight, length, volume. "
            .. "custom = law, tax, ritual, right. jargon = old or rare word. concept = only when nothing else fits.",
        "",
    }
    for i, term in ipairs(terms) do lines[#lines + 1] = i .. ". " .. term.name .. ": " .. first_words(term.about, 110) end
    lines[#lines + 1] = ""
    lines[#lines + 1] = 'Return ONLY JSON, one line for all entries: {"term_categories":{"1":"measure","2":"title"}}'
    return table.concat(lines, "\n")
end

-- Takes the answer in. Returns how many were sorted; the others are marked, and not asked about again
function M.apply(plugin, terms, answer)
    local given = type(answer) == "table" and answer.term_categories
    if type(given) ~= "table" or next(given) == nil or not plugin.book_data then return 0 end
    local ones, count = plugin.book_data.term_categories or {}, 0
    plugin.book_data.term_categories = ones
    for i, term in ipairs(terms) do
        local key = KEY_OF[clean(given[tostring(i)] or given[i])]
        if key and key ~= "lore" then ones[term.key], count = key, count + 1 else ones[term.key] = "-" end
    end
    return count
end

function M.sortInBackground(plugin)
    local ai, document = plugin.ai_helper, plugin.ui and plugin.ui.document
    if plugin._sorting_terms or not document or not ai or not ai.askInBackground then return false end
    if ai.hasApiKey and not ai:hasApiKey() then return false end
    if #M.unsorted(plugin) == 0 then return false end
    plugin._sorting_terms = true
    local UIManager = require("ui/uimanager")
    local file = require("datastorage"):getSettingsDir() .. "/xray/term_categories.json"
    local function gone() return plugin.destroyed or not plugin.ui or plugin.ui.document ~= document end
    local thread = coroutine.create(function()
        while not gone() do
            local terms = M.unsorted(plugin)
            while #terms > PER_REQUEST do table.remove(terms) end
            if #terms == 0 then return end
            local answer, _, message = ai:askInBackground(M.prompt(terms), file, coroutine.yield, gone)
            if gone() then return end
            local before = plugin.book_data.term_categories
            local count = M.apply(plugin, terms, answer)
            plugin:log(("XRayPlugin: %d of %d terms sorted by category%s"):format(count, #terms, message and " (" .. tostring(message) .. ")" or ""))
            if plugin.book_data.term_categories == before and count == 0 then return end
            if plugin.cache_manager then plugin.cache_manager:asyncSaveCache(document.file, plugin.book_data) end
        end
    end)
    local function step()
        local ok, err = coroutine.resume(thread)
        if ok and coroutine.status(thread) ~= "dead" then UIManager:scheduleIn(0.5, step) return end
        plugin._sorting_terms = nil
        if not ok then plugin:log("XRayPlugin: terms not sorted: " .. tostring(err)) end
    end
    step()
    return true
end

return M
