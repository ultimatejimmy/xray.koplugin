--[[
    xray_view.lua
    What the reader may know, at one place of one story. The only file that decides it: screens ask
    a view, never the store. See docs/data-model.md, section 5.

    Reads only. A view is made for one position and thrown away when the page changes.

    What is in reach depends on the story that is open:
    - this story: up to the page, or all of it when the reader chose "whole book"
    - earlier volumes of the same series: all of it. They count as read
    - later volumes: nothing, ever
    - another story of the same book, another series: only about an entity shared with it, and only
      up to the place reached there
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Rules = require(plugin_path .. "xray_model_rules")
local utils = require(plugin_path .. "xray_utils")

local View = {}
View.__index = View

local EVERYTHING = { chapter = math.huge, at = 1 }
local WIDER = { -- scopes that reach beyond a story of a collection, and beyond a series
    book = { book = true, series = true, library = true },
    library = { library = true },
}

local function listed(columns, prefix)
    local out = {}
    for i, name in ipairs(columns) do out[i] = prefix .. '"' .. name .. '"' end
    return table.concat(out, ",")
end

-- position: { story, chapter, at, whole }
function View.new(store, position)
    local self = setmetatable({ store = store, position = position, cache = {} }, View)
    self:_findReach()
    return self
end

function View:_findReach()
    local store, open = self.store, self.position.story
    local stories = store:query({ "id", "number", "book_id", "series_id", "series_number" }, [[
        SELECT story.id, story.number, story.book_id, book.series_id, book.series_number
        FROM story JOIN book ON book.id = story.book_id]])
    local reading = {}
    for _, row in ipairs(store:find("reading")) do reading[row.story_id] = row end
    local here
    for _, story in ipairs(stories) do if story.id == open then here = story end end
    if not here then error("view: unknown story", 0) end

    self.reach, self.order = {}, {}
    for _, story in ipairs(stories) do
        local reached = reading[story.id]
        local same_series = here.series_id and story.series_id == here.series_id
        if story.id == open then
            self.reach[open] = self.position.whole and { limit = EVERYTHING }
                or { limit = { chapter = self.position.chapter, at = self.position.at or 0 } }
        elseif story.book_id == here.book_id then
            if reached then self.reach[story.id] = { limit = reached, shared = WIDER.book } end
        elseif same_series then
            if story.series_number and here.series_number and story.series_number < here.series_number then
                self.reach[story.id] = { limit = EVERYTHING }
            end
        elseif reached then
            self.reach[story.id] = { limit = reached, shared = WIDER.library }
        end
        -- Which of two facts is the later one: the open story last, other series first
        local group = story.id == open and 3 or same_series and 2 or story.book_id == here.book_id and 1 or 0
        self.order[story.id] = { group, story.series_number or 0, story.number or 0 }
    end
end

function View:bookOf(story)
    local row = self.store:find("story", { id = story })[1]
    return row and self.store:find("book", { id = row.book_id })[1]
end

-- Below zero when a is told before b, zero at the same place
function View:comparePlace(a, b)
    if self:_later(a, b) then return 1 end
    return self:_later(b, a) and -1 or 0
end

-- Is a the later one? Falls back on the numbers of the rows, so that every device answers the same.
function View:_later(a, b)
    if a.known_story ~= b.known_story then
        local x, y = self.order[a.known_story], self.order[b.known_story]
        for i = 1, 3 do if x[i] ~= y[i] then return x[i] > y[i] end end
        return a.known_story > b.known_story
    end
    if a.known_chapter ~= b.known_chapter then return a.known_chapter > b.known_chapter end
    if a.known_at ~= b.known_at then return a.known_at > b.known_at end
    return nil
end

local function madeLater(a, b)
    if a.made_on == b.made_on then return a.number > b.number end
    return a.made_on > b.made_on
end

function View:_scopes()
    if not self.cache.scopes then
        local scopes = {}
        for _, row in ipairs(self.store:find("entity")) do scopes[row.id] = row.scope_kind end
        self.cache.scopes = scopes
    end
    return self.cache.scopes
end

local ENTITY_COLUMNS = { name = { "entity_id" }, fact = { "entity_id" }, link = { "from_id", "to_id" }, event_entity = { "entity_id" } }

-- Rows of one table within reach, without those whose place was taken by another row within reach.
function View:rows(name)
    local kept = self.cache[name]
    if not kept then
        local only = self.only and self.only[name]
        kept = self:_read(name, only and only.sql, only and only.values)
        self.cache[name] = kept
    end
    return kept
end

-- Whether a row that was not read, as it is not one of those asked for, is within reach
function View:_isReached(name, id)
    local row = self.store:find(name, { id = id })[1]
    local reach = row and self.reach[row.known_story]
    if not reach then return false end
    local limit = reach.limit
    if row.known_chapter > limit.chapter or (row.known_chapter == limit.chapter and row.known_at > limit.at) then return false end
    for _, column in ipairs(reach.shared and ENTITY_COLUMNS[name] or {}) do
        if not row[column] or not reach.shared[self:_scopes()[row[column]]] then return false end
    end
    return not reach.shared or ENTITY_COLUMNS[name] ~= nil
end

-- where, values: a condition on `t`, to read only some of them
function View:_read(name, where, values)
    local Schema = require(plugin_path .. "xray_store_schema")
    local columns = Schema.by_name[name].names
    local sql = "SELECT " .. listed(columns, "t.") .. ' FROM "' .. name .. '" t WHERE t.known_story = ?'
        .. " AND (t.known_chapter < ? OR (t.known_chapter = ? AND t.known_at <= ?))" .. (where and " AND " .. where or "") .. " ORDER BY t.rowid"
    local all, here = {}, {}
    for story, reach in pairs(self.reach) do
        local limit = reach.limit
        local chapter = limit.chapter == math.huge and 1e9 or limit.chapter
        for _, row in ipairs(self.store:query(columns, sql, story, chapter, chapter, limit.at, unpack(values or {}))) do
            local allowed = true
            if reach.shared then
                local ends = ENTITY_COLUMNS[name]
                allowed = ends ~= nil
                for _, column in ipairs(ends or {}) do
                    if not row[column] or not reach.shared[self:_scopes()[row[column]]] then allowed = false end
                end
            end
            if allowed then
                all[#all + 1] = row
                here[row.id] = true
            end
        end
    end
    if not self.cache.taken then
        local taken = {}
        for _, row in ipairs(self.store:find("replaces")) do
            taken[row.old_id] = taken[row.old_id] or {}
            table.insert(taken[row.old_id], row.new_id)
        end
        -- Taken back without anything in its place
        local withdrawn = {}
        for _, row in ipairs(self.store:find("decision", { kind = "withdrawn" })) do withdrawn[row.subject] = true end
        self.cache.taken, self.cache.withdrawn = taken, withdrawn
    end
    local kept = {}
    for _, row in ipairs(all) do
        local gone = self.cache.withdrawn[row.id] or false
        for _, new in ipairs(self.cache.taken[row.id] or {}) do if here[new] or (where and not gone and self:_isReached(name, new)) then gone = true end end
        if not gone then kept[#kept + 1] = row end
    end
    table.sort(kept, function(a, b)
        if a.id == b.id then return false end
        local later = self:_later(b, a)
        if later == nil then return madeLater(b, a) end
        return later
    end)
    return kept
end

--[[
    The same answers about one entity, reading its own rows only: the whole library is several
    megabytes, too much to open a sheet on a tablet. names, fact, facts, factByStory and lifeEvents of that
    entity; the name of another one is asked from the whole view.
]]
function View:about(id)
    local same = self:_same()
    id = same.top(id)
    local wanted, ids, waiting = {}, {}, { id }
    for other in pairs(same.joined) do if same.top(other) == id then waiting[#waiting + 1] = other end end
    while #waiting > 0 do
        local one = table.remove(waiting)
        if not wanted[one] then
            wanted[one], ids[#ids + 1] = true, one
            -- After an undone merge, the rows of one may be those of the other: see _owner
            for _, pair in ipairs(same.parted) do
                if pair[1] == one then waiting[#waiting + 1] = pair[2] elseif pair[2] == one then waiting[#waiting + 1] = pair[1] end
            end
        end
    end
    local among = "entity_id IN (?" .. (",?"):rep(#ids - 1) .. ")"
    local only = { sql = "t." .. among, values = ids }
    -- Of the events, those of their life alone: the others belong to the timeline
    local lives = " IN (SELECT w.event_id FROM event_entity w JOIN event e ON e.id = w.event_id WHERE e.note = 'life' AND w.role = 'who' AND w." .. among .. ")"
    return self:_part({ name = only, fact = only, event = { sql = "t.id" .. lives, values = ids }, event_entity = { sql = "t.event_id" .. lives, values = ids } }, id)
end

-- The same answers about everybody, but for these fields only: what a list needs
function View:light(fields)
    return self:_part({ fact = { sql = "t.field IN (?" .. (",?"):rep(#fields - 1) .. ")", values = fields } })
end

function View:_part(only, id)
    self:rows("decision")
    self:_gone()
    local cache = self.cache
    return setmetatable({ whole = self, store = self.store, position = self.position, reach = self.reach, order = self.order, only = only, subject = id,
        cache = { same = cache.same, gone = cache.gone, taken = cache.taken, withdrawn = cache.withdrawn, scopes = cache.scopes, decision = cache.decision } }, View)
end

-- Entities that are one, seen from here. The smallest id stands for all, whatever the direction of
-- the links, so that every device chooses the same. Its name is the one the links lead to.
function View:_same()
    if self.cache.same then return self.cache.same end
    local above, parted, leaves, joined = {}, {}, {}, {}
    local function top(id)
        while above[id] do id = above[id] end
        return id
    end
    for _, row in ipairs(self.cache.link or self:_read("link", "t.kind = 'same'")) do
        if row.kind == "same" then
            if row.nature == "not" then
                parted[#parted + 1] = { row.from_id, row.to_id }
            else
                leaves[row.from_id] = true
                joined[row.from_id], joined[row.to_id] = true, true
                local a, b = top(row.from_id), top(row.to_id)
                if a < b then above[b] = a elseif b < a then above[a] = b end
            end
        end
    end
    self.cache.same = { top = top, parted = parted, leaves = leaves, joined = joined }
    return self.cache.same
end

function View:one(id) return self:_same().top(id) end

-- For any script: string.lower() only knows the letters of English
local function folded(text) return (utils:utf8Lower(tostring(text or "")):gsub("^%s+", ""):gsub("%s+$", "")) end
View.folded = folded

-- When a wrong merge has been undone, what was learnt in the meantime sits on the wrong entity. The
-- name the text used says whose it is. Nothing is rewritten: it is worked out here.
function View:_owner(row, column)
    local id = row[column]
    local same = self:_same()
    if row.named_as and #same.parted > 0 then
        if not self.cache.called then
            local called = {}
            for _, name in ipairs(self:rows("name")) do
                called[name.entity_id] = called[name.entity_id] or {}
                if not name.named_as and name.kind ~= "refused" then called[name.entity_id][folded(name.text)] = true end
            end
            -- A refused name is not a name of that entity, whichever was written first
            for _, name in ipairs(self:rows("name")) do
                if name.kind == "refused" then called[name.entity_id][folded(name.text)] = nil end
            end
            self.cache.called = called
        end
        local said, called = folded(row.named_as), self.cache.called
        for _, pair in ipairs(same.parted) do
            for i = 1, 2 do
                local mine, other = pair[i], pair[3 - i]
                if id == mine and same.top(mine) ~= same.top(other)
                    and (called[other] or {})[said] and not (called[mine] or {})[said] then
                    return same.top(other)
                end
            end
        end
    end
    return same.top(id)
end

function View:_grouped(name)
    local key = name .. " by entity"
    if not self.cache[key] then
        local groups = {}
        for _, row in ipairs(self:rows(name)) do
            local id = self:_owner(row, "entity_id")
            groups[id] = groups[id] or {}
            table.insert(groups[id], row)
        end
        self.cache[key] = groups
    end
    return self.cache[key]
end

-- The rows of one table that are about this entity, the earliest first
function View:rowsOf(name, id) return self:_grouped(name)[self:one(id)] or {} end

function View:_gone()
    if not self.cache.gone then
        local gone = {}
        for _, row in ipairs(self:rows("decision")) do
            if row.kind == "deleted" then gone[self:one(row.subject)] = true end
        end
        self.cache.gone = gone
    end
    return self.cache.gone
end

-- The row that gives the main name
function View:mainRow(id)
    local leaves, main = self:_same().leaves, nil
    local rows = self:rowsOf("name", id)
    for _, row in ipairs(rows) do
        if row.kind == "main" then
            local better = not main or (leaves[main.entity_id] and not leaves[row.entity_id])
            if main and not leaves[main.entity_id] == not leaves[row.entity_id] then
                better = Rules.source_rank[row.source] >= Rules.source_rank[main.source]
            end
            if better then main = row end
        end
    end
    return main or rows[1]
end

-- Decisions to leave a name out of the lists, although the book still uses it for this one
function View:hiddenNames(id)
    local out = {}
    id = self:one(id)
    for _, row in ipairs(self:rows("decision")) do
        if row.kind == "name_hidden" and row.other and self:one(row.subject) == id then out[#out + 1] = row end
    end
    return out
end

-- Main name first, then the others in the order the reader met them. Empty: not known here.
function View:names(id)
    id = self:one(id)
    if self.subject and self.subject ~= id then return self.whole:about(id):names(id) end
    if self:_gone()[id] then return {} end
    local rows, refused, seen, out, main = self:rowsOf("name", id), {}, {}, {}, self:mainRow(id)
    for _, row in ipairs(rows) do if row.kind == "refused" then refused[folded(row.text)] = true end end
    -- Not in the list, but the book may still say it: the sheet opens under that name. Never the main one.
    for _, row in ipairs(self:hiddenNames(id)) do refused[folded(row.other)] = true end
    if main then
        out[1] = main.text
        seen[folded(main.text)] = true
    end
    for _, row in ipairs(rows) do
        local key = folded(row.text)
        if row.kind ~= "refused" and not refused[key] and not seen[key] then
            seen[key] = true
            out[#out + 1] = row.text
        end
    end
    return out
end

function View:nameOf(id) return self:names(id)[1] end
function View:isKnown(id) return self:nameOf(id) ~= nil end

local function better(self, field, a, b) -- does b take the place of a?
    local rank_a, rank_b = Rules.source_rank[a.source], Rules.source_rank[b.source]
    if Rules.fixed[field] and rank_a ~= rank_b then return rank_b > rank_a end
    local later = self:_later(b, a)
    if later ~= nil then return later end
    if rank_a ~= rank_b then return rank_b > rank_a end
    return madeLater(b, a)
end

-- The row that holds now for a field: for what never changes (birth), the best source; for what does
-- (role), the latest place, the reader first at the same place.
function View:fact(id, field, story)
    if not self:isKnown(id) then return nil end
    local best
    for _, row in ipairs(self:_grouped("fact")[self:one(id)] or {}) do
        if row.field == field and (not story or row.known_story == story) and (not best or better(self, field, best, row)) then
            best = row
        end
    end
    return best and best.value, best
end

-- Every row of a field that holds several values, such as the phrases somebody said
function View:facts(id, field)
    local out = {}
    if not self:isKnown(id) then return out end
    for _, row in ipairs(self:_grouped("fact")[self:one(id)] or {}) do
        if row.field == field then out[#out + 1] = row end
    end
    return out
end

-- The last text of each story, the open one first, then backwards: how a sheet shows descriptions.
function View:factByStory(id, field)
    local stories, seen = {}, {}
    if not self:isKnown(id) then return stories end
    for _, row in ipairs(self:_grouped("fact")[self:one(id)] or {}) do
        if row.field == field and not seen[row.known_story] then
            seen[row.known_story] = true
            local value, best = self:fact(id, field, row.known_story)
            stories[#stories + 1] = { story = row.known_story, value = value, row = best }
        end
    end
    table.sort(stories, function(a, b) return a.story ~= b.story and self:_later(a.row, b.row) == true end)
    return stories
end

function View:kindOf(id) return (self:fact(id, "kind")) end

-- Links whose two ends are known here, with the entities that stand for them.
function View:links(kind, id)
    if not self.cache.links then
        local all = {}
        for _, row in ipairs(self:rows("link")) do
            if row.kind ~= "same" then
                local link = {}
                for column, value in pairs(row) do link[column] = value end
                -- named_as of a link is the name of its first end
                link.from_id, link.to_id = self:_owner(row, "from_id"), self:one(row.to_id)
                if link.from_id ~= link.to_id and self:isKnown(link.from_id) and self:isKnown(link.to_id) then
                    all[#all + 1] = link
                end
            end
        end
        self.cache.links = all
    end
    if not kind and not id then return self.cache.links end
    local out = {}
    id = id and self:one(id)
    for _, link in ipairs(self.cache.links) do
        if (not kind or link.kind == kind) and (not id or link.from_id == id or link.to_id == id) then out[#out + 1] = link end
    end
    return out
end

-- Everybody and everything known here, each once. kind: optional.
function View:entities(kind)
    local out = {}
    for id in pairs(self:_grouped("name")) do
        if self:isKnown(id) and (not kind or self:kindOf(id) == kind) then out[#out + 1] = id end
    end
    table.sort(out)
    return out
end

-- Events told so far in the open story, or in another one within reach.
function View:events(story)
    story = story or self.position.story
    local out = {}
    for _, row in ipairs(self:rows("event")) do
        if row.known_story == story and not row.part_of then out[#out + 1] = row end
    end
    return out
end

function View:partsOf(event_id)
    local out = {}
    for _, row in ipairs(self:rows("event")) do if row.part_of == event_id then out[#out + 1] = row end end
    table.sort(out, function(a, b)
        if (a.position or 0) ~= (b.position or 0) then return (a.position or 0) < (b.position or 0) end
        return a.id < b.id
    end)
    return out
end

function View:tookPart(event_id, role)
    local out, seen = {}, {}
    for _, row in ipairs(self:rows("event_entity")) do
        local id = row.entity_id and self:one(row.entity_id)
        if id and row.event_id == event_id and (not role or row.role == role) and not seen[id] and self:isKnown(id) then
            seen[id] = true
            out[#out + 1] = id
        end
    end
    return out
end

-- The events of a person's life, which are not those of the timeline, each with its place
function View:lifeEvents(id)
    local out = {}
    id = self:one(id)
    for _, row in ipairs(self:rows("event")) do
        if row.note == "life" then
            for _, who in ipairs(self:tookPart(row.id, "who")) do
                if who == id then
                    local event = { place = self:saidIn(row.id, "where")[1] }
                    for column, value in pairs(row) do event[column] = value end
                    out[#out + 1] = event
                end
            end
        end
    end
    return out
end

-- Fields that hold several values at once: two of them do not contradict each other
local SEVERAL = { quote = true, first_mention = true }
local LINK_SAYS = { "nature", "degree", "word_from", "word_to", "word_both", "since", "until", "note", "passage" }

--[[
    What the reader has said in two ways on two devices, neither knowing of the other. Found without any clock.
    { { entity, field | link and other | deleted, rows = ids }, ... }. See docs/sync-both-ways.md, section 5.
]]
function View:conflicts()
    local replaced = {}
    for _, row in ipairs(self.store:find("replaces")) do
        replaced[row.new_id] = replaced[row.new_id] or {}
        table.insert(replaced[row.new_id], row.old_id)
    end
    -- The first rows of the chain that led to this one; none when it corrects nothing
    local function roots_of(id)
        local roots, seen, waiting, any = {}, { [id] = true }, { id }, false
        while #waiting > 0 do
            for _, old in ipairs(replaced[table.remove(waiting)] or {}) do
                if not seen[old] then
                    seen[old] = true
                    if replaced[old] then waiting[#waiting + 1] = old else roots[old], any = true, true end
                end
            end
        end
        return roots, any
    end
    local function apart(a, b, needs_root)
        if a.made_on == b.made_on then return false end
        local x, some_x = roots_of(a.id)
        local y, some_y = roots_of(b.id)
        if not some_x and not some_y then return not needs_root end
        for id in pairs(x) do if y[id] then return true end end
        return false
    end
    local found = {}
    local function search(rows, about, other, needs_root)
        local ids = {}
        for _, a in ipairs(rows) do
            for _, b in ipairs(rows) do
                if a ~= b and other(a, b) and apart(a, b, needs_root) then ids[#ids + 1] = a.id break end
            end
        end
        if #ids == 0 then return end
        table.sort(ids)
        about.rows = ids
        found[#found + 1] = about
    end
    local function grouped(rows, key_of)
        local groups, order = {}, {}
        for _, row in ipairs(rows) do
            local key = key_of(row)
            if key then
                if not groups[key] then groups[key] = {} order[#order + 1] = key end
                table.insert(groups[key], row)
            end
        end
        return function()
            local key = table.remove(order, 1)
            return key, groups[key]
        end
    end

    for _, rows in grouped(self:rows("fact"), function(row)
        return row.source == "reader" and not SEVERAL[row.field] and self:_owner(row, "entity_id") .. "\0" .. row.field
    end) do
        local entity, field = self:_owner(rows[1], "entity_id"), rows[1].field
        if self:isKnown(entity) then
            -- A role of chapter 3 and one of chapter 9 are both true
            search(rows, { entity = entity, field = field }, function(a, b)
                return a.value ~= b.value and (Rules.fixed[field] or self:_later(a, b) == nil)
            end)
        end
    end
    for entity, rows in grouped(self:rows("name"), function(row)
        return row.source == "reader" and row.kind == "main" and self:_owner(row, "entity_id")
    end) do
        if self:isKnown(entity) then search(rows, { entity = entity, field = "name" }, function(a, b) return a.text ~= b.text end) end
    end
    local function ends(link)
        local a, b = link.from_id, link.to_id
        if ((Rules.data.links[link.kind] or {}).both_ways or link.kind == "kin") and b < a then a, b = b, a end
        return a, b
    end
    for _, rows in grouped(self:links(), function(link)
        return link.source == "reader" and not link.part_of and table.concat({ link.kind, ends(link) }, "\0")
    end) do
        local kind, a, b = rows[1].kind, ends(rows[1])
        -- Two people may well have two ties: only two changes of the same one are a conflict
        search(rows, { entity = a, other = b, link = kind }, function(x, y)
            for _, column in ipairs(LINK_SAYS) do if x[column] ~= y[column] then return true end end
            return false
        end, kind == "tie" or kind == "word")
    end
    -- Emptied on one side, changed on the other: the reader took a value away, and another device had put
    -- something else in its place
    for _, decision in ipairs(self:rows("decision")) do
        local gone = decision.kind == "withdrawn" and decision.other == "reader" and self.store:find("fact", { id = decision.subject })[1]
        if gone then
            local roots, any = roots_of(gone.id)
            if not any then roots = { [gone.id] = true } end
            local ids = {}
            for _, row in ipairs(self:rows("fact")) do
                if row.source == "reader" and row.field == gone.field and row.made_on ~= decision.made_on and self:_owner(row, "entity_id") == self:_owner(gone, "entity_id") then
                    for id in pairs((roots_of(row.id))) do if roots[id] then ids[#ids + 1] = row.id break end end
                end
            end
            table.sort(ids)
            if #ids > 0 then found[#found + 1] = { entity = self:_owner(gone, "entity_id"), field = gone.field, emptied = decision.id, rows = ids } end
        end
    end
    -- Deleted on one side, changed on the other: the deletion says what its device held then
    for _, decision in ipairs(self:rows("decision")) do
        if decision.kind == "deleted" then
            local entity, held, unseen, listed = self:one(decision.subject), {}, {}, {}
            for device, number in (decision.other or ""):gmatch("(%S+):(%d+)") do held[device] = tonumber(number) end
            for name, columns in pairs(ENTITY_COLUMNS) do
                for _, row in ipairs(self:rows(name)) do
                    if row.source == "reader" and row.made_on ~= decision.made_on and row.number > (held[row.made_on] or 0) then
                        for _, column in ipairs(columns) do
                            if row[column] and self:one(row[column]) == entity and not listed[row.id] then
                                listed[row.id] = true
                                unseen[#unseen + 1] = row.id
                            end
                        end
                    end
                end
            end
            table.sort(unseen)
            if #unseen > 0 then found[#found + 1] = { entity = entity, deleted = decision.id, rows = unseen } end
        end
    end
    return found
end

-- The words of the text for who or where, whether anybody is recognised or not
function View:saidIn(event_id, role)
    local out = {}
    for _, row in ipairs(self:rows("event_entity")) do
        if row.event_id == event_id and row.role == role then
            out[#out + 1] = row.named_as or self:nameOf(row.entity_id)
        end
    end
    return out
end

return View
