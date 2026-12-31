--[[
    xray_store_export.lua
    The entries of one volume in the form today's screens know, made from the store. The opposite of
    xray_store_import.lua. Goes away with the last screen that needs it (step 14).

    Nothing here decides what the reader may see: every place is handed out with what it guards, as
    before. Only details that hold one value at a time depend on the place given in options.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Import = require(plugin_path .. "xray_store_import")

local M = {}

local DETAILS = { "occupation", "physical_traits", "mental_traits", "opinions", "decisive_actions",
    "first_mention", "birth_date", "birth_place", "death_date", "death_place", "age" }
local PLAIN = { gender = "gender", sex = "sex", importance = "importance", context = "context_in_book", category = "category",
    expanded = "expanded", wikipedia_lang = "wikipedia_lang", wikipedia_title = "wikipedia_title", wikipedia_url = "wikipedia_url" }
local NUMBERS = { latitude = "lat", longitude = "lon", accuracy_km = "geo_accuracy_km" }
-- What a figure of history is called in today's second list
local PUBLIC = { public_role = "role", public_status = "status" }
local CHANGING = { description = true, biography = true, role = true, status = true, change = true }
local IS_DETAIL = {}
for _, field in ipairs(DETAILS) do IS_DETAIL[field] = true end

local function json()
    local ok, lib = pcall(require, "json")
    return ok and lib or require("rapidjson")
end
local function decoded(text)
    local ok, value = pcall(json().decode, text)
    return ok and value or nil
end

local function before(a, b)
    if a.known_chapter ~= b.known_chapter then return a.known_chapter < b.known_chapter end
    if a.known_at ~= b.known_at then return a.known_at < b.known_at end
    return a.number < b.number
end
local function later(a, b)
    if a.known_chapter ~= b.known_chapter then return a.known_chapter > b.known_chapter end
    return a.known_at > b.known_at
end

local Export = {}
Export.__index = Export

--[[
    options: place { chapter, at } of the reader (nil: everything reached),
             page_of(chapter, at) the page of a place in the present layout, or nil
]]
function M.open(store, book, options)
    options = options or {}
    local self = setmetatable({ store = store, book = book, story = book.id .. "#1", place = options.place,
        page_of = options.page_of or function() end, titles = {}, rows = {} }, Export)
    for _, chapter in ipairs(store:find("chapter", { story_id = self.story })) do self.titles[chapter.number] = chapter.title end
    self.withdrawn, self.takes = {}, {}
    for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do self.withdrawn[row.subject] = true end
    for _, row in ipairs(store:find("replaces")) do
        self.takes[row.old_id] = self.takes[row.old_id] or {}
        table.insert(self.takes[row.old_id], row.new_id)
    end
    return self
end

function Export:gate(row)
    return { chapter_index = row.known_chapter, chapter_pct = row.known_at, chapter_title = self.titles[row.known_chapter],
        page_hint = self.page_of(row.known_chapter, row.known_at),
        -- With them, a share of 0 is a place and not a default (see Places:of in the import)
        ch_start_page = self.page_of(row.known_chapter, 0) or 0, ch_end_page = self.page_of(row.known_chapter, 1) or 0 }
end

function Export:reached(row)
    local place = self.place
    return not place or row.known_chapter < place.chapter or (row.known_chapter == place.chapter and row.known_at <= place.at + 0.0005)
end

-- Rows still standing. One whose place was taken by a row of a later place still holds until then.
function Export:standing(rows)
    local by_id, out = {}, {}
    for _, row in ipairs(rows) do by_id[row.id] = row end
    for _, row in ipairs(rows) do
        local gone = self.withdrawn[row.id]
        for _, id in ipairs(self.takes[row.id] or {}) do
            local new = by_id[id]
            -- Even when the new one was withdrawn since: what was replaced does not come back by itself
            if new and not later(new, row) then gone = true end
        end
        if not gone then out[#out + 1] = row end
    end
    table.sort(out, before)
    return out
end

function Export:grouped(name, column, where)
    local groups = {}
    for _, row in ipairs(self:standing(self.store:find(name, where or { known_story = self.story }))) do
        groups[row[column]] = groups[row[column]] or {}
        table.insert(groups[row[column]], row)
    end
    return groups
end

function Export:prepare()
    self.names, self.facts = self:grouped("name", "entity_id"), self:grouped("fact", "entity_id")
    self.hidden, self.deleted = {}, {}
    for _, row in ipairs(self:standing(self.store:find("decision", { kind = "deleted" }))) do
        self.hidden[row.subject], self.deleted[row.subject] = true, true
    end
    for _, row in ipairs(self:standing(self.store:find("link", { kind = "same" }))) do
        if row.nature ~= "not" then
            self.hidden[row.from_id] = true
        end
    end
    self.kinds = {}
    for _, row in ipairs(self:standing(self.store:find("fact", { field = "kind" }))) do self.kinds[row.entity_id] = row.value end
    self.aside, self.search = {}, {}
    for _, row in ipairs(self.store:find("housekeeping")) do
        if row.key == "place_search" then self.search[row.owner] = decoded(row.value)
        else
            local story, list = row.key:match("^aside (%S+) (%S+)$")
            if story == self.story then
                self.aside[row.owner] = self.aside[row.owner] or {}
                self.aside[row.owner][list] = decoded(row.value)
            end
        end
    end
    self.life, self.at_event = {}, self:grouped("event_entity", "event_id")
    self.events, self.parts = {}, {}
    for _, row in ipairs(self:standing(self.store:find("event", { known_story = self.story }))) do
        if row.part_of then
            self.parts[row.part_of] = self.parts[row.part_of] or {}
            table.insert(self.parts[row.part_of], row)
        elseif row.note == "life" then
            for _, one in ipairs(self.at_event[row.id] or {}) do
                if one.role == "who" and one.entity_id then
                    self.life[one.entity_id] = self.life[one.entity_id] or {}
                    table.insert(self.life[one.entity_id], row)
                end
            end
        else
            self.events[#self.events + 1] = row
        end
    end
    return self
end

local function lower(text) return utils:utf8Lower(text) end

-- One entry. list: which of today's lists it is made for.
function Export:sheet(id, list)
    local facts, names = self.facts[id] or {}, self.names[id] or {}
    local aside = self.aside[id] and self.aside[id][list] or {}
    local item = { entity_id = id, graph_id = aside.graph_id, id = aside.id, name_backup = aside.name_backup, ai_hidden = aside.ai_hidden, corrected = aside.corrected }
    local historical = list == "historical_figures"
    local text_field = historical and "biography" or "description"

    local first
    for _, row in ipairs(names) do if row.kind ~= "refused" and (not first or before(row, first)) then first = row end end
    if not first then return nil end
    -- Somebody with two sheets: each begins with its own first text
    local other
    for _, row in ipairs(facts) do
        if row.field == (historical and "description" or "biography") then other = true end
    end
    if other then
        for _, row in ipairs(facts) do if row.field == text_field then first = row break end end
    end

    -- Names
    local main
    for _, row in ipairs(names) do
        if row.kind == "main" and (not main or row.source == "reader" or main.source ~= "reader") then main = row end
    end
    main = main or first
    item.name, item.name_locked = main.text, main.source == "reader" or nil
    local seen, gates = { [lower(main.text)] = true }, {}
    item.aliases = {}
    local function alias(row)
        local key = lower(row.text)
        if row.kind == "refused" or seen[key] then return end
        seen[key] = true
        table.insert(item.aliases, row.text)
        if later(row, first) then gates[key] = self:gate(row) end
    end
    local refused = {} -- once each: said twice, it was written once more at every save
    for _, row in ipairs(names) do
        if row.kind == "refused" and not refused[lower(row.text)] then
            refused[lower(row.text)] = true
            item.rejected_aliases = item.rejected_aliases or {}
            table.insert(item.rejected_aliases, row.text)
            seen[lower(row.text)] = true
        end
    end
    for _, row in ipairs(names) do alias(row) end
    if next(gates) then item.alias_visible_from = gates end
    item.visible_from = self:gate(first)

    -- Texts, roles and statuses: one state for each place where something changes
    local places, edits = {}, {}
    local function at_place(row)
        local last = places[#places]
        if last and last.row.known_chapter == row.known_chapter and last.row.known_at == row.known_at
            and not (row.field == text_field and last[text_field]) then return last end
        places[#places + 1] = { row = row }
        return places[#places]
    end
    local values, waiting, quotes = {}, {}, {}
    local function wait(row, field, value)
        local one
        for _, other in ipairs(waiting) do if not later(row, other.row) and not later(other.row, row) then one = other end end
        if not one then
            one = { row = row, src = { name = item.name } }
            waiting[#waiting + 1] = one
        end
        if field == "quotes" then
            one.src.quotes = one.src.quotes or {}
            table.insert(one.src.quotes, value)
        else
            one.src[field] = value
        end
    end
    local quoted = {}
    for _, row in ipairs(facts) do
        local field = row.field
        if field == "quote" then
            if quoted[row.value] then field = nil end -- the same words from two scans
            quoted[row.value] = true
        end
        if not field then -- said already
        elseif PUBLIC[field] then
            field = historical and PUBLIC[field] or "public"
        elseif historical and (field == "role" or field == "status") then
            field = "public"
        end
        if field == "public" then
            values.other_list = true
        elseif row.source == "reader" and field ~= "kind" and field ~= "quote" then
            local edit = edits[#edits]
            if not edit or later(row, edit.row) or edit.fields[field] then
                edit = { row = row, fields = {} }
                edits[#edits + 1] = edit
            end
            edit.fields[field == text_field and (list == "terms" and "definition" or text_field) or PLAIN[field] or field] = row.value
        elseif field == "biography" and not historical or field == "description" and historical then
            values.other_list = true
        elseif CHANGING[field] then
            local one = at_place(row)
            one[field] = row.value
            if field == text_field then one.evidence = row.passage end
        elseif field == "quote" then
            if self:reached(row) then
                quotes[#quotes + 1] = row.value
                values.quotes = row
            else
                wait(row, "quotes", row.value)
            end
        elseif field == "birth_estimated" then
            item.birth_estimated = true
        elseif IS_DETAIL[field] then
            if self:reached(row) or not later(row, first) then
                local old = values[field]
                if not old or row.source == "verified" or old.source ~= "verified" then values[field] = row end
            else
                wait(row, field, row.value)
            end
        elseif PLAIN[field] then
            item[field == "importance" and historical and "importance_in_book" or PLAIN[field]] = row.value
        elseif NUMBERS[field] then
            item[NUMBERS[field]] = tonumber(row.value)
        end
    end

    local role, status, text
    -- What was said before a correction is not said again after it: it would win over the correction
    local corrected = {}
    for _, edit in ipairs(edits) do
        for field in pairs(edit.fields) do
            field = (field == "description" or field == "definition" or field == "biography") and text_field or field
            corrected[field] = corrected[field] or {}
            table.insert(corrected[field], edit.row)
        end
    end
    local said = {}
    local function kept(field, old, one)
        if one[field] then said[field] = one.row return one[field] end
        for _, row in ipairs(old and corrected[field] or {}) do
            if later(one.row, row) and not later(said[field], row) then return nil end
        end
        return old
    end
    for _, one in ipairs(places) do
        role, status, text = kept("role", role, one), kept("status", status, one), kept(text_field, text, one)
        if text or list == "characters" then
            item.states = item.states or {}
            local state = self:gate(one.row)
            state.description, state.role, state.status = text, role, status
            state.evidence, state.change = one.evidence, one.change
            table.insert(item.states, state)
        end
    end
    -- The entry itself keeps the last words there were, for what reads it without a place
    for i = #places, 1, -1 do role, status, text = role or places[i].role, status or places[i].status, text or places[i][text_field] end
    item.role, item.status = role, status
    if list == "terms" then item.definition = text elseif historical then item.biography = text end
    item.description = text

    for _, field in ipairs(DETAILS) do
        local row = values[field]
        if row then
            item[field] = row.value
            if later(row, first) then
                item.rich_from = item.rich_from or {}
                item.rich_from[field] = self:gate(row)
            end
        end
    end
    if values.birth_date and values.birth_date.source == "verified" then item.birth_verified = true end
    if #quotes > 0 then
        item.quotes = quotes
        if later(values.quotes, first) then
            item.rich_from = item.rich_from or {}
            item.rich_from.quotes = self:gate(values.quotes)
        end
    end
    for _, one in ipairs(waiting) do
        item.pending_rich = item.pending_rich or {}
        table.insert(item.pending_rich, { gate = self:gate(one.row), src = one.src })
    end
    for _, edit in ipairs(edits) do
        item.user_edits = item.user_edits or {}
        local record = self:gate(edit.row)
        record.fields = edit.fields
        table.insert(item.user_edits, record)
    end
    for field, gate in pairs(aside.emptied or {}) do
        item.user_edits = item.user_edits or {}
        local record
        for _, one in ipairs(item.user_edits) do if one.chapter_index == gate.chapter_index and one.chapter_pct == gate.chapter_pct and one.fields[field] == nil then record = one end end
        if not record then
            record = { chapter_index = gate.chapter_index, chapter_pct = gate.chapter_pct, page_hint = gate.chapter_index and self.page_of(gate.chapter_index, gate.chapter_pct or 0) or gate.page_hint,
                ch_start_page = gate.chapter_index and self.page_of(gate.chapter_index, 0), ch_end_page = gate.chapter_index and self.page_of(gate.chapter_index, 1), fields = {} }
            table.insert(item.user_edits, record)
        end
        record.fields[field] = ""
    end
    for _, row in ipairs(self.life[id] or {}) do
        item.events = item.events or {}
        table.insert(item.events, { type = row.title, note = row.summary, date = row.date, quote = row.passage,
            place = self:words(row.id, "where"), visible_from = self:gate(row) })
    end
    for field, value in pairs(self.search[id] or {}) do item[field] = value end
    return item
end

function Export:words(event, role, all)
    local out = {}
    for _, row in ipairs(self.at_event[event] or {}) do
        if row.role == role then
            local name = row.named_as
            if not name and row.entity_id then
                for _, one in ipairs(self.names[row.entity_id] or {}) do if one.kind == "main" then name = one.text end end
            end
            out[#out + 1] = name
        end
    end
    if all then return out end
    return out[1]
end

function Export:timeline(data, friezes)
    data.timeline = {}
    for _, row in ipairs(self.events) do
        local event = self:gate(row)
        local index = event.chapter_index
        event = { chapter = row.title, chapter_index = index, chapter_pct = row.known_at, event = row.summary, date = row.date,
            date_label = row.date_said, start = row.start, ["end"] = row["until"], span_label = row.span, source_quote = row.passage,
            place = self:words(row.id, "where"), page = self.page_of(index, 0), end_page = self.page_of(index, 1) }
        for _, part in ipairs(self.parts[row.id] or {}) do
            local journey = part.note == "journey"
            local key = journey and "travels" or "moments"
            event[key] = event[key] or {}
            local one = { label = part.title, summary = part.summary, characters = self:words(part.id, "who", true) }
            if journey then
                one.from, one.to = self:words(part.id, "from"), self:words(part.id, "to")
            else
                one.at, one.place = part.date, self:words(part.id, "where")
            end
            one.position = part.position
            table.insert(event[key], one)
        end
        for _, key in ipairs({ "moments", "travels" }) do
            table.sort(event[key] or {}, function(a, b) return (a.position or 0) < (b.position or 0) end)
            for _, one in ipairs(event[key] or {}) do one.position = nil end
        end
        table.insert(data.timeline, event)
        local frieze
        for _, one in ipairs(friezes or {}) do
            if not frieze and not one.used and one.chapter == index and (one.event == Import.fold(row.summary) or one.event == nil) then frieze = one end
        end
        if frieze then
            frieze.used = true
            data.chapter_narratives = data.chapter_narratives or {}
            local function text(value) return value or "" end
            data.chapter_narratives[frieze.key] = { book_index = data.series_index, chapter_index = index, chapter_title = row.title,
                page = frieze.page, event = text(row.summary), date = text(row.date), date_label = text(row.date_said),
                place = text(event.place), start = text(row.start), ["end"] = text(row["until"]), span_label = text(row.span),
                location = text(frieze.location or event.place), note = text(row.note or frieze.note), source_quote = text(row.passage),
                moments = event.moments or {}, travels = event.travels or {} }
        end
    end
end

-- The whole volume, as the file of a book holds it
function Export:volume()
    self:prepare()
    local book = self.book
    local data = { title = book.title, book_title = book.title, author = book.author, series_slug = book.series_id,
        series_index = book.series_number, characters = {}, historical_figures = {}, locations = {}, terms = {} }
    if book.series_id then
        local series = self.store:find("series", { id = book.series_id })[1]
        data.series = series and series.title
    end
    local friezes, order
    for _, row in ipairs(self.store:find("housekeeping", { owner = book.id })) do
        if row.key == "order" then order = row.value
        elseif row.key == "friezes" then friezes = decoded(row.value)
        else data[row.key] = decoded(row.value) end
    end
    local rank, count = {}, 0
    for id in (order or ""):gmatch("%S+") do
        count = count + 1
        rank[id] = rank[id] or count
    end
    local ids = {}
    local second_only = {}
    for id in pairs(self.names) do
        if self.hidden[id] and not self.deleted[id] then
            for _, row in ipairs(self.facts[id] or {}) do if row.field == "historical" then second_only[id] = true end end
        end
        if not self.hidden[id] or second_only[id] then ids[#ids + 1] = id end
    end
    table.sort(ids, function(a, b)
        local x, y = rank[a] or math.huge, rank[b] or math.huge
        if x ~= y then return x < y end
        return self.names[a][1].number < self.names[b][1].number
    end)
    for _, id in ipairs(ids) do
        local kind, lists = self.kinds[id], {}
        if kind == "place" then lists[1] = "locations"
        elseif kind == "term" or kind == "group" then lists[1] = "terms"
        else
            local historical, character
            for _, row in ipairs(self.facts[id] or {}) do
                if row.field == "historical" then historical = true
                elseif row.field == "description" then character = true end
            end
            if (character or not historical) and not second_only[id] then lists[1] = "characters" end
            if historical then lists[#lists + 1] = "historical_figures" end
        end
        for _, list in ipairs(lists) do
            local item = self:sheet(id, list)
            if item then
                item.sort_order = #data[list] + 1
                table.insert(data[list], item)
            end
        end
    end
    self:timeline(data, friezes)
    return data
end

-- All the volumes of the store that belong to a series, or one book
function M.volumes(store, where, options)
    local out = {}
    for _, book in ipairs(store:find("book", where)) do out[#out + 1] = M.open(store, book, options):volume() end
    table.sort(out, function(a, b) return (a.series_index or 0) < (b.series_index or 0) end)
    return out
end

return M
