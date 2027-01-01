--[[
    xray_hindsight.lua
    What the AI knows and the reader does not: how the lives of real people went on.

    The instructions forbid it, and it still happens with a well-known history. Here the answer about
    a chapter is compared with its text, before anything is kept:
    - another name of somebody must be printed in the chapter;
    - the date of a death must be there too, unless the answer says that the person is dead;
    - a sentence that gives a year to come, which the chapter does not name, is left out.
    Only names and numbers are compared, so no language is assumed.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Evidence = require(plugin_path .. "xray_evidence")

local M = {}

local PEOPLE = { "new_characters", "character_state_updates", "character_profiles" }
local LISTS = { "new_characters", "character_state_updates", "character_profiles", "new_locations", "location_state_updates",
    "new_terms", "term_state_updates", "relations" }
-- The words of the AI itself. Quotes of the book are not in it.
local TEXTS = { "description", "intro_description", "definition", "role", "intro_role", "occupation", "physical_traits", "mental_traits",
    "opinions", "decisive_actions", "note", "rela", "from_role", "to_role", "label" }
local AHEAD = 150 -- years: further than that, a number is a sum or a distance

local function year_of(value)
    local year
    for found in tostring(value or ""):gmatch("%f[%d]%d%d%d%d%f[%D]") do year = math.max(year or 0, tonumber(found)) end
    return year
end

-- The year the chapter has come to, as the answer dates it
local function story_year(delta)
    local year
    for _, field in ipairs({ "timeline_event", "chapter_narrative", "timeline" }) do
        local event = delta[field]
        if type(event) == "table" then
            if event[1] then event = event[1] end
            for _, key in ipairs({ "date", "start", "end", "date_label" }) do
                local found = type(event[key]) == "string" and year_of(event[key])
                if found then year = math.max(year or 0, found) end
            end
        end
    end
    return year
end

local function said(index, year) return index:find(" " .. year .. " ", 1, true) ~= nil end

-- `text` without the sentences, or the brackets, that name a year to come. Nil when nothing is left.
function M.withoutYearsToCome(text, index, now)
    local function early(part)
        for found in part:gmatch("%f[%d]%d%d%d%d%f[%D]") do
            local year = tonumber(found)
            if year > now and year <= now + AHEAD and not said(index, found) then return true end
        end
        return false
    end
    if not early(text) then return text end
    local out = text:gsub("%s*%b()", function(part) if early(part) then return "" end end)
    if early(out) then
        local kept = {}
        -- Ends of sentences, those of Chinese and Japanese included
        local marked = out:gsub("([%.!%?;]+)(%s+)", "%1%2\1"):gsub("\227\128\130", "\227\128\130\1")
        for part in marked:gmatch("[^\1]+") do if not early(part) then kept[#kept + 1] = part end end
        out = table.concat(kept)
    end
    out = out:gsub("^%s+", ""):gsub("%s+$", "")
    return out ~= "" and out or nil
end

-- Takes out of `delta` what the chapter cannot have told. index: of its text, from Evidence.index.
-- report(what, why) is called for each thing left out. Returns how many.
function M.clean(delta, index, report)
    local count = 0
    local function out(what, why)
        count = count + 1
        if report then report(what, why) end
    end
    for _, field in ipairs(PEOPLE) do
        for _, person in ipairs(type(delta[field]) == "table" and delta[field] or {}) do
            if type(person) == "table" then
                if type(person.aliases) == "table" then
                    local kept = {}
                    for _, alias in ipairs(person.aliases) do
                        if type(alias) == "string" and Evidence.printed(index, alias) then kept[#kept + 1] = alias
                        else out("another name of " .. tostring(person.name), "not printed in the chapter") end
                    end
                    person.aliases = kept
                end
                local death = type(person.death) == "table" and person.death or {}
                local date = person.death_date or death.date
                if (date or person.death_place or death.place) and utils.statusKey(person.status) ~= "dead" then
                    local year = tostring(date or ""):match("%d%d%d%d?")
                    if not (year and said(index, year)) then
                        person.death, person.death_date, person.death_place = nil, nil, nil
                        out("the death of " .. tostring(person.name), "not told by the chapter")
                    end
                end
            end
        end
    end
    local now = story_year(delta)
    if not now then return count end
    for _, field in ipairs(LISTS) do
        for _, item in ipairs(type(delta[field]) == "table" and delta[field] or {}) do
            for _, key in ipairs(type(item) == "table" and TEXTS or {}) do
                if type(item[key]) == "string" then
                    local text = M.withoutYearsToCome(item[key], index, now)
                    if text ~= item[key] then
                        item[key] = text
                        out(key .. " of " .. tostring(item.name or item.from), "a year to come")
                    end
                end
            end
        end
    end
    return count
end

return M
