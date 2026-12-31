--[[
    xray_prior_copies.lua
    What a book's working copy holds from earlier volumes, in a file of its own.

    In a late volume most entries are copies of earlier ones, and they hardly ever change. They
    used to be written again with every save. xray_cache.lua now keeps their places only, and
    xray_cache.prior-<signature>.lua the entries. The name holds the signature: a save that stops
    half way leaves the old pair whole. A lost file is no loss, the earlier volumes have it all.
]]

local M = {}

local LISTS = { "characters", "historical_figures", "locations", "terms", "timeline" }
local FEWEST = 40 -- below this a second file is not worth it
local LONG_TEXT = 32
local TEXTS_KEPT = 6000
local PRIME = 2147483647

local function plain_hash(text)
    local hash = 5381
    for i = 1, #text do hash = (hash * 33 + text:byte(i)) % PRIME end
    return hash
end

-- The same long texts come back at every save
local hashes, count = {}, 0
function M.textHash(text)
    if #text < LONG_TEXT then return plain_hash(text) end
    local known = hashes[text]
    if known then return known end
    if count >= TEXTS_KEPT then hashes, count = {}, 0 end
    known = plain_hash(text)
    hashes[text], count = known, count + 1
    return known
end

local function kept(key, value)
    local kind = type(value)
    return kind ~= "function" and kind ~= "userdata" and kind ~= "thread"
        and (type(key) ~= "string" or key:sub(1, 1) ~= "_")
end

-- Does not depend on the order in which a table gives its fields
local function hash_of(value, depth)
    if type(value) ~= "table" then return M.textHash(tostring(value)) end
    local sum = 7
    if depth > 12 then return sum end
    for key, item in pairs(value) do
        if kept(key, item) then
            sum = (sum + (M.textHash(tostring(key)) * 31 + hash_of(item, depth + 1) * 17) % PRIME) % PRIME
        end
    end
    return sum
end

local function is_copy(entry)
    return type(entry) == "table" and entry.source == "series_prior"
end

-- data -> what goes to xray_cache.lua, the copies, their signature. Nothing is changed in `data`.
-- Returns nil when there are too few copies.
function M.split(data)
    local copies, places, total, signature = {}, {}, 0, 11
    local main = {}
    for key, value in pairs(data) do main[key] = value end
    for _, name in ipairs(LISTS) do
        local list = data[name]
        if type(list) == "table" then
            local own, moved, at = {}, {}, {}
            for index, entry in ipairs(list) do
                if is_copy(entry) then
                    moved[#moved + 1] = entry
                    local last = at[#at]
                    if last and last[2] == index - 1 then last[2] = index else at[#at + 1] = { index, index } end
                    signature = (signature * 31 + hash_of(entry, 1)) % PRIME
                else
                    own[#own + 1] = entry
                end
            end
            if #moved > 0 then
                for i, range in ipairs(at) do at[i] = range[1] .. "-" .. range[2] end
                main[name], copies[name], places[name] = own, moved, table.concat(at, ",")
                total = total + #moved
            end
        end
    end
    if total < FEWEST then return nil end
    signature = string.format("%d-%d", signature, total)
    main.prior_copies = { signature = signature, places = places }
    return main, { signature = signature, lists = copies }, signature
end

-- Put the copies back at their places. False when `copies` is not the file this cache was saved with.
function M.join(main, copies)
    local mark = main.prior_copies
    main.prior_copies = nil
    if type(mark) ~= "table" then return true end
    if type(copies) ~= "table" or copies.signature ~= mark.signature or type(copies.lists) ~= "table" then
        main.series_prior_stamps = nil -- as if an earlier volume had changed: they are copied afresh
        return false
    end
    for name, places in pairs(mark.places or {}) do
        local own, moved, out = main[name] or {}, copies.lists[name] or {}, {}
        local next_own, next_moved = 1, 1
        for first, last in tostring(places):gmatch("(%d+)%-(%d+)") do
            while #out + 1 < tonumber(first) and own[next_own] do
                out[#out + 1], next_own = own[next_own], next_own + 1
            end
            for _ = tonumber(first), tonumber(last) do
                if moved[next_moved] then out[#out + 1], next_moved = moved[next_moved], next_moved + 1 end
            end
        end
        for i = next_own, #own do out[#out + 1] = own[i] end
        main[name] = out
    end
    return true
end

function M.fileFor(cache_file, signature)
    return (cache_file:gsub("%.lua$", "")) .. ".prior-" .. signature .. ".lua"
end

-- Remove the files of earlier saves. `signature`: the one in use, nil for none.
function M.clean(lfs, cache_file, signature)
    local dir, name = cache_file:match("^(.*)/([^/]+)%.lua$")
    if not lfs or not lfs.dir or not dir then return end
    local wanted = signature and M.fileFor(cache_file, signature):match("[^/]+$")
    local old = {}
    pcall(function()
        for file in lfs.dir(dir) do
            if file:sub(1, #name + 7) == name .. ".prior-" and file ~= wanted then old[#old + 1] = file end
        end
    end)
    for _, file in ipairs(old) do os.remove(dir .. "/" .. file) end
end

return M
