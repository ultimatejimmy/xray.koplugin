--[[
    xray_reader.lua
    What the screens ask the library: "who is this, at this page?". See docs/plan-screens.md.

    Every rule against spoilers is in xray_view.lua. Here the answers are put in the form a screen
    needs, as plain tables that hold no row and no file: a screen keeps one while it is open, and
    lets it go. Nothing is written from here: see xray_writer.lua.

    Turning a page asks nothing. What two questions of the same place share is kept until the place
    or the library changes.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Library = require(plugin_path .. "xray_library")
local View = require(plugin_path .. "xray_view")
local PersonStatus = require(plugin_path .. "xray_person_status")
local utils = require(plugin_path .. "xray_utils")

local M = {}

-- One value, the one that holds here
local DETAILS = { "occupation", "gender", "sex", "physical_traits", "mental_traits", "opinions", "decisive_actions", "first_mention",
    "birth_date", "birth_place", "death_date", "death_place", "category" }
local TOLD_SOON = { "birth_date", "birth_place", "first_mention" } -- see xray_told.lua
local LISTED = { "kind", "role", "public_role", "status", "public_status", "category" }

local kept -- { key, view }

-- Changes with each row that is added, here or by another device, and with the place reached in each book
local function stamp(store)
    local out = {}
    for _, row in ipairs(store:query({ "id", "received" }, "SELECT id, received FROM device ORDER BY id")) do out[#out + 1] = row.id .. ":" .. row.received end
    for _, row in ipairs(store:query({ "s", "c", "a" }, "SELECT story_id, chapter, at FROM reading ORDER BY story_id")) do
        out[#out + 1] = row.s .. "@" .. row.c .. "/" .. row.a
    end
    return table.concat(out, " ")
end

-- work(view, store), with the view of this place. place: { chapter, at, whole }
local function ask(path, place, work)
    return Library.with(function(store)
        local owner = store:query({ "owner" }, "SELECT owner FROM housekeeping WHERE key='path' AND value=?", path)[1]
        if not owner then return nil end
        local key = table.concat({ Library.file(), owner.owner, tostring(place.chapter), tostring(place.at), tostring(place.whole), stamp(store) }, "|")
        if not kept or kept.key ~= key then
            kept = { key = key, view = View.new(store, { story = owner.owner .. "#1", chapter = place.chapter, at = place.at, whole = place.whole }) }
        end
        kept.view.store = store
        local answer = { pcall(work, kept.view, store) }
        if kept then kept.view.store = nil end
        if not answer[1] then
            kept = nil
            error(answer[2], 0)
        end
        return unpack(answer, 2, table.maxn(answer)) -- the first may be nil, with a reason after it
    end)
end

-- The place of the reader in this book, as the library knows it. whole: they chose to see everything
function M.here(path, whole)
    local place = (Library.place_of and Library.place_of(path) or {}).place
    return place and { chapter = place.chapter, at = place.at or 0, whole = whole or nil }
end

-- Let go of what is kept, when a book closes
function M.forget() kept = nil end

local function books(store)
    local out = {}
    for _, row in ipairs(store:query({ "story", "number", "title", "series" },
        "SELECT story.id, book.series_number, book.title, book.series_id FROM story JOIN book ON book.id = story.book_id")) do
        out[row.story] = row
    end
    return out
end

-- The words of rows, each once, those of this volume first: a sheet has room for a few only
local function words(rows, column, story)
    local out, said = {}, {}
    for _, here in ipairs({ true, false }) do
        for _, row in ipairs(rows) do
            local key = View.folded(row[column]):gsub("%s+", " ")
            if (row.known_story == story) == here and not said[key] then said[key], out[#out + 1] = true, row[column] end
        end
    end
    return out
end

-- The tree knows people by a number, its own in each series
local function numbered(view, store, number)
    local book = view:bookOf(view.position.story)
    for _, row in ipairs(number and store:query({ "id" }, [[SELECT h.owner FROM housekeeping h JOIN entity e ON e.id = h.owner
        WHERE h.key = 'person' AND h.value = ? AND e.scope_id = ?]], number, book.series_id or book.id) or {}) do return row.id end
end

local function or_nothing(value) return value ~= "" and value or nil end

-- A death shows once the story has told it, or when the reader wrote it. A date alone may come from history.
local function settleDeath(view, about, id, out)
    local said = {}
    for _, row in ipairs(about:facts(id, "status")) do said[#said + 1] = { status = row.value, story = row.known_story, chapter = row.known_chapter, row = row } end
    table.sort(said, function(a, b) return view:_later(b.row, a.row) == true end)
    local _, last = about:fact(id, "status")
    if not out.details.death_date and not out.details.death_place then return end
    -- Told, and dated: an old "alive" is a mistake. Told only: the sheet may mix two people of one name.
    if PersonStatus.isToldDead(out.status, said) and not (last and last.source == "reader") and utils.statusKey(out.status) ~= "dead" then out.status = "dead" end
    if view.position.whole or utils.statusKey(out.status) == "dead" then return end
    for _, field in ipairs({ "death_date", "death_place" }) do
        local _, row = about:fact(id, field)
        if row and row.source ~= "reader" then out.details[field] = nil end
    end
end

--[[
    Everything a sheet shows of one entity, or nil and "not met" when the reader has not met it.
    id: of the entity, or { person = its number in the tree }:
    { id, kind, name, aliases, hidden, role, status, text, details = { field = value }, quotes, events,
      public = { role, status, text }, birth_estimated, birth_verified, earlier = { { number, title, text, same_series }, ... }, first = { story, chapter, at },
      soon = { field = value } }
    soon: known at the end of this chapter only, but the page may have said it already.
    public: of a figure of history, what the world knows of them, when the story has words of its own too.
    hidden: names taken out of the lists, that the book still uses for this one. own_names: those the reader wrote.
    text: of this book. earlier: what the volumes before said, the nearest first.
]]
function M.sheet(path, place, id)
    return ask(path, place, function(view, store)
        if type(id) == "table" then id = numbered(view, store, id.person) end
        if not id then return nil end
        local about = view:about(id)
        id = view:one(id)
        local names = about:names(id)
        if not names[1] then return nil, "not met" end
        local story = view.position.story
        local function value(field) return or_nothing((about:fact(id, field))) end
        -- What somebody is, man or woman, tells nothing of the story: said of the whole volume
        local whole
        local function anywhere(field)
            whole = whole or View.new(store, { story = story, chapter = 0, whole = true }):about(id)
            return or_nothing((whole:fact(id, field)))
        end
        local out = { id = id, kind = value("kind") or anywhere("kind"), name = names[1], aliases = {}, details = {}, earlier = {},
            hidden = {}, quotes = words(about:facts(id, "quote"), "value", story) }
        local other = {}
        for i = 2, #names do other[View.folded(names[i])] = names[i] end
        for _, name in ipairs(words(about:rowsOf("name", id), "text", story)) do
            name = View.folded(name)
            if other[name] then
                table.insert(out.aliases, other[name])
                other[name] = nil
            end
        end
        local met = {}
        for _, row in ipairs(about:_grouped("name")[id] or {}) do
            if row.kind ~= "refused" then met[View.folded(row.text)] = true end
            if row.source == "reader" then
                out.own_names = out.own_names or {}
                table.insert(out.own_names, row.text)
            end
        end
        for _, row in ipairs(view:hiddenNames(id)) do
            if met[View.folded(row.other)] then
                met[View.folded(row.other)] = nil
                out.hidden[#out.hidden + 1] = row.other
            end
        end
        -- A figure of history has two sheets: what the story says of them comes first
        out.role = value("role") or value("public_role")
        out.status = value("status") or value("public_status")
        for _, field in ipairs(DETAILS) do out.details[field] = value(field) end
        settleDeath(view, about, id, out)
        if not out.details.sex and not out.details.gender then
            out.details.gender, out.details.sex = anywhere("gender"), anywhere("sex")
        end
        -- An age read in an earlier volume is out of date
        out.details.age = or_nothing((about:fact(id, "age", story)))
        -- Told in this chapter, which the scan read to its end: whoever has the text can say if it was read already
        for _, field in ipairs(not view.position.whole and TOLD_SOON or {}) do
            if not out.details[field] then
                local row = store:query({ "value" }, [[SELECT value FROM fact WHERE entity_id = ? AND field = ? AND known_story = ? AND known_chapter = ?
                    AND value <> '' AND id NOT IN (SELECT old_id FROM replaces) AND id NOT IN (SELECT subject FROM decision WHERE kind = 'withdrawn')
                    ORDER BY made_at DESC LIMIT 1]], id, field, story, view.position.chapter)[1]
                if row then
                    out.soon = out.soon or {}
                    out.soon[field] = row.value
                end
            end
        end
        local _, birth = about:fact(id, "birth_date")
        out.birth_verified = birth and birth.source == "verified" or nil
        out.birth_estimated = birth and birth.source ~= "verified" and birth.source ~= "reader" and value("birth_estimated") ~= nil or nil
        for _, row in ipairs(about:lifeEvents(id)) do
            out.events = out.events or {}
            table.insert(out.events, { id = row.id, type = row.title, note = row.summary, date = row.date, quote = row.passage, place = row.place })
        end
        out.public = { role = value("public_role"), status = value("public_status"), text = or_nothing((about:fact(id, "biography", story))) }
        local titles, series
        for _, field in ipairs({ "description", "definition", "biography" }) do
            for _, one in ipairs(about:factByStory(id, field)) do
                if one.story == story then out.text = out.text or or_nothing(one.value)
                elseif or_nothing(one.value) then
                    titles = titles or books(store)
                    series = titles[story].series
                    local book = titles[one.story] or {}
                    out.earlier[#out.earlier + 1] = { story = one.story, number = book.number, title = book.title, text = one.value, row = one.row,
                        same_series = series ~= nil and book.series == series }
                end
            end
        end
        table.sort(out.earlier, function(a, b)
            if a.story ~= b.story then return view:_later(a.row, b.row) == true end
            return a.row.field > b.row.field
        end)
        for _, one in ipairs(out.earlier) do one.row = nil end
        local first = about:rows("name")[1]
        for _, row in ipairs(about:_grouped("name")[id] or {}) do if row.kind ~= "refused" then first = row break end end
        out.first = { story = first.known_story, chapter = first.known_chapter, at = first.known_at }
        return out
    end)
end

-- Everybody, or everything, of one kind that is known here, without their texts:
-- { { id, name, aliases, role, status, category, here }, ... } by id. here: this very book names it.
function M.list(path, place, kind)
    return ask(path, place, function(view)
        local light, out = view:light(LISTED), {}
        local story = view.position.story
        local named = light:_grouped("name")
        for _, id in ipairs(light:entities(kind)) do
            local names = light:names(id)
            local one = { id = id, name = table.remove(names, 1), aliases = names, here = false,
                role = or_nothing((light:fact(id, "role"))) or or_nothing((light:fact(id, "public_role"))),
                status = or_nothing((light:fact(id, "status"))) or or_nothing((light:fact(id, "public_status"))),
                category = or_nothing((light:fact(id, "category"))) }
            for _, row in ipairs(named[id] or {}) do if row.known_story == story and row.kind ~= "refused" then one.here = true break end end
            out[#out + 1] = one
        end
        return out
    end)
end

-- Who stands for this one: two entries may have been joined since the screen was opened
function M.one(path, place, id) return ask(path, place, function(view) return view:one(id) end) end

return M
