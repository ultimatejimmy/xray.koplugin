-- The events of the chapter being read, as far as the reader has come.
--
-- The AI describes a whole chapter at once, and an event has no page. Its place is an estimate: the
-- text has named the people who are new in it, and the reader is far enough for its rank among the
-- events. An event whose text names somebody not met yet waits for that person.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Places = require(plugin_path .. "xray_places")

local M = {}

-- These tell the chapter as a whole, its end included
local WHOLE_CHAPTER = { "note", "event", "summary", "description", "source_quote", "sourceQuote" }
local NEARLY_DONE = 0.95
-- An event starts a little before its equal share of the chapter: the last one takes some room too
local SHARE = 0.75

local function folded(text)
    return " " .. utils.nameKey(tostring(text or "")):gsub("[%s%p]+", " ") .. " "
end

-- The names of people of the tree who are not in `met`, and not the name of anybody who is
local function names_not_met(people, met)
    local known, names = {}, {}
    local function each(person, use)
        use(person.name)
        for _, alias in ipairs(person.aliases or {}) do use(alias) end
    end
    for _, person in pairs(met) do each(person, function(name) known[folded(name)] = true end) end
    for id, person in pairs(people or {}) do
        if not met[id] then
            each(person, function(name)
                local key = folded(name)
                if key ~= "  " and key ~= " " and not known[key] then names[key] = true end
            end)
        end
    end
    return names
end

local function speaks_of_unmet(moment, unmet)
    local text = folded(tostring(moment.label or "") .. " . " .. tostring(moment.summary or ""))
    for name in pairs(unmet) do
        -- One word alone is often a first name that somebody already met has too
        if name:find("%S %S") and text:find(name, 1, true) then return true end
    end
    return false
end

-- The event without the people not met yet, whom only the AI's list gives away
local function with_people_met(moment, unmet)
    local out, people = {}, {}
    for key, value in pairs(moment) do out[key] = value end
    for _, name in ipairs(moment.characters or {}) do
        if not unmet[folded(name)] then people[#people + 1] = name end
    end
    out.characters = people
    return out
end

-- The page each event starts on, false when nothing tells. `first_named`: name -> first page of
-- this chapter that names the person.
local function start_pages(moments, first_named)
    local pages, seen = {}, {}
    for i, moment in ipairs(moments) do
        local news = {}
        for _, name in ipairs(moment.characters or {}) do
            local key = utils.nameKey(name)
            if not seen[key] and first_named and first_named[key] then news[#news + 1] = first_named[key] end
            seen[key] = true
        end
        table.sort(news)
        -- The middle one: a single early mention says little
        pages[i] = news[math.ceil(#news / 2)] or false
    end
    return pages
end

local function names_unreached(text, unreached)
    text = " " .. Places.fold(text) .. " "
    for name in pairs(unreached or {}) do
        if name ~= "" and text:find(" " .. name .. " ", 1, true) then return true end
    end
    return false
end

-- The journeys made so far. Like the events, they come in order and have no page.
local function travels_so_far(travels, place, unreached)
    local out = {}
    for i, travel in ipairs(type(travels) == "table" and travels or {}) do
        if place and place < SHARE * (i - 1) / #travels then break end
        if type(travel) == "table" and not names_unreached(tostring(travel.from or travel.from_place or "") .. " . "
            .. tostring(travel.to or travel.to_place or ""), unreached) then
            table.insert(out, travel)
        end
    end
    return out
end

-- `narrative` itself when it is not the chapter being read. Otherwise a copy with only what is
-- reached. `people`: the whole tree; `met`: those of the snapshot.
function M.asReached(narrative, people, met, ctx)
    ctx = ctx or {}
    if ctx.full_book or tonumber(narrative.book_index) ~= tonumber(ctx.book_index)
        or tonumber(narrative.chapter_index) ~= tonumber(ctx.chapter_index) then return narrative end
    local place = tonumber(ctx.chapter_pct)
    if place and place >= NEARLY_DONE then place = 1 end
    local out = {}
    for key, value in pairs(narrative) do out[key] = value end
    if place ~= 1 then
        for _, field in ipairs(WHOLE_CHAPTER) do out[field] = nil end
        out.reached_only = true -- the website then takes the last event of the list as the current one
    end
    local moments = type(narrative.moments) == "table" and narrative.moments or {}
    local unmet = names_not_met(people, met or {})
    local pages, page = start_pages(moments, ctx.first_named), tonumber(ctx.page)
    out.moments = {}
    for i, moment in ipairs(moments) do
        local reached = i == 1 or place == 1
        if not reached then
            reached = (not place or place >= SHARE * (i - 1) / #moments) and (not pages[i] or not page or page >= pages[i])
        end
        if not reached then break end -- those after it are further still
        if not speaks_of_unmet(moment, unmet) then table.insert(out.moments, with_people_met(moment, unmet)) end
    end
    if place ~= 1 then
        -- The place of the chapter names all of its places at once: say where the story is instead
        out.location, out.place = nil, nil
        for _, moment in ipairs(out.moments) do
            local where = moment.place or moment.location
            if where and not names_unreached(where, ctx.unreached_places) then out.location = where end
        end
        out.travels = travels_so_far(narrative.travels, place, ctx.unreached_places)
    end
    return out
end

function M.count(narratives)
    local count = 0
    for _, narrative in pairs(narratives or {}) do
        count = count + #(type(narrative.moments) == "table" and narrative.moments or {}) + (narrative.note and 1 or 0)
            + #(type(narrative.travels) == "table" and narrative.travels or {})
    end
    return count
end

return M
