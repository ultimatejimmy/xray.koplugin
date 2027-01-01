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

local M = {}

-- One value, the one that holds here
local DETAILS = { "occupation", "gender", "sex", "physical_traits", "mental_traits", "opinions", "decisive_actions", "age",
    "birth_date", "birth_place", "death_date", "death_place", "category" }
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
        return unpack(answer, 2)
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
    for _, row in ipairs(store:query({ "story", "number", "title" },
        "SELECT story.id, book.series_number, book.title FROM story JOIN book ON book.id = story.book_id")) do
        out[row.story] = row
    end
    return out
end

local function values(rows)
    local out = {}
    for i, row in ipairs(rows) do out[i] = row.value end
    return out
end

local function or_nothing(value) return value ~= "" and value or nil end

--[[
    Everything a sheet shows of one entity, or nil when the reader has not met it:
    { id, kind, name, aliases, hidden, role, status, text, details = { field = value }, quotes, mentions,
      earlier = { { number, title, text }, ... }, first = { story, chapter, at } }
    hidden: names taken out of the lists, that the book still uses for this one.
    text: of this book. earlier: what the volumes before said, the nearest first.
]]
function M.sheet(path, place, id)
    return ask(path, place, function(view, store)
        local about = view:about(id)
        id = view:one(id)
        local names = about:names(id)
        if not names[1] then return nil end
        local story = view.position.story
        local function value(field) return or_nothing((about:fact(id, field))) end
        local out = { id = id, kind = value("kind"), name = table.remove(names, 1), aliases = names, details = {}, earlier = {},
            hidden = {}, quotes = values(about:facts(id, "quote")), mentions = values(about:facts(id, "first_mention")) }
        local met = {}
        for _, row in ipairs(about:_grouped("name")[id] or {}) do if row.kind ~= "refused" then met[View.folded(row.text)] = true end end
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
        local titles
        for _, field in ipairs({ "description", "definition", "biography" }) do
            for _, one in ipairs(about:factByStory(id, field)) do
                if one.story == story then out.text = out.text or or_nothing(one.value)
                elseif or_nothing(one.value) then
                    titles = titles or books(store)
                    local book = titles[one.story] or {}
                    out.earlier[#out.earlier + 1] = { story = one.story, number = book.number, title = book.title, text = one.value, row = one.row }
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
