-- When each person of the series graph is first known, taken from the volumes themselves.
--
-- Feeding a volume can only move a person's first appearance earlier. One wrong date (a volume
-- whose number was unknown counts as the first) was therefore kept for ever, and showed people
-- of later volumes to somebody reading an earlier one. A rebuild notes what each volume says
-- while it is fed, then replaces the dates that no volume supports.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

-- graph -> { [volume] = { entries = { { id, name, gate } }, names = { [key] = gate } } }
-- Weak, and never written to the graph file.
local noted = setmetatable({}, { __mode = "k" })

local function is_own(character)
    return type(character) == "table" and type(character.name) == "string" and character.source ~= "series_prior"
end

local function order(gate)
    return (tonumber(gate.book_index) or 0) * 100000 + (tonumber(gate.chapter_index) or 0)
end

local function gate_of(character, volume)
    local gate = {}
    for key, value in pairs(type(character.visible_from) == "table" and character.visible_from or {}) do gate[key] = value end
    gate.book_index = volume
    return gate
end

-- `characters`: those just fed, each with the graph_id it received. `all`: the volume's whole
-- list, including people the reader has not met yet.
function M.note(graph, volume, characters, all)
    volume = tonumber(volume)
    if type(graph) ~= "table" or not volume then return end
    local record = { entries = {}, names = {} }
    for _, character in ipairs(characters or {}) do
        if is_own(character) then
            table.insert(record.entries, { id = character.graph_id, name = character.name, gate = gate_of(character, volume) })
        end
    end
    for _, character in ipairs(all or characters or {}) do
        if is_own(character) then
            local gate = gate_of(character, volume)
            record.names[utils.nameKey(character.name)] = gate
            for _, alias in ipairs(type(character.aliases) == "table" and character.aliases or {}) do
                local key = type(alias) == "string" and utils.nameKey(alias)
                if key and not record.names[key] then record.names[key] = gate end
            end
        end
    end
    noted[graph] = noted[graph] or {}
    noted[graph][volume] = record
end

local function named_in(record, person)
    local gate = record.names[utils.nameKey(person.name)]
    if gate then return gate end
    for _, alias in ipairs(person.aliases or {}) do
        gate = type(alias) == "string" and record.names[utils.nameKey(alias)]
        if gate then return gate end
    end
    return nil
end

-- Returns how many people moved to another volume.
function M.apply(graph, store)
    local volumes = type(graph) == "table" and noted[graph]
    if not volumes then return 0 end
    noted[graph] = nil

    local found = {}
    for volume, record in utils.sortedPairs(volumes) do
        for _, entry in ipairs(record.entries) do
            local person = entry.id and graph.people[entry.id]
                or (store and store.findPersonByName and store:findPersonByName(graph, entry.name))
            if person then
                local known = found[person.id] or { books = {} }
                found[person.id] = known
                known.books[volume] = true
                if not known.gate or order(entry.gate) < order(known.gate) then known.gate = entry.gate end
            end
        end
    end

    local moved = 0
    for id, person in pairs(graph.people or {}) do
        local old = type(person.visible_from) == "table" and person.visible_from or {}
        local old_book = tonumber(old.book_index)
        local known = found[id]
        -- Volumes that were not fed this time (later ones) keep what was known about them
        local books, first_other = {}, nil
        for _, book in ipairs(person.books or {}) do
            book = tonumber(book)
            if book and not volumes[book] then
                books[book] = true
                if not first_other or book < first_other then first_other = book end
            end
        end

        local gate
        if known then
            for book in pairs(known.books) do books[book] = true end
            gate = known.gate
            if old_book and not volumes[old_book] and old_book < gate.book_index then
                gate = old
            elseif old_book == gate.book_index and not gate.chapter_index and old.chapter_index then
                gate = old
            end
        elseif old_book and volumes[old_book] and not named_in(volumes[old_book], person) then
            -- Said to come from a volume that does not know this person
            for volume, record in utils.sortedPairs(volumes) do
                gate = named_in(record, person)
                if gate then books[volume] = true; break end
            end
            if first_other and (not gate or first_other < gate.book_index) then gate = { book_index = first_other } end
        end

        if gate then
            if tonumber(gate.book_index) ~= old_book then moved = moved + 1 end
            person.visible_from = gate
            person.books = {}
            for book in pairs(books) do table.insert(person.books, book) end
            table.sort(person.books)
        end
    end
    return moved
end

return M
