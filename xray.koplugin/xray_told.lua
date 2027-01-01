--[[
    xray_told.lua
    Where a chapter tells when and where somebody was born, and the sentence that first names them.

    A scan reads a whole chapter, so what it finds is known at its end only, unless the place can be found.
    The book often says it in its first lines: here the text itself is asked. A birth counts as told where
    its year is printed near the person's name; a year worked out from an age is printed nowhere.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Evidence = require(plugin_path .. "xray_evidence")

local M = {}

local NEAR = 250 -- letters before and after
M.FIELDS = { "birth_date", "birth_place", "first_mention" }

local function text_of(value) return type(value) == "string" and value:find("%S") and value or nil end

-- { field = letters into the text }, for what this text tells. index: from Evidence.index
-- person: { name, aliases, birth_date, birth_place, first_mention }
function M.where(index, person)
    local out = {}
    if type(index) ~= "string" or type(person) ~= "table" then return out end
    out.first_mention = text_of(person.first_mention) and Evidence.where(index, person.first_mention) or nil
    local date = text_of(person.birth_date)
    local year = date and not date:find("%a") and date:match("^%d%d%d%d")
    if not year then return out end
    local from = 1
    while true do
        local at, to = index:find(" " .. year .. " ", from, true)
        if not at then return out end
        local first, last = index:find(" ", math.max(1, at - NEAR), true), to + NEAR
        last = index:find(" ", last, true) or #index
        local around = index:sub(first, last)
        if Evidence.names(around, tostring(person.name or ""), person.aliases) then
            out.birth_date = at
            if text_of(person.birth_place) and Evidence.printed(around, person.birth_place) then out.birth_place = math.min(#index, last) end
            return out
        end
        from = to
    end
end

-- Notes on the people of a scan's answer how far into the chapter each of these is told: told_at = { field = 0..1 }
function M.mark(delta, index)
    for _, list in ipairs({ "new_characters", "character_state_updates", "character_profiles" }) do
        for _, one in ipairs(type(delta[list]) == "table" and delta[list] or {}) do
            if type(one) == "table" then
                local birth = type(one.birth) == "table" and one.birth or {}
                local found = M.where(index, { name = one.name, aliases = one.aliases, birth_date = one.birth_date or birth.date,
                    birth_place = one.birth_place or birth.place, first_mention = text_of(one.first_mention) or one.evidence })
                if next(found) then
                    one.told_at = {}
                    for field, at in pairs(found) do one.told_at[field] = math.max(0.001, math.min(1, at / #index)) end
                end
            end
        end
    end
end

return M
