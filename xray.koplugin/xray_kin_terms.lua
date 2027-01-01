-- The word for how two people are related, worked out from the way between them in the family tree.
--
-- Only marriages, parents and siblings are recorded; everything else follows from them. The rules
-- and the words are those of the website (public/kin-terms.js, public/kinship.js): change both.
--
-- Steps go from the first person to the second: "child" means the first is a parent of the next
-- one, "parent" that they are their child, then "sibling", "half" (half-sibling) and "spouse".
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local RelationLabels = require(plugin_path .. "xray_relation_labels")

local M = {}

local MAX_STEPS = 6 -- longer ways never fit in the words below
local MAX_PARTS = 3

-- man, woman, not known
local WORDS = {
    en = {
        spouse = { "husband", "wife", "spouse" }, parent = { "father", "mother", "parent" }, child = { "son", "daughter", "child" },
        sibling = { "brother", "sister", "sibling" }, half = { "half-brother", "half-sister", "half-sibling" },
        stepSibling = { "stepbrother", "stepsister", "stepsibling" }, stepParent = { "stepfather", "stepmother", "step-parent" },
        stepChild = { "stepson", "stepdaughter", "stepchild" }, parentInLaw = { "father-in-law", "mother-in-law", "parent-in-law" },
        childInLaw = { "son-in-law", "daughter-in-law", "child-in-law" }, siblingInLaw = { "brother-in-law", "sister-in-law", "sibling-in-law" },
        uncle = { "uncle", "aunt", "uncle/aunt" }, nephew = { "nephew", "niece", "nephew/niece" }, cousin = { "cousin", "cousin", "cousin" },
        distantCousin = { "distant cousin", "distant cousin", "distant cousin" },
        distant = { "distant relative by marriage", "distant relative by marriage", "distant relative by marriage" },
    },
    fr = {
        spouse = { "époux", "épouse", "époux/épouse" }, parent = { "père", "mère", "parent" }, child = { "fils", "fille", "enfant" },
        sibling = { "frère", "sœur", "frère/sœur" }, half = { "demi-frère", "demi-sœur", "demi-frère/demi-sœur" },
        stepSibling = { "quasi-frère", "quasi-sœur", "quasi-frère/quasi-sœur" }, stepParent = { "beau-père", "belle-mère", "beau-parent" },
        stepChild = { "beau-fils", "belle-fille", "beau-fils/belle-fille" }, parentInLaw = { "beau-père", "belle-mère", "beau-parent" },
        childInLaw = { "gendre", "belle-fille", "gendre/belle-fille" }, siblingInLaw = { "beau-frère", "belle-sœur", "beau-frère/belle-sœur" },
        uncle = { "oncle", "tante", "oncle/tante" }, nephew = { "neveu", "nièce", "neveu/nièce" }, cousin = { "cousin", "cousine", "cousin(e)" },
        distantCousin = { "cousin éloigné", "cousine éloignée", "cousin(e) éloigné(e)" },
        distant = { "parent éloigné par alliance", "parente éloignée par alliance", "parent(e) éloigné(e) par alliance" },
    },
    es = {
        spouse = { "esposo", "esposa", "cónyuge" }, parent = { "padre", "madre", "progenitor/a" }, child = { "hijo", "hija", "hijo/a" },
        sibling = { "hermano", "hermana", "hermano/a" }, half = { "medio hermano", "media hermana", "medio/a hermano/a" },
        stepSibling = { "hermanastro", "hermanastra", "hermanastro/a" }, stepParent = { "padrastro", "madrastra", "padrastro/madrastra" },
        stepChild = { "hijastro", "hijastra", "hijastro/a" }, parentInLaw = { "suegro", "suegra", "suegro/a" },
        childInLaw = { "yerno", "nuera", "yerno/nuera" }, siblingInLaw = { "cuñado", "cuñada", "cuñado/a" },
        uncle = { "tío", "tía", "tío/a" }, nephew = { "sobrino", "sobrina", "sobrino/a" }, cousin = { "primo", "prima", "primo/a" },
        distantCousin = { "primo lejano", "prima lejana", "primo/a lejano/a" },
        distant = { "pariente lejano político", "pariente lejana política", "pariente lejano/a político/a" },
    },
}
local BY_MARRIAGE = { en = " by marriage", fr = " par alliance", es = " por matrimonio" }

local function pick(words, sex) return words[sex == "m" and 1 or sex == "f" and 2 or 3] end
local function both(sex, man, woman) return sex == "m" and man or sex == "f" and woman or man .. "/" .. woman end
local function spanish(stems, last)
    return function(n, sex)
        local stem = stems[n - 1] or last
        if not stem then return nil end
        return sex and both(sex, stem .. "o", stem .. "a") or stem .. "o/a"
    end
end
local es_up, es_down = spanish({ "abuel", "bisabuel", "tatarabuel" }), spanish({ "niet", "bisniet", "tataraniet" })
local es_uncle, es_nephew = spanish({ "abuel", "bisabuel", "tatarabuel" }, "tatarabuel"), spanish({ "niet", "bisniet", "tataraniet" }, "tataraniet")

-- Words for relations that go further back: n is 1 for the closest one.
local FURTHER = {
    ancestor = {
        en = function(n, sex) return ("great-"):rep(n - 2) .. (sex and both(sex, "grandfather", "grandmother") or "grandparent") end,
        fr = function(n, sex) return ("arrière-"):rep(n - 2) .. (sex and both(sex, "grand-père", "grand-mère") or "grand-parent") end,
        es = function(n, sex) return es_up(n, sex) or both(sex, "antepasado", "antepasada") end,
    },
    descendant = {
        en = function(n, sex) return ("great-"):rep(n - 2) .. (sex and both(sex, "grandson", "granddaughter") or "grandchild") end,
        fr = function(n, sex) return ("arrière-"):rep(n - 2) .. (sex and both(sex, "petit-fils", "petite-fille") or "petit-enfant") end,
        es = function(n, sex) return es_down(n, sex) or "descendiente" end,
    },
    uncle = {
        en = function(n, sex) local g = ("great-"):rep(n - 1) return both(sex, g .. "uncle", g .. "aunt") end,
        fr = function(n, sex) local g = ("arrière-"):rep(n - 2) return both(sex, g .. "grand-oncle", g .. "grand-tante") end,
        es = function(n, sex) return both(sex, "tío " .. es_uncle(n, "m"), "tía " .. es_uncle(n, "f")) end,
    },
    nephew = {
        en = function(n, sex) local g = ("great-"):rep(n - 1) return both(sex, g .. "nephew", g .. "niece") end,
        fr = function(n, sex) local g = ("arrière-"):rep(n - 2) return both(sex, g .. "petit-neveu", g .. "petite-nièce") end,
        es = function(n, sex) return both(sex, "sobrino " .. es_nephew(n, "m"), "sobrina " .. es_nephew(n, "f")) end,
    },
}

local IN_LAW = { parentInLaw = "parent", childInLaw = "child", siblingInLaw = "sibling" }

local function word_for(term, sex, lang, full_lang)
    local text
    if term.kind == "ancestor" or term.kind == "descendant" then
        if term.n == 1 then text = pick(WORDS[lang][term.kind == "ancestor" and "parent" or "child"], sex)
        else text = FURTHER[term.kind][lang](term.n, sex) end
    elseif (term.n or 1) > 1 then
        text = FURTHER[term.kind][lang](term.n, sex)
    else
        -- The plugin has in-law words in more languages than the website
        local own = lang ~= full_lang and IN_LAW[term.kind]
        text = own and RelationLabels.inLawLabel(own, full_lang, sex and sex:upper()) or pick(WORDS[lang][term.kind], sex)
    end
    return term.married and text .. BY_MARRIAGE[lang] or text
end

-- Relation by blood of a way without any marriage
local function blood(steps)
    local up, down, half = 0, 0, false
    for _, step in ipairs(steps) do
        if step == "parent" and down == 0 then up = up + 1
        elseif step == "child" then down = down + 1
        elseif (step == "sibling" or step == "half") and down == 0 then
            up, down, half = up + 1, down + 1, step == "half"
        else return nil end
    end
    if up == 0 then return { kind = "ancestor", n = down } end
    if down == 0 then return { kind = "descendant", n = up } end
    if up == 1 and down == 1 then return { kind = half and "half" or "sibling" } end
    if up == 1 then return { kind = "uncle", n = down - 1 } end
    if down == 1 then return { kind = "nephew", n = up - 1 } end
    return { kind = (up == 2 and down == 2) and "cousin" or "distantCousin" }
end

-- The wife of someone's father may be the mother, when no mother is recorded. She is then
-- "the wife of the father", neither mother nor stepmother.
local function doubtful(path, steps, parent_count)
    for i, step in ipairs(steps) do
        if step == "spouse" then
            if steps[i + 1] == "child" and parent_count(path[i + 2]) < 2 then return true end
            if steps[i - 1] == "parent" and parent_count(path[i - 1]) < 2 then return true end
        end
    end
    return false
end

local KNOWN = {
    ["child.spouse"] = "parentInLaw", ["spouse.parent"] = "childInLaw",
    ["sibling.spouse"] = "siblingInLaw", ["spouse.sibling"] = "siblingInLaw", ["spouse.sibling.spouse"] = "siblingInLaw",
    ["spouse.child"] = "stepParent", ["parent.spouse"] = "stepChild", ["parent.spouse.child"] = "stepSibling",
}

local function slice(list, first, last)
    local out = {}
    for i = first, last do out[#out + 1] = list[i] end
    return out
end

-- One word for the whole way, or nil
local function single(path, steps, parent_count)
    local plain, married = {}, false
    for i, step in ipairs(steps) do
        plain[i] = step == "half" and "sibling" or step
        married = married or step == "spouse"
    end
    if #steps == 0 then return nil end
    if not married then return blood(steps) end
    if #steps == 1 then return { kind = "spouse" } end
    if doubtful(path, steps, parent_count) then return nil end
    local known = KNOWN[table.concat(plain, ".")]
    if known then return { kind = known } end
    -- The husband of an aunt, the nephew of a wife: the word of the blood relation, by marriage
    local first = steps[1] == "spouse"
    if first == (steps[#steps] == "spouse") then return nil end
    local rest = first and slice(steps, 2, #steps) or slice(steps, 1, #steps - 1)
    for _, step in ipairs(rest) do if step == "spouse" then return nil end end
    local base = blood(rest)
    if not base or base.kind == "sibling" or base.kind == "half" then return nil end
    if (base.kind == "ancestor" or base.kind == "descendant") and base.n < 2 then return nil end
    base.married = true
    return base
end

-- The way cut into as few words as possible: "brother of the wife of the cousin"
local function parts(path, steps, parent_count)
    local best = { [0] = {} }
    for last = 1, #steps do
        for first = 0, last - 1 do
            if best[first] and not (best[last] and #best[last] <= #best[first] + 1) then
                local term = single(slice(path, first + 1, last + 1), slice(steps, first + 1, last), parent_count)
                if term and (not term.married or (first == 0 and last == #steps)) then
                    local list = slice(best[first], 1, #best[first])
                    list[#list + 1] = { term = term, id = path[first + 1] }
                    best[last] = list
                end
            end
        end
    end
    return best[#steps]
end

local function of_the(word, sex, lang)
    if lang == "en" then return " of the " .. word end
    if lang == "es" then return (sex == "f" and " de la " or " del ") .. word end
    if utils.nameKey(word):match("^[aeiou]") or word:match("^é") or word:match("^œ") then return " de l’" .. word end
    return (sex == "f" and " de la " or " du ") .. word
end

-- What the first person of `way.path` is to the last one: { text, kind, n, married }. `kind` is
-- "compound" when it takes several words, "distant" when it would take too many.
-- about: { sexOf = id -> "m" | "f" | nil, parentCount = id -> number, lang }
function M.describe(way, about)
    local lang = WORDS[about.lang] and about.lang or "en"
    local words = parts(way.path, way.steps, about.parentCount)
    if not words or #words == 0 or #words > MAX_PARTS then
        return { kind = "distant", text = pick(WORDS[lang].distant, about.sexOf(way.path[1])) }
    end
    local text = ""
    for i, part in ipairs(words) do
        local sex = about.sexOf(part.id)
        local word = word_for(part.term, sex, lang, about.lang)
        text = text .. (i == 1 and word or of_the(word, sex, lang))
    end
    if #words > 1 then return { kind = "compound", text = text } end
    local term = words[1].term
    return { kind = term.kind, n = term.n, married = term.married, text = text }
end

-- ── the way between two people ───────────────────────────────────────────────

local function count(map)
    local n = 0
    for _ in pairs(map or {}) do n = n + 1 end
    return n
end

function M.parentCount(index, id) return count(index.parents[id]) end

-- One parent in common while each has another one on record
function M.isHalf(index, a, b)
    local pa, pb, shared = index.parents[a] or {}, index.parents[b] or {}, 0
    for id in pairs(pa) do if pb[id] then shared = shared + 1 end end
    return shared == 1 and count(pa) >= 2 and count(pb) >= 2
end

-- `index`: see SeriesGraph:buildKinIndex, so only what the reader may know.
-- id -> { path, steps }, the shortest way through blood and marriages
function M.waysFrom(index, from)
    local moves = { { "child", index.children }, { "parent", index.parents }, { "sibling", index.siblings }, { "spouse", index.spouses } }
    local found, level = { [from] = { id = from } }, { from }
    for _ = 1, MAX_STEPS do
        local reached = {}
        for _, id in ipairs(level) do
            for _, move in ipairs(moves) do
                for other in utils.sortedPairs(move[2][id] or {}) do
                    if not found[other] then
                        found[other] = { id = other, step = move[1], from = found[id] }
                        reached[#reached + 1] = other
                    end
                end
            end
        end
        level = reached
    end
    local ways = {}
    for id, entry in pairs(found) do
        if id ~= from then
            local path, steps, here = {}, {}, entry
            while here do
                table.insert(path, 1, here.id)
                if here.step then table.insert(steps, 1, here.step) end
                here = here.from
            end
            -- A sibling met through a parent is one step
            local short_path, short_steps = { path[1] }, {}
            for i, step in ipairs(steps) do
                if step == "child" and short_steps[#short_steps] == "parent" then
                    table.remove(short_path)
                    table.remove(short_steps)
                    step = "sibling"
                end
                if step == "sibling" and M.isHalf(index, short_path[#short_path], path[i + 1]) then step = "half" end
                table.insert(short_path, path[i + 1])
                table.insert(short_steps, step)
            end
            ways[id] = { path = short_path, steps = short_steps }
        end
    end
    return ways
end

local BACK = { child = "parent", parent = "child" }
function M.reverse(way)
    local out = { path = {}, steps = {} }
    for i = #way.path, 1, -1 do table.insert(out.path, way.path[i]) end
    for i = #way.steps, 1, -1 do table.insert(out.steps, BACK[way.steps[i]] or way.steps[i]) end
    return out
end

function M.hasMarriage(way)
    for _, step in ipairs(way.steps) do if step == "spouse" then return true end end
    return false
end

-- ── words written by the AI or by hand ───────────────────────────────────────

local function fold(text)
    return (utils.nameKey(tostring(text or "")):gsub("œ", "oe"):gsub("[%s%p]+", " "):gsub("^ ", ""):gsub(" $", ""))
end
local FAMILY = { parent = "ancestor", child = "descendant", distantCousin = "cousin", half = "sibling" }
local kinds_by_word
local function kinds_of(word)
    if not kinds_by_word then
        kinds_by_word = {}
        local function add(kind, text)
            local key = fold(text)
            kinds_by_word[key] = kinds_by_word[key] or {}
            kinds_by_word[key][FAMILY[kind] or kind] = true
        end
        for lang, words in pairs(WORDS) do
            for kind, list in pairs(words) do for _, text in ipairs(list) do add(kind, text) end end
            for kind, by_lang in pairs(FURTHER) do
                for n = 2, 3 do
                    add(kind, by_lang[lang](n, "m"))
                    add(kind, by_lang[lang](n, "f"))
                    add(kind, by_lang[lang](n))
                end
            end
        end
        for kind, own in pairs(IN_LAW) do
            for _, lang in ipairs({ "de", "it", "pt_br", "nl" }) do
                add(kind, RelationLabels.inLawLabel(own, lang, "M"))
                add(kind, RelationLabels.inLawLabel(own, lang, "F"))
            end
        end
        for text, kind in pairs({ ["beaux-frères"] = "siblingInLaw", ["belles-sœurs"] = "siblingInLaw", ["brothers-in-law"] = "siblingInLaw",
            ["sisters-in-law"] = "siblingInLaw", ["cuñados"] = "siblingInLaw", ["cousins"] = "cousin", ["cousines"] = "cousin" }) do
            add(kind, text)
        end
    end
    return kinds_by_word[fold(word)]
end

-- Whether a written word ("Uncle", "Belle-sœur") says the same as `term`
function M.says(word, term)
    local kinds = term and kinds_of(word)
    return kinds ~= nil and kinds[FAMILY[term.kind] or term.kind] == true
end

-- `label` without what `term` already says: "Rival / Uncle" -> "Rival". Nil when nothing is left.
function M.without(label, term)
    if type(label) ~= "string" then return label end
    local kept, dropped = {}, false
    for part in label:gmatch("[^/]+") do
        part = part:gsub("^%s+", ""):gsub("%s+$", "")
        if M.says(part, term) then dropped = true elseif part ~= "" then table.insert(kept, part) end
    end
    if not dropped then return label end
    return #kept > 0 and table.concat(kept, " / ") or nil
end

return M
