--[[
    xray_person_pins.lua
    Corrections the reader made to a person of the series graph, here or on the website.

    The graph is fed again and again from the book caches, which only know what the AI
    wrote. A pinned field keeps the reader's value (or its absence) through every feed.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local Pins = {}

-- These change as the story goes on: a state from a later chapter replaces the pin.
local EVOLVING = { role = true, status = true, description = true }
-- Without these a person cannot be found or shown again: a reset puts the old value back.
-- The other fields are emptied, and the next feed fills them from the books.
local KEPT_ON_RESET = { name = true, aliases = true, visible_from = true, sex = true }

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end

local function without(list, names)
    local gone, out = {}, {}
    for _, name in ipairs(names or {}) do gone[utils.nameKey(name)] = true end
    for _, name in ipairs(list or {}) do
        if not gone[utils.nameKey(name)] then table.insert(out, name) end
    end
    return out
end

local function joined(list, more)
    local out = copy(list or {})
    for _, name in ipairs(without(more, list)) do table.insert(out, name) end
    return out
end

-- Aliases are pinned as what was added and what was taken away: a later chapter can still
-- reveal another one. `shown` is the list the reader changed into `wanted`.
function Pins.setAliases(person, wanted, shown)
    person.pins = person.pins or {}
    local pin = person.pins.aliases or { before = copy(person.aliases or {}), add = {}, drop = {} }
    pin.drop = without(joined(pin.drop, without(shown, wanted)), wanted)
    pin.add = without(joined(pin.add, without(wanted, shown)), pin.drop)
    person.pins.aliases = pin
    person.aliases = joined(without(person.aliases, pin.drop), pin.add)
end

local function pinned_value(field, pin, current)
    if field == "aliases" then return joined(without(current, pin.drop), pin.add) end
    return copy(pin.value)
end

-- `value` nil means the reader emptied the field. `at` is the reading position, with `here` for
-- a change made on this device and `from_site` for one made on the website.
function Pins.set(person, field, value, at)
    at = at or {}
    if value == "" then value = nil end
    person.pins = person.pins or {}
    local old = person.pins[field]
    local before = person[field]
    if old then before = old.before end
    person.pins[field] = {
        value = copy(value),
        before = KEPT_ON_RESET[field] and copy(before) or nil,
        book_index = tonumber(at.book_index),
        chapter_index = tonumber(at.chapter_index),
        on_device = at.here and os.time() or nil,
        from_site = at.from_site and true or nil,
    }
    person[field] = copy(value)
end

function Pins.apply(person)
    for field, pin in pairs(person and person.pins or {}) do
        person[field] = pinned_value(field, pin, person[field])
    end
end

function Pins.clear(person)
    if not person or not person.pins then return false end
    for field, pin in pairs(person.pins) do person[field] = copy(pin.before) end
    person.pins = nil
    return true
end

local function is_later(gate, pin)
    local book, pin_book = tonumber(gate.book_index), pin.book_index
    if book and pin_book and book ~= pin_book then return book > pin_book end
    local chapter = tonumber(gate.chapter_index)
    return chapter ~= nil and pin.chapter_index ~= nil and chapter > pin.chapter_index
end

-- Put the pins on `view`, the person as seen at one reading position.
function Pins.applyToView(view, person, is_visible)
    for field, pin in pairs(person.pins or {}) do
        local replaced = false
        if EVOLVING[field] then
            for _, state in ipairs(person.states or {}) do
                local gate = {
                    book_index = state.book_index or (person.visible_from and person.visible_from.book_index),
                    chapter_index = state.chapter_index,
                    page_hint = state.page_hint,
                    chapter_pct = state.chapter_pct,
                }
                if type(state[field]) == "string" and state[field] ~= "" and is_later(gate, pin) and is_visible(gate) then
                    replaced = true
                end
            end
        end
        if not replaced then view[field] = pinned_value(field, pin, view[field]) end
    end
    return view
end

return Pins
