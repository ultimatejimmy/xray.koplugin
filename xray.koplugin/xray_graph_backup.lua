--[[
    xray_graph_backup.lua
    Safety copies of the series graph. The volumes can feed the graph again without the AI,
    but what the reader corrected exists only there.

    <slug>.graph.lua.prev   the graph as it was up to a day ago
    <slug>.graph.lua.mine   the reader's corrections alone, written each time they change:
                            { names = { id = name }, pins, deleted_relationships, edited_pairs,
                              merged_names, entity_merges, links = { { a, b, link, ... } } }
    <slug>.graph.lua.<date> a graph that suddenly lost over half of its people

    When the graph is missing or unreadable, .prev is loaded, or a new graph is fed from the
    volumes; the corrections are then put back by name. `graph.restore_mine` says that this is
    not finished: people come back one volume at a time.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Pins = require(plugin_path .. "xray_person_pins")
local logger = require("logger")

local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then ok_lfs, lfs = pcall(require, "lfs") end
if not ok_lfs or type(lfs) ~= "table" then lfs = nil end

local M = { PREV_AGE = 24 * 3600 }
local written = {}   -- path -> last corrections text
local sizes = {}     -- path -> people in the last saved graph

local function read_file(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

local function copy_file(from, to)
    local text = read_file(from)
    if not text or #text < 20 then return false end
    return utils:atomicWriteFile(to, text) == true
end

local function count(map)
    local n = 0
    for _ in pairs(map or {}) do n = n + 1 end
    return n
end

local function serialize(value, out)
    if type(value) == "table" then
        out[#out + 1] = "{"
        for key, item in utils.sortedPairs(value) do
            if type(item) == "table" or type(item) == "string" or type(item) == "number" or type(item) == "boolean" then
                out[#out + 1] = "[" .. (type(key) == "number" and tostring(key) or ("%q"):format(key)) .. "]="
                serialize(item, out)
                out[#out + 1] = ","
            end
        end
        out[#out + 1] = "}\n"
    elseif type(value) == "string" then
        out[#out + 1] = ("%q"):format(value)
    else
        out[#out + 1] = tostring(value)
    end
end

-- The reader's corrections, or nil when there are none.
function M.collect(graph, store)
    local mine = { names = {}, pins = {}, links = {}, deleted_relationships = graph.deleted_relationships or {},
        edited_pairs = {}, merged_names = graph.merged_names or {}, entity_merges = graph.entity_merges or {} }
    local function remember(id)
        local person = graph.people[id]
        if person then mine.names[id] = person.name end
    end
    for id, person in pairs(graph.people or {}) do
        if type(person.pins) == "table" and next(person.pins) then
            mine.pins[id] = person.pins
            remember(id)
        end
    end
    for key in pairs(mine.deleted_relationships) do
        local a, b = tostring(key):match("^([^|]*)|([^|]*)")
        remember(a)
        remember(b)
    end
    for key, edit in pairs(graph.edited_pairs or {}) do
        if type(edit) == "table" then
            local a, b = tostring(key):match("^([^|]*)|([^|]*)$")
            mine.edited_pairs[key] = edit
            remember(a)
            remember(b)
            if graph.people[a] and graph.people[b] then
                for _, link in ipairs(store:linksBetween(graph, a, b)) do table.insert(mine.links, link) end
            end
        end
    end
    for _, id in pairs(mine.merged_names) do remember(id) end
    if not next(mine.pins) and not next(mine.deleted_relationships) and not next(mine.edited_pairs)
        and not next(mine.merged_names) and not next(mine.entity_merges) then return nil end
    return mine
end

-- Before the graph file is replaced: keep the one on disk when it is time, or when the new
-- one lost most of its people.
function M.beforeSave(path, graph)
    local stamp = lfs and lfs.attributes(path .. ".prev", "modification")
    if type(stamp) ~= "number" or os.time() - stamp >= M.PREV_AGE then copy_file(path, path .. ".prev") end
    local now, before = count(graph.people), sizes[path]
    if before and before >= 20 and now < before / 2 then
        copy_file(path, path .. "." .. os.date("%Y%m%d-%H%M%S"))
        logger.warn("SeriesGraph: the graph shrank from", before, "to", now, "people; the old one is kept")
    end
    sizes[path] = now
end

function M.loaded(path, graph)
    sizes[path] = count(graph.people)
end

function M.afterSave(path, graph, store)
    -- While corrections are being put back, the file holds more than the graph.
    if graph.restore_mine then return end
    local mine = M.collect(graph, store)
    if not mine then return end
    local out = { "-- The reader's corrections to the series graph. Used when the graph file is lost.\nreturn " }
    serialize(mine, out)
    local text = table.concat(out)
    if written[path] == text and M.hasMine(path) then return end
    if utils:atomicWriteFile(path .. ".mine", text) then written[path] = text end
end

function M.hasMine(path)
    local file = io.open(path .. ".mine", "r")
    if file then file:close() end
    return file ~= nil
end

-- Put the corrections back. Returns how many could not be placed yet.
function M.restore(graph, mine, store)
    local missing = 0
    local function id_of(id)
        local name = mine.names and mine.names[id]
        local person = graph.people[id]
        if person and (not name or utils.nameKey(person.name) == utils.nameKey(name)) then return id end
        person = name and store:findPersonByName(graph, name)
        if person then return person.id end
        missing = missing + 1
        return nil
    end
    for name, id in utils.sortedPairs(mine.merged_names) do
        local to = id_of(id)
        graph.merged_names = graph.merged_names or {}
        if to and not graph.merged_names[name] then graph.merged_names[name] = to end
    end
    local known = {}
    graph.entity_merges = graph.entity_merges or {}
    for _, merge in ipairs(graph.entity_merges) do known[tostring(merge.keep) .. "|" .. tostring(merge.removed)] = true end
    for _, merge in ipairs(mine.entity_merges or {}) do
        if not known[tostring(merge.keep) .. "|" .. tostring(merge.removed)] then table.insert(graph.entity_merges, merge) end
    end
    for id, pins in utils.sortedPairs(mine.pins) do
        local to = id_of(id)
        if to then
            graph.people[to].pins = pins
            Pins.apply(graph.people[to])
        end
    end
    for key, value in utils.sortedPairs(mine.deleted_relationships) do
        local a, b, rest = tostring(key):match("^([^|]*)|([^|]*)(.*)$")
        local x, y = id_of(a), id_of(b)
        if x and y then
            -- Only parent links and associations read from the first person to the second.
            if not (rest:find("^|parent") or rest:find("^|asso") or rest:find("^|grandparent") or rest:find("^|uncle")) and x > y then x, y = y, x end
            graph.deleted_relationships = graph.deleted_relationships or {}
            graph.deleted_relationships[x .. "|" .. y .. rest] = value
        end
    end
    local decided = {}
    for key, edit in utils.sortedPairs(mine.edited_pairs) do
        local a, b = tostring(key):match("^([^|]*)|([^|]*)$")
        local x, y = id_of(a), id_of(b)
        if x and y then
            for _, link in ipairs(store:linksBetween(graph, x, y)) do store:dropLink(graph, link.link, link.from, link.to, link.rela) end
            if x > y then x, y = y, x end
            graph.edited_pairs = graph.edited_pairs or {}
            graph.edited_pairs[x .. "|" .. y] = edit
            decided[x .. "|" .. y] = true
        end
    end
    for _, link in ipairs(mine.links or {}) do
        local from, to = id_of(link.from), id_of(link.to)
        if from and to and decided[from < to and from .. "|" .. to or to .. "|" .. from] then
            local ctx = { visible_from = link.visible_from, quote = link.quote }
            if link.link == "parent" then store:addParentChild(graph, from, to, ctx)
            elseif link.link == "spouse" then store:addSpouse(graph, from, to, ctx)
            elseif link.link == "sibling" then store:addSibling(graph, from, to, ctx)
            elseif link.rela then store:addAssociation(graph, from, to, link.rela, nil, ctx) end
        end
    end
    if store.applyRemovals then store:applyRemovals(graph) end
    return missing
end

-- While `graph.restore_mine` is set, on each save. `final`: every volume was fed.
function M.continueRestore(path, graph, store, final)
    if not graph.restore_mine then return end
    local mine = utils.loadLuaTableFile(path .. ".mine")
    local missing = type(mine) == "table" and M.restore(graph, mine, store) or 0
    if missing == 0 or final then
        graph.restore_mine = nil
        if missing > 0 then
            copy_file(path .. ".mine", path .. ".mine.old") -- what found no place is kept
            logger.warn("SeriesGraph:", missing, "corrections could not be put back; see", path .. ".mine.old")
        end
    end
end

return M
