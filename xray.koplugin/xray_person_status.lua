-- Dead or alive, at the reader's place.
--
-- Each volume says from which chapter somebody is dead. The tree used to keep the first status
-- it was given, so a person met alive stayed alive. It now keeps the place of the death, one per
-- volume, in person.died_from, and a view of the tree asks whether the reader has reached it.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local END_OF_VOLUME = 9999

local function is_dead(status) return utils.statusKey(status) == "dead" end

local function place(source, book)
    return { book_index = book, chapter_index = tonumber(source.chapter_index), page_hint = tonumber(source.page_hint or source.page),
        chapter_pct = source.chapter_pct, ch_start_page = source.ch_start_page, ch_end_page = source.ch_end_page }
end

local function order(gate)
    return (tonumber(gate.book_index) or 0) * 1000000 + (tonumber(gate.chapter_index) or 0) * 10000 + (tonumber(gate.page_hint) or 0)
end

-- Where this volume makes the death known, or nil. A chapter can call somebody dead by mistake:
-- it counts only when the person does not come back in two or more later chapters.
function M.deathIn(character, book)
    local states = {}
    for _, state in ipairs(type(character.states) == "table" and character.states or {}) do
        if type(state) == "table" and utils.statusKey(state.status) then table.insert(states, place(state, book)); states[#states].dead = is_dead(state.status) end
    end
    table.sort(states, function(a, b) return order(a) < order(b) end)
    local found, alive_in, last_alive = nil, 0, nil
    for i = #states, 1, -1 do
        local state = states[i]
        if state.dead then
            if alive_in < 2 then found = state end
        elseif state.chapter_index ~= last_alive then
            alive_in, last_alive = alive_in + 1, state.chapter_index
        end
    end
    if found then found.dead = nil; return found end
    if is_dead(character.status) then
        -- Never seen alive: dead from the start. Otherwise the chapter is not known.
        if #states == 0 and not (type(character.history) == "table" and #character.history > 1) then
            return place(type(character.visible_from) == "table" and character.visible_from or {}, book)
        end
        return { book_index = book, chapter_index = END_OF_VOLUME }
    end
    return nil
end

local function birth_year(record)
    return tonumber(tostring(record.birth_date or ""):match("%d%d%d%d?"))
end

-- A grandmother and her granddaughter can share a name, and land on one record. Birth years are
-- often estimates, twenty years apart from one volume to the next: only a wide gap counts.
local function is_namesake(person, character)
    local a, b = birth_year(person), birth_year(character)
    return a and b and math.abs(a - b) > 30
end

-- What one volume says replaces what it said before.
function M.note(person, character, book)
    book = tonumber(book)
    if not book then return end
    local kept = {}
    for _, gate in ipairs(person.died_from or {}) do
        if tonumber(gate.book_index) ~= book then table.insert(kept, gate) end
    end
    local death = not is_namesake(person, character) and M.deathIn(character, book)
    if death then table.insert(kept, death) end
    table.sort(kept, function(a, b) return order(a) < order(b) end)
    person.died_from = kept[1] and kept or nil
end

-- Two records of one person become one.
function M.join(keep, drop)
    if not drop.died_from then return end
    keep.died_from = keep.died_from or {}
    for _, gate in ipairs(drop.died_from) do table.insert(keep.died_from, gate) end
    table.sort(keep.died_from, function(a, b) return order(a) < order(b) end)
end

--[[
    Is this person dead for the reader? The date of a death proves nothing: the AI knows from history
    when a real person died, and may give it long before the story tells it.
    status: the one that holds here. said: every status in reach, in order, { status, story, chapter }.
    As in deathIn(), a death counts when the person does not come back in two or more later chapters
    of the same volume. The next volume may begin with an old sheet that still says "alive".
]]
function M.isToldDead(status, said)
    if is_dead(status) then return true end
    local alive_in, story, chapter = 0, nil, nil
    for i = #(said or {}), 1, -1 do
        local one = said[i]
        if one.story ~= story then alive_in, story, chapter = 0, one.story, nil end
        if is_dead(one.status) then
            if alive_in < 2 then return true end
        elseif one.chapter ~= chapter then
            alive_in, chapter = alive_in + 1, one.chapter
        end
    end
    return false
end

-- Without a word of the story, nothing of a death shows
function M.hideUntold(view, status, whole)
    if not whole and not is_dead(status) then view.death, view.death_date, view.death_place = nil, nil, nil end
end

-- `reached` answers for a place in the story. whole: the reader chose to see everything.
function M.applyTo(view, person, reached, whole)
    local first = type(person.died_from) == "table" and person.died_from[1]
    if not first then return M.hideUntold(view, view.status, whole) end
    if reached(first) then
        view.status = "dead"
    else
        if is_dead(view.status) then view.status = "alive" end
        view.death, view.death_date, view.death_place = nil, nil, nil
    end
end

return M
