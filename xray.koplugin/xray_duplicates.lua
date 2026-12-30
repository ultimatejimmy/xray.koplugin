--[[
    xray_duplicates.lua
    Duplicate candidate building, rejection persistence, review dialogs, and interactive merge flows for KOReader X-Ray Plugin.
--]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local RichFields = require(plugin_path .. "xray_rich_fields")

local M = {}

-- ── Permanent merges ────────────────────────────────────────────────────────
--
-- Entries of earlier volumes are copied in afresh on every import, and the series graph is fed
-- again from every volume, so a merge has to be remembered and done again each time.
--
-- book_data.entity_merges = list, oldest first, of
--   category     "characters" or "locations"
--   keep         name of the kept entry before the merge
--   removed      name of the entry merged into it
--   name         name of the kept entry afterwards (the more complete of the two)
--   description  text after the merge
--   keep_sum, removed_sum   fingerprints of the two texts it was made from
--   aliases      other names of the removed entry
--   graph_only   the removed entry was known only from the series graph
--   entity       the removed entry, when this book's own analysis had produced it
-- Later volumes read them from the series file; graph.entity_merges holds those of characters.

local nameKey = utils.nameKey

local function textOf(item)
    return item.description or item.biography or ""
end

local function fingerprint(text)
    text = text:gsub("%s+", "") -- imports tidy the spacing
    local sum = 5381
    for i = 1, #text do sum = (sum * 33 + text:byte(i)) % 4294967296 end
    return #text .. ":" .. string.format("%.0f", sum)
end

local function copyOf(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do
        if type(k) ~= "string" or k:sub(1, 1) ~= "_" then copy[k] = copyOf(v) end
    end
    return copy
end

local function hasAlias(item, key)
    for _, alias in ipairs(item.aliases or {}) do
        if nameKey(alias) == key then return true end
    end
    return false
end

local function byName(list, name, except)
    local key = nameKey(name)
    for _, item in ipairs(list or {}) do
        if key ~= "" and item ~= except and nameKey(item.name) == key then return item end
    end
    return nil
end

-- Kept on every import: this book's own entries and those the reader changed
local function isLasting(item)
    return item.source ~= "series_prior" or item.user_edits ~= nil or item.name_backup ~= nil
end

function M:getEntityMerges()
    return self.book_data and self.book_data.entity_merges or {}
end

-- A lasting entry that already took in `name` must not get its text appended again
function M:isMergedAway(category, name)
    local key = nameKey(name)
    for _, merge in ipairs(self:getEntityMerges()) do
        if merge.category == category and nameKey(merge.removed) == key then
            for _, item in ipairs(self[category] or {}) do
                if isLasting(item) and hasAlias(item, key) then return true end
            end
        end
    end
    return false
end

-- Do the remembered merges again. `inherited` holds those made in earlier volumes.
function M:applyEntityMerges(inherited)
    local function apply(merge, from_earlier)
        local list = self[merge.category]
        if type(list) ~= "table" then return end
        if self.getDeletedEntries and not byName(list, merge.name) then
            for _, tomb in ipairs(self:getDeletedEntries()) do
                if tomb.category == merge.category and nameKey(tomb.name) == nameKey(merge.name) then
                    -- The reader deleted the merged entry: neither half may come back
                    for i = #list, 1, -1 do
                        local key = nameKey(list[i].name)
                        if not isLasting(list[i]) and (key == nameKey(merge.keep) or key == nameKey(merge.removed)) then
                            table.remove(list, i)
                        end
                    end
                    return
                end
            end
        end
        local keep = byName(list, merge.keep)
        local removed = byName(list, merge.removed, keep)
        if not keep and nameKey(merge.name) ~= nameKey(merge.removed) then keep = byName(list, merge.name, removed) end
        if not keep then
            for _, item in ipairs(list) do
                if item ~= removed and isLasting(item) and hasAlias(item, nameKey(merge.removed)) then keep = item break end
            end
        end
        if not keep then
            return
        end
        if not removed then
            if not merge.graph_only or isLasting(keep) then return end
            removed = { name = merge.removed, aliases = copyOf(merge.aliases), source = "series_prior" }
            table.insert(list, removed)
        end

        local text
        if isLasting(keep) then
            text = textOf(keep)
        elseif from_earlier then
            text = merge.description
        elseif merge.keep_sum == fingerprint(textOf(keep))
            and (merge.graph_only or merge.removed_sum == fingerprint(textOf(removed))) then
            text = merge.description
        end -- otherwise an earlier volume was analysed again: join the new texts
        self:mergeEntryItems(list, keep, removed, text)
    end
    for _, merge in ipairs(inherited or {}) do apply(merge, true) end
    for _, merge in ipairs(self:getEntityMerges()) do apply(merge, false) end
end

-- The merges made in the volumes a series import reads from, oldest volume first
function M.inheritedMerges(cache_data, indices)
    local list = {}
    for _, index in ipairs(indices or {}) do
        local book = cache_data and cache_data.books and cache_data.books[index]
        for _, merge in ipairs(book and book.entity_merges or {}) do table.insert(list, merge) end
    end
    return list
end

local function swapId(value, from, to)
    if value == from then return to end
    if type(value) == "table" then
        for k, v in pairs(value) do value[k] = swapId(v, from, to) end
    end
    return value
end

-- Links are keyed by both ids: move those of the merged person
local function moveLinkKeys(entries, from, to)
    local moved = {}
    for key, value in pairs(entries or {}) do
        local a, b, rest = tostring(key):match("^([^|]*)|([^|]*)(.*)$")
        if a == from or b == from then
            table.insert(moved, { key = key, a = a == from and to or a, b = b == from and to or b, rest = rest, value = value })
        end
    end
    for _, entry in ipairs(moved) do
        entries[entry.key] = nil
        local a, b = entry.a, entry.b
        -- Parent links and associations read from the first person to the second
        local directed = entry.rest:find("^|parent") or entry.rest:find("^|asso")
        if not directed and a > b then a, b = b, a end
        local key = a .. "|" .. b .. entry.rest
        if a ~= b and entries[key] == nil then entries[key] = swapId(entry.value, from, to) end
    end
end

-- Make the two names one person of the series graph. Returns that person.
function M.mergeGraphPeople(graph, store, merge)
    if not graph or not store or not store.findPeopleByPrimaryName then return nil end
    local function only(name)
        local people = store:findPeopleByPrimaryName(graph, name)
        return #people == 1 and people[1] or nil
    end
    local removed = only(merge.removed)
    local keep = only(merge.keep)
    if not keep and nameKey(merge.name) ~= nameKey(merge.removed) then keep = only(merge.name) end

    if keep and removed and keep ~= removed then
        for field, pin in pairs(removed.pins or {}) do
            keep.pins = keep.pins or {}
            if keep.pins[field] == nil and field ~= "name" and field ~= "aliases" then keep.pins[field] = pin end
        end
        local keep_id, removed_id = keep.id, removed.id
        if not store:mergePersonInto(graph, keep_id, removed_id) then return nil end
        RichFields.mergeCharacterRichFields(keep, removed)
        for _, field in ipairs({ "role", "status", "sex" }) do
            if not keep[field] or keep[field] == "" then keep[field] = removed[field] end
        end
        if removed.states and #removed.states > 0 and not (keep.states and #keep.states > 0) then keep.states = removed.states end
        local a, b = keep.visible_from, removed.visible_from
        if a and b then
            local a_book, b_book = tonumber(a.book_index) or 0, tonumber(b.book_index) or 0
            if b_book < a_book or (b_book == a_book and (tonumber(b.chapter_index) or 0) < (tonumber(a.chapter_index) or 0)) then
                keep.visible_from = b
            end
        end
        moveLinkKeys(graph.deleted_relationships, removed_id, keep_id)
        moveLinkKeys(graph.pair_labels, removed_id, keep_id)
        moveLinkKeys(graph.edited_pairs, removed_id, keep_id)
        for key, id in pairs(graph.merged_names or {}) do
            if id == removed_id then graph.merged_names[key] = keep_id end
        end
        for _, family in pairs(graph.families or {}) do
            if family.husb and family.husb == family.wife then family.wife = nil end
        end
        if store.dedupeFamilyChildren then store:dedupeFamilyChildren(graph) end
        if store.collapseDuplicateFamilies then store:collapseDuplicateFamilies(graph) end
        if store.applyRemovals then store:applyRemovals(graph) end
    end

    local person = keep or removed
    if not person then return nil end
    if not (person.pins and person.pins.name) and nameKey(person.name) ~= nameKey(merge.name) then
        local old = person.name
        person.name = merge.name
        store:confirmSamePerson(graph, person.id, old)
    end
    for _, name in ipairs({ merge.keep, merge.removed }) do
        if nameKey(name) ~= nameKey(person.name) then store:confirmSamePerson(graph, person.id, name) end
    end
    local aliases = {}
    for _, alias in ipairs(person.aliases or {}) do
        if nameKey(alias) ~= nameKey(person.name) then table.insert(aliases, alias) end
    end
    person.aliases = aliases
    return person
end

-- After the graph was fed from the books again
function M:applyMergesToGraph(graph, store)
    if not graph then return end
    local done = {}
    for _, list in ipairs({ graph.entity_merges or {}, self:getEntityMerges() }) do
        for _, merge in ipairs(list) do
            local key = nameKey(merge.keep) .. "|" .. nameKey(merge.removed)
            if (merge.category or "characters") == "characters" and not done[key] then
                done[key] = true
                M.mergeGraphPeople(graph, store, merge)
            end
        end
    end
end

-- Whether a graph person is one half of a merge whose result is in `list`
function M:isListedAsMerged(name, list)
    local final, key = {}, nameKey(name)
    for _, merge in ipairs(self:getEntityMerges()) do
        if merge.category == "characters" then
            for _, old in ipairs({ merge.keep, merge.removed }) do
                if nameKey(old) ~= nameKey(merge.name) then final[nameKey(old)] = nameKey(merge.name) end
            end
        end
    end
    if not final[key] then return false end
    local target = key
    for _ = 1, 20 do
        if not final[target] then break end
        target = final[target]
    end
    for _, item in ipairs(list or {}) do
        if nameKey(item.name) == target or hasAlias(item, key) then return true end
    end
    return false
end

local function currentGraph(self)
    if not self.getSeriesGraphStore or not self.getSeriesGraphContext then return nil end
    local ok, graph, store, ctx = pcall(function()
        local store, ctx = self:getSeriesGraphStore(), self:getSeriesGraphContext() or {}
        local graph = self._series_graph
        if (not graph or (ctx.slug and graph.series_slug and graph.series_slug ~= ctx.slug)) and ctx.slug and store.load then
            graph = store:load(ctx.slug)
        end
        return graph, store, ctx
    end)
    if ok and graph and graph.people then return graph, store, ctx end
    return nil
end

-- The book's list, plus the people on the Characters screen that only the series graph knows
function M:duplicateScanList(list, list_name)
    if list_name ~= "characters" or (self.isAnthologyMode and self:isAnthologyMode()) then return list end
    local graph, store, ctx = currentGraph(self)
    if not graph or not store.visiblePeople or not self.characterFromGraphPerson then return list end
    local all, known = {}, {}
    for _, item in ipairs(list) do
        table.insert(all, item)
        known[nameKey(item.name)] = true
    end
    local ok, people = pcall(store.visiblePeople, store, graph, ctx)
    for _, person in ipairs(ok and people or {}) do
        if not known[nameKey(person.name)] and not self:isListedAsMerged(person.name, list) then
            known[nameKey(person.name)] = true
            table.insert(all, self.characterFromGraphPerson(person))
        end
    end
    return all
end

-- Merge `secondary` into `primary` for good: here, after every import, and in the series graph.
-- Returns whether it was done, the kept entry's earlier name, and the kept entry.
function M:mergeForGood(list, list_name, primary, secondary, ai_text)
    if not primary or not secondary or primary == secondary then return false end
    local function graphOnly(item) return item.source == "series_graph" end
    -- An entry of the book holds more than a person known only from the graph
    if graphOnly(primary) and not graphOnly(secondary) then primary, secondary = secondary, primary end
    local keep_is_graph_only = graphOnly(primary)
    local removed = secondary
    if graphOnly(secondary) then
        -- A plain name and text: its graph position means nothing in the book's list
        removed = copyOf(secondary)
        removed.source, removed.visible_from, removed.graph_only = "series_prior", nil, true
        table.insert(list, removed)
    end
    if keep_is_graph_only then table.insert(list, primary) end

    local merge = {
        category = list_name,
        keep = primary.name,
        removed = secondary.name,
        keep_sum = fingerprint(textOf(primary)),
        removed_sum = fingerprint(textOf(secondary)),
        aliases = copyOf(secondary.aliases or {}),
        graph_only = removed ~= secondary or nil,
        story_id = primary.story_id,
    }
    if removed == secondary and secondary.source ~= "series_prior" then merge.entity = copyOf(secondary) end

    local ok, old_name = self:mergeEntryItems(list, primary, removed, ai_text)
    if keep_is_graph_only then
        for i = #list, 1, -1 do
            if list[i] == primary then table.remove(list, i) end
        end
    end
    if not ok then return false end
    merge.name, merge.description = primary.name, textOf(primary)

    self.book_data = self.book_data or {}
    self.book_data.entity_merges = self.book_data.entity_merges or {}
    table.insert(self.book_data.entity_merges, merge)

    if list_name == "characters" then
        local done, err = pcall(function()
            local graph, store, ctx = currentGraph(self)
            if not graph then return end
            graph.entity_merges = graph.entity_merges or {}
            table.insert(graph.entity_merges, { category = "characters", keep = merge.keep, removed = merge.removed, name = merge.name })
            local person = M.mergeGraphPeople(graph, store, merge)
            if person and not keep_is_graph_only then primary.graph_id = person.id end
            store:save(ctx.slug or graph.series_slug, graph)
        end)
        if not done then self:log("XRayPlugin: merge not copied to the series graph: " .. tostring(err)) end
    end
    return true, old_name, primary
end

-- Save, sync the series and website, and refresh underlines, once after one or more merges
local function saveMerges(self, list, list_name)
    for _, item in ipairs(list) do item._norm_name, item._norm_aliases = nil, nil end
    self.book_data[list_name] = list
    if self.afterEntriesChanged and self.series_manager then
        self:afterEntriesChanged(list_name)
        return
    end
    local doc_file = self.ui and self.ui.document and self.ui.document.file
    if doc_file and self.cache_manager then self.cache_manager:asyncSaveCache(doc_file, self.book_data) end
end

-- The name to show at this page; a later reveal stays hidden
local function shownName(plugin, item)
    return (plugin.getDisplayName and plugin:getDisplayName(item)) or item.name
end

function M:buildDuplicateCandidates(list, current_story)
    if not list then return {} end
    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    if not is_anthology or not current_story or not current_story.story_id then
        return list
    end

    local cur_sid = current_story.story_id
    local candidates = {}
    local seen_cores = {}

    for _, item in ipairs(list) do
        local sid = item.story_id or (self.resolveEntityStory and self:resolveEntityStory(item))
        local role, in_cur = false, false
        if self.getEntityStoryRole then
            role, in_cur = self:getEntityStoryRole(item, cur_sid)
        else
            in_cur = (sid == cur_sid)
        end

        local eligible = (sid == cur_sid) or (in_cur == true) or (sid == nil)
        if eligible then
            local core, title = self:canonicalNameKey(item.name or "")
            if core == "" then
                table.insert(candidates, item)
            else
                local bucket = seen_cores[core]
                if not bucket then
                    seen_cores[core] = { { item = item, title = title, sid = sid } }
                    table.insert(candidates, item)
                else
                    local found_entry = nil
                    for _, entry in ipairs(bucket) do
                        if entry.title == nil or title == nil or entry.title == title then
                            found_entry = entry
                            break
                        end
                    end
                    if not found_entry then
                        table.insert(bucket, { item = item, title = title, sid = sid })
                        table.insert(candidates, item)
                    else
                        -- If the incoming item belongs to the current story and the stored one doesn't, swap
                        if sid == cur_sid and found_entry.sid ~= cur_sid then
                            for c_idx, c_it in ipairs(candidates) do
                                if c_it == found_entry.item then
                                    candidates[c_idx] = item
                                    found_entry.item = item
                                    found_entry.sid = sid
                                    break
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return candidates
end

function M:resolveDuplicatePair(candidates, pair, current_story)
    if not candidates or not pair or not pair.primary or not pair.secondary then return nil end
    local cur_sid = current_story and current_story.story_id
    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()

    local function findBestMatch(query)
        if not query or query == "" then return nil end
        local q_lower = query:lower()
        local tier1, tier2, tier3 = {}, {}, {}

        for _, it in ipairs(candidates) do
            local it_name = it.name or ""
            local it_sid = it.story_id or (self.resolveEntityStory and self:resolveEntityStory(it))
            if it_name:lower() == q_lower then
                table.insert(tier1, { item = it, sid = it_sid })
            elseif self.namesMatchCanonical and self:namesMatchCanonical(it_name, query) then
                table.insert(tier2, { item = it, sid = it_sid })
            elseif it.aliases and type(it.aliases) == "table" then
                for _, a in ipairs(it.aliases) do
                    if type(a) == "string" and (a:lower() == q_lower or (self.namesMatchCanonical and self:namesMatchCanonical(a, query))) then
                        table.insert(tier3, { item = it, sid = it_sid })
                        break
                    end
                end
            end
        end

        local function pickFromTier(t)
            if #t == 0 then return nil end
            if cur_sid then
                for _, e in ipairs(t) do
                    if e.sid == cur_sid then return e.item end
                end
            end
            return t[1].item
        end

        return pickFromTier(tier1) or pickFromTier(tier2) or pickFromTier(tier3)
    end

    local p_item = findBestMatch(pair.primary)
    local s_item = findBestMatch(pair.secondary)

    if not p_item or not s_item or p_item == s_item then
        return nil
    end

    local p_sid = p_item.story_id or (self.resolveEntityStory and self:resolveEntityStory(p_item))
    local s_sid = s_item.story_id or (self.resolveEntityStory and self:resolveEntityStory(s_item))
    local cross_story = is_anthology and (p_sid ~= s_sid)

    if cross_story and cur_sid then
        if p_sid ~= cur_sid and s_sid ~= cur_sid then
            return nil
        end
    end

    return p_item, s_item, cross_story
end

function M:makeRejectKey(p_item, s_item)
    if not p_item or not s_item then return "" end
    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local p_name = (p_item.name or ""):lower()
    local s_name = (s_item.name or ""):lower()
    local name_key = p_name < s_name and (p_name .. "|" .. s_name) or (s_name .. "|" .. p_name)

    if not is_anthology then
        return name_key
    end

    local p_sid = tostring(p_item.story_id or (self.resolveEntityStory and select(1, self:resolveEntityStory(p_item))) or "")
    local s_sid = tostring(s_item.story_id or (self.resolveEntityStory and select(1, self:resolveEntityStory(s_item))) or "")
    local sid_key = p_sid < s_sid and (p_sid .. "|" .. s_sid) or (s_sid .. "|" .. p_sid)
    return sid_key .. "::" .. name_key
end

function M:isPairRejected(p_item, s_item)
    if not p_item or not s_item or not self.book_data or not self.book_data.rejected_merge_pairs then
        return false
    end
    local rejs = self.book_data.rejected_merge_pairs
    local scoped_key = self:makeRejectKey(p_item, s_item)
    if rejs[scoped_key] then return true end

    -- Legacy key check
    local p_name = (p_item.name or ""):lower()
    local s_name = (s_item.name or ""):lower()
    local legacy_key = p_name < s_name and (p_name .. "|" .. s_name) or (s_name .. "|" .. p_name)
    return rejs[legacy_key] == true
end

function M:filterValidDuplicatePairs(list, pairs)
    if not pairs or not list then return {} end
    if not self.book_data then
        if not self.cache_manager then
            self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
        end
        self.book_data = self.cache_manager:loadCache(self.ui.document.file) or {}
    end

    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local current_story = is_anthology and self.getCurrentStory and self:getCurrentStory() or nil
    local candidates = self:buildDuplicateCandidates(list, current_story)

    local filtered = {}
    local seen_resolved = {}

    for _, pair in ipairs(pairs) do
        local p_item, s_item, cross_story = self:resolveDuplicatePair(candidates, pair, current_story)
        if p_item and s_item and not self:isPairRejected(p_item, s_item)
            and not utils.isOtherNumber(p_item.name, s_item.name) then
            local r_key = tostring(p_item) .. "<->" .. tostring(s_item)
            local r_key_rev = tostring(s_item) .. "<->" .. tostring(p_item)
            if not seen_resolved[r_key] and not seen_resolved[r_key_rev] then
                seen_resolved[r_key] = true
                table.insert(filtered, {
                    primary = p_item.name,
                    secondary = s_item.name,
                    reason = pair.reason or "Similar entries",
                    _p = p_item,
                    _s = s_item,
                    cross_story = cross_story,
                })
            end
        end
    end
    return filtered
end

function M:walkDuplicatePairs(list, list_name, pairs_found)
    local InfoMessage = require("ui/widget/infomessage")
    local ButtonDialog = require("ui/widget/buttondialog")

    self:log("XRayPlugin: Walking " .. tostring(pairs_found and #pairs_found or 0) .. " duplicate pair(s) for " .. tostring(list_name))

    if not pairs_found or #pairs_found == 0 then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("no_duplicates_found") or "No duplicates found.",
            timeout = 3
        })
        return
    end

    if not self.book_data then
        if not self.cache_manager then
            self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
        end
        self.book_data = self.cache_manager:loadCache(self.ui.document.file) or {}
    end

    local scan_list = self:duplicateScanList(list, list_name)
    pairs_found = self:filterValidDuplicatePairs(scan_list, pairs_found)

    self:log("XRayPlugin: " .. tostring(#pairs_found) .. " pair(s) remain after filtering rejected/non-existent for " .. tostring(list_name))

    if #pairs_found == 0 then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("no_duplicates_found") or "No duplicates found.",
            timeout = 3
        })
        return
    end

    -- Walk through pairs one at a time
    local pair_idx = 1
    local merge_count = 0
    local merged_into = {} -- a third entry may be paired with one that is already gone

    local function saveAndRefresh()
        if merge_count == 0 then return end
        if not self.cache_manager then
            self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
        end
        saveMerges(self, list, list_name)
    end

    local function processNextPair()
        if pair_idx > #pairs_found then
            saveAndRefresh()
            local msg = merge_count > 0
                and self.loc:t("ai_merged_n", merge_count)
                or  (self.loc:t("no_merges_performed") or "No merges performed.")
            UIManager:show(InfoMessage:new{ text = msg, timeout = 3 })
            self:log("XRayPlugin: Duplicate walk complete. " .. tostring(merge_count) .. " merge(s) performed.")
            if list_name == "characters" then self:showCharacters()
            elseif list_name == "locations" then self:showLocations() end
            return
        end

        local pair = pairs_found[pair_idx]
        pair_idx = pair_idx + 1

        -- Validate both entries still exist in list by reference
        local primary_item = pair._p
        local secondary_item = pair._s
        while merged_into[primary_item] do primary_item = merged_into[primary_item] end
        while merged_into[secondary_item] do secondary_item = merged_into[secondary_item] end
        local p_found, s_found = false, false

        for _, it in ipairs(scan_list) do
            if it == primary_item then p_found = true end
            if it == secondary_item then s_found = true end
        end

        -- Fallback to name search if references are missing (e.g. from legacy callers)
        if not p_found or not s_found then
            for _, it in ipairs(scan_list) do
                if it.name and it.name:lower() == (pair.primary or ""):lower() then
                    primary_item = it
                    p_found = true
                end
                if it.name and it.name:lower() == (pair.secondary or ""):lower() then
                    secondary_item = it
                    s_found = true
                end
            end
        end

        if not p_found or not s_found or not primary_item or not secondary_item or primary_item == secondary_item then
            processNextPair()  -- skip silently
            return
        end

        local is_cross = pair.cross_story == true
        local cur_sid = (self.isAnthologyMode and self:isAnthologyMode()) and self.getCurrentStory and (function()
            local cs = self:getCurrentStory()
            return cs and cs.story_id
        end)() or nil

        local confirm_dialog
        if is_cross then
            -- Cross-story Link Confirmation
            local anchor, local_item = primary_item, secondary_item
            local p_sid = primary_item.story_id or (self.resolveEntityStory and select(1, self:resolveEntityStory(primary_item)))
            if p_sid == cur_sid then
                local_item, anchor = primary_item, secondary_item
            end

            local confirm_text = string.format(
                "%s\n\n%s: %s\n%s: %s (%s)\n\n%s: %s",
                self.loc:t("ai_link_confirm_title") or "Same entity in another story?",
                self.loc:t("link_this_story_label") or "THIS STORY",
                shownName(self, local_item),
                self.loc:t("link_same_as_label") or "SAME AS",
                shownName(self, anchor),
                anchor.story_title or "?",
                self.loc:t("reason") or "Reason",
                pair.reason or "Similar entries"
            )

            confirm_dialog = ButtonDialog:new{
                modal = true,
                title = confirm_text,
                buttons = {{
                    {
                        text = self.loc:t("link_button") or "Link",
                        callback = function()
                            self:log("XRayPlugin: Linking duplicate cross-story: local '" .. tostring(local_item.name) .. "', anchor '" .. tostring(anchor.name) .. "'")
                            UIManager:close(confirm_dialog)
                            local old_local_name = local_item.name
                            local survivor = self:linkEntriesAcrossStories(list, anchor, local_item)
                            if survivor then
                                if self.markStoryPresence then
                                    if anchor.story_id then self:markStoryPresence(anchor.name, anchor.story_id) end
                                    if survivor.story_id then self:markStoryPresence(anchor.name, survivor.story_id) end
                                end
                                if self.migrateStoryPresence and old_local_name ~= survivor.name then
                                    self:migrateStoryPresence(old_local_name, survivor.name)
                                end
                                merge_count = merge_count + 1
                            end
                            processNextPair()
                        end
                    },
                    {
                        text = self.loc:t("skip") or "Skip",
                        callback = function()
                            self:log("XRayPlugin: Skipping pair '" .. tostring(pair.primary) .. "' / '" .. tostring(pair.secondary) .. "'")
                            UIManager:close(confirm_dialog)
                            processNextPair()
                        end
                    },
                    {
                        text = self.loc:t("reject_pair") or "Reject",
                        callback = function()
                            self:log("XRayPlugin: Rejecting cross-story pair '" .. tostring(pair.primary) .. "' / '" .. tostring(pair.secondary) .. "'")
                            UIManager:close(confirm_dialog)
                            local doc_file = self.ui and self.ui.document and self.ui.document.file
                            if not self.book_data then
                                if not self.cache_manager then
                                    self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
                                end
                                self.book_data = (doc_file and self.cache_manager:loadCache(doc_file)) or {}
                            end
                            self.book_data.rejected_merge_pairs = self.book_data.rejected_merge_pairs or {}
                            local key = self:makeRejectKey(primary_item, secondary_item)
                            self.book_data.rejected_merge_pairs[key] = true
                            
                            if not self.cache_manager then
                                self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
                            end
                            if doc_file and self.cache_manager then
                                self.cache_manager:asyncSaveCache(doc_file, self.book_data)
                            end
                            
                            UIManager:show(InfoMessage:new{ text = self.loc:t("pair_rejected") or "Pair marked as not a duplicate.", timeout = 2 })
                            processNextPair()
                        end
                    },
                    {
                        text = self.loc:t("stop") or "Stop",
                        callback = function()
                            self:log("XRayPlugin: User stopped duplicate walk after " .. tostring(merge_count) .. " merge(s)")
                            UIManager:close(confirm_dialog)
                            pair_idx = #pairs_found + 1
                            processNextPair()
                        end
                    }
                }}
            }
        else
            -- Same-story Merge Confirmation
            local confirm_text = string.format(
                "%s\n\nKEEP:   %s\nREMOVE: %s\n\n%s: %s",
                self.loc:t("ai_merge_confirm_title") or "AI Duplicate Detected",
                shownName(self, primary_item), shownName(self, secondary_item),
                self.loc:t("reason") or "Reason",
                pair.reason or "Similar entries"
            )

            confirm_dialog = ButtonDialog:new{
                modal = true,
                title = confirm_text,
                buttons = {{
                    {
                        text = self.loc:t("merge_button") or "Merge",
                        callback = function()
                            self:log("XRayPlugin: Merging duplicate pair: keep '" .. tostring(primary_item.name) .. "', remove '" .. tostring(secondary_item.name) .. "'")
                            UIManager:close(confirm_dialog)
                            local sec_name_before = secondary_item.name
                            local p_desc = primary_item.description or primary_item.biography
                            local s_desc = secondary_item.description or secondary_item.biography
                            if p_desc and s_desc then
                                local wait_msg = InfoMessage:new{ text = self.loc:t("merging_smartly") or "Merging...", timeout = 120 }
                                UIManager:show(wait_msg)
                                UIManager:scheduleIn(0.1, function()
                                    coroutine.wrap(function()
                                        if self.destroyed or not self.ui or not self.ui.document then return end
                                        if self.ai_helper then self.ai_helper:setTrapWidget(wait_msg) end
                                        local ai_desc = self.ai_helper:mergeDescriptionsWithAI(p_desc, s_desc)
                                        if self.ai_helper then self.ai_helper:resetTrapWidget() end
                                        UIManager:close(wait_msg)
                                        local ok, old_p_name, kept = self:mergeForGood(list, list_name, primary_item, secondary_item, ai_desc)
                                        if ok then
                                            if kept ~= primary_item then primary_item, secondary_item, sec_name_before = kept, primary_item, primary_item.name end
                                            merged_into[secondary_item] = kept
                                            merge_count = merge_count + 1
                                            if self.migrateStoryPresence then
                                                self:migrateStoryPresence(sec_name_before, primary_item.name)
                                                if old_p_name and old_p_name ~= primary_item.name then
                                                    self:migrateStoryPresence(old_p_name, primary_item.name)
                                                end
                                            end
                                        end
                                        processNextPair()
                                    end)()
                                end)
                            else
                                local ok, old_p_name, kept = self:mergeForGood(list, list_name, primary_item, secondary_item, nil)
                                if ok then
                                    if kept ~= primary_item then primary_item, secondary_item, sec_name_before = kept, primary_item, primary_item.name end
                                    merged_into[secondary_item] = kept
                                    merge_count = merge_count + 1
                                    if self.migrateStoryPresence then
                                        self:migrateStoryPresence(sec_name_before, primary_item.name)
                                        if old_p_name and old_p_name ~= primary_item.name then
                                            self:migrateStoryPresence(old_p_name, primary_item.name)
                                        end
                                    end
                                end
                                processNextPair()
                            end
                        end
                    },
                    {
                        text = self.loc:t("skip") or "Skip",
                        callback = function()
                            self:log("XRayPlugin: Skipping pair '" .. tostring(pair.primary) .. "' / '" .. tostring(pair.secondary) .. "'")
                            UIManager:close(confirm_dialog)
                            processNextPair()
                        end
                    },
                    {
                        text = self.loc:t("reject_pair") or "Reject",
                        callback = function()
                            self:log("XRayPlugin: Rejecting pair '" .. tostring(pair.primary) .. "' / '" .. tostring(pair.secondary) .. "'")
                            UIManager:close(confirm_dialog)
                            local doc_file = self.ui and self.ui.document and self.ui.document.file
                            if not self.book_data then
                                if not self.cache_manager then
                                    self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
                                end
                                self.book_data = (doc_file and self.cache_manager:loadCache(doc_file)) or {}
                            end
                            self.book_data.rejected_merge_pairs = self.book_data.rejected_merge_pairs or {}
                            local key = self:makeRejectKey(primary_item, secondary_item)
                            self.book_data.rejected_merge_pairs[key] = true
                            
                            -- Save cache to persist rejection
                            if not self.cache_manager then
                                self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
                            end
                            if doc_file and self.cache_manager then
                                self.cache_manager:asyncSaveCache(doc_file, self.book_data)
                            end
                            
                            UIManager:show(InfoMessage:new{ text = self.loc:t("pair_rejected") or "Pair marked as not a duplicate.", timeout = 2 })
                            processNextPair()
                        end
                    },
                    {
                        text = self.loc:t("stop") or "Stop",
                        callback = function()
                            self:log("XRayPlugin: User stopped duplicate walk after " .. tostring(merge_count) .. " merge(s)")
                            UIManager:close(confirm_dialog)
                            pair_idx = #pairs_found + 1
                            processNextPair()
                        end
                    }
                }}
            }
        end
        UIManager:show(confirm_dialog)
    end

    processNextPair()
end

function M:showAIFindDuplicatesFlow(list, list_name, entity_label)
    local InfoMessage = require("ui/widget/infomessage")
    local ButtonDialog = require("ui/widget/buttondialog")

    self:log("XRayPlugin: AI duplicate scan started for " .. tostring(list_name))

    if not self.ai_helper or not self.ai_helper:hasApiKey() then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("ai_key_required") or "An AI API key is required.",
            timeout = 4
        })
        return
    end

    local props = self.ui.document:getProps() or {}
    local title  = props.title  or (self.book_data and self.book_data.book_title) or "Unknown"
    local author = props.authors or (self.book_data and self.book_data.author)     or "Unknown"
    local current_page = self.ui:getCurrentPage()
    local reading_percent = math.floor((current_page / self.ui.document:getPageCount()) * 100)
    local spoiler_setting = self.ai_helper.settings and self.ai_helper.settings.spoiler_setting or "spoiler_free"
    if spoiler_setting == "full_book" then reading_percent = 100 end

    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local current_story = is_anthology and self:getCurrentStory(current_page) or nil

    if not self.chapter_analyzer then
        self.chapter_analyzer = require(plugin_path .. "xray_chapteranalyzer"):new()
    end
    local dup_book_text = self.chapter_analyzer:getTextForAnalysis(
        self.ui, 15000, nil, current_page, nil, nil, current_story)

    local target_list = self:duplicateScanList(list, list_name)
    if is_anthology then
        target_list = self:buildDuplicateCandidates(list, current_story)
    end

    local wait_msg = InfoMessage:new{
        text = self.loc:t("ai_scanning_duplicates") or "AI is scanning for duplicates...",
        timeout = 120
    }
    UIManager:show(wait_msg)

    UIManager:scheduleIn(0.1, function()
        if self.destroyed or not self.ui or not self.ui.document then return end
        local scope_story_id = current_story and current_story.story_id or nil
        local pairs_found, err_code, err_msg = self.ai_helper:findDuplicates(
            title, author, target_list, entity_label, reading_percent, dup_book_text, scope_story_id
        )
        UIManager:close(wait_msg)

        if not pairs_found then
            self:log("XRayPlugin: AI duplicate scan failed for " .. tostring(list_name) .. ": " .. tostring(err_msg))
            UIManager:show(InfoMessage:new{
                text = (self.loc:t("ai_error") or "AI Error: ") .. tostring(err_msg),
                timeout = 4
            })
            return
        end

        self:log("XRayPlugin: AI duplicate scan found " .. tostring(#pairs_found) .. " pair(s) for " .. tostring(list_name))
        self:walkDuplicatePairs(list, list_name, pairs_found)
    end)
end

function M:findLocalDuplicates(list, list_name)
    list = self:duplicateScanList(list, list_name)
    local pairs = {}
    local seen = {}
    local function names_of(item)
        local out = {}
        if type(item.name) == "string" and item.name ~= "" then table.insert(out, item.name) end
        if type(item.aliases) == "table" then
            for _, a in ipairs(item.aliases) do
                if type(a) == "string" and a ~= "" then table.insert(out, a) end
            end
        end
        return out
    end
    local norm = nameKey
    for i = 1, #list do
        for j = i + 1, #list do
            local a, b = list[i], list[j]
            if a ~= b then
                local match
                for _, na in ipairs(names_of(a)) do
                    for _, nb in ipairs(names_of(b)) do
                        if norm(na) ~= "" and norm(na) == norm(nb) then
                            match = match or na
                        end
                    end
                end
                if match and not utils.isOtherNumber(a.name, b.name) then
                    local key = tostring(i) .. "|" .. tostring(j)
                    if not seen[key] then
                        seen[key] = true
                        table.insert(pairs, { _p = a, _s = b, primary = a.name, secondary = b.name,
                            reason = "« " .. match .. " »" })
                    end
                end
            end
        end
    end
    return pairs
end

function M:showMergeFlow(list, list_name)
    local ButtonDialog = require("ui/widget/buttondialog")
    local InfoMessage = require("ui/widget/infomessage")
    
    local primary_dialog, secondary_dialog
    local showPrimaryPicker, pickSecondary
    local is_anthology = self.isAnthologyMode and self:isAnthologyMode()
    local cur_story = is_anthology and self.getCurrentStory and self:getCurrentStory() or nil
    local cur_sid = cur_story and cur_story.story_id
    
    pickSecondary = function(primary_item)
        local buttons = {}
        local p_st = is_anthology and (primary_item.story_id or (self.resolveEntityStory and select(1, self:resolveEntityStory(primary_item)))) or nil
        for _, item in ipairs(list) do
            if item ~= primary_item then
                local i_st = is_anthology and (item.story_id or (self.resolveEntityStory and select(1, self:resolveEntityStory(item)))) or nil
                local allowed = true
                if is_anthology then
                    -- Allowed if same story, or if one of the two belongs to the current story
                    allowed = (p_st == i_st) or (cur_sid and (p_st == cur_sid or i_st == cur_sid))
                end

                if allowed then
                    local secondary_item = item
                    local secondary_name = shownName(self, item)
                    local display_label = secondary_name
                    local is_cross = is_anthology and (p_st ~= i_st)
                    if is_cross and item.story_title then
                        display_label = string.format("%s (%s)", secondary_name, item.story_title)
                    end

                    table.insert(buttons, {{
                        text = display_label,
                        align = "left",
                        callback = function()
                            if secondary_dialog then
                                UIManager:close(secondary_dialog)
                                secondary_dialog = nil
                            end

                            if is_cross then
                                -- Cross-story Link Confirmation
                                local anchor, local_item = primary_item, secondary_item
                                if p_st == cur_sid then
                                    local_item, anchor = primary_item, secondary_item
                                end

                                local confirm
                                confirm = ButtonDialog:new{
                                    modal = true,
                                    title = string.format(
                                        "%s\n\n%s: %s\n%s: %s (%s)",
                                        self.loc:t("ai_link_confirm_title") or "Same entity in another story?",
                                        self.loc:t("link_this_story_label") or "THIS STORY",
                                        shownName(self, local_item),
                                        self.loc:t("link_same_as_label") or "SAME AS",
                                        shownName(self, anchor),
                                        anchor.story_title or "?"
                                    ),
                                    buttons = {{
                                        {
                                            text = self.loc:t("close") or "Close",
                                            callback = function() UIManager:close(confirm) end,
                                        },
                                        {
                                            text = self.loc:t("link_button") or "Link",
                                            is_enter_default = true,
                                            callback = function()
                                                UIManager:close(confirm)
                                                local old_local_name = local_item.name
                                                local survivor = self:linkEntriesAcrossStories(list, anchor, local_item)
                                                if survivor then
                                                    if self.markStoryPresence then
                                                        if anchor.story_id then self:markStoryPresence(anchor.name, anchor.story_id) end
                                                        if survivor.story_id then self:markStoryPresence(anchor.name, survivor.story_id) end
                                                    end
                                                    if self.migrateStoryPresence and old_local_name ~= survivor.name then
                                                        self:migrateStoryPresence(old_local_name, survivor.name)
                                                    end

                                                    local doc_file = self.ui and self.ui.document and self.ui.document.file
                                                    if not self.cache_manager then
                                                        self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
                                                    end
                                                    if not self.book_data then
                                                        self.book_data = (doc_file and self.cache_manager:loadCache(doc_file)) or {}
                                                    end
                                                    local cache = self.book_data
                                                    if list_name == "characters" then
                                                        cache.characters = list
                                                    elseif list_name == "locations" then
                                                        cache.locations = list
                                                    end
                                                    if doc_file and self.cache_manager then
                                                        self.cache_manager:asyncSaveCache(doc_file, cache)
                                                    end

                                                    for _, it in ipairs(list) do
                                                        it._norm_name = nil
                                                        it._norm_aliases = nil
                                                    end

                                                    UIManager:show(InfoMessage:new{
                                                        text = self.loc:t("merge_success") or "Entries merged successfully.",
                                                        timeout = 3
                                                    })

                                                    if list_name == "characters" then
                                                        self:showCharacters()
                                                    elseif list_name == "locations" then
                                                        self:showLocations()
                                                    end
                                                end
                                            end
                                        }
                                    }}
                                }
                                UIManager:show(confirm)
                            else
                                -- Same-story Merge Confirmation
                                local confirm
                                confirm = ButtonDialog:new{
                                    modal = true,
                                    title = string.format(
                                        self.loc:t("merge_confirm") or "Merge %s into %s? The secondary entry will be deleted and its aliases absorbed.",
                                        secondary_name, shownName(self, primary_item)
                                    ),
                                    buttons = {{
                                        {
                                            text = self.loc:t("close") or "Close",
                                            callback = function()
                                                UIManager:close(confirm)
                                            end,
                                        },
                                        {
                                            text = self.loc:t("yes") or "Yes",
                                            is_enter_default = true,
                                            callback = function()
                                                UIManager:close(confirm)
                                                local wait_msg = InfoMessage:new{ text = self.loc:t("merging_smartly") or "Merging...", timeout = 120 }
                                                UIManager:show(wait_msg)
                                                
                                                UIManager:scheduleIn(0.1, function()
                                                    if self.destroyed or not self.ui or not self.ui.document then return end
                                                    local ai_merged_desc = nil
                                                    if self.ai_helper and self.ai_helper:hasApiKey() then
                                                        if primary_item.description and secondary_item.description then
                                                            if self.ai_helper then self.ai_helper:setTrapWidget(wait_msg) end
                                                            ai_merged_desc = self.ai_helper:mergeDescriptionsWithAI(primary_item.description, secondary_item.description)
                                                            if self.ai_helper then self.ai_helper:resetTrapWidget() end
                                                        end
                                                    end
                                                    
                                                    UIManager:close(wait_msg)
                                                    
                                                    local sec_name_before = secondary_item.name
                                                    local ok, old_p_name = self:mergeForGood(list, list_name, primary_item, secondary_item, ai_merged_desc)
                                                    if ok then
                                                        if self.migrateStoryPresence then
                                                            self:migrateStoryPresence(sec_name_before, primary_item.name)
                                                            if old_p_name and old_p_name ~= primary_item.name then
                                                                self:migrateStoryPresence(old_p_name, primary_item.name)
                                                            end
                                                        end

                                                        local doc_file = self.ui and self.ui.document and self.ui.document.file
                                                        if not self.cache_manager then
                                                            self.cache_manager = require(plugin_path .. "xray_cachemanager"):new()
                                                        end
                                                        if not self.book_data then
                                                            self.book_data = (doc_file and self.cache_manager:loadCache(doc_file)) or {}
                                                        end
                                                        saveMerges(self, list, list_name)

                                                        UIManager:show(InfoMessage:new{
                                                            text = self.loc:t("merge_success") or "Entries merged successfully.",
                                                            timeout = 3
                                                        })
                                                        
                                                        if list_name == "characters" then
                                                            self:showCharacters()
                                                        elseif list_name == "locations" then
                                                            self:showLocations()
                                                        end
                                                    else
                                                        UIManager:show(InfoMessage:new{
                                                            text = self.loc:t("merge_failed") or "Merge failed.",
                                                            timeout = 3
                                                        })
                                                    end
                                                end)
                                            end,
                                        },
                                    }},
                                }
                                UIManager:show(confirm)
                            end
                        end
                    }})
                end
            end
        end
        
        table.insert(buttons, {{
            text = self.loc:t("merge_back") or "← Back",
            callback = function()
                if secondary_dialog then
                    UIManager:close(secondary_dialog)
                    secondary_dialog = nil
                end
                showPrimaryPicker()
            end
        }})
        
        secondary_dialog = ButtonDialog:new{
            modal = true,
            title = self.loc:t("merge_pick_secondary") or "Choose the entry to REMOVE",
            buttons = buttons
        }
        UIManager:show(secondary_dialog)
    end
    
    showPrimaryPicker = function()
        local buttons = {}
        local candidates = list
        if is_anthology and not self.anthology_show_all_stories and cur_story then
            candidates = self:buildDuplicateCandidates(list, cur_story)
        end
        for _, item in ipairs(candidates) do
            local primary_item = item
            local display_text = shownName(self, item)
            if is_anthology and self.anthology_show_all_stories and item.story_title then
                display_text = string.format("%s (%s)", shownName(self, item), item.story_title)
            end
            table.insert(buttons, {{
                text = display_text,
                align = "left",
                callback = function()
                    if primary_dialog then
                        UIManager:close(primary_dialog)
                        primary_dialog = nil
                    end
                    pickSecondary(primary_item)
                end
            }})
        end
        
        table.insert(buttons, {{
            text = self.loc:t("close") or "Close",
            callback = function()
                if primary_dialog then
                    UIManager:close(primary_dialog)
                    primary_dialog = nil
                end
            end
        }})
        
        primary_dialog = ButtonDialog:new{
            modal = true,
            title = self.loc:t("merge_pick_primary") or "Choose the entry to KEEP",
            buttons = buttons
        }
        UIManager:show(primary_dialog)
    end

    showPrimaryPicker()
end



return M
