--[[
    xray_corrections.lua
    What a scan may change in what X-Ray already knows.

    1. Every link, new person and correction in an answer needs a passage of the chapter, which
       is looked up in the chapter's text. Without it the item is dropped (checkChapterEvidence).
    2. Corrections that pass are applied and remembered (applyChapterCorrections), or kept for
       later when the chapter is still ahead of the reader (activateReachedCorrections).
    3. The reader's own edits are never touched, and any correction can be reviewed and most of
       them undone (showCorrections).
]]

local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Evidence = require(plugin_path .. "xray_evidence")
local Hindsight = require(plugin_path .. "xray_hindsight")
local Store = require(plugin_path .. "xray_correction_store")
local ReferenceFacts = require(plugin_path .. "xray_reference_facts")
local TextDialog = require(plugin_path .. "xray_text_dialog")

local M = {}

local MAX_KNOWN_LINKS = 90
local key_of = utils.nameKey
local BLOOD = { parent = true, child = true, sibling = true }

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

local function filled(value)
    return type(value) == "string" and value:match("%S") ~= nil
end

local function graph_of(self)
    if not self.loadOrCreateSeriesGraph then return nil end
    local ok, graph, ctx, store = pcall(function() return self:loadOrCreateSeriesGraph() end)
    if not ok or type(graph) ~= "table" or type(graph.people) ~= "table" then return nil end
    return graph, ctx or {}, store or self:getSeriesGraphStore()
end

local function book_of(self)
    return tonumber(self.book_data and (self.book_data.series_index or self.book_data.book_index)) or 1
end

-- The sheet with this name, or the only one with this alias.
local function sheet_named(list, name)
    local key, found = key_of(name), nil
    if key == "" then return nil end
    for _, item in ipairs(list or {}) do
        if key_of(item.name) == key then return item end
    end
    for _, item in ipairs(list or {}) do
        for _, alias in ipairs(item.aliases or {}) do
            if key_of(alias) == key then
                if found and found ~= item then return nil end
                found = item
            end
        end
    end
    return found
end

local function is_before(book, chapter, other_book, other_chapter)
    book, chapter = tonumber(book) or 1, tonumber(chapter) or 0
    other_book, other_chapter = tonumber(other_book) or 1, tonumber(other_chapter) or 0
    return book < other_book or (book == other_book and chapter < other_chapter)
end

-- ── What the AI is told ─────────────────────────────────────────────────────

-- Links already recorded between people named in these chapters. `items` = { { text, chapter_index } }
function M:knownLinksNote(items, book_index)
    local graph, _, store = graph_of(self)
    if not graph then return "" end
    local indexes, text, book, last, first = {}, {}, tonumber(book_index) or book_of(self), 0, nil
    for _, item in ipairs(items or {}) do
        local chapter = tonumber(item.narrative_chapter or item.chapter_index or item.toc_index) or 0
        indexes[chapter] = Evidence.index(item.text)
        last, first = math.max(last, chapter), math.min(first or chapter, chapter)
        table.insert(text, item.text or "")
    end
    local index = Evidence.index(table.concat(text, "\n"))
    local present = {}
    for id, person in pairs(graph.people) do
        if filled(person.name) and Evidence.names(index, person.name, person.aliases) then present[id] = person end
    end
    local lines, from_here = {}, {}
    local function add(link, from, to, record, rela)
        local a, b = present[from], present[to]
        local gate = type(record.visible_from) == "table" and record.visible_from or {}
        if not a or not b or is_before(book, last, gate.book_index, gate.chapter_index) then return end
        local text = ("%s | %s | %s"):format(a.name, link == "other" and ("other: " .. tostring(rela or "?")) or link, b.name)
        local here = tonumber(gate.book_index) == book and indexes[tonumber(gate.chapter_index) or -1]
        if not here then
            table.insert(lines, "- " .. text)
        elseif Evidence.hasQuote(here, record.quote) then
            table.insert(from_here, ("- R%d | %s | proof given: \"%s\""):format(#from_here + 1, text, record.quote))
        else
            table.insert(from_here, ("- R%d | %s | NO PROOF FOUND in this chapter"):format(#from_here + 1, text))
        end
    end
    for _, fam in ipairs(store:familyList(graph)) do
        if fam.husb and fam.wife then add("spouse", fam.husb, fam.wife, fam) end
        for i, child in ipairs(fam.children or {}) do
            local id, record = store:childId(child), type(child) == "table" and child or fam
            if fam.husb then add("parent", fam.husb, id, record) end
            if fam.wife then add("parent", fam.wife, id, record) end
            if not fam.husb and not fam.wife then
                for j = i + 1, #fam.children do add("sibling", id, store:childId(fam.children[j]), record) end
            end
        end
    end
    -- The same link is often stored from both sides: show it once.
    local shown = {}
    for _, asso in ipairs(graph.associations or {}) do
        local back = shown[asso.to .. "|" .. asso.from]
        -- As the chapters before these left it
        local words = store:standingWords(asso, { book_index = book, chapter_index = first and first - 1 })
        if words and not (back and (back[key_of(asso.to_role)] or back[key_of(asso.rela)] or back["> " .. key_of(asso.rela)])) then
            add("other", asso.from, asso.to, asso, words .. (filled(asso.to_role) and " (the second is to the first: " .. asso.to_role .. ")" or ""))
        end
        local key = asso.from .. "|" .. asso.to
        shown[key] = shown[key] or {}
        shown[key][key_of(asso.rela)] = true
        if filled(asso.to_role) then shown[key]["> " .. key_of(asso.to_role)] = true end
    end
    if #lines + #from_here == 0 then return "" end
    while #lines > MAX_KNOWN_LINKS do table.remove(lines) end
    local note = "KNOWN LINKS BETWEEN PEOPLE NAMED HERE (first person | link | second person; `parent` means the first is the parent; for `other`, the words say what the first is to the second):\n"
        .. table.concat(lines, "\n")
    if #from_here > 0 then
        note = note .. "\n\nLINKS TO REVIEW (an earlier scan of this same text returned them; it made mistakes):\n"
            .. table.concat(from_here, "\n")
            .. "\nAdd `link_review` with one entry for EACH of them: {\"id\":\"R1\",\"right\":true} or {\"id\":\"R1\",\"right\":false}."
            .. "\nA link is right only when the text shows exactly that degree or role, between exactly these two people, in that direction."
            .. " A link that is only worded differently, or that the text also states elsewhere, is right."
            .. " Every link that is not right also needs a remove_link in `corrections`, and the right link in `relations` when the text gives it."
    end
    return note
end

-- ── Checking an answer ──────────────────────────────────────────────────────

local LINK_KINDS = { parent = "parent", child = "child", spouse = "spouse", sibling = "sibling", other = "other", asso = "other" }

local function relation_kind(item)
    if tostring(item.kind or ""):upper() == "ASSO" then return "other" end
    return LINK_KINDS[tostring(item.type or item.rela or ""):lower()] or "other"
end

-- Turns one raw correction into an entry, or returns nil and why not.
local function read_correction(self, raw, index, at, graph, store)
    if type(raw) ~= "table" then return nil, "not an object" end
    local proven = Evidence.hasQuote(index, raw.quote)
    local entry = { quote = filled(raw.quote) and raw.quote or nil, reason = filled(raw.reason) and raw.reason or nil,
        book_index = at.book_index, chapter_index = at.chapter_index, at = os.time() }
    local function person(name) return graph and filled(name) and store:findPersonByName(graph, name) or nil end

    if raw.type == "remove_link" then
        local link = LINK_KINDS[tostring(raw.link or ""):lower()]
        local from, to = person(raw.from), person(raw.to)
        if not link or not from or not to or from == to then return nil, "unknown link or people" end
        if link == "child" then link, from, to = "parent", to, from end
        if store:isPairEdited(graph, from.id, to.id) then return nil, "edited by the reader" end
        local rela = link == "other" and filled(raw.rela) and raw.rela:gsub("%s*%(the second is.*$", "") or nil
        local known
        for _, item in ipairs(store:linksBetween(graph, from.id, to.id)) do
            local fits = item.link == link and (link ~= "parent" or item.from == from.id)
                and (not rela or key_of(item.rela) == key_of(rela))
            if fits then known = known or item end
        end
        if not known then return nil, "no such link" end
        local gate = known.visible_from or {}
        -- A link this very chapter was said to state, and does not, needs no counter-proof.
        local baseless = tonumber(gate.book_index) == at.book_index and tonumber(gate.chapter_index) == at.chapter_index
            and not Evidence.hasQuote(index, known.quote)
        if not proven and not baseless then return nil, "proof not found in the chapter" end
        entry.kind, entry.link, entry.rela = "link", link, rela
        entry.from, entry.to, entry.from_id, entry.to_id = from.name, to.name, from.id, to.id
        entry.old_quote, entry.old_book, entry.old_chapter = known.quote, tonumber(gate.book_index), tonumber(gate.chapter_index)
        return entry
    end

    if not proven then return nil, "proof not found in the chapter" end
    local all = self.duplicateScanList and self:duplicateScanList(self.characters or {}, "characters") or self.characters or {}
    local sheet = sheet_named(all, raw.name)
    if not sheet then return nil, "unknown person" end
    entry.name = sheet.name
    local facts = ReferenceFacts.forSeries(at.slug)
    local verified = facts and facts.by_name[key_of(sheet.name)]

    if raw.type == "remove_alias" then
        if not filled(raw.alias) or key_of(raw.alias) == key_of(sheet.name) then return nil, "not an alias" end
        local has = false
        for _, alias in ipairs(sheet.aliases or {}) do has = has or key_of(alias) == key_of(raw.alias) end
        if not has then return nil, "no such alias" end
        if Store.pinned(sheet, "aliases") then return nil, "edited by the reader" end
        entry.kind, entry.alias = "alias", raw.alias
        entry.belongs_to = filled(raw.belongs_to) and raw.belongs_to or nil
        return entry
    elseif raw.type == "same_person" then
        local other = sheet_named(all, raw.other)
        if not other or other == sheet then return nil, "unknown second person" end
        if not Evidence.names(index, sheet.name, sheet.aliases) or not Evidence.names(index, other.name, other.aliases) then
            return nil, "the chapter does not name both"
        end
        if utils.isOtherNumber(sheet.name, other.name) then return nil, "different rulers" end
        local g1, g2 = utils.genderKey(sheet.gender), utils.genderKey(other.gender)
        if g1 and g2 and g1 ~= g2 then return nil, "different genders" end
        local b1, b2 = tostring(sheet.birth_date or ""):match("%d%d%d+"), tostring(other.birth_date or ""):match("%d%d%d+")
        if b1 and b2 and b1 ~= b2 and not sheet.birth_estimated and not other.birth_estimated then return nil, "different birth dates" end
        if self.isPairRejected and self:isPairRejected(sheet, other) then return nil, "refused by the reader" end
        if verified and facts.by_name[key_of(other.name)] and facts.by_name[key_of(other.name)] ~= verified then
            return nil, "verified as two people"
        end
        local a, b = person(sheet.name), person(other.name)
        for _, item in ipairs(a and b and a ~= b and store:linksBetween(graph, a.id, b.id) or {}) do
            if item.link ~= "other" then return nil, "they are relatives" end
        end
        entry.kind, entry.other = "merge", other.name
        return entry
    elseif raw.type == "not_a_person" then
        if verified or sheet.user_edits or sheet.pins then return nil, "edited by the reader" end
        local gate = type(sheet.visible_from) == "table" and sheet.visible_from or {}
        local only_here = tonumber(gate.chapter_index) == at.chapter_index and sheet.source ~= "series_prior" and sheet.source ~= "series_graph"
        for _, state in ipairs(sheet.states or {}) do
            only_here = only_here and tonumber(state.chapter_index) == at.chapter_index
        end
        if not only_here then return nil, "other chapters know this person" end
        entry.kind = "delete"
        return entry
    elseif raw.type == "fix_fact" then
        if not Store.FACT_FIELDS[raw.field] or not filled(raw.value) then return nil, "unknown field" end
        if verified and ((raw.field == "birth_date" and verified.birth ~= nil) or (verified.fields and verified.fields[raw.field])) then
            return nil, "verified fact"
        end
        if Store.pinned(sheet, raw.field) then return nil, "edited by the reader" end
        if raw.field:find("_date", 1, true) and not (raw.value:match("^%d%d%d%d?$") or raw.value:match("^%d%d%d%d?%-%d%d?%-?%d*$")
            or raw.value:match("^ABT %d%d%d%d?$")) then
            return nil, "not a date"
        end
        if key_of(sheet[raw.field]) == key_of(raw.value) then return nil, "already so" end
        entry.kind, entry.field, entry.value = "fact", raw.field, raw.value
        entry.old = filled(sheet[raw.field]) and sheet[raw.field] or nil
        return entry
    end
    return nil, "unknown correction"
end

-- Drops from `delta` what the chapter does not prove. `index` comes from Evidence.index.
function M:checkChapterEvidence(delta, index, chapter_index, book_index)
    if type(delta) ~= "table" or type(index) ~= "string" then return end
    local graph, ctx, store = graph_of(self)
    local at = { book_index = tonumber(book_index) or book_of(self), chapter_index = tonumber(chapter_index), slug = ctx and ctx.slug }
    local stats = { links = 0, people = 0, corrections = 0 }
    local function reject(kind, what, why)
        stats[kind] = stats[kind] + 1
        if self.log then self:log(("XRayPlugin: Not kept, %s: %s"):format(why, what)) end
    end

    -- The log does not repeat what was left out: the reader may open it
    local early = Hindsight.clean(delta, index, function(what, why)
        if self.log then self:log(("XRayPlugin: Not kept, %s: %s"):format(why, what)) end
    end)
    stats.early = early
    require(plugin_path .. "xray_told").mark(delta, index)

    local corrections, dropped = {}, {}
    for _, raw in ipairs(type(delta.corrections) == "table" and delta.corrections or {}) do
        local entry, why = read_correction(self, raw, index, at, graph, store)
        if entry then
            table.insert(corrections, entry)
            if entry.kind == "link" then table.insert(dropped, entry) end
        else
            local what = type(raw) == "table" and table.concat({ tostring(raw.type), tostring(raw.name or raw.from), tostring(raw.other or raw.alias or raw.to or raw.value or "") }, " / ") or "?"
            reject("corrections", "correction " .. what, why)
        end
    end
    delta.corrections = corrections

    for _, field in ipairs({ "new_characters", "character_state_updates" }) do
        local kept = {}
        for _, person in ipairs(type(delta[field]) == "table" and delta[field] or {}) do
            if type(person) == "table" and filled(person.name) then
                if sheet_named(self.characters, person.name) or Evidence.names(index, person.name, person.aliases)
                    or Evidence.hasQuote(index, person.evidence) then
                    table.insert(kept, person)
                else
                    reject("people", "person " .. person.name, "not named in the chapter")
                end
            end
        end
        if delta[field] then delta[field] = kept end
    end

    local function aliases_of(name)
        for _, list in ipairs({ self.characters or {}, delta.new_characters or {} }) do
            local sheet = sheet_named(list, name)
            if sheet then return sheet.aliases end
        end
    end
    -- `rela`: an uncle who turns out to be a great-uncle has "other" removed and "other" added.
    local function removed_here(link, from, to, rela)
        for _, entry in ipairs(dropped) do
            local same = entry.from_id == from and entry.to_id == to
            local flipped = entry.from_id == to and entry.to_id == from
            local same_text = link ~= "other" or not entry.rela or key_of(entry.rela) == key_of(rela)
            if entry.link == link and same_text and (same or (flipped and link ~= "parent")) then return true end
        end
        return false
    end
    local relations = {}
    for _, item in ipairs(type(delta.relations) == "table" and delta.relations or {}) do
        local from, to = type(item) == "table" and item.from, type(item) == "table" and item.to
        if filled(from) and filled(to) then
            local what, why = from .. " — " .. tostring(item.type or item.from_role or "?") .. " — " .. to, nil
            if not Evidence.hasQuote(index, item.quote) then
                why = "proof not found in the chapter"
            elseif not Evidence.names(index, from, aliases_of(from)) and not Evidence.names(index, to, aliases_of(to)) then
                why = "neither person is named in the chapter"
            elseif graph then
                local a, b = store:findPersonByName(graph, from), store:findPersonByName(graph, to)
                local kind = relation_kind(item)
                if a and b and a ~= b then
                    if kind == "child" then a, b, kind = b, a, "parent" end
                    if removed_here(kind, a.id, b.id, item.from_role or item.rela) then why = "the same answer says it is wrong" end
                    if not why and (BLOOD[kind] or kind == "spouse") then
                        for _, known in ipairs(store:linksBetween(graph, a.id, b.id)) do
                            local agrees = known.link == kind and (kind ~= "parent" or known.from == a.id)
                            if known.link ~= "other" and not agrees and not removed_here(known.link, known.from, known.to) then
                                why = "contradicts a known link that was not corrected"
                            end
                        end
                    end
                    if not why and kind == "parent" then
                        local parents = {}
                        for _, fam in ipairs(store:familyList(graph)) do
                            for _, child in ipairs(fam.children or {}) do
                                if store:childId(child) == b.id then
                                    for _, id in ipairs({ fam.husb or false, fam.wife or false }) do
                                        if id and id ~= a.id and not removed_here("parent", id, b.id) then parents[id] = true end
                                    end
                                end
                            end
                        end
                        local count = 0
                        for _ in pairs(parents) do count = count + 1 end
                        if count >= 2 then why = "two other parents are already known" end
                    end
                end
            end
            if why then reject("links", what, why) else table.insert(relations, item) end
        end
    end
    if delta.relations then delta.relations = relations end
    local stored = self.book_data and self.book_data.chapter_relations
    self:keepEarlierProvenRelations(delta, index, type(stored) == "table" and stored[tostring(at.book_index) .. ":" .. tostring(at.chapter_index)])
    if self.log and (stats.links + stats.people + stats.corrections + #corrections) > 0 then
        self:log(("XRayPlugin: Evidence check, chapter %s: kept %d links and %d corrections; dropped %d links, %d people, %d corrections.")
            :format(tostring(chapter_index), #relations, #corrections, stats.links, stats.people, stats.corrections))
    end
    return stats
end

-- ── Applying ────────────────────────────────────────────────────────────────

local function merge_sheets(self, entry)
    local list = self.characters
    if type(list) ~= "table" or not self.mergeForGood then return false end
    local all = self.duplicateScanList and self:duplicateScanList(list, "characters") or list
    local keep, other = sheet_named(all, entry.name), sheet_named(all, entry.other)
    if not keep or not other or keep == other then return false end
    return self:mergeForGood(list, "characters", keep, other) and true or false
end

-- Like a deletion by the reader: it can be restored under Deleted Entries.
local function delete_sheet(self, entry, graph, store)
    for i, sheet in ipairs(self.characters or {}) do
        if key_of(sheet.name) == key_of(entry.name) then
            table.remove(self.characters, i)
            self.book_data = self.book_data or {}
            self.book_data.deleted_entities = self.book_data.deleted_entities or {}
            local aliases = {}
            for _, alias in ipairs(sheet.aliases or {}) do table.insert(aliases, alias) end
            table.insert(self.book_data.deleted_entities, {
                category = "characters", name = sheet.name, aliases = aliases, entity = sheet,
                story_id = sheet.story_id, story_title = sheet.story_title,
            })
            local person = graph and store:findPersonByPrimaryName(graph, sheet.name)
            if person then store:removePerson(graph, person.id) end
            return true
        end
    end
    return false
end

local function run(self, entry, graph, store)
    if entry.kind == "merge" then return merge_sheets(self, entry) end
    if entry.kind == "delete" then return delete_sheet(self, entry, graph, store) end
    Store.applyToPeople({ entry }, self.characters)
    if graph then Store.applyToGraph({ entry }, graph, store) end
    return true
end

-- The links an earlier scan of this chapter stored, plus those of this one. Each scan finds a
-- few that another misses, so one that still has its proof here is only dropped by a correction.
function M:keepEarlierProvenRelations(delta, index, earlier)
    if type(delta) ~= "table" or type(delta.relations) ~= "table" or type(index) ~= "string" then return end
    local function pair(item)
        local a, b = key_of(item.from), key_of(item.to)
        return a < b and a .. "|" .. b or b .. "|" .. a
    end
    local settled = {}
    for _, item in ipairs(delta.relations) do settled[pair(item)] = true end
    for _, entry in ipairs(delta.corrections or {}) do
        if entry.kind == "link" then settled[pair(entry)] = true end
    end
    for _, item in ipairs(earlier or {}) do
        if type(item) == "table" and filled(item.from) and filled(item.to) and not settled[pair(item)]
            and Evidence.hasQuote(index, item.quote) then
            table.insert(delta.relations, item)
        end
    end
end

-- `delta` went through checkChapterEvidence. Returns how many corrections were made now.
function M:applyChapterCorrections(delta, book_index, chapter_index)
    local graph, ctx, store = graph_of(self)
    if not graph or type(delta) ~= "table" or not ctx.slug then return 0 end
    local ahead = not ctx.full_book and is_before(ctx.book_index, ctx.chapter_index, book_index, chapter_index)
    local list, made = Store.load(ctx.slug), 0

    -- A link the text proves after all: an earlier correction no longer holds.
    local lifted = false
    for _, item in ipairs(delta.relations or {}) do
        local kind, from, to = relation_kind(item), item.from, item.to
        if kind == "child" then kind, from, to = "parent", to, from end
        local a, b = store:findPersonByName(graph, from), store:findPersonByName(graph, to)
        for _, entry in ipairs(a and b and list or {}) do
            if entry.kind == "link" and entry.link == kind and not entry.undone and not entry.lifted
                and Store.same(entry, { kind = "link", link = kind, from = a.name, to = b.name, rela = entry.rela })
                and (kind ~= "other" or key_of(entry.rela) == key_of(item.from_role or item.rela)) then
                entry.lifted, lifted = true, true
            end
        end
    end
    if lifted then Store.save(ctx.slug, list) end

    for _, entry in ipairs(delta.corrections or {}) do
        if entry.kind then
            entry.pending = ahead or nil
            local known = Store.find(list, entry)
            if not (known and known.undone) and not Store.wasRefused(list, entry) and (ahead or run(self, entry, graph, store)) and Store.add(ctx.slug, entry) then
                if not ahead then
                    made = made + 1
                    if self.log then self:log("XRayPlugin: Corrected: " .. self:describeCorrection(entry)) end
                end
            end
        end
    end
    delta.corrections = nil
    self._scan_corrections = (self._scan_corrections or 0) + made
    return made
end

-- The reader reached a new chapter: corrections found there earlier can be made now.
function M:activateReachedCorrections()
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    if not ctx.slug then return 0 end
    local list, reached = Store.load(ctx.slug), {}
    for _, entry in ipairs(list) do
        if entry.pending and (ctx.full_book or not is_before(ctx.book_index, ctx.chapter_index, entry.book_index, entry.chapter_index)) then
            table.insert(reached, entry)
        end
    end
    if #reached == 0 then return 0 end
    local graph, _, store = graph_of(self)
    if not graph then return 0 end
    for _, entry in ipairs(reached) do
        entry.pending = nil
        if not run(self, entry, graph, store) then entry.lifted = true end -- no longer applies
    end
    Store.save(ctx.slug, list)
    store:save(ctx.slug, graph)
    if self.checkpointHorizonScan then pcall(function() self:checkpointHorizonScan() end) end
    return #reached
end

-- ── Reviewing ───────────────────────────────────────────────────────────────

function M:describeCorrection(entry)
    if entry.kind == "link" then
        local link = entry.link == "other" and (entry.rela or t(self, "correction_link_other", "link"))
            or t(self, "correction_link_" .. entry.link, entry.link)
        return t(self, "correction_link", "Wrong link removed: %s — %s — %s"):format(entry.from, link, entry.to)
    elseif entry.kind == "alias" then
        local text = t(self, "correction_alias", "“%s” is not another name of %s"):format(entry.alias, entry.name)
        if entry.belongs_to then text = text .. " → " .. entry.belongs_to end
        return text
    elseif entry.kind == "fact" then
        return ("%s: %s → %s"):format(entry.name, entry.old or "—", entry.value)
    elseif entry.kind == "merge" then
        return t(self, "correction_merge", "%s and %s are the same person"):format(entry.name, entry.other)
    end
    return t(self, "correction_delete", "%s is not a person"):format(entry.name)
end

function M:undoCorrection(entry)
    local graph, ctx, store = graph_of(self)
    if not graph then return false end
    entry.undone = true
    if entry.kind == "link" then
        local a, b = store:findPersonByName(graph, entry.from), store:findPersonByName(graph, entry.to)
        if a and b then
            local gate = entry.old_book and { book_index = entry.old_book, chapter_index = entry.old_chapter } or nil
            local link_ctx = { visible_from = gate, quote = entry.old_quote }
            if entry.link == "parent" then store:addParentChild(graph, a.id, b.id, link_ctx)
            elseif entry.link == "spouse" then store:addSpouse(graph, a.id, b.id, link_ctx)
            elseif entry.link == "sibling" then store:addSibling(graph, a.id, b.id, link_ctx)
            elseif entry.rela then store:addAssociation(graph, a.id, b.id, entry.rela, nil, link_ctx) end
        end
    elseif entry.kind == "alias" or entry.kind == "fact" then
        local people = { sheet_named(self.characters, entry.name) or false, store:findPersonByName(graph, entry.name) or false }
        for _, person in ipairs(people) do
            if person and entry.kind == "alias" then
                person.aliases = person.aliases or {}
                table.insert(person.aliases, entry.alias)
            elseif person then
                person[entry.field] = entry.old
            end
        end
    else
        return false
    end
    Store.save(ctx.slug, Store.load(ctx.slug))
    store:save(ctx.slug, graph)
    if self.checkpointHorizonScan then pcall(function() self:checkpointHorizonScan() end) end
    if self.scheduleCompanionSnapshot then pcall(function() self:scheduleCompanionSnapshot(nil, { force = true }) end) end
    return true
end

function M:showCorrections()
    if self.corrections_menu then UIManager:close(self.corrections_menu) end
    self.corrections_menu = nil
    local ctx = self.getSeriesGraphContext and self:getSeriesGraphContext() or {}
    local items = {}
    local list = Store.load(ctx.slug)
    for i = #list, 1, -1 do
        local entry = list[i]
        if not (entry.pending or entry.undone or entry.lifted or entry.kind == "refused" or entry.kind == "different" or entry.kind == "quiet" or entry.kind == "said") then
            table.insert(items, { text = self:describeCorrection(entry), callback = function() self:showCorrection(entry) end })
        end
    end
    if #items == 0 then
        UIManager:show(InfoMessage:new{ text = t(self, "corrections_empty", "The AI has not corrected anything yet."), timeout = 4 })
        return
    end
    self.corrections_menu = self:newMenu("corrections_menu", { modal = true,
        title = t(self, "menu_corrections", "Corrections made by the AI"), item_table = items,
    })
    UIManager:show(self.corrections_menu)
end

function M:showCorrection(entry)
    local lines = {}
    if entry.reason then table.insert(lines, entry.reason) end
    if entry.quote then table.insert(lines, "« " .. entry.quote .. " »") end
    table.insert(lines, t(self, "correction_where", "Volume %s, chapter %s"):format(tostring(entry.book_index or "?"), tostring(entry.chapter_index or "?")))
    local dialog
    local row = { { text = t(self, "close", "Close"), callback = function() UIManager:close(dialog) end } }
    if entry.kind == "merge" then
        table.insert(lines, t(self, "correction_merge_final", "Two merged sheets cannot be separated again automatically."))
    elseif entry.kind == "delete" then
        table.insert(lines, t(self, "correction_delete_where", "It can be restored in Maintenance → Deleted Entries."))
    else
        table.insert(row, 1, { text = t(self, "correction_undo", "Undo"), callback = function()
            UIManager:close(dialog)
            self:undoCorrection(entry)
            self:showCorrections()
        end })
    end
    dialog = TextDialog.show{ title = self:describeCorrection(entry), text = table.concat(lines, "\n\n"), buttons = { row } }
end

return M
