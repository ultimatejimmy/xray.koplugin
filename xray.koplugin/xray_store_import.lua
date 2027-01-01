--[[
    xray_store_import.lua
    Brings the present files of a series, or of one book, into the store. Reads only: the old files
    are never changed. Asks nothing of the AI.

    What is a copy of an earlier volume is not brought over: the store reads the earlier volume.
    Links between people stay in the graph file until the tree is worked out (step 11).

    Nothing is lost in silence. A field nobody knows is counted in report.unplaced, a text left out on
    purpose in report.left_out, with its reason. Both hold codes and numbers, never a name or a text.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local SeriesManager = require(plugin_path .. "xray_seriesmanager")

local M = {}

local LISTS = {
    { list = "characters", kind = "person" },
    { list = "historical_figures", kind = "person", historical = true },
    { list = "locations", kind = "place" },
    { list = "terms", kind = "term" },
}

-- Details of a person, known from their own chapter when it was noted
local DETAILS = { "occupation", "physical_traits", "mental_traits", "opinions", "decisive_actions",
    "first_mention", "birth_date", "birth_place", "death_date", "death_place", "age" }
-- Shown as soon as the sheet is
local PLAIN = { "gender", "sex", "importance_in_book", "context_in_book", "importance", "category", "expanded",
    "wikipedia_lang", "wikipedia_title", "wikipedia_url" }
-- "gender" is a word in the language of the book, "sex" is a code
local RENAMED = { importance_in_book = "importance", context_in_book = "context",
    lat = "latitude", lon = "longitude", geo_accuracy_km = "accuracy_km" }
local SEARCHES = { "geo_status", "geo_checked_at", "geo_approx_checked" }
-- Worked out again from other volumes, from the list the entry sits in, or from the layout
local DERIVED = { from_series = true, is_series = true, source_book = true, story_title = true, story_id = true,
    source = true, id = true, sort_order = true, entity_id = true }
local BOOK_COLUMNS = { title = true, author = true, book_title = true, book_author = true, series = true,
    series_slug = true, series_index = true, characters = true, historical_figures = true, locations = true,
    terms = true, timeline = true, chapter_narratives = true, chapter_relations = true, deleted_entities = true, entity_merges = true }
local BOOK_DERIVED = { series_context_loaded = true, series_prior_stamps = true, cache_version = true, cached_at = true,
    prior_copies = true }
-- Lists whose old form today's screens still need as it is: to undo a merge, to bring back an entry,
-- and to feed the graph until the tree is worked out (step 11). Never shown by a view.
local KEPT_AS_IS = { "chapter_relations", "entity_merges", "deleted_entities" }

local function present(value)
    return type(value) == "number" or (type(value) == "string" and value:find("%S") ~= nil and value ~= "---")
end

local function filled(value)
    if type(value) == "table" then return next(value) ~= nil end
    return present(value) or value == true
end

local function fold(text)
    text = utils:utf8Lower(tostring(text or "")):gsub("’", "'"):gsub("%s+", " ")
    return (text:gsub("^ ", ""):gsub(" $", ""))
end
M.fold = fold

local function json()
    local ok, lib = pcall(require, "json")
    return ok and lib or require("rapidjson")
end

-- Short, and the same on every device for the same title and author: it is written in every row
local function shortId(text)
    local bit = require("bit")
    local a, b = 5381, 52711
    for i = 1, #text do
        local byte = text:byte(i)
        a = bit.bxor(bit.tobit(a * 33), byte)
        b = bit.bxor(bit.tobit(b * 31), byte)
    end
    return bit.tohex(a) .. bit.tohex(b, 4)
end

local function ownText(text)
    if not present(text) then return nil end
    if not SeriesManager.hasPriorSection(text) then return text end
    local own = SeriesManager.currentBookText(text)
    if own == text then return nil end -- nothing but earlier volumes
    return own
end

-- ---------------------------------------------------------------------------------------------
-- Positions
-- ---------------------------------------------------------------------------------------------

local Places = {}
Places.__index = Places

-- What one volume says about its chapters: titles, and the pages they had when something was noted
function Places.new(volume)
    local self = setmetatable({ titles = {}, by_title = {}, bounds = {}, last = 0, first = nil, votes = {} }, Places)
    local function see(number, title, from, to)
        number = tonumber(number)
        if not number then return end
        self.last = math.max(self.last, number)
        self.first = math.min(self.first or number, number)
        if present(title) then
            self.votes[number] = self.votes[number] or {}
            self.votes[number][title] = (self.votes[number][title] or 0) + 1
        end
        from, to = tonumber(from), tonumber(to)
        if from and to and to > from then
            self.bounds[number] = self.bounds[number] or {}
            local seen = self.bounds[number][from .. "-" .. to] or { from, to, 0 }
            seen[3] = seen[3] + 1
            self.bounds[number][from .. "-" .. to] = seen
        end
    end
    local function gate(g) if type(g) == "table" then see(g.chapter_index, g.chapter_title, g.ch_start_page, g.ch_end_page) end end
    for _, spec in ipairs(LISTS) do
        for _, item in ipairs(volume[spec.list] or {}) do
            gate(item.visible_from)
            for _, state in ipairs(item.states or {}) do gate(state) end
        end
    end
    for _, event in ipairs(volume.timeline or {}) do see(event.chapter_index, event.chapter, event.page, event.end_page) end
    for _, story in pairs(volume.chapter_narratives or {}) do
        if type(story) == "table" then see(story.chapter_index, story.chapter_title) end
    end
    for number, votes in pairs(self.votes) do
        local best
        for title, count in pairs(votes) do
            if not best or count > votes[best] or (count == votes[best] and title < best) then best = title end
            local key = fold(title)
            if not self.by_title[key] or number < self.by_title[key] then self.by_title[key] = number end
        end
        self.titles[number] = best
    end
    self.first = self.first or 1
    return self
end

-- A title already known for this number
function Places:title(number, title)
    if not self.titles[number] then self.titles[number] = title end
    local key = fold(title)
    if key ~= "" and not self.by_title[key] then self.by_title[key] = number end
    self.last = math.max(self.last, number)
end

-- The layout this page was counted in: one where the chapter starts there, else the most frequent
-- one that holds it. As xray_page_layout.lua does.
function Places:_share(chapter, page)
    local best
    for _, pages in pairs(self.bounds[chapter] or {}) do
        if page >= pages[1] and page <= pages[2] then
            local better = not best
            if best then
                local a, b = pages[1] == page, best[1] == page
                if a ~= b then better = a
                elseif pages[3] ~= best[3] then better = pages[3] > best[3]
                else better = pages[1] < best[1] or (pages[1] == best[1] and pages[2] < best[2]) end
            end
            if better then best = pages end
        end
    end
    if best then return (page - best[1]) / (best[2] - best[1]) end
end

-- { chapter, at }, or nil when the gate says nothing. Unsure how far into the chapter: its end, as
-- late is better than too early.
function Places:of(gate)
    if type(gate) ~= "table" then return nil end
    local chapter = tonumber(gate.chapter_index) or self.by_title[fold(gate.chapter_title or gate.chapter)]
    local page = tonumber(gate.page_hint or gate.page)
    if not chapter then
        if not page then return nil end
        for number in pairs(self.bounds) do
            if self:_share(number, page) and (not chapter or number > chapter) then chapter = number end
        end
        if not chapter then return nil end
    end
    local at = tonumber(gate.chapter_pct)
    -- 0 without the limits of the chapter was only a default: its page knows better
    if at == 0 and page and not gate.ch_start_page then at = nil end
    if not at then
        local from, to = tonumber(gate.ch_start_page), tonumber(gate.ch_end_page)
        if page and from and to and to > from then at = (page - from) / (to - from) end
        at = at or (page and self:_share(chapter, page)) or 1
    end
    return { chapter = chapter, at = math.max(0, math.min(1, at)) }
end

local function before(a, b)
    if a.chapter ~= b.chapter then return a.chapter < b.chapter end
    return a.at < b.at
end

-- ---------------------------------------------------------------------------------------------
-- One volume
-- ---------------------------------------------------------------------------------------------

local Import = {}
Import.__index = Import

function Import:count(group, what, number)
    self.report[group][what] = (self.report[group][what] or 0) + (number or 1)
end

function Import:row(tbl, volume, place, row)
    row.known_story, row.known_chapter, row.known_at = volume.story, place.chapter, place.at
    return row
end

function Import:fact(volume, entity, field, value, place, more)
    if not present(value) then return nil end
    more = more or {}
    self:count("rows", "facts")
    self.values[entity .. "\0" .. field .. "\0" .. fold(value)] = true
    return self.store:add("fact", self:row("fact", volume, place, { entity_id = entity, field = field, value = tostring(value),
        source = more.source or "import", passage = present(more.passage) and more.passage or nil }), more.replaced)
end

function Import:name(volume, entity, text, kind, place, source, named_as)
    if not present(text) then return end
    self:count("rows", "names")
    self.names_of[entity .. "\0" .. fold(text)] = true
    self.store:add("name", self:row("name", volume, place, { entity_id = entity, text = text, key = fold(text), kind = kind,
        source = source or "import", named_as = named_as }))
end

-- key: what finds this entity again when the same files are read another time
function Import:newEntity(volume, key)
    self:count("rows", "entities")
    local id = self.store:add("entity", { scope_kind = self.series and "series" or "book", scope_id = self.series or volume.book })
    self.first_place[id] = { volume = volume }
    if self.store.entityKey then
        key = volume.story .. "/" .. key
        self.key_count[key] = (self.key_count[key] or 0) + 1
        self.store:entityKey(id, key .. "/" .. self.key_count[key])
    end
    return id
end

function Import:noteFirst(entity, volume, place)
    self.first_place[entity] = self.first_place[entity] or { volume = volume }
    local first = self.first_place[entity]
    if first.volume == volume and (not first.place or before(place, first.place)) then first.place = place end
end

-- Whether an entry and a person of the graph share a name. Without names to compare: yes.
function M.isPerson(item, person)
    if type(person) ~= "table" or not person.name then return true end
    local names = { [fold(person.name)] = true }
    for _, name in ipairs(person.aliases or {}) do names[fold(name)] = true end
    if names[fold(item.name)] then return true end
    -- The reader said that this name is that person: { [folded name] = true }
    if person.merged and person.merged[require(plugin_path .. "xray_series_graph").foldName(item.name)] then return true end
    for _, name in ipairs(item.aliases or {}) do if fold(name) == fold(person.name) then return true end end
    return false
end

-- The entity of an entry: by the person of the family graph, else by its exact name. A name that is
-- only close is not enough: the reader joins those, and can part them again.
function Import:findEntity(volume, spec, item)
    if item.entity_id then return item.entity_id, false end -- it came out of the store
    local person = spec.kind == "person" and item.graph_id
    if person and self.graph_people and not self.graph_people[person] then
        self:count("notes", "person_not_in_graph")
        person = nil
    elseif person and self.graph_people and not M.isPerson(item, self.graph_people[person]) then
        -- The number is from a time when it stood for somebody else
        self:count("notes", "number_of_somebody_else")
        person = nil
    end
    local by_person, by_name = person and "graph:" .. person, spec.kind .. ":" .. fold(item.name)
    local id = by_person and self.known[by_person] or self.known[by_name]
    local twin
    if id and volume.used[id] then
        if spec.historical and volume.used[id] ~= "historical_figures" then
            self:count("notes", "person_in_both_lists")
        else
            twin, id = id, nil
            self:count("notes", "two_entries_for_one")
        end
    end
    local fresh = not id
    id = id or self:newEntity(volume, by_person or by_name)
    if by_person and not self.known[by_person] then self.known[by_person] = id end
    if not self.known[by_name] then self.known[by_name] = id end
    return id, fresh, twin
end

function Import:isCopy(volume, spec, item)
    if not (item.from_series or item.is_series or item.source == "series_prior") then return false end
    if item.entity_id or filled(item.states) or filled(item.history) then return false end
    if filled(item.user_edits) or filled(item.name_backup) then return false end
    local id = (item.graph_id and self.known["graph:" .. item.graph_id]) or self.known[spec.kind .. ":" .. fold(item.name)]
    if not id or volume.used[id] then return false end
    local own = ownText(item.definition or item.description)
    if own and own ~= "" and not self.texts[id .. "\0" .. fold(own)] then
        -- This volume says something of its own when it has a place here. Without one, the text is an
        -- older version of what the earlier volume says.
        if item.visible_from then return false end
        self:old(volume, id, own)
    end
    return true, id
end

-- A text today's screens never show. It was paid for, so it is kept, under a field no screen reads.
function Import:old(volume, entity, value)
    if self.partial then return end -- the present form of an entry repeats its last text
    value = ownText(value)
    if not value or self.texts[entity .. "\0" .. fold(value)] then return end
    self.texts[entity .. "\0" .. fold(value)] = true
    self:count("notes", "old_text_kept_aside")
    self:fact(volume, entity, "old_description", value, { chapter = volume.places.last, at = 1 })
end

-- A copy may have learnt something in this volume
function Import:learntByCopy(volume, entity, item, place)
    local gates, learnt = item.alias_visible_from or {}, type(item.rich_from) == "table" and item.rich_from or {}
    place = place or { chapter = volume.places.last, at = 1 }
    for _, name in ipairs(item.aliases or {}) do
        if not self.names_of[entity .. "\0" .. fold(name)] then
            self:name(volume, entity, name, "alias", volume.places:of(gates[utils:utf8Lower(name)]) or place)
            self:count("notes", "name_learnt_by_a_copy")
        end
    end
    local function take(field, value, gate)
        if not present(value) or self.values[entity .. "\0" .. field .. "\0" .. fold(value)] then return end
        self:count("notes", "detail_learnt_by_a_copy")
        self:fact(volume, entity, field, value, volume.places:of(gate) or place)
    end
    for _, field in ipairs(DETAILS) do take(field, item[field], learnt[field]) end
    for _, field in ipairs(PLAIN) do take(RENAMED[field] or field, item[field]) end
    for _, quote in ipairs(item.quotes or {}) do take("quote", quote, learnt.quotes) end
    self:events(volume, entity, item, place)
    self:waiting(volume, entity, item, place)
end

local function sorted(list, places, reach)
    local out = {}
    for i, state in ipairs(list or {}) do
        out[#out + 1] = { state = state, order = i, place = places:of(state) or reach }
    end
    table.sort(out, function(a, b)
        if a.place.chapter ~= b.place.chapter or a.place.at ~= b.place.at then return before(a.place, b.place) end
        return a.order < b.order
    end)
    return out
end

function Import:events(volume, entity, item, place)
    for _, event in ipairs(item.events or {}) do
        local at = volume.places:of(event.visible_from) or place
        local id = self.store:add("event", self:row("event", volume, at, { title = event.type, summary = event.note,
            date = event.date, passage = event.quote, source = "import", note = "life" }))
        self:count("rows", "events")
        self.store:add("event_entity", self:row("event_entity", volume, at, { event_id = id, entity_id = entity, role = "who" }))
        if present(event.place) then
            self.store:add("event_entity", self:row("event_entity", volume, at, { event_id = id, named_as = event.place, role = "where" }))
        end
    end
end

-- Details waiting for their chapter: in the store they simply have a later position
function Import:waiting(volume, entity, item, place)
    for _, waiting in ipairs(item.pending_rich or {}) do
        local at = volume.places:of(waiting.gate) or { chapter = volume.places.last, at = 1 }
        if waiting.gate and waiting.gate.chapter_end_page then at = { chapter = at.chapter, at = 1 } end
        local src = waiting.src or {}
        local function take(field, value)
            if type(value) == "table" then
                local parts = {}
                for _, part in ipairs(value) do if present(part) then parts[#parts + 1] = part end end
                value = table.concat(parts, "; ")
            end
            if present(value) then self:fact(volume, entity, RENAMED[field] or field, value, at) end
        end
        for _, field in ipairs(DETAILS) do take(field, src[field]) end
        take("gender", src.gender)
        for _, block in ipairs({ "birth", "death" }) do
            if type(src[block]) == "table" then
                take(block .. "_date", src[block].date)
                take(block .. "_place", src[block].place)
            end
        end
        for _, quote in ipairs(type(src.quotes) == "table" and src.quotes or {}) do
            self:fact(volume, entity, "quote", type(quote) == "table" and (quote.text or quote.quote) or quote, at)
        end
        for _, alias in ipairs(type(src.aliases) == "table" and src.aliases or {}) do
            self:name(volume, entity, alias, "alias", at)
        end
        self:events(volume, entity, { events = src.events }, at)
        self:count("notes", "waiting_details_placed")
    end
end

function Import:entry(volume, spec, item)
    local copy, original = self:isCopy(volume, spec, item)
    if copy then
        volume.used[original] = spec.list
        if self.trace then self.trace[item] = original end
        self:count("left_out", "copy_of_an_earlier_volume")
        local place = volume.places:of(item.visible_from)
        if place then self:name(volume, original, item.name, "main", place) end
        self:learntByCopy(volume, original, item, place)
        return
    end
    local places = volume.places
    local entity, fresh, twin = self:findEntity(volume, spec, item)
    volume.used[entity] = volume.used[entity] or spec.list
    if self.trace then self.trace[item] = entity end
    volume.entries = volume.entries + 1

    -- Where it is first known
    local place = places:of(item.visible_from)
    for _, group in ipairs({ item.states or {}, place and {} or item.history or {} }) do
        if not place then
            for _, record in ipairs(group) do
                local at = places:of(record)
                if at and (not place or before(at, place)) then place = at end
            end
        end
    end
    if place and filled(item.states) and not filled(item.history) then
        -- Seen before anything is said of it: as today, it waits for its first text
        local first
        for _, record in ipairs(item.states) do
            local at = places:of(record)
            if at and (not first or before(at, first)) then first = at end
        end
        if first and before(place, first) then place = first end
    end
    if not place then
        place = { chapter = places.last, at = 1 }
        self:count("notes", volume.last and "without_position_in_the_last_volume" or "without_position")
    end
    self:noteFirst(entity, volume, place)
    if fresh or not self.partial and not self.kinds[entity] then
        self.kinds[entity] = spec.kind
        self:fact(volume, entity, "kind", spec.kind, place)
    end

    -- Names
    local seen, gates, backup = { [fold(item.name)] = true }, item.alias_visible_from or {}, item.name_backup
    self:name(volume, entity, item.name, "main", place, (item.name_locked or backup) and "reader")
    local added = {}
    for _, name in ipairs(backup and backup.added or {}) do added[fold(name)] = true end
    local function alias(name, source)
        if not present(name) or seen[fold(name)] then return end
        seen[fold(name)] = true
        local at = places:of(gates[utils:utf8Lower(name)] or gates[name:lower()]) or place
        -- Came with an entry joined to this one: if they are parted again, it goes with the other
        local borrowed = self.merged_names[fold(name)] and name or nil
        if borrowed then self:count("notes", "name_shared_with_the_merged_entry") end
        self:name(volume, entity, name, "alias", before(at, place) and place or at, source, borrowed)
    end
    for _, name in ipairs(item.aliases or {}) do
        alias(name, added[fold(name)] and "reader")
    end
    local taken_out = {}
    for _, name in ipairs(item.rejected_aliases or {}) do
        if present(name) and not taken_out[fold(name)] then
            taken_out[fold(name)] = true
            self:name(volume, entity, name, "refused", place, "reader")
        end
    end
    if backup then
        local refused = {}
        for _, name in ipairs(item.rejected_aliases or {}) do refused[fold(name)] = true end
        for _, name in ipairs({ backup.name, unpack(backup.aliases or {}) }) do if not refused[fold(name)] then alias(name) end end
    end

    -- Texts. A figure of history has two sheets today: its own text is kept apart.
    local text_field = spec.historical and "biography" or "description"
    local role_field, status_field = spec.historical and "public_role" or "role", spec.historical and "public_status" or "status"
    local states = sorted(item.states, places, place)
    -- Emptied by the reader: nothing of it is said any more, up to there. What it was is kept for a reset.
    local emptied, corrected = {}, {}
    for _, one in ipairs(item.corrected or {}) do corrected[#corrected + 1] = one end
    for _, edit in ipairs(item.user_edits or {}) do
        for field, value in pairs(type(edit.fields) == "table" and edit.fields or {}) do
            local named = field == "role" and role_field or field == "status" and status_field or RENAMED[field] or field
            local at = places:of(edit) or place
            if value == "" and field ~= "quotes" and not (emptied[named] and before(at, emptied[named].place)) then emptied[named] = { field = field, place = at, gate = edit } end
        end
    end
    for _, edit in ipairs(item.user_edits or {}) do -- said again later: not empty any more
        for field, value in pairs(type(edit.fields) == "table" and edit.fields or {}) do
            local named = field == "role" and role_field or field == "status" and status_field or RENAMED[field] or field
            if value ~= "" and emptied[named] and not before(places:of(edit) or place, emptied[named].place) then emptied[named] = nil end
        end
    end
    local function gone(named, value, at, record)
        local one = emptied[named]
        if not one or before(one.place, at) then return false end
        for _, old in ipairs(corrected) do if old.field == one.field and old.value == value and old.gate and record and old.gate.chapter_index == record.chapter_index and old.gate.chapter_pct == record.chapter_pct then return true end end
        local gate = {}
        for _, key in ipairs({ "chapter_index", "chapter_pct", "page_hint", "ch_start_page", "ch_end_page" }) do gate[key] = (record or item.visible_from or {})[key] end
        corrected[#corrected + 1] = { field = one.field, value = value, gate = gate }
        return true
    end
    local role, status
    -- Rows of what may be corrected from where it was first said: { { id, place }, ... } for each field
    local made = {}
    local function noted(field, id, at)
        if not id then return end
        made[field] = made[field] or {}
        table.insert(made[field], { id = id, place = at })
    end
    local function changing(state, at)
        local value = present(state.role) and state.role
        if value and value ~= role and gone(role_field, value, at, state) then role = value end
        if value and value ~= role then noted(role_field, self:fact(volume, entity, role_field, value, at), at) role = value end
        value = present(state.status) and state.status
        if value and value ~= status and gone(status_field, value, at, state) then status = value end
        if value and value ~= status then noted(status_field, self:fact(volume, entity, status_field, value, at), at) status = value end
        self:fact(volume, entity, "change", state.change, at)
    end
    local function text(value, at, passage, replaced)
        value = ownText(value)
        if not value then return end
        self.texts[entity .. "\0" .. fold(value)] = true
        local id = self:fact(volume, entity, text_field, value, at, { passage = passage, replaced = replaced })
        noted(text_field, id, at)
        return id
    end
    local covered = {} -- texts of the older form that a state has replaced
    local first_state = states[1] and states[1].place
    for _, one in ipairs(sorted(item.history, places, { chapter = places.last, at = 1 })) do
        local record = one.state
        if first_state and not before(one.place, first_state) then
            covered[#covered + 1] = record.biography or record.definition or record.description
        else
            text(record.biography or record.definition or record.description, before(one.place, place) and place or one.place)
            changing(record, one.place)
        end
    end
    for _, one in ipairs(states) do
        text(one.state.description, one.place, one.state.evidence)
        changing(one.state, one.place)
    end
    local base = item.biography or item.definition or item.description
    if #states == 0 and not filled(item.history) then
        text(base, place)
        if item.definition and present(item.description) and fold(ownText(item.description)) ~= fold(ownText(item.definition)) then
            covered[#covered + 1] = item.description
        end
    elseif base then
        covered[#covered + 1] = base
    end
    for _, value in ipairs(covered) do self:old(volume, entity, value) end
    if #states == 0 then
        if not role and not (present(item.role) and gone(role_field, item.role, place)) then noted(role_field, self:fact(volume, entity, role_field, item.role, place), place) end
        if not status then noted(status_field, self:fact(volume, entity, status_field, item.status, place), place) end
    elseif present(item.role) and not self.values[entity .. "\0role\0" .. fold(item.role)] then
        self:count("left_out", "base_role_never_shown")
    end

    -- Details
    local learnt = type(item.rich_from) == "table" and item.rich_from or {}
    local function detail_place(field)
        local gate = learnt[field] or (filled(item.rich_visible_from) and item.rich_visible_from) or nil
        local where = volume
        if gate and gate.book_index and volume.number and tonumber(gate.book_index) ~= volume.number then
            where = self.volumes[tonumber(gate.book_index)]
            if not where or where.number > volume.number then return volume, place end
        end
        local at = where.places:of(gate)
        if not at or (where == volume and before(at, place)) then at = place end
        return where, at
    end
    for _, field in ipairs(DETAILS) do
        if present(item[field]) then
            local where, at = detail_place(field)
            local sure = field:find("^birth_") and item.birth_verified
            local id = not (where == volume and gone(field, item[field], at, learnt[field])) and self:fact(where, entity, field, item[field], at, { source = sure and "verified" or nil }) or nil
            if where == volume then noted(field, id, at) end
        end
    end
    if item.birth_estimated then
        local where, at = detail_place("birth_date")
        self:fact(where, entity, "birth_estimated", "yes", at)
    end
    for _, field in ipairs(PLAIN) do
        if not (present(item[field]) and gone(RENAMED[field] or field, item[field], place)) then self:fact(volume, entity, RENAMED[field] or field, item[field], place) end
    end
    local person = spec.kind == "person" and item.graph_id and self.graph_people and self.graph_people[item.graph_id]
    if person and not M.isPerson(item, person) then person = nil end
    if person and present(person.sex) and not present(item.sex) and fresh then self:fact(volume, entity, "sex", person.sex, place) end
    for _, field in ipairs({ "lat", "lon", "geo_accuracy_km" }) do
        self:fact(volume, entity, RENAMED[field], item[field], place)
    end
    if spec.historical then self:fact(volume, entity, "historical", "yes", place) end
    local quoted = {}
    for _, quote in ipairs(item.quotes or {}) do
        local where, at = detail_place("quotes")
        if quoted[quote] then quote = nil else quoted[quote] = true end
        self:fact(where, entity, "quote", quote, at)
    end
    self:events(volume, entity, item, place)
    self:waiting(volume, entity, item, place)

    -- What the reader corrected, and what the correction hid
    local hidden, text_edited = {}, false
    for _, edit in ipairs(item.user_edits or {}) do
        local fields = edit.fields or {}
        if fields.description or fields.definition or fields.biography then text_edited = true end
    end
    for _, records in pairs(item.ai_hidden or {}) do
        for _, record in ipairs(records) do
            local at = places:of(record) or place
            if text_edited then
                hidden[#hidden + 1] = text(record.description, at, record.evidence)
            else
                self:old(volume, entity, record.description) -- put aside by a rebuild of the sheet
            end
            self:count("notes", "text_hidden_by_a_correction")
        end
    end
    for _, edit in ipairs(item.user_edits or {}) do
        local at = places:of(edit) or place
        for field, value in pairs(edit.fields or {}) do
            local is_text = field == "description" or field == "definition" or field == "biography"
            local always = field == "birth_date" or field == "birth_place" or field == "first_mention" or field == "gender"
            local named = is_text and text_field or field == "role" and role_field or field == "status" and status_field or RENAMED[field] or field
            local where, replaced = always and place or at, {}
            for _, id in ipairs(is_text and hidden or {}) do replaced[#replaced + 1] = id end
            -- A mistake, corrected from where it was first said: what was said from there to here gives way
            local since = not always and type(edit.since) == "table" and places:of(edit.since[field])
            if since and not before(at, since) then
                for _, one in ipairs(made[named] or {}) do
                    if not before(one.place, since) and not before(at, one.place) then replaced[#replaced + 1] = one.id end
                end
                where = since
            end
            self:fact(volume, entity, named, value, where, { source = "reader", replaced = #replaced > 0 and replaced or nil })
            self:count("notes", "corrections_by_the_reader")
        end
    end

    local search = {}
    for _, field in ipairs(SEARCHES) do search[field] = item[field] end
    if next(search) then self.store:put("housekeeping", { owner = entity, key = "place_search", value = json().encode(search) }) end
    -- What an undo of the reader needs, and the number of the person in the graph file
    local aside = {}
    if #corrected > 0 then aside.corrected = corrected end
    for named, one in pairs(emptied) do
        local gate = {}
        for _, key in ipairs({ "chapter_index", "chapter_pct", "page_hint", "ch_start_page", "ch_end_page" }) do gate[key] = one.gate[key] end
        aside.emptied = aside.emptied or {}
        aside.emptied[one.field] = gate
        if self.store.emptied then self.store:emptied(entity, named) end
    end
    for _, field in ipairs({ "name_backup", "ai_hidden", "graph_id", "id" }) do if filled(item[field]) then aside[field] = item[field] end end
    if next(aside) or self.store.emptied then
        self.store:put("housekeeping", { owner = entity, key = "aside " .. volume.story .. " " .. spec.list, value = next(aside) and json().encode(aside) or "{}" })
    end
    if twin then self:join(volume, entity, twin) end
    if item.sort_order then volume.order[#volume.order + 1] = { item.sort_order, entity } end

    local placed = { name = true, aliases = true, alias_visible_from = true, rejected_aliases = true, name_locked = true,
        name_backup = true, corrected = true, graph_id = true, states = true, history = true, visible_from = true, description = true,
        definition = true, biography = true, role = true, status = true, rich_from = true, rich_visible_from = true,
        birth_verified = true, birth_estimated = true, quotes = true, events = true, pending_rich = true,
        user_edits = true, ai_hidden = true, lat = true, lon = true, geo_accuracy_km = true }
    for _, fields in ipairs({ DETAILS, PLAIN, SEARCHES }) do for _, field in ipairs(fields) do placed[field] = true end end
    for field, value in pairs(item) do
        if not placed[field] and not DERIVED[field] and filled(value) then self:count("unplaced", spec.list .. "." .. tostring(field)) end
    end
end

-- Two entities that are one. Known from the first moment either is, as a mistake was wrong from the start.
function Import:join(volume, from, to)
    local a, b = self.first_place[from], self.first_place[to]
    local first = a
    if b.volume.position < a.volume.position or (a.volume == b.volume and before(b.place, a.place)) then first = b end
    self.store:add("link", self:row("link", first.volume, first.place, { kind = "same", nature = "mistake", from_id = from,
        to_id = to, source = "import" }))
    self:count("rows", "joined")
end

function Import:merges(volume, data)
    for _, merge in ipairs(data.entity_merges or {}) do
        local spec
        for _, one in ipairs(LISTS) do if one.list == merge.category then spec = one end end
        -- keep: the entry before the merge. name: what it is called since. removed: the one that went into it.
        local kept = spec and (self.known[spec.kind .. ":" .. fold(merge.name)] or self.known[spec.kind .. ":" .. fold(merge.keep)])
        if merge.graph_only then
            self:count("left_out", "merge_of_the_graph_only")
        elseif not kept then
            self:count("left_out", "merge_whose_entry_is_gone")
        else
            local item = merge.entity
            if not item then
                item = { name = merge.removed, aliases = merge.aliases }
                self:count("notes", "merge_with_names_and_text_only")
            end
            local copy = {}
            for field, value in pairs(item) do copy[field] = value end
            copy.name = copy.name or merge.removed
            copy.graph_id, copy.is_series, copy.from_series, copy.source = nil, nil, nil, nil
            if not copy.visible_from and not filled(copy.states) and not filled(copy.history) then
                local first = self.first_place[kept]
                local at = first.volume == volume and first.place or { chapter = volume.places.first, at = 0 }
                copy.visible_from = { chapter_index = at.chapter, chapter_pct = at.at }
            end
            -- It must not be taken for the one it was merged into, nor for one of an earlier volume
            local key = spec.kind .. ":" .. fold(copy.name)
            local before_merge = self.known[key]
            self.known[key] = nil
            local names = self.merged_names
            self.merged_names = {}
            self:entry(volume, spec, copy)
            self.merged_names = names
            local entity = self.known[key]
            self.known[key] = before_merge or entity
            self:old(volume, entity, merge.description)
            self:join(volume, entity, kept)
        end
    end
end

function Import:deleted(volume, data)
    for _, gone in ipairs(data.deleted_entities or {}) do
        local spec
        for _, one in ipairs(LISTS) do if one.list == gone.category then spec = one end end
        if spec then
            local id = self.known[spec.kind .. ":" .. fold(gone.name)]
            if not id then
                local copy = {}
                for field, value in pairs(gone.entity or {}) do copy[field] = value end
                copy.name, copy.aliases = copy.name or gone.name, copy.aliases or gone.aliases
                self:entry(volume, spec, copy)
                id = self.known[spec.kind .. ":" .. fold(copy.name)]
            end
            local place = volume.places:of(gone.entity and gone.entity.visible_from) or { chapter = volume.places.first, at = 0 }
            self.store:add("decision", self:row("decision", volume, place, { kind = "deleted", subject = id }))
            self:count("rows", "deleted")
        else
            self:count("unplaced", "deleted_entities." .. tostring(gone.category))
        end
    end
end

-- The AI describes a whole chapter at once, and its moments have no page. They come in order, each a little
-- before its equal share of the chapter: the last one takes some room too. An event with a place of its own
-- keeps it for its moments. The same estimate as xray_chapter_events.lua.
M.PART_SHARE = 0.75
function M.partPlace(head_at, position, count)
    if head_at < 1 or count < 1 then return head_at end
    return M.PART_SHARE * (position - 1) / count
end

-- Whoever is named in an event: recognised by an exact name, else only the words
function Import:tookPart(volume, event, role, name, kind, place)
    if not present(name) then return end
    local id = self.known[kind .. ":" .. fold(name)] or self.other_names[kind .. ":" .. fold(name)]
    self:count("notes", id and "named_in_events_recognised" or "named_in_events_words_only")
    self.store:add("event_entity", self:row("event_entity", volume, place, { event_id = event, entity_id = id or nil,
        named_as = name, role = role }))
end

function Import:timeline(volume, data)
    local stories, told = {}, {}
    for _, story in pairs(data.chapter_narratives or {}) do
        if type(story) == "table" and story.chapter_index then
            stories[story.chapter_index] = stories[story.chapter_index] or {}
            table.insert(stories[story.chapter_index], story)
        end
    end
    local known_fields = { chapter = true, chapter_index = true, chapter_pct = true, page = true, end_page = true, event = true,
        date = true, date_label = true, start = true, ["end"] = true, span_label = true, place = true, source_quote = true,
        moments = true, travels = true, note = true, story_id = true, story_title = true }
    local function parts(event, list, head, travels)
        for i, part in ipairs(list or {}) do
            local at = { chapter = head.chapter, at = M.partPlace(head.at, i, #list) }
            local id = self.store:add("event", self:row("event", volume, at, { part_of = event, position = i, title = part.label,
                summary = part.summary, date = part.at, note = travels and "journey" or nil, source = "import" }))
            self:count("rows", travels and "journeys" or "moments")
            self:tookPart(volume, id, "where", part.place, "place", at)
            self:tookPart(volume, id, "from", part.from, "place", at)
            self:tookPart(volume, id, "to", part.to, "place", at)
            for _, name in ipairs(part.characters or {}) do self:tookPart(volume, id, "who", name, "person", at) end
        end
    end
    for _, item in ipairs(data.timeline or {}) do
        for field, value in pairs(item) do
            if not known_fields[field] and filled(value) then self:count("unplaced", "timeline." .. field) end
        end
        local place = volume.places:of(item)
        -- A summary tells the whole chapter: without a place inside it, only its end is safe
        if place and not item.chapter_pct then place = { chapter = place.chapter, at = 1 } end
        if not place then
            place = { chapter = volume.places.last, at = 1 }
            self:count("notes", "event_without_position")
        end
        -- The frieze of the chapter repeats its event: what it adds is a note, and moments if missing
        local story
        for _, one in ipairs(stories[item.chapter_index] or {}) do
            if not story and not told[one] and fold(one.event) == fold(item.event) then story = one end
        end
        if story then told[story] = true end
        story = story or {}
        local function either(field) return present(item[field]) and item[field] or present(story[field]) and story[field] or nil end
        local id = self.store:add("event", self:row("event", volume, place, { title = item.chapter, summary = item.event,
            date = either("date"), date_said = either("date_label"), start = either("start"), ["until"] = either("end"),
            span = either("span_label"), note = either("note"), passage = either("source_quote"), source = "import" }))
        self:count("rows", "events")
        self:tookPart(volume, id, "where", either("place"), "place", place)
        if present(story.location) and fold(story.location) ~= fold(either("place")) then
            self:tookPart(volume, id, "where", story.location, "place", place)
        end
        parts(id, filled(item.moments) and item.moments or story.moments, place, false)
        parts(id, filled(item.travels) and item.travels or story.travels, place, true)
    end
    for _, list in pairs(stories) do
        for _, one in ipairs(list) do if not told[one] then self:count("left_out", "frieze_without_its_event") end end
    end
end

function Import:volume(volume)
    local data = volume.data
    self.store:put("book", { id = volume.book, title = data.book_title or data.title or volume.title, author = data.author or data.book_author,
        language = volume.language, series_id = self.series, series_number = volume.number })
    self.store:put("story", { id = volume.story, book_id = volume.book, number = 1 })
    for number, title in pairs(volume.places.titles) do
        self.store:put("chapter", { id = volume.story .. "/" .. number, story_id = volume.story, number = number, title = title })
    end
    for _, spec in ipairs(LISTS) do
        for _, item in ipairs(data[spec.list] or {}) do self:entry(volume, spec, item) end
    end
    if not self.partial then
        self:merges(volume, data)
        self:deleted(volume, data)
    end
    for _, spec in ipairs(LISTS) do
        for _, item in ipairs(data[spec.list] or {}) do
            local id = self.known[spec.kind .. ":" .. fold(item.name)]
            for _, name in ipairs(item.aliases or {}) do
                local key = spec.kind .. ":" .. fold(name)
                -- A name two entries share points to nobody
                if self.other_names[key] ~= nil and self.other_names[key] ~= id then self.other_names[key] = false
                else self.other_names[key] = id end
            end
        end
    end
    self:timeline(volume, data)
    table.sort(volume.order, function(a, b) return a[1] < b[1] end)
    local order = {}
    for i, one in ipairs(volume.order) do order[i] = one[2] end
    if not self.partial then
        self.store:put("housekeeping", { owner = volume.book, key = "order", value = table.concat(order, " ") })
    end
    for _, field in ipairs(KEPT_AS_IS) do
        if filled(data[field]) then
            self.store:put("housekeeping", { owner = volume.book, key = field, value = json().encode(data[field]) })
        end
    end
    local keys = {}
    for key, story in pairs(data.chapter_narratives or {}) do
        if type(story) == "table" and story.chapter_index then
            keys[#keys + 1] = { key = key, chapter = story.chapter_index, page = story.page, location = story.location, note = story.note,
                event = fold(story.event) }
        end
    end
    table.sort(keys, function(a, b) return tostring(a.key) < tostring(b.key) end)
    if #keys > 0 then self.store:put("housekeeping", { owner = volume.book, key = "friezes", value = json().encode(keys) }) end
    for field, value in pairs(data) do
        if not BOOK_COLUMNS[field] and not BOOK_DERIVED[field] and filled(value) then
            if type(value) == "function" or type(value) == "userdata" then
                self:count("unplaced", "book." .. field)
            else
                self.store:put("housekeeping", { owner = volume.book, key = field, value = json().encode(value) })
            end
        end
    end
end

--[[
    volumes: list of { data = what the file of the book holds, title, language }, any order. For a
             part of a volume (xray_library.lua): book, its id, and places, made from the whole
    options: series (its slug, or nil for a book alone), series_title, graph (the family graph, only to
             know who is who),
             trace (a table that receives the entity of each entry, to compare)
    All or nothing. Returns the report.
]]
function M.run(store, volumes, options)
    options = options or {}
    local self = setmetatable({ store = store, series = options.series, graph_people = options.graph and options.graph.people,
        trace = options.trace, partial = options.partial, known = options.known or {}, other_names = {}, kinds = {}, texts = {}, names_of = {}, values = {}, first_place = {}, merged_names = {}, volumes = {}, key_count = {},
        report = { rows = {}, notes = {}, left_out = {}, unplaced = {} } }, Import)
    local list = {}
    for i, given in ipairs(volumes) do
        local data = given.data
        local title = data.book_title or data.title or given.title or ("book " .. i)
        local book = given.book or shortId(fold(title) .. "|" .. fold(data.author or data.book_author))
        list[i] = { given = given, data = data, title = title, language = given.language, number = tonumber(data.series_index), book = book,
            story = book .. "#1", places = given.places or Places.new(data), used = {}, order = {}, entries = 0 }
    end
    table.sort(list, function(a, b) return (a.number or 0) < (b.number or 0) end)
    for i, volume in ipairs(list) do
        volume.position = i
        volume.last = i == #list
        if volume.number then self.volumes[volume.number] = volume end
        volume.given.book, volume.given.story = volume.book, volume.story
        for _, merge in ipairs(volume.data.entity_merges or {}) do
            if not merge.graph_only then
                self.merged_names[fold(merge.removed)] = true
                for _, name in ipairs(merge.aliases or {}) do self.merged_names[fold(name)] = true end
            end
        end
    end
    store:write(function()
        if self.series then store:put("series", { id = self.series, title = options.series_title or self.series }) end
        for _, volume in ipairs(list) do
            if #store:find("book", { id = volume.book }) > 0 then error("import: this book is already in the store", 0) end
            self:volume(volume)
        end
    end)
    self.report.stories = {}
    for i, volume in ipairs(list) do self.report.stories[i] = volume.story end
    return self.report
end

M.Places = Places
function M.bookId(title, author) return shortId(fold(title) .. "|" .. fold(author)) end

return M
