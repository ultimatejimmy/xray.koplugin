--[[
    xray_correction_store.lua
    Mistakes in the notes that a scan found and proved with the book's text, in
    settings/xray/series/<slug>.corrections.lua.

    The family graph is fed from every volume again and again, and each volume keeps its own
    wording, so a correction has to be applied after each of those times. It is kept apart from
    the data for that reason, and so that the reader can look at it and undo it.

    return { version = 1, list = { {
        kind = "link" | "alias" | "fact" | "merge" | "delete" | "refused" | "different" | "quiet" | "said",
        link = "parent" | "spouse" | "sibling" | "other",  from, to, from_id, to_id, rela
        name, alias, belongs_to                             -- alias of `name` that is somebody else's
        name, field, value, old                             -- a corrected fact
        name, other                                         -- merge: one person had two sheets
        name, other                                         -- different: the reader said they are two
        name, sign, text, field, value                      -- refused: a proposal of "Fix with AI" the reader declined
        name, field, other, had_alias                       -- quiet, said: words of the reader, see xray_reader_words.lua
        quote, reason, book_index, chapter_index, at,
        pending = true,   -- found in a chapter the reader has not reached: not applied yet
        undone = true,    -- the reader disagreed: never applied, nor made again
        lifted = true,    -- a later scan proved the link after all
    }, ... } }

    Order of authority: the reader's own edits, then the verified facts file, then this.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then lfs = nil end

local M = { FACT_FIELDS = { birth_date = true, death_date = true, gender = true, occupation = true } }
local loaded = {}

local key_of = utils.nameKey

function M.path(slug)
    return require("datastorage"):getSettingsDir() .. "/xray/series/" .. slug .. ".corrections.lua"
end

function M.load(slug)
    if type(slug) ~= "string" or slug == "" then return {} end
    local path = M.path(slug)
    local stamp = lfs and lfs.attributes and lfs.attributes(path, "modification")
    local known = loaded[path]
    if known and (known.stamp == stamp or known.unsaved) then return known.list end
    local data = (not lfs or stamp) and utils.loadLuaTableFile and utils.loadLuaTableFile(path)
    local list = type(data) == "table" and type(data.list) == "table" and data.list or {}
    loaded[path] = { stamp = stamp, list = list }
    return list
end

function M.save(slug, list)
    local path = M.path(slug)
    loaded[path] = { list = list, unsaved = true }
    local tmp = path .. ".tmp"
    local file = io.open(tmp, "w")
    if not file then return false end
    file:write("-- Mistakes found and proved by AI scans. See them in Maintenance.\nreturn { version = 1, list = {\n")
    for _, entry in ipairs(list) do
        local fields = {}
        for field, value in utils.sortedPairs(entry) do
            if type(value) == "string" then
                fields[#fields + 1] = ("%s = %q"):format(field, value):gsub("\\\n", "\\n")
            elseif type(value) == "number" or type(value) == "boolean" then
                fields[#fields + 1] = ("%s = %s"):format(field, tostring(value))
            end
        end
        file:write("  { ", table.concat(fields, ", "), " },\n")
    end
    file:write("} }\n")
    file:close()
    os.remove(path)
    local ok = os.rename(tmp, path) and true or false
    if ok then loaded[path] = { list = list, stamp = lfs and lfs.attributes and lfs.attributes(path, "modification") } end
    return ok
end

-- A name the reader took away from a person is no longer an alias of that person
local function as_alias(entry)
    if entry.kind == "quiet" and entry.had_alias and entry.field == "person" then
        return { kind = "alias", name = entry.other, alias = entry.name }
    end
    return entry
end

local function active(entry)
    return not (entry.pending or entry.undone or entry.lifted)
end

function M.same(a, b)
    if a.kind ~= b.kind then return false end
    if a.kind == "link" then
        if a.link ~= b.link or key_of(a.rela) ~= key_of(b.rela) then return false end
        local af, at, bf, bt = key_of(a.from), key_of(a.to), key_of(b.from), key_of(b.to)
        return (af == bf and at == bt) or (a.link ~= "parent" and af == bt and at == bf)
    end
    if a.kind == "different" then
        local x, y = key_of(a.name) .. "|" .. key_of(a.other), key_of(b.name) .. "|" .. key_of(b.other)
        return x == y or x == key_of(b.other) .. "|" .. key_of(b.name)
    end
    if key_of(a.name) ~= key_of(b.name) then return false end
    if a.kind == "alias" then return key_of(a.alias) == key_of(b.alias) end
    if a.kind == "merge" then return key_of(a.other) == key_of(b.other) end
    return a.field == b.field
end

function M.find(list, entry)
    for i, other in ipairs(list) do
        if M.same(other, entry) then return other, i end
    end
end

-- Whether the reader declined this same change when "Fix with AI" proposed it.
function M.wasRefused(list, entry)
    local signs = {}
    if entry.kind == "alias" then
        signs[key_of(entry.name)] = "remove_alias|" .. key_of(entry.alias)
    elseif entry.kind == "fact" then
        signs[key_of(entry.name)] = "field|" .. entry.field .. "|" .. key_of(entry.value)
    elseif entry.kind == "link" then
        local parent = entry.link == "parent"
        signs[key_of(entry.to)] = "remove_link|" .. entry.link .. "|" .. key_of(entry.from) .. "|"
        signs[key_of(entry.from)] = "remove_link|" .. (parent and "child" or entry.link) .. "|" .. key_of(entry.to) .. "|"
    end
    for _, known in ipairs(list) do
        local sign = known.kind == "refused" and signs[key_of(known.name)]
        if sign and known.sign:sub(1, #sign) == sign then return true end
    end
    return false
end

-- Adds or renews an entry. Returns nil when the reader had undone the same one.
function M.add(slug, entry)
    local list = M.load(slug)
    local known, at = M.find(list, entry)
    if known and known.undone then return nil end
    if known then
        entry.old = entry.old or known.old
        list[at] = entry
    else
        table.insert(list, entry)
    end
    M.save(slug, list)
    return entry
end

function M.pinned(person, field)
    if person.pins and person.pins[field] then return true end
    for _, edit in ipairs(person.user_edits or {}) do
        if edit.fields and edit.fields[field] ~= nil then return true end
    end
    return false
end

-- Aliases and facts, on any list of sheets: a volume's characters or the people of the graph.
function M.applyToPeople(list, people)
    local by_name
    for _, entry in ipairs(list or {}) do
        entry = as_alias(entry)
        if active(entry) and (entry.kind == "alias" or entry.kind == "fact") then
            if not by_name then
                by_name = {}
                for _, person in pairs(people or {}) do
                    if type(person) == "table" and type(person.name) == "string" then
                        local key = key_of(person.name)
                        by_name[key] = by_name[key] or {}
                        table.insert(by_name[key], person)
                    end
                end
            end
            for _, person in ipairs(by_name[key_of(entry.name)] or {}) do
                if entry.kind == "alias" and not M.pinned(person, "aliases") then
                    local kept = {}
                    for _, alias in ipairs(person.aliases or {}) do
                        if key_of(alias) ~= key_of(entry.alias) then table.insert(kept, alias) end
                    end
                    person.aliases = kept
                elseif entry.kind == "fact" and M.FACT_FIELDS[entry.field] and not M.pinned(person, entry.field) then
                    person[entry.field] = entry.value
                    if entry.field == "birth_date" then
                        person.birth_estimated = entry.value:match("^ABT ") ~= nil or nil
                    elseif entry.field == "gender" then
                        local gender = utils.genderKey(entry.value)
                        if person.sex ~= nil and gender then person.sex = gender == "female" and "F" or "M" end
                    end
                end
            end
        end
    end
end

-- Whether a link the volumes still state was found to be wrong.
function M.blocks(slug, link, from, to, rela)
    if link == "child" then link, from, to = "parent", to, from end
    for _, entry in ipairs(M.load(slug)) do
        if active(entry) and entry.kind == "link" and entry.link == link
            and M.same(entry, { kind = "link", link = link, from = from, to = to, rela = entry.rela })
            and (link ~= "other" or not entry.rela or key_of(entry.rela) == key_of(rela)) then
            return true
        end
    end
    return false
end

function M.applyToGraph(list, graph, store)
    if type(graph) ~= "table" or type(graph.people) ~= "table" or #(list or {}) == 0 then return end
    M.applyToPeople(list, graph.people)
    for _, entry in ipairs(list) do
        entry = as_alias(entry)
        if active(entry) and entry.kind == "link" then
            local function person(id, name)
                return graph.people[id] and id or (store:findPersonByName(graph, name) or {}).id
            end
            local from, to = person(entry.from_id, entry.from), person(entry.to_id, entry.to)
            if from and to and not store:isPairEdited(graph, from, to) then
                store:dropLink(graph, entry.link, from, to, entry.rela)
            end
        elseif active(entry) and entry.kind == "alias" and graph.merged_names then
            local key, owner = store.nameKey(entry.alias), store:findPersonByPrimaryName(graph, entry.name)
            if owner and graph.merged_names[key] == owner.id then graph.merged_names[key] = nil end
        end
    end
end

return M
