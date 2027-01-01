--[[
    xray_relation_text.lua
    What a link is called on screen. The graph keeps every word the chapters used for it, each with
    the place where it was said; the reader sees two short ones at most, among those reached, and
    what the person is to the other rather than an office they hold.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local RelationLabels = require(plugin_path .. "xray_relation_labels")

local M = {}

local LONGEST = 30 -- characters of one label
local SHOWN = 2

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

local fold_cache, fold_count = {}, 0
local function fold(s)
    local known = fold_cache[s]
    if known then return known end
    local out = RelationLabels.fold(tostring(s or ""))
    if fold_count > 2000 then fold_cache, fold_count = {}, 0 end
    fold_cache[s], fold_count = out, fold_count + 1
    return out
end

-- Words that say what one person is to another. Words of a line mean nearly the same: one is enough.
local MEANINGS = {
    lord = "suzerain suzeraine seigneur maitre maitresse patron patronne chef employeur overlord liege lord master boss employer chief superior superieur commandant commander",
    servant = "serviteur servante valet ecuyer domestique damoiseau suivante page servant squire maid handmaid attendant employee employe",
    vassal = "vassal vassale feal liegeman",
    ally = "allie alliee allies alliees partisan partisane ally supporter partenaire partner",
    enemy = "ennemi ennemie ennemis adversaire enemy foe opponent adversary persecuteur persecutor bourreau",
    rival = "rival rivale rivaux rivals",
    friend = "ami amie amis compagnon compagne camarade friend companion comrade",
    confidant = "confident confidente confidant confidante",
    accomplice = "complice complices accomplice accomplices conspirateur conjure conspirator",
    advisor = "conseiller conseillere advisor adviser counselor counsellor",
    protector = "protecteur protectrice tuteur tutrice gardien gardienne protector guardian guard bodyguard",
    protege = "protege protegee pupille ward protegees",
    creditor = "creancier creanciere creditor",
    debtor = "debiteur debitrice debtor",
    lover = "amant amante amants lover lovers",
    betrothed = "fiance fiancee fiances betrothed",
    mentor = "mentor precepteur preceptrice professeur teacher tutor",
    pupil = "disciple eleve apprenti apprentie pupil student apprentice",
    host = "hote hotesse host hostess",
    guest = "invite invitee guest",
    messenger = "messager messagere emissaire messenger envoy",
    lieutenant = "lieutenant adjoint assistant assistante deputy",
    captor = "geolier geoliere ravisseur jailer captor",
    prisoner = "prisonnier prisonniere captif captive prisoner hostage otage",
    godparent = "parrain marraine godfather godmother",
    godchild = "filleul filleule godson goddaughter godchild",
    colleague = "collegue confrere associe associee colleague associate",
    neighbour = "voisin voisine neighbour neighbor",
    client = "client cliente customer",
    victim = "victime victim",
}
local MEANING_OF = {}
for meaning, words in pairs(MEANINGS) do
    for word in words:gmatch("%S+") do MEANING_OF[word] = meaning end
end
local PHRASES = { ["garde du corps"] = "protector", ["homme de main"] = "accomplice", ["bras droit"] = "lieutenant",
    ["right hand"] = "lieutenant", ["dame de compagnie"] = "servant", ["damoiselle de compagnie"] = "servant" }

-- "Constable of France", "chef de la revolte": an office or a deed, not a tie between two people
local function names_an_office(text)
    local plain = " " .. fold(text) .. " "
    if plain:find(" du ", 1, true) or plain:find(" des ", 1, true) or plain:find(" de la ", 1, true)
        or plain:find(" de l'", 1, true) or plain:find(" of the ", 1, true) then return true end
    return text:find("%sd[e']%s*%u") ~= nil or text:find("%sd’%s*%u") ~= nil or text:find("%sof%s+%u") ~= nil
end

-- 1: only a tie. 2: a tie with a detail. 3: something else. 4: an office
-- Returns also what it means and the word that says it.
local function weigh(text, office_words)
    local plain = fold(text)
    local whole = PHRASES[plain] or MEANING_OF[plain] or RelationLabels.canonical(text)
    if whole then return 1, whole, text end
    if RelationLabels.isKinship(text) then return 1, plain, text end
    if names_an_office(text) then return 4, plain, text end
    for word in text:gmatch("[^%s%-]+") do
        local meaning = MEANING_OF[fold(word)] or RelationLabels.canonical(word)
        if meaning then return 2, meaning, word end
    end
    if office_words and office_words ~= "" and office_words:find(plain, 1, true) then return 4, plain, text end
    return 3, plain, text
end

function M.parts(label)
    local out = {}
    for part in tostring(label or ""):gmatch("[^/]+") do
        part = trim(part)
        if part ~= "" then out[#out + 1] = part end
    end
    return out
end

-- The words the link itself says: those after `own_words` were added from a later place, by its parts
function M.ownWords(asso)
    local list = asso.own_words and M.parts(asso.rela) or {}
    if #list <= (asso.own_words or 0) then return asso.rela end
    return table.concat(list, " / ", 1, asso.own_words)
end

-- "Damoiseau, confident", "suzerain et chef": two words for the same moment
local function pieces(text)
    local out = {}
    for part in (text .. ","):gmatch("([^,;]+)[,;]") do
        part = trim(part)
        local left, right = part:match("^(.-)%s+et%s+(.+)$")
        if not left then left, right = part:match("^(.-)%s+and%s+(.+)$") end
        if left and left ~= "" then
            out[#out + 1], out[#out + 2] = trim(left), trim(right)
        elseif part ~= "" then
            out[#out + 1] = part
        end
    end
    return out
end

local function characters(text)
    local _, count = text:gsub("[^\128-\191]", "")
    return count
end

local function cut(text)
    if characters(text) <= LONGEST then return text end
    local kept
    for word in text:gmatch("%S+") do
        local longer = kept and (kept .. " " .. word) or word
        if kept and characters(longer) > LONGEST then break end
        kept = longer
    end
    -- not "adviser of the"
    local small = { de = 1, du = 1, des = 1, la = 1, le = 1, les = 1, ["et"] = 1, a = 1, au = 1, of = 1, the = 1, ["and"] = 1, to = 1, son = 1, sa = 1 }
    while kept:find("%s") and small[fold(kept:match("(%S+)$"))] do kept = kept:gsub("%s+%S+$", "") end
    return kept
end

-- What a word means, to know that two words say the same tie. Nil for an office or a word we do not know.
function M.meaning(text)
    local rank, meaning = weigh(trim(text))
    return rank <= 2 and meaning or nil
end

-- Does this word still hold here? A link may end, and begin again: aspect.changes, in order, { { gate, ended } }
function M.holds(aspect, reached)
    local holds = true
    for _, change in ipairs(not aspect.kept and aspect.changes or {}) do
        if not reached or reached(change.gate) then holds = not change.ended end
    end
    return holds
end

local function order(gate)
    gate = type(gate) == "table" and gate or {}
    return (tonumber(gate.book_index) or 0) * 1e8 + (tonumber(gate.chapter_index) or 0) * 1e5
        + (tonumber(gate.page_hint or gate.page) or 0)
end

-- aspects: { { text, visible_from, unknown (nobody knows when it was said), kept (the reader's), changes } }
-- opts.reached(gate): has the reader got there; opts.holder: the person the words describe;
-- opts.pair: words for two people together, "brother and sister" stays whole.
function M.short(aspects, opts)
    opts = opts or {}
    local holder = opts.holder
    local office_words = holder and fold(table.concat({ tostring(holder.occupation or ""), tostring(holder.role or "") }, " ")) or nil
    local found, own, dated, over = {}, {}, false, {}
    for index, aspect in ipairs(aspects or {}) do
        if aspect.kept or aspect.reader and M.holds(aspect, opts.reached) and (not opts.reached or opts.reached(aspect.visible_from)) then
            own[#own + 1] = aspect.text
        elseif not M.holds(aspect, opts.reached) then
            over[M.meaning(aspect.text) or ""] = true
        elseif aspect.unknown or not opts.reached or opts.reached(aspect.visible_from) then
            for _, text in ipairs(opts.pair and { aspect.text } or pieces(aspect.text)) do
                local rank, meaning, word = weigh(text, office_words)
                if not aspect.unknown then dated = true end
                found[#found + 1] = { text = text, rank = rank, meaning = meaning, word = word, index = #found,
                    at = order(aspect.visible_from), unknown = aspect.unknown, kin = RelationLabels.isKinship(text) }
            end
        end
    end
    if #own >= SHOWN then return table.concat(own, " / ") end

    -- A word nobody can date may tell what comes later. A family tie was there from the start.
    local best, kept = 9, {}
    for _, item in ipairs(found) do
        if not (item.unknown and dated and not item.kin) then
            kept[#kept + 1] = item
            best = math.min(best, item.rank)
        end
    end
    local by_meaning, list = {}, {}
    for _, item in ipairs(kept) do
        if item.rank == best or (best <= 2 and item.rank <= 2) then
            local same = by_meaning[item.meaning]
            if not same then
                by_meaning[item.meaning] = item
                list[#list + 1] = item
            elseif item.rank < same.rank then
                same.text, same.rank, same.word = item.text, item.rank, item.word
            end
        end
    end
    if #list == 0 then return #own > 0 and table.concat(own, " / ") or nil end
    -- Family first, then what was said last: a link changes as the story goes on
    table.sort(list, function(a, b)
        if a.kin ~= b.kin then return a.kin end
        if a.at ~= b.at then return a.at > b.at end
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.index < b.index
    end)
    local room = (best <= 2 and SHOWN or 1) - #own
    local chosen = {}
    for i = 1, math.min(room, #list) do chosen[i] = list[i] end
    table.sort(chosen, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.index < b.index
    end)
    local total = 0
    for _, item in ipairs(chosen) do total = total + characters(item.text) end
    for _, item in ipairs(chosen) do
        local text = cut(item.text)
        -- "former political ally" is not an ally once that word has ended
        if item.rank == 2 and total > LONGEST and not over[item.meaning] then text = item.word end
        own[#own + 1] = text
    end
    return table.concat(own, " / ")
end

return M
