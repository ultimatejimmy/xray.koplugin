--[[
    xray_companion_edits.lua
    Changes of people and links that come as a list, in the form the website once used: today those the
    reader approves after an AI check (xray_fix_ai.lua). Edits made on the website come as rows of the library.
]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local logger = require("logger")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Pins = require(plugin_path .. "xray_person_pins")
local RelationLabels = require(plugin_path .. "xray_relation_labels")
local utils = require(plugin_path .. "xray_utils")

local M = {}

local function bare(id)
    return (tostring(id or ""):gsub("@", ""))
end

local function text(value)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    return value ~= "" and value or nil
end

local function text_list(value)
    local out = {}
    for _, item in ipairs(type(value) == "table" and value or {}) do
        if text(item) then table.insert(out, text(item)) end
    end
    return out
end

-- —— People ——————————————————————————————————————————————————

local GENDER = { fr = { M = "Masculin", F = "Féminin" }, en = { M = "male", F = "female" } }

-- The website's field names, as fields of a graph person. Only changed fields are sent.
local function person_fields(fields, lang)
    local out, order = {}, {}
    local function put(field, value)
        out[field] = value
        table.insert(order, field)
    end
    for _, field in ipairs({ "name", "occupation" }) do
        if fields[field] ~= nil then put(field, text(fields[field])) end
    end
    if fields.aliases ~= nil then put("aliases", text_list(fields.aliases)) end
    if fields.quotes ~= nil then put("quotes", text_list(fields.quotes)) end
    if fields.firstMentions ~= nil then put("first_mention", text_list(fields.firstMentions)[1]) end
    if fields.sex ~= nil then
        local sex = (fields.sex == "M" or fields.sex == "F") and fields.sex or nil
        put("sex", sex)
        put("gender", sex and (GENDER[lang] or GENDER.en)[sex] or nil)
    end
    if fields.birth ~= nil then
        local birth = type(fields.birth) == "table" and fields.birth or {}
        put("birth_date", text(birth.date))
        put("birth_place", text(birth.place))
        put("birth_estimated", nil)
    end
    if fields.death ~= nil then
        -- An empty table means dead with nothing known about it; false means alive.
        local dead = type(fields.death) == "table"
        put("death_date", dead and text(fields.death.date) or nil)
        put("death_place", dead and text(fields.death.place) or nil)
        put("deceased", dead or nil)
        put("status", dead and "dead" or "alive")
    end
    for field, value in pairs(type(fields.traits) == "table" and fields.traits or {}) do
        put(field, text(value))
        if field == "opinions" then put("political_opinions", text(value)) end
    end
    if fields.events ~= nil then
        local events = {}
        for _, ev in ipairs(type(fields.events) == "table" and fields.events or {}) do
            table.insert(events, {
                type = text(ev.type) or text(ev.value), date = text(ev.date), place = text(ev.place),
                note = text(ev.note), quote = text(ev.quote),
            })
        end
        put("events", events)
    end
    if type(fields.visibleFrom) == "table" then
        put("visible_from", {
            book_index = tonumber(fields.visibleFrom.book_index),
            chapter_index = tonumber(fields.visibleFrom.chapter_index),
        })
    end
    return out, order
end

-- The book caches still use the old name: it must keep leading to this person.
-- It does not come back as an alias, unless it is in `aliases`.
local function remember_old_name(store, graph, person, old_name, aliases)
    graph.merged_names = graph.merged_names or {}
    graph.merged_names[store.nameKey(old_name)] = person.id
    for _, alias in ipairs(aliases or {}) do
        if utils.nameKey(alias) == utils.nameKey(old_name) then return end
    end
    Pins.setAliases(person, {}, { old_name })
end

local function apply_person(store, graph, edit, ctx)
    local id = bare(edit.person)
    local fields = type(edit.fields) == "table" and edit.fields or {}
    local person = graph.people[id]
    if not person then
        if edit.create ~= true or not text(fields.name) then return false end
        person = { id = id, name = text(fields.name), aliases = {}, books = { ctx.book_index } }
        graph.people[id] = person
    end
    local old_name = person.name
    local values, order = person_fields(fields, ctx.language)
    local view = store:resolvePersonAt(person, ctx)
    if values.name == nil then values.name = old_name end
    -- What the website showed when the reader changed it.
    local shown_aliases = view.aliases or {}
    for _, field in ipairs(order) do
        if field == "aliases" then
            Pins.setAliases(person, values.aliases, shown_aliases)
        else
            Pins.set(person, field, values[field], ctx)
        end
    end
    values.shown_aliases = shown_aliases
    if person.name ~= old_name then
        remember_old_name(store, graph, person, old_name, person.aliases)
    end
    return true, person, old_name, values, order
end

-- —— Relations ————————————————————————————————————————————————

local function add_relation(store, graph, edit, me, other)
    -- No gate: the link shows as soon as both people do.
    local ctx = { note = text(edit.note), quote = text(edit.quote) }
    return store:stateRelation(graph, me, other, nil, function()
        if edit.role == "parent" then return store:addParentChild(graph, other, me, ctx) end
        if edit.role == "child" then return store:addParentChild(graph, me, other, ctx) end
        if edit.role == "spouse" then return store:addSpouse(graph, me, other, ctx) end
        if edit.role == "sibling" then return store:addSibling(graph, me, other, ctx) end
        local mine, theirs = text(edit.myRole), text(edit.theirRole)
        if not mine then return nil end
        local asso = store:addAssociation(graph, me, other, mine, ctx.note, ctx)
        if asso and theirs then
            asso.from_role, asso.to_role = mine, theirs
            local back = store:addAssociation(graph, other, me, theirs, ctx.note, ctx)
            if back then back.from_role, back.to_role = theirs, mine end
        end
        return asso
    end)
end

local function remove_relation(store, graph, edit, me, other)
    if edit.role ~= "other" then
        return (store:removeRelation(graph, me, { role = edit.role, other_id = other }))
    end
    local found = {}
    for _, asso in ipairs(graph.associations or {}) do
        if (asso.from == me and asso.to == other and text(edit.rela) and store:linkSays(asso, edit.rela))
            or (asso.from == other and asso.to == me and text(edit.otherRela) and store:linkSays(asso, edit.otherRela)) then
            table.insert(found, asso)
        end
    end
    for _, asso in ipairs(found) do store:removeRelation(graph, me, { asso = asso, other_id = other }) end
    return #found > 0
end

local function apply_relation(store, graph, edit)
    local me, other = bare(edit.me), bare(edit.other)
    if not graph.people[me] or not graph.people[other] then return false end
    local done
    if edit.action == "add" then
        done = add_relation(store, graph, edit, me, other)
    else
        done = remove_relation(store, graph, edit, me, other)
    end
    return done
end

-- —— Taking edits in ——————————————————————————————————————————————

-- Same text fields as the reader can edit on the device; the rest lives in the graph only.
local SHEET_FIELDS = {
    "description", "role", "status", "occupation", "gender", "first_mention",
    "birth_date", "birth_place", "death_date", "death_place",
}

-- The naming functions save, refresh and copy to the graph after each change. Here that
-- is done once, by the caller, for the whole edit.
local function quietly(self, fn)
    local names = { "afterEntriesChanged", "onEntryContentEdited", "pinReaderEdit" }
    local own = {}
    for _, name in ipairs(names) do own[name] = rawget(self, name) end
    self.afterEntriesChanged = function() end
    self.onEntryContentEdited, self.pinReaderEdit = false, false
    local ok, result = pcall(fn)
    for _, name in ipairs(names) do self[name] = own[name] end
    if not ok then error(result, 0) end
    return result
end

local function find_sheet(self, id, name)
    for _, item in ipairs(self.characters or {}) do
        if item.graph_id == id and utils.nameKey(item.name) == utils.nameKey(name) then return item end
    end
    local category, index = self:findEntityLocation({ name = name })
    return category == "characters" and self.characters[index] or nil
end

-- Show the change on this book's own character sheet too. Returns whether it changed, and
-- whether a name did.
function M:applyEditToSheet(id, old_name, values, order)
    if not self.FIELD_EDIT_BATCH or not self.applyFieldEdit or not self.findEntityLocation then return false end
    local sheet = find_sheet(self, id, old_name)
    if not sheet then return false end
    local changed, renamed = false, false
    local sent = {}
    for _, field in ipairs(order) do sent[field] = true end
    for _, field in ipairs(SHEET_FIELDS) do
        if sent[field] then
            changed = self:applyFieldEdit(sheet, field, values[field] or "", { batch = true }) or changed
        end
    end
    if self.renameEntity and (sent.name or sent.aliases) then
        renamed = quietly(self, function()
            local any = false
            -- "book": the website corrects a name, it does not reveal a new one here.
            if sent.name and values.name then any = self:renameEntity(sheet, values.name, "book") or any end
            if sent.aliases then
                local wanted, shown = {}, {}
                for _, alias in ipairs(values.aliases) do wanted[utils.nameKey(alias)] = true end
                for _, alias in ipairs(values.shown_aliases or {}) do
                    shown[utils.nameKey(alias)] = true
                    -- Only what the website showed can have been removed there. An alias it
                    -- did not show belongs to a later chapter and stays.
                    if not wanted[utils.nameKey(alias)] then
                        any = self:removeEntityAlias(sheet, alias, "book") or any
                    end
                end
                for _, alias in ipairs(values.aliases) do
                    if not shown[utils.nameKey(alias)] then any = self:addEntityAlias(sheet, alias, "book") or any end
                end
            end
            return any
        end)
    end
    return changed or renamed, renamed
end

local function delete_person(self, store, graph, id)
    local person = graph.people[id]
    if not person then return false end
    local name, namesakes = store.nameKey(person.name), 0
    for _, other in pairs(graph.people) do
        if store.nameKey(other.name) == name then namesakes = namesakes + 1 end
    end
    -- Deleting on the device goes by name and also keeps the AI from adding the person
    -- back. With a namesake it would take both out, so only the graph entry goes.
    if namesakes == 1 and self.deleteEntity then
        local category, index
        if self.findEntityLocation then category, index = self:findEntityLocation({ name = person.name }) end
        local entity = category == "characters" and self.characters[index]
            or { source = "series_graph", name = person.name, aliases = person.aliases }
        pcall(function() self:deleteEntity(entity) end)
    end
    if graph.people[id] then store:removePerson(graph, id) end
    return true
end

local function failure_reason(graph, edit)
    local ids = edit.kind == "relation" and { edit.me, edit.other } or { edit.person }
    for _, id in ipairs(ids) do
        if not graph.people[bare(id)] then return "missing_person" end
    end
    return "refused"
end

-- Make each change in the graph and on the sheet. The caller saves the graph.
local function run_edits(self, edits, store, graph, ctx)
    local lang = self.loc and self.loc.getLanguage and self.loc:getLanguage() or "en"
    local at = { book_index = ctx.book_index, chapter_index = ctx.chapter_index, language = lang, here = true }
    for _, key in ipairs({ "page", "is_gate_unlocked", "full_book" }) do at[key] = ctx[key] end
    local sheet_changed, names_changed = false, false
    local failed = {}
    for _, edit in ipairs(edits) do
        local ok, done, person, old_name, values, order = pcall(function()
            if edit.kind == "person" then return apply_person(store, graph, edit, at) end
            if edit.kind == "relation" then return apply_relation(store, graph, edit) end
            if edit.kind == "delete" then return delete_person(self, store, graph, bare(edit.person)) end
        end)
        -- Removing what is already gone is no failure
        local gone = edit.kind == "delete" or (edit.kind == "relation" and edit.action ~= "add")
        if not ok then
            logger.warn("XRay companion edit failed:", tostring(edit.id), tostring(done))
        end
        if not ok or (not done and not gone) then
            table.insert(failed, { id = tonumber(edit.id), reason = not ok and "error" or failure_reason(graph, edit) })
        elseif edit.kind == "person" and done and person then
            local shown, changed, renamed = pcall(function()
                return self:applyEditToSheet(person.id, old_name, values, order)
            end)
            if not shown then logger.warn("XRay companion edit not shown on the sheet:", tostring(changed)) end
            sheet_changed = (shown and changed) or sheet_changed
            names_changed = (shown and renamed) or names_changed
        end
    end
    return failed, sheet_changed, names_changed
end

local function show_changes(self, sheet_changed, names_changed)
    if sheet_changed and self.afterEntriesChanged then
        pcall(function() self:afterEntriesChanged("characters", not names_changed) end)
    end
    if self.onSeriesGraphRefreshed then pcall(self.onSeriesGraphRefreshed, self, "companion") end
    if self.refreshSeriesGraphUI then pcall(self.refreshSeriesGraphUI, self) end
end

-- Changes the reader approved on this device, in the website's format. They count as the
-- reader's own: no later scan replaces them. Returns how many worked, or nil.
function M:applyApprovedEdits(edits)
    local graph, ctx, store = self:ensureCompanionGraph()
    if not graph or not graph.people then return nil end
    local failed, sheet_changed, names_changed = run_edits(self, edits, store, graph, ctx)
    if not store:save(ctx.slug, graph) then return nil end
    self._series_graph = graph
    show_changes(self, sheet_changed, names_changed)
    if self.scheduleCompanionSnapshot and self.companionConfigured and self:companionConfigured() then
        self:scheduleCompanionSnapshot(nil, { force = true })
    end
    return #edits - #failed
end

-- The graph person of a sheet, also right after the sheet was renamed.
local function find_person(store, graph, item)
    if not graph or not next(graph.people or {}) then return nil end
    local person = store:findPersonForCharacter(graph, item)
    if person then return person end
    for _, names in ipairs({ item.match_names or {}, item.aliases or {} }) do
        for _, name in ipairs(names) do
            local known = store:findPeopleByPrimaryName(graph, name)
            if #known == 1 then return known[1] end
        end
    end
    return nil
end

-- An edit made on the device reaches the graph, and through it the website. The field
-- editor calls this after a change; `value` is text, or a list for aliases and quotes.
function M:pinReaderEdit(item, field, value)
    local graph, ctx, store = self:ensureCompanionGraph()
    local person = find_person(store, graph, item)
    if not person then return false end
    ctx = setmetatable({ here = true }, { __index = ctx })
    if field == "aliases" then
        -- A name from a page not reached yet must not show on the website.
        local shown = store:resolvePersonAt(person, ctx).aliases or {}
        Pins.setAliases(person, text_list(self.getUnlockedAliases and self:getUnlockedAliases(item) or value), shown)
    elseif type(value) == "table" then
        Pins.set(person, field, text_list(value), ctx)
    else
        if field == "name" then
            if not text(value) or text(value) == person.name then return false end
            local old_name = person.name
            Pins.set(person, field, text(value), ctx)
            remember_old_name(store, graph, person, old_name,
                self.getUnlockedAliases and self:getUnlockedAliases(item) or item.aliases)
            return store:save(ctx.slug, graph)
        end
        Pins.set(person, field, text(value), ctx)
        if field == "gender" then Pins.set(person, "sex", store.mapSex(value), ctx) end
        if field == "status" then Pins.set(person, "deceased", text(value) == "dead" or nil, ctx) end
    end
    return store:save(ctx.slug, graph)
end

function M:unpinReaderEdits(item)
    local graph, ctx, store = self:ensureCompanionGraph()
    local person = find_person(store, graph, item)
    if not Pins.clear(person) then return false end
    -- The old name is the person's own again.
    if graph.merged_names and graph.merged_names[store.nameKey(person.name)] == person.id then
        graph.merged_names[store.nameKey(person.name)] = nil
    end
    return store:save(ctx.slug, graph)
end

return M
