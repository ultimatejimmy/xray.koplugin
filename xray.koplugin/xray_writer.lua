--[[
    xray_writer.lua
    What the reader changes, written as rows: the table of docs/sync-both-ways.md, section 4. The
    same rules as model/edits.js of the website, and the same rows for the same edit.
    The other door is xray_reader.lua. See docs/plan-screens.md.

    Rows are never changed. A row that corrects another takes its place in the book too: otherwise the
    mistake would show again to somebody who looks at an earlier chapter. Only what is new takes the
    place of the reader. For a role, a job or a description the reader chooses: "correct everywhere",
    or "from here on" (from_here), when the old value was true until then.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Library = require(plugin_path .. "xray_library")
local Rules = require(plugin_path .. "xray_model_rules")
local View = require(plugin_path .. "xray_view")
local fold = View.folded -- as names are compared when they are shown, here and on the website

local M = {}
local LIFE = "life" -- the `note` of an event that belongs to a person, not to the timeline

local function refuse(code) error({ refused = code }, 0) end
local function place_of(row) return { known_story = row.known_story, known_chapter = row.known_chapter, known_at = row.known_at } end
local function with(row, more)
    for key, value in pairs(more) do row[key] = value end
    return row
end
local BLANKS = { "^%s+", "^\194\160", "^\226\128\175", "%s+$", "\194\160$", "\226\128\175$" }
local function text(value)
    value = tostring(value or "")
    local before
    repeat
        before = value
        for _, blank in ipairs(BLANKS) do value = value:gsub(blank, "") end
    until value == before
    return value
end
local function filled(value) value = text(value) return value ~= "" and value or nil end
local function ids_of(rows) local out = {} for i, row in ipairs(rows) do out[i] = row.id end return out end
local function keep(rows, wanted) local out = {} for _, row in ipairs(rows) do if wanted(row) then out[#out + 1] = row end end return out end
local function has(rows, id) for _, row in ipairs(rows) do if row.id == id then return true end end return false end

local Writer = {}
Writer.__index = Writer

local function new(view, add, from_here)
    local here = view.position
    return setmetatable({ whole = view, add = add, from_here = from_here,
        here = { known_story = here.story, known_chapter = here.chapter, known_at = here.at or 0 } }, Writer)
end

-- The view of one entity: an edit of a sheet does not read the library
function Writer:of(id)
    self.about = self.about or {}
    id = self.whole:one(id)
    self.about[id] = self.about[id] or self.whole:about(id)
    return self.about[id]
end

function Writer:earliest(rows)
    local first = rows[1]
    for _, row in ipairs(rows) do if self.whole:comparePlace(row, first) < 0 then first = row end end
    return place_of(first)
end

-- Taken back at any place, with nothing instead
function Writer:withdraw(rows)
    for _, row in ipairs(rows) do self.add("decision", with({ kind = "withdrawn", subject = row.id, other = "reader" }, self.here)) end
end

-- ---------------------------------------------------------------------------------------------
-- Fields
-- ---------------------------------------------------------------------------------------------

--[[
    The rows that a new value takes the place of. For what never changes (birth), all those in reach.
    For what does (role), those that say the value shown, back to where it was first said: an older
    value was true then. A row of the reader at that same place must go too, or it could win.
]]
function Writer:corrected(id, field)
    local view = self:of(id)
    local rows = view:facts(id, field)
    if Rules.fixed[field] or #rows == 0 then return rows end
    local shown = view:fact(id, field)
    local others = keep(rows, function(row) return row.value ~= shown end)
    local run = keep(rows, function(row)
        if row.value ~= shown then return false end
        for _, other in ipairs(others) do if view:comparePlace(row, other) < 0 then return false end end
        return true
    end)
    local first = self:earliest(run)
    for _, row in ipairs(others) do
        if row.source == "reader" and row.known_story == first.known_story and row.known_chapter == first.known_chapter and row.known_at == first.known_at then
            run[#run + 1] = row
        end
    end
    return run
end

-- One value of a field; an empty one takes every value away, or the one before would come back
function Writer:setField(id, field, value, options)
    options = options or {}
    local view, wanted = self:of(id), filled(value)
    if not wanted then return self:withdraw(view:facts(id, field)) end
    if view:fact(id, field) == wanted then return end
    local replaced = options.new and {} or self:corrected(id, field)
    return self.add("fact", with({ entity_id = self.whole:one(id), field = field, value = wanted, source = "reader" },
        #replaced > 0 and self:earliest(replaced) or options.place or self.here), ids_of(replaced))
end

-- A field of several values, such as the phrases somebody said
function Writer:setList(id, field, values)
    local rows, wanted, said, order = self:of(id):facts(id, field), {}, {}, {}
    for _, value in ipairs(values) do
        value = filled(value)
        if value and not wanted[value] then wanted[value], order[#order + 1] = true, value end
    end
    for _, row in ipairs(rows) do said[row.value] = true end
    self:withdraw(keep(rows, function(row) return not wanted[row.value] end))
    for _, value in ipairs(order) do
        if not said[value] then self.add("fact", with({ entity_id = self.whole:one(id), field = field, value = value, source = "reader" }, self.here)) end
    end
end

function Writer:setSex(id, sex)
    self:setField(id, "sex", sex)
    self:withdraw(self:of(id):facts(id, "gender")) -- the same thing in words, of the language of the scan
end

-- birth: { date, place }, or false when nothing is known
function Writer:setBirth(id, birth)
    birth = birth or {}
    self:setField(id, "birth_date", birth.date)
    self:setField(id, "birth_place", birth.place)
end

-- Dying is news of the story, at the place of the reader. Being alive after all is a correction.
function Writer:setDeath(id, death)
    local status = self:of(id):fact(id, "status")
    if not death then self:setField(id, "status", "alive")
    elseif status ~= "dead" and status ~= "deceased" then self:setField(id, "status", "dead", { new = true }) end
    death = death or {}
    self:setField(id, "death_date", death.date)
    self:setField(id, "death_place", death.place)
end

-- ---------------------------------------------------------------------------------------------
-- Names
-- ---------------------------------------------------------------------------------------------

-- A name refused or hidden stays so, unless that is taken back when it is wanted again
function Writer:allow(id, name)
    self:withdraw(keep(self:of(id):rowsOf("name", id), function(row) return row.kind == "refused" and fold(row.text) == fold(name) end))
    self:withdraw(keep(self.whole:hiddenNames(id), function(row) return fold(row.other) == fold(name) end))
end

-- The old main name stays as another name
function Writer:setMain(id, name)
    local wanted = filled(name) or refuse("name_needed")
    local view = self:of(id)
    local main = view:mainRow(id)
    if main and main.text == wanted then return end
    self:allow(id, wanted)
    -- Of two main names of the reader, the later one would win, or that of the device named last
    local mine = keep(view:rowsOf("name", id), function(row) return row.kind == "main" and row.source == "reader" end)
    -- On the entity that gives the name, which is not always the one that stands for the others
    self.add("name", with({ entity_id = main and main.entity_id or self.whole:one(id), text = wanted, kind = "main", source = "reader" },
        main and self:earliest({ main, unpack(mine) }) or self.here), ids_of(mine))
    for _, row in ipairs(mine) do
        if fold(row.text) ~= fold(wanted) then
            self.add("name", with({ entity_id = row.entity_id, text = row.text, kind = "alias", source = "reader" }, place_of(row)))
        end
    end
end

-- names: all the other names, as the sheet shows them after the edit. new_main: one that became the main name.
function Writer:setAliases(id, names, new_main)
    local view = self:of(id)
    local wanted, order, shown, before = {}, {}, {}, view:names(id)
    for _, name in ipairs(names) do
        name = filled(name)
        if name then
            if not wanted[fold(name)] then order[#order + 1] = fold(name) end
            wanted[fold(name)] = name
        end
    end
    for i, name in ipairs(before) do
        shown[fold(name)] = true
        if i > 1 and not wanted[fold(name)] and fold(name) ~= fold(new_main or "") then
            local rows = keep(view:rowsOf("name", id), function(row) return fold(row.text) == fold(name) end)
            self.add("name", with({ entity_id = self.whole:one(id), text = name, kind = "refused", source = "reader" }, self:earliest(rows)))
        end
    end
    for _, key in ipairs(order) do
        if not shown[key] then
            self:allow(id, wanted[key])
            local written = keep(view:rowsOf("name", id), function(row) return row.kind ~= "refused" and fold(row.text) == key end)
            if #written == 0 then self.add("name", with({ entity_id = self.whole:one(id), text = wanted[key], kind = "alias", source = "reader" }, self.here)) end
        end
    end
end

-- { book_index, chapter_index } as a place. Without a chapter, the start of the volume.
function Writer:placeFrom(gate)
    local store, open = self.whole.store, self.whole:bookOf(self.whole.position.story)
    local books = open.series_id and store:find("book", { series_id = open.series_id }) or {}
    local number, book = gate and tonumber(gate.book_index), nil
    if not number then for _, one in ipairs(books) do number = math.min(number or math.huge, one.series_number or 0) end end
    for _, one in ipairs(books) do if one.series_number == number then book = one break end end
    if not book and not gate then book = open end
    local story = book and store:find("story", { book_id = book.id })[1] or refuse("unknown_book")
    -- Only the chapter is known: its end, late rather than early
    if gate and gate.chapter_index then return { known_story = story.id, known_chapter = tonumber(gate.chapter_index), known_at = 1 } end
    local first
    for _, chapter in ipairs(store:find("chapter", { story_id = story.id })) do first = math.min(first or math.huge, chapter.number) end
    return { known_story = story.id, known_chapter = first or 0, known_at = 0 }
end

--[[
    Somebody is known from their first name on, so the names move, and nothing else. Only the first
    ones when it is earlier: a name revealed later stays where it is.
]]
function Writer:setFirstAppearance(id, gate)
    local place, view = self:placeFrom(gate), self:of(id)
    local function number(story) return tonumber(self.whole:bookOf(story).series_number) or 0 end
    local ahead = number(place.known_story) - number(self.here.known_story)
    if ahead > 0 or ahead == 0 and self.whole:comparePlace(place, self.here) > 0 then
        -- Names between here and there move too. A view puts its own story last, so it has to be the later one
        view = View.new(self.whole.store, { story = place.known_story, chapter = 0, whole = true }):about(id)
    end
    local rows = keep(view:rowsOf("name", id), function(row) return row.kind ~= "refused" end)
    if #rows == 0 then return end
    local first = rows[1]
    for _, row in ipairs(rows) do if view:comparePlace(row, first) < 0 then first = row end end
    local earlier = view:comparePlace(place, first) < 0
    local moved = keep(rows, function(row)
        if earlier then return view:comparePlace(row, first) == 0 end
        return view:comparePlace(row, place) < 0
    end)
    self:withdraw(moved)
    for _, row in ipairs(moved) do
        self.add("name", with({ entity_id = row.entity_id, text = row.text, kind = row.kind, source = row.source, passage = row.passage, named_as = row.named_as }, place))
    end
end

-- ---------------------------------------------------------------------------------------------
-- Life events
-- ---------------------------------------------------------------------------------------------

-- events: all of them after the edit, { id, type, date, place, note, quote }; those that were there carry their id
function Writer:setEvents(id, events)
    local before, kept, gone = {}, {}, {}
    for _, event in ipairs(events) do if event.id then kept[event.id] = true end end
    for _, event in ipairs(self.whole:lifeEvents(id)) do
        before[event.id] = event
        if not kept[event.id] then gone[#gone + 1] = event end
    end
    self:withdraw(gone)
    for _, event in ipairs(events) do
        local old = event.id and (before[event.id] or refuse("missing_event"))
        local row = { title = filled(event.type), summary = filled(event.note), date = filled(event.date), passage = filled(event.quote) }
        local where = filled(event.place)
        local same = old and (where or "") == (old.place or "")
        for _, column in ipairs({ "title", "summary", "date", "passage" }) do same = same and (row[column] or "") == (old[column] or "") end
        if not same and (where or next(row)) then
            local place = old and place_of(old) or self.here
            local made = self.add("event", with(with(row, { note = LIFE, source = "reader" }), place), old and { old.id } or {})
            self.add("event_entity", with({ event_id = made, entity_id = self.whole:one(id), role = "who" }, place))
            if where then self.add("event_entity", with({ event_id = made, named_as = where, role = "where" }, place)) end
        end
    end
end

-- ---------------------------------------------------------------------------------------------
-- People
-- ---------------------------------------------------------------------------------------------

--[[
    fields: name, aliases, sex, occupation, birth, death, traits = { field = value }, quotes,
    first_mentions, events, visible_from. Only those that are there; false or "" empties.
]]
function Writer:setFields(id, fields)
    local how = { new = self.from_here }
    if fields.name ~= nil then self:setMain(id, fields.name) end
    if fields.aliases then self:setAliases(id, fields.aliases, fields.name) end
    if fields.sex ~= nil then self:setSex(id, fields.sex) end
    if fields.occupation ~= nil then self:setField(id, "occupation", fields.occupation, how) end
    if fields.birth ~= nil then self:setBirth(id, fields.birth) end
    if fields.death ~= nil then self:setDeath(id, fields.death) end
    local traits = {}
    for field in pairs(fields.traits or {}) do traits[#traits + 1] = field end
    table.sort(traits)
    for _, field in ipairs(traits) do self:setField(id, field, fields.traits[field], how) end
    if fields.quotes then self:setList(id, "quote", fields.quotes) end
    if fields.first_mentions then self:setList(id, "first_mention", fields.first_mentions) end
    if fields.events then self:setEvents(id, fields.events) end
    if fields.visible_from ~= nil then self:setFirstAppearance(id, fields.visible_from) end
end

function Writer:create(kind, fields)
    local name = filled(fields.name) or refuse("name_needed")
    local book = self.whole:bookOf(self.whole.position.story)
    local first = fields.visible_from and self:placeFrom(fields.visible_from) or self.here
    local id = self.add("entity", { scope_kind = book.series_id and "series" or "book", scope_id = book.series_id or book.id })
    self.add("name", with({ entity_id = id, text = name, kind = "main", source = "reader" }, first))
    self.add("fact", with({ entity_id = id, field = "kind", value = kind, source = "reader" }, first))
    if filled(fields.sex) then self.add("fact", with({ entity_id = id, field = "sex", value = filled(fields.sex), source = "reader" }, first)) end
    for _, alias in ipairs(fields.aliases or {}) do
        alias = filled(alias)
        if alias and fold(alias) ~= fold(name) then self.add("name", with({ entity_id = id, text = alias, kind = "alias", source = "reader" }, self.here)) end
    end
    local others = with({}, fields)
    others.name, others.aliases, others.sex, others.visible_from = nil, nil, nil, nil
    self:setFields(id, others)
    return id
end

-- With what this device holds of the others, so that a change it had not seen is noticed
function Writer:delete(id)
    self.add("decision", with({ kind = "deleted", subject = self.whole:one(id), other = Library.heldThen(self.whole.store) },
        self:earliest(self:of(id):rowsOf("name", id))))
end

-- ---------------------------------------------------------------------------------------------
-- Links
-- ---------------------------------------------------------------------------------------------

function Writer:known(id)
    if not id or not self:of(id):isKnown(id) then refuse("missing_person") end
    return self.whole:one(id)
end

-- The link that is asked for. role is what the other one is to `me`.
function Writer:wanted(edit)
    local mine, theirs = self:known(edit.me), self:known(edit.other)
    local link
    if edit.role == "parent" then link = { kind = "parent", nature = "birth", from_id = mine, to_id = theirs }
    elseif edit.role == "child" then link = { kind = "parent", nature = "birth", from_id = theirs, to_id = mine }
    elseif edit.role == "spouse" then link = { kind = "union", nature = "marriage", from_id = mine, to_id = theirs }
    elseif edit.role == "sibling" then link = { kind = "kin", degree = "sibling", from_id = mine, to_id = theirs }
    elseif edit.role == "other" and filled(edit.my_role) then
        link = { kind = "tie", from_id = mine, to_id = theirs, word_from = filled(edit.my_role), word_to = filled(edit.their_role) }
    else refuse("bad_form") end
    link.note, link.passage = filled(edit.note), filled(edit.quote)
    return link
end

local function is_pair(a, b)
    return a.from_id == b.from_id and a.to_id == b.to_id or a.from_id == b.to_id and a.to_id == b.from_id
end

-- The same link, whichever scan wrote it: taking one row away would leave the other in sight
function Writer:twins(link)
    local both_ways = Rules.links[link.kind].both_ways or link.kind == "kin"
    return keep(self.whole:links(link.kind), function(one)
        if one.part_of or one.degree ~= link.degree then return false end
        if not (one.from_id == link.from_id and one.to_id == link.to_id) and not (both_ways and is_pair(one, link)) then return false end
        return link.kind ~= "tie" or fold(one.word_from) == fold(link.word_from) and fold(one.word_to) == fold(link.word_to)
    end)
end

function Writer:partsOf(links) return keep(self.whole:links("tie"), function(part) return part.part_of ~= nil and has(links, part.part_of) end) end

-- The word that unites two people comes from their ties. It goes with the last one.
function Writer:uniting(link, gone)
    if link.kind ~= "tie" then return {} end
    for _, one in ipairs(self.whole:links("tie")) do if is_pair(one, link) and not has(gone, one.id) then return {} end end
    return keep(self.whole:links("word"), function(one) return is_pair(one, link) end)
end

function Writer:find(id)
    for _, link in ipairs(self.whole:links()) do if link.id == id then return link end end
    refuse("missing_link")
end

function Writer:addLink(edit)
    local link = self:wanted(edit)
    local fine, reason = Rules.check(link, self.whole)
    if not fine then refuse(reason) end
    if #self:twins(link) > 0 then refuse("already_there") end
    return self.add("link", with(with(link, { source = "reader" }), self.here))
end

function Writer:removeLink(edit)
    local link = self:find(edit.link)
    local gone = self:twins(link)
    for _, part in ipairs(self:partsOf(gone)) do gone[#gone + 1] = part end
    local uniting = self:uniting(link, gone)
    self:withdraw(gone)
    self:withdraw(uniting)
end

function Writer:changeLink(edit)
    local old, link = self:find(edit.link), self:wanted(edit)
    local gone, view = self:twins(old), self.whole
    local others = keep(view:links(link.kind), function(one) return not has(gone, one.id) end)
    local fine, reason = Rules.check(link, { kindOf = function(_, id) return view:kindOf(id) end, links = function() return others end })
    if not fine then refuse(reason) end
    for _, one in ipairs(self:twins(link)) do if has(others, one.id) then refuse("already_there") end end
    -- Whether it says the same of the same people, whatever its reason and quote
    local same = #gone > 0 and old.kind == link.kind and old.from_id == link.from_id and old.to_id == link.to_id and old.degree == link.degree
        and fold(old.word_from) == fold(link.word_from) and fold(old.word_to) == fold(link.word_to)
    -- What the sheet does not show of the link stays with it: an adoption, a date
    for _, column in ipairs(same and { "nature", "degree", "since", "until", "label", "said", "word_both" } or {}) do link[column] = old[column] end
    local id = self.add("link", with(with(link, { source = "reader" }), self:earliest(gone)), ids_of(gone))
    local parts = self:partsOf(gone)
    self:withdraw(parts)
    if not same then
        local all = with({}, gone)
        for _, part in ipairs(parts) do all[#all + 1] = part end
        self:withdraw(self:uniting(old, all))
    else
        for _, part in ipairs(parts) do
            local copy = with(with({}, part), { from_id = link.from_id, to_id = link.to_id, part_of = id })
            copy.id, copy.made_on, copy.number, copy.made_at, copy.scan_id = nil, nil, nil, nil, nil
            self.add("link", copy)
        end
    end
    return id
end

-- ---------------------------------------------------------------------------------------------

local LINKS = { add = "addLink", change = "changeLink", remove = "removeLink" }

-- One edit, in a transaction that is open already. story, place: where the reader is.
function M.apply(store, story, place, add, edit)
    local view = View.new(store, { story = story, chapter = place.chapter, at = place.at })
    -- Links are checked against all the others, but of the people only their kind matters
    local writer = new(edit.kind == "relation" and view:light({ "kind" }) or view, add, edit.from_here)
    if edit.kind == "person" and edit.create then return writer:create("person", edit.fields)
    elseif edit.kind == "person" then return writer:setFields(writer:known(edit.person), edit.fields)
    elseif edit.kind == "delete" then return writer:delete(writer:known(edit.person))
    elseif edit.kind == "relation" and LINKS[edit.action] then return writer[LINKS[edit.action]](writer, edit) end
    refuse("bad_form")
end

--[[
    What the reader changed, at their place of a book: all of it or nothing. Each edit sees what the
    ones before did. People are named by the ids of their entities, links and events by those of their rows.
    edits: a list of
      { kind = "person", person, fields, from_here }, { kind = "person", create = true, fields }, { kind = "delete", person },
      { kind = "relation", action = "add", me, other, role, my_role, their_role, note, quote },
      { kind = "relation", action = "change", link, me, other, role, … }, { kind = "relation", action = "remove", link }
    Returns what each made, or nil and why it is refused.
]]
function M.write(path, place, edits)
    return Library.change(function(store, add)
        local owner = store:query({ "owner" }, "SELECT owner FROM housekeeping WHERE key='path' AND value=?", path)[1] or refuse("unknown_book")
        local made = {}
        for i, edit in ipairs(edits) do made[i] = M.apply(store, owner.owner .. "#1", place, add, edit) or false end
        return made
    end)
end

return M
