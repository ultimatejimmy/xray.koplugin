--[[
    xray_store_draft.lua
    Takes what an import would write, without a file, then writes in the real store only what differs
    from what it holds. Rows are never changed: what is new is added, naming the row whose place it
    takes; what is gone is withdrawn.

    pause: called often, so that long work can let the reader turn a page (see xray_shadow.lua).
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Schema = require(plugin_path .. "xray_store_schema")

local Draft = {}
Draft.__index = Draft

function Draft.new(pause)
    return setmetatable({ rows = {}, puts = {}, keys = {}, empty = {}, count = 0, pause = pause or function() end }, Draft)
end

-- What the import asks of a store
function Draft:write(work) return work() end
function Draft:find() return {} end
function Draft:entityKey(id, key) self.keys[id] = key end
-- The reader emptied this field: what is withdrawn of it says so
function Draft:emptied(entity, field) self.empty[#self.empty + 1] = { entity, field } end
function Draft:put(name, row) self.puts[#self.puts + 1] = { name, row } end
function Draft:add(name, row, replaced)
    self.count = self.count + 1
    local id = "@" .. self.count
    self.rows[name] = self.rows[name] or {}
    table.insert(self.rows[name], { id = id, row = row, replaced = replaced })
    self.pause()
    return id
end

-- Tables in an order where what a row points to comes first; the columns that point to other rows;
-- the columns that say "the same thing, perhaps told otherwise".
local ORDER = {
    { "name", refs = { "entity_id" }, about = { "entity_id", "known_story", "kind", "key" } },
    { "fact", refs = { "entity_id" }, about = { "entity_id", "known_story", "field", "known_chapter" } },
    { "link", refs = { "from_id", "to_id" }, about = { "kind", "from_id", "to_id", "known_story" } },
    { "event", refs = { "part_of" }, about = { "known_story", "known_chapter", "part_of", "title", "position" } },
    { "event_entity", refs = { "event_id", "entity_id" }, about = { "event_id", "role" } },
    { "decision", refs = { "subject", "other" }, about = { "kind", "subject" } },
}
local BOOKKEEPING = { id = true, made_on = true, number = true, made_at = true }
-- Several of these stand side by side at one place: none takes the place of another
local MANY = { quote = true, old_description = true, change = true }

-- Texts that follow the story: each holds until the next one
local CHANGES = { role = true, status = true, description = true, biography = true }

local function subject_of(row, columns)
    local parts = {}
    for i, column in ipairs(columns) do parts[i] = tostring(row[column]) end
    return table.concat(parts, "\0")
end

--[[
    store: the real one. stories: ids of the stories this draft tells whole.
    part: for a draft that tells a few entries only: { entities = set of ids, mine = set of the ids of the
          rows it answers for }. Rows outside of it are left alone.
    find_only: writes nothing, and returns the set of the rows this draft finds in the store.
    All or nothing. Returns { added, replaced, withdrawn, same }, the ids of the entities (draft id -> real id).
]]
function Draft:apply(store, stories, part, find_only)
    local report, ids = { added = 0, replaced = 0, withdrawn = 0, same = 0 }, {}
    local told = {}
    for _, story in ipairs(stories) do told[story] = true end
    local mine, found = part and part.mine, {}
    store:write(function()
        if not find_only then for _, put in ipairs(self.puts) do
            local name, row = put[1], put[2]
            local where = {}
            for _, column in ipairs(Schema.by_name[name].key) do where[column] = row[column] end
            local old, differs = store:find(name, where)[1], false
            for _, column in ipairs(Schema.by_name[name].names) do
                if row[column] ~= nil and (not old or old[column] ~= row[column]) then differs = true end
            end
            -- The key may hold the draft id of an entity: written below, once the real one is known
            if name == "housekeeping" and (row.owner:sub(1, 1) == "@" or row.key == "order") then differs = false end
            if differs then store:put(name, row) end
            self.pause()
        end end

        local by_key = {}
        for _, row in ipairs(store:find("housekeeping", { key = "import_key" })) do by_key[row.value] = row.owner end
        for _, item in ipairs(self.rows.entity or {}) do
            local key = self.keys[item.id]
            local id = key and by_key[key]
            if not id and not find_only then
                id = store:add("entity", item.row)
                if key then store:put("housekeeping", { owner = id, key = "import_key", value = key }) end
                report.added = report.added + 1
            end
            ids[item.id] = id
            self.pause()
        end
        for _, put in ipairs(self.puts) do
            local name, row = put[1], put[2]
            if name == "housekeeping" and not find_only then
                local owner = ids[row.owner]
                local value = row.value
                if row.key == "order" then value = value:gsub("@%d+", ids) end
                if owner or value ~= row.value then
                    local new = { owner = owner or row.owner, key = row.key, value = value }
                    local old = store:find("housekeeping", { owner = new.owner, key = new.key })[1]
                    -- "{}": nothing is put aside any more. Said only where something was
                    if (old or value ~= "{}") and (not old or old.value ~= value) then store:put("housekeeping", new) end
                end
            end
        end

        local taken, withdrawn = {}, {}
        for _, row in ipairs(store:find("replaces")) do
            taken[row.old_id] = taken[row.old_id] or {}
            taken[row.old_id][row.new_id] = true
        end
        for _, row in ipairs(store:find("decision", { kind = "withdrawn" })) do withdrawn[row.subject] = true end

        for _, spec in ipairs(ORDER) do
            local name = spec[1]
            local columns = {}
            for _, column in ipairs(Schema.by_name[name].names) do
                -- Whose name it was before a merge is a remark, not another name
                if not BOOKKEEPING[column] and not (name == "name" and column == "named_as") then columns[#columns + 1] = column end
            end
            -- What the store holds of these stories, by subject
            local held = {}
            local function hold(rows)
                for _, row in ipairs(rows) do
                    if not withdrawn[row.id] and not (name == "decision" and row.kind == "withdrawn") then
                        local subject = subject_of(row, spec.about)
                        held[subject] = held[subject] or {}
                        table.insert(held[subject], row)
                    end
                    self.pause()
                end
            end
            local list = self.rows[name]
            if part and spec.refs[1] == "entity_id" then
                for id in pairs(part.entities) do
                    for _, story in ipairs(stories) do hold(store:find(name, { entity_id = id, known_story = story })) end
                end
            elseif not part or list or next(part.others or {}) then
                for _, story in ipairs(stories) do hold(store:find(name, { known_story = story })) end
            end
            local waiting = {}
            for _, item in ipairs(list or {}) do
                local row = item.row
                for _, column in ipairs(spec.refs) do row[column] = row[column] and (ids[row[column]] or row[column]) end
                if row.kind == "refused" and name == "name" then row.source = row.source or "reader" end
                local replaced = {}
                for i, old in ipairs(item.replaced or {}) do replaced[i] = ids[old] or old end
                local subject = subject_of(row, spec.about)
                local match
                for _, old in ipairs(held[subject] or {}) do
                    if not old.found then
                        local same = true
                        for _, column in ipairs(columns) do
                            local a, b = row[column], old[column]
                            if type(a) == "boolean" then a = a and 1 or 0 end
                            -- Somebody named in an event: the words count, whoever they were taken for that day
                            local guess = name == "event_entity" and column == "entity_id" and row.named_as ~= nil
                            -- A name taken out is out of the whole story, wherever the reader was that day
                            local anywhere = name == "name" and row.kind == "refused" and (column == "known_chapter" or column == "known_at")
                            if a ~= b and not guess and not anywhere then same = false break end
                        end
                        -- A row whose place was taken cannot come back: the same words are then a new row.
                        -- Unless this very draft says that its place is taken.
                        if same and taken[old.id] and not self.hidden[item.id] then same = false end
                        if same then match = old break end
                    end
                end
                if match then
                    match.found = true
                    found[match.id] = true
                    ids[item.id] = match.id
                    report.same = report.same + 1
                    for _, old in ipairs(replaced) do
                        if not find_only and not (taken[old] and taken[old][match.id]) then store:add("replaces", { new_id = match.id, old_id = old }) end
                    end
                    self.pause()
                elseif find_only then -- not there
                elseif name == "event" then
                    -- Its moments point to it: it needs its id at once
                    waiting[#waiting + 1] = { item, row, replaced, subject }
                    self:_place(store, name, waiting[#waiting], held, taken, ids, report, mine)
                    waiting[#waiting] = nil
                else
                    waiting[#waiting + 1] = { item, row, replaced, subject }
                end
            end
            -- A value said again further on shows as one: whoever changes it changes both. Left alone, the
            -- second would bring the old value back.
            if find_only and name == "fact" then
                local runs = {}
                for _, rows in pairs(held) do
                    for _, row in ipairs(rows) do
                        if CHANGES[row.field] and not taken[row.id] then
                            local key = row.entity_id .. "\0" .. row.known_story .. "\0" .. row.field
                            runs[key] = runs[key] or {}
                            table.insert(runs[key], row)
                        end
                    end
                end
                for _, run in pairs(runs) do
                    table.sort(run, function(a, b)
                        if a.known_chapter ~= b.known_chapter then return a.known_chapter < b.known_chapter end
                        if a.known_at ~= b.known_at then return a.known_at < b.known_at end
                        return a.number < b.number
                    end)
                    for i = 2, #run do
                        if found[run[i - 1].id] and run[i].value == run[i - 1].value and run[i].source == run[i - 1].source then found[run[i].id] = true end
                    end
                end
            end
            -- After every match is known, a new row may take the place of one that is gone
            for _, one in ipairs(waiting) do self:_place(store, name, one, held, taken, ids, report, mine) end
            local by_reader = {}
            for _, one in ipairs(name == "fact" and self.empty or {}) do by_reader[(ids[one[1]] or one[1]) .. "\0" .. one[2]] = "reader" end
            for _, rows in pairs(held) do
                for _, old in ipairs(rows) do
                    if not find_only and not old.found and not taken[old.id] and (not mine or mine[old.id]) then
                        store:add("decision", { kind = "withdrawn", subject = old.id, other = old.field and by_reader[old.entity_id .. "\0" .. old.field], known_story = old.known_story,
                            known_chapter = old.known_chapter, known_at = old.known_at })
                        report.withdrawn = report.withdrawn + 1
                    end
                end
            end
        end
    end)
    if find_only then return found end
    return report, ids
end

function Draft:_place(store, name, one, held, taken, ids, report, mine)
    local item, row, replaced, subject = one[1], one[2], one[3], one[4]
    if not MANY[row.field] and name ~= "event" then
        for _, old in ipairs(held[subject] or {}) do
            -- Only at the very same place: a row taken by one of a later place would still hold before it
            if not old.found and not taken[old.id] and (not mine or mine[old.id])
                and old.known_chapter == row.known_chapter and old.known_at == row.known_at then
                old.found = true
                taken[old.id] = {}
                replaced[#replaced + 1] = old.id
                report.replaced = report.replaced + 1
                break
            end
        end
    end
    ids[item.id] = store:add(name, row, replaced)
    report.added = report.added + 1
    self.pause()
end

-- Rows of the draft whose place another row of the draft takes
function Draft:finish()
    self.hidden = {}
    for _, list in pairs(self.rows) do
        for _, item in ipairs(list) do for _, old in ipairs(item.replaced or {}) do self.hidden[old] = true end end
    end
    return self
end

return Draft
