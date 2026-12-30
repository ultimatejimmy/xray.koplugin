-- The same detail of a person changed on this device and on the website.
--
-- A website edit carries what its page showed before the change (`base`) and when this device made
-- that page's data (`base_exported_at`, on this device's clock). A detail the reader changed here
-- since then is kept, and both values go back to the website, where the reader chooses.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

-- Fields of a person, by the name the website gives them. The others are "traits.<field>".
local WEBSITE_NAME = {
    name = "name", occupation = "occupation", quotes = "quotes", first_mention = "firstMentions",
    sex = "sex", birth_date = "birth", birth_place = "birth", events = "events", visible_from = "visibleFrom",
    status = "death", death_date = "death", death_place = "death",
}
-- These are written along with another field, and share its fate.
local FOLLOWS = { gender = "sex", birth_estimated = "birth_date", deceased = "status", political_opinions = "opinions" }

local function trimmed(value)
    if type(value) == "number" then value = tostring(value) end
    if type(value) ~= "string" then return "" end
    return value:match("^%s*(.-)%s*$")
end

local function joined(parts, separator)
    local out = {}
    for _, part in ipairs(parts) do
        if part ~= "" then out[#out + 1] = part end
    end
    return table.concat(out, separator)
end

-- One text for any value: to compare two of them, and to show one on the website
local function as_text(value, field)
    if field == "status" then return utils.statusKey(value) == "dead" and "dead" or "" end
    if type(value) ~= "table" then return trimmed(value) end
    if value.book_index or value.chapter_index then
        return joined({ trimmed(value.book_index), trimmed(value.chapter_index) }, ", ")
    end
    local out = {}
    for _, item in ipairs(value) do
        out[#out + 1] = type(item) ~= "table" and trimmed(item)
            or joined({ trimmed(item.type), trimmed(item.date), trimmed(item.place), trimmed(item.note) }, ", ")
    end
    return joined(out, " · ")
end

local function shown_value(name, field, view)
    if name == "birth" then return joined({ trimmed(view.birth_date), trimmed(view.birth_place) }, ", ") end
    if name == "death" then
        if utils.statusKey(view.status) ~= "dead" then return "" end
        local known = joined({ trimmed(view.death_date), trimmed(view.death_place) }, ", ")
        return known ~= "" and known or "†"
    end
    return as_text(view[field], field)
end

-- `values`, `before`: what the edit writes and what its page showed, as fields of a person.
-- `view`: the person as shown at the reader's place. Returns the fields to leave alone, and what
-- to tell the website, nil when there is no clash.
function M.find(person, view, edit, values, order, before)
    local keep = {}
    if edit.force == true or edit.create == true or type(edit.base) ~= "table" then return keep, nil end
    local exported = tonumber(edit.base_exported_at)
    local names, theirs = {}, {}
    local function report(field)
        local name = WEBSITE_NAME[field] or ("traits." .. field)
        if not theirs[name] then table.insert(names, name) end
        theirs[name] = shown_value(name, field, view)
    end
    for _, field in ipairs(order) do
        local pin = person.pins and person.pins[field]
        if pin and not pin.from_site and field ~= "aliases" and not FOLLOWS[field] then
            local now = as_text(view[field], field)
            local wanted, base = as_text(values[field], field), as_text(before[field], field)
            -- The page may have been made after the change here, and still show another value,
            -- such as the text of a later chapter. Then the website's edit is the newer one.
            local page_is_newer = exported and pin.on_device and pin.on_device < exported
            if now ~= wanted and now ~= base and not page_is_newer then
                keep[field] = true
                -- A birth travels as date and place: the one that was not touched is no clash
                if wanted ~= base then report(field) end
            end
        end
    end
    -- Alive here: a date of death from the website would make the person dead again
    if keep.status then
        for _, field in ipairs({ "death_date", "death_place" }) do
            keep[field] = true
            if as_text(values[field], field) ~= as_text(before[field], field) then report(field) end
        end
    end
    for field, leader in pairs(FOLLOWS) do
        if keep[leader] then keep[field] = true end
    end
    return keep, #names > 0 and { reason = "changed_on_tablet", fields = names, values = theirs } or nil
end

return M
