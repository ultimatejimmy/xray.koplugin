--[[
    xray_store_schema.lua
    The tables of the store, as data. The reasons are in docs/data-model.md, section 4.

    Groups of columns shared by many tables:
    sync   who made the row and its number there: together they are its identity on every device
    known  from which place of which story the reader may see it. Never empty: this is what keeps
           spoilers away
    said   who claims it, what proves it, under which name the text says it
]]

local M = {}

M.VERSION = 2

local SYNC = {
    { "id", "TEXT PRIMARY KEY NOT NULL" },
    { "made_on", "TEXT NOT NULL" },
    { "number", "INTEGER NOT NULL" },
    { "made_at", "INTEGER NOT NULL" },
}
local KNOWN = {
    { "known_story", "TEXT NOT NULL" },
    { "known_chapter", "INTEGER NOT NULL" },
    { "known_at", "REAL NOT NULL CHECK (known_at BETWEEN 0 AND 1)" },
}
local SAID = {
    { "source", "TEXT NOT NULL CHECK (source IN ('reader', 'verified', 'import', 'ai'))" },
    { "passage", "TEXT" },
    { "named_as", "TEXT" },
    { "scan_id", "TEXT" },
}

-- rows = "added": only ever added, travels to other devices.
-- rows = "current": one row per key, written over.
M.tables = {
    { name = "device", rows = "current", key = { "id" }, columns = {
        { "id", "TEXT PRIMARY KEY NOT NULL" },
        { "received", "INTEGER NOT NULL DEFAULT 0" },
        { "version", "INTEGER" },
        { "mine", "INTEGER NOT NULL DEFAULT 0" },
    } },
    { name = "series", rows = "current", key = { "id" }, columns = {
        { "id", "TEXT PRIMARY KEY NOT NULL" },
        { "title", "TEXT NOT NULL" },
        { "language", "TEXT" },
    } },
    { name = "book", rows = "current", key = { "id" }, columns = {
        { "id", "TEXT PRIMARY KEY NOT NULL" },
        { "title", "TEXT NOT NULL" },
        { "author", "TEXT" },
        { "language", "TEXT" },
        { "series_id", "TEXT" },
        { "series_number", "REAL" },
    } },
    { name = "story", rows = "current", key = { "id" }, columns = {
        { "id", "TEXT PRIMARY KEY NOT NULL" },
        { "book_id", "TEXT NOT NULL" },
        { "number", "INTEGER NOT NULL" },
        { "title", "TEXT" },
    } },
    { name = "chapter", rows = "current", key = { "id" }, columns = {
        { "id", "TEXT PRIMARY KEY NOT NULL" },
        { "story_id", "TEXT NOT NULL" },
        { "number", "INTEGER NOT NULL" },
        { "title", "TEXT" },
    } },
    { name = "reading", rows = "current", key = { "story_id" }, columns = {
        { "story_id", "TEXT PRIMARY KEY NOT NULL" },
        { "chapter", "INTEGER NOT NULL" },
        { "at", "REAL NOT NULL" },
    } },
    -- Never shown, so it needs no position. owner: a book, an entity, or "" for the store itself
    { name = "housekeeping", rows = "current", key = { "owner", "key" }, columns = {
        { "owner", "TEXT NOT NULL" },
        { "key", "TEXT NOT NULL" },
        { "value", "TEXT" },
    } },
    { name = "kin_word", rows = "current", key = { "language", "degree", "form" }, columns = {
        { "language", "TEXT NOT NULL" },
        { "degree", "TEXT NOT NULL" },
        { "form", "TEXT NOT NULL" },
        { "word", "TEXT NOT NULL" },
        { "source", "TEXT NOT NULL" },
    } },
    { name = "entity", rows = "added", columns = {
        { "scope_kind", "TEXT NOT NULL CHECK (scope_kind IN ('story', 'book', 'series', 'library'))" },
        { "scope_id", "TEXT NOT NULL" },
    }, indexes = { { "scope_id" } } },
    { name = "name", rows = "added", known = true, said = true, columns = {
        { "entity_id", "TEXT NOT NULL" },
        { "text", "TEXT NOT NULL" },
        { "key", "TEXT NOT NULL" },
        { "kind", "TEXT NOT NULL CHECK (kind IN ('main', 'alias', 'refused'))" },
    }, indexes = { { "entity_id" }, { "key" }, { "known_story", "known_chapter" } } },
    { name = "fact", rows = "added", known = true, said = true, columns = {
        { "entity_id", "TEXT NOT NULL" },
        { "field", "TEXT NOT NULL" },
        { "value", "TEXT NOT NULL" },
    }, indexes = { { "entity_id", "field" }, { "known_story", "known_chapter" } } },
    { name = "link", rows = "added", known = true, said = true, columns = {
        { "kind", "TEXT NOT NULL" },
        { "from_id", "TEXT NOT NULL" },
        { "to_id", "TEXT NOT NULL" },
        { "nature", "TEXT" },
        { "degree", "TEXT" },
        { "word_from", "TEXT" },
        { "word_to", "TEXT" },
        { "word_both", "TEXT" },
        { "since", "TEXT" },
        { "until", "TEXT" },
        { "said", "TEXT" },    -- the words of the text for the first side, when word_from sums them up
        { "label", "TEXT" },
        { "note", "TEXT" },
        { "part_of", "TEXT" }, -- one of the words of a tie, with its own place
    }, indexes = { { "from_id" }, { "to_id" } } },
    { name = "event", rows = "added", known = true, said = true, columns = {
        { "part_of", "TEXT" },
        { "position", "INTEGER" }, -- order inside its event
        { "title", "TEXT" },
        { "summary", "TEXT" },
        { "date", "TEXT" },
        { "date_said", "TEXT" },
        { "start", "TEXT" },
        { "until", "TEXT" },
        { "span", "TEXT" },
        { "note", "TEXT" },
    }, indexes = { { "known_story", "known_chapter" }, { "part_of" } } },
    { name = "event_entity", rows = "added", known = true, columns = {
        { "event_id", "TEXT NOT NULL" },
        { "entity_id", "TEXT CHECK (entity_id IS NOT NULL OR named_as IS NOT NULL)" },
        { "named_as", "TEXT" }, -- the words of the text, all there is while nobody is recognised
        { "role", "TEXT NOT NULL CHECK (role IN ('where', 'who', 'from', 'to'))" },
    }, indexes = { { "event_id" }, { "entity_id" } } },
    { name = "scan", rows = "added", columns = {
        { "story_id", "TEXT NOT NULL" },
        { "chapter", "INTEGER NOT NULL" },
        { "model", "TEXT" },
        { "instructions", "TEXT" },
    }, indexes = { { "story_id", "chapter" } } },
    { name = "decision", rows = "added", known = true, columns = {
        { "kind", "TEXT NOT NULL" },
        { "subject", "TEXT NOT NULL" },
        { "other", "TEXT" },
    }, indexes = { { "subject" } } },
    { name = "replaces", rows = "added", columns = {
        { "new_id", "TEXT NOT NULL" },
        { "old_id", "TEXT NOT NULL" },
    }, indexes = { { "new_id" }, { "old_id" } } },
}

M.by_name = {}
for _, tbl in ipairs(M.tables) do
    local all = {}
    local function take(list) for _, column in ipairs(list) do all[#all + 1] = column end end
    if tbl.rows == "added" then take(SYNC) end
    take(tbl.columns)
    if tbl.known then take(KNOWN) end
    if tbl.said then take(SAID) end
    tbl.all = all
    tbl.names, tbl.has = {}, {}
    for i, column in ipairs(all) do
        tbl.names[i] = column[1]
        tbl.has[column[1]] = true
    end
    M.by_name[tbl.name] = tbl
end

local function quoted(name) return '"' .. name .. '"' end

-- The statements that make an empty store of the present version
function M.statements()
    local out = {}
    for _, tbl in ipairs(M.tables) do
        local parts = {}
        for i, column in ipairs(tbl.all) do parts[i] = quoted(column[1]) .. " " .. column[2] end
        if tbl.key and #tbl.key > 1 then
            local key = {}
            for i, name in ipairs(tbl.key) do key[i] = quoted(name) end
            parts[#parts + 1] = "PRIMARY KEY (" .. table.concat(key, ", ") .. ")"
        end
        out[#out + 1] = "CREATE TABLE " .. quoted(tbl.name) .. " (" .. table.concat(parts, ", ") .. ")"
        for _, index in ipairs(tbl.indexes or {}) do
            local cols = {}
            for i, name in ipairs(index) do cols[i] = quoted(name) end
            out[#out + 1] = "CREATE INDEX " .. quoted(tbl.name .. "_" .. table.concat(index, "_"))
                .. " ON " .. quoted(tbl.name) .. " (" .. table.concat(cols, ", ") .. ")"
        end
    end
    return out
end

-- From version n to n + 1: M.upgrades[n] = list of statements
M.upgrades = {
    [1] = {
        'ALTER TABLE "link" ADD COLUMN "said" TEXT',
        'ALTER TABLE "link" ADD COLUMN "label" TEXT',
        'ALTER TABLE "link" ADD COLUMN "note" TEXT',
        'ALTER TABLE "link" ADD COLUMN "part_of" TEXT',
    },
}

return M
