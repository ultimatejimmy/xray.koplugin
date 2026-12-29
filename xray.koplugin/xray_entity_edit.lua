-- Manual editing, deletion and restoring of X-Ray entries

local UIManager = require("ui/uimanager")
local logger = require("logger")

local M = {}

local CATEGORIES = { "characters", "historical_figures", "locations", "terms" }

-- The fields each type lets the reader edit
local FIELDS = {
    characters = { "description", "role", "status", "occupation", "gender", "aliases", "first_mention", "birth_date", "birth_place", "death_date", "death_place", "quotes" },
    historical_figures = { "description", "role" },
    locations = { "description" },
    terms = { "description" },
}

local LIST_MENUS = {
    characters = "char_menu",
    historical_figures = "hf_menu",
    locations = "loc_menu",
    terms = "terms_menu",
}

local function categoryLabel(loc, category)
    if category == "characters" then return loc:t("entity_type_character") or "Character" end
    if category == "historical_figures" then return loc:t("entity_type_historical") or "Historical Figure" end
    if category == "locations" then return loc:t("entity_type_location") or "Location" end
    return loc:t("entity_type_term") or "Term"
end

local function norm(s)
    if type(s) ~= "string" then return "" end
    return (s:lower():gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

local function hasName(names, target)
    for _, n in ipairs(names or {}) do
        if norm(n) == target then return true end
    end
    return false
end

-- Entries without a story belong to the whole book
local function sameStory(a, b)
    return not a or not b or a == b
end

local function storyOf(self, entity)
    if entity.story_id then return entity.story_id end
    if self.isAnthologyMode and self:isAnthologyMode() and self.resolveEntityStory then
        return (self:resolveEntityStory(entity))
    end
    return nil
end

local function namesMatch(self, a, b)
    if norm(a) == norm(b) then return true end
    return self.namesMatchCanonical ~= nil and self:namesMatchCanonical(a, b) == true
end

-- A deleted entry returning under one of its aliases only counts if it still carries the old name,
-- so a different entry that happens to share a common alias is not blocked
local function matchesDeletion(self, tomb, item, story_id)
    if type(item.name) ~= "string" or item.name == "" then return false end
    if not sameStory(tomb.story_id, item.story_id or story_id) then return false end
    if namesMatch(self, item.name, tomb.name) then return true end
    return hasName(tomb.aliases, norm(item.name)) and hasName(item.aliases, norm(tomb.name))
end

local function ensureBookData(self)
    if not self.book_data then
        local doc_file = self.ui and self.ui.document and self.ui.document.file
        self.book_data = (doc_file and self.cache_manager and self.cache_manager:loadCache(doc_file)) or {}
    end
    return self.book_data
end

function M:getDeletedEntries()
    return ensureBookData(self).deleted_entities or {}
end

function M:canDeleteEntries()
    local cm = self.cache_manager
    return not (cm and cm.isReadOnly and cm:isReadOnly(self.book_data))
end

-- Category and index of an entry; falls back to name and story when given a copy
function M:findEntityLocation(entity)
    if type(entity) ~= "table" then return nil end
    for _, category in ipairs(CATEGORIES) do
        for i, item in ipairs(self[category] or {}) do
            if item == entity then return category, i end
        end
    end
    local target = norm(entity.name)
    if target == "" then return nil end
    for _, category in ipairs(CATEGORIES) do
        for i, item in ipairs(self[category] or {}) do
            if norm(item.name) == target and sameStory(item.story_id, entity.story_id) then
                return category, i
            end
        end
    end
    return nil
end

-- True when an incoming entry was deleted by the user. An entry that is still listed takes
-- priority, so updates keep reaching it; names_only ignores the aliases of listed entries.
function M:isBlockedByDeletion(category, item, story_id, names_only)
    if type(item) ~= "table" then return false end
    local blocked = false
    for _, tomb in ipairs(self:getDeletedEntries()) do
        if tomb.category == category and matchesDeletion(self, tomb, item, story_id) then
            blocked = true
            break
        end
    end
    if not blocked then return false end

    local target = norm(item.name)
    for _, living in ipairs(self[category] or {}) do
        if sameStory(living.story_id, item.story_id or story_id)
           and (norm(living.name) == target or (not names_only and hasName(living.aliases, target))) then
            return false
        end
    end
    return true
end

function M:filterDeletedItems(list, category, story_id, names_only)
    if type(list) ~= "table" then return list end
    -- Every incoming path comes through here, so the user's name choices are applied here too
    if self.applyNameChoices then list = self:applyNameChoices(list, category, story_id) end
    if #self:getDeletedEntries() == 0 then return list end
    local kept = {}
    for _, item in ipairs(list) do
        if not self:isBlockedByDeletion(category, item, story_id, names_only) then
            table.insert(kept, item)
        end
    end
    return kept
end

function M:getDeletedNames(category, story_id)
    local names = {}
    for _, tomb in ipairs(self:getDeletedEntries()) do
        if tomb.category == category and sameStory(tomb.story_id, story_id) then
            table.insert(names, tomb.name)
        end
    end
    return names
end

-- A copy for later books in a series: edits are written into the text, without their positions
function M:getSeriesReadyEntry(item)
    if not (item.user_edits or item.name_backup) then return item end
    local copy = {}
    for k, v in pairs(item) do copy[k] = v end
    copy.user_edits, copy.ai_hidden, copy.pending_rebuild = nil, nil, nil
    if self.stripNameChoices then self:stripNameChoices(copy) end

    local desc_key = (item.biography and "biography") or (item.definition and "definition") or "description"
    local states = {}
    for i, s in ipairs(item.states or {}) do states[i] = s end
    local final = {}
    for _, field in ipairs({ "description", "role", "status", "gender", "occupation" }) do
        local value = self:applyUserEdit(item, field, nil, nil, nil, true)
        if value ~= nil then
            final[field] = value
            copy[field == "description" and desc_key or field] = value
        end
    end
    -- Later books read the final state to fill gaps, so it must agree with the edit
    if #states > 0 then
        local last = {}
        for k, v in pairs(states[#states]) do last[k] = v end
        for _, field in ipairs({ "description", "role", "status" }) do
            if final[field] ~= nil then last[field] = final[field] end
        end
        states[#states] = last
        copy.states = states
    end
    return copy
end

-- Series imports: drop entries deleted in this book, or in that prior book or a later one
function M:filterSeriesItems(list, category, cache_data, indices, source_idx)
    local result = self:filterDeletedItems(list or {}, category, nil, true)
    local tombs = {}
    for _, idx in ipairs(indices or {}) do
        local book = idx >= source_idx and cache_data.books[idx]
        for _, tomb in ipairs(book and book.deleted_entities or {}) do
            if tomb.category == category then table.insert(tombs, tomb) end
        end
    end
    local ready = {}
    for i, item in ipairs(result) do ready[i] = self:getSeriesReadyEntry(item) end
    result = ready
    if #tombs == 0 then return result end

    local kept = {}
    for _, item in ipairs(result) do
        local deleted = false
        for _, tomb in ipairs(tombs) do
            -- Story ids are specific to each book, so they are not compared here
            if matchesDeletion(self, { name = tomb.name, aliases = tomb.aliases }, item) then
                deleted = true
                break
            end
        end
        if not deleted then table.insert(kept, item) end
    end
    return kept
end

-- Update the screen, underlines, saved cache and series record after entries change.
-- keep_underlines is set when no name changed.
function M:afterEntriesChanged(category, keep_underlines)
    local book_data = ensureBookData(self)
    book_data[category] = self[category]
    if self.saveCurrentBookCache then self:saveCurrentBookCache(book_data) end

    local doc = self.ui and self.ui.document
    if self.series_manager and self.markSeriesSyncDirty and doc then
        local ok, err = pcall(function()
            local props = doc:getProps() or {}
            local title = book_data.book_title or props.title
            local author = book_data.author or props.authors
            local info = self.series_manager:getSeriesInfo(book_data, props, title, author)
            local slug = (info and info.slug) or book_data.series_slug
            if slug and info and info.index then
                self:markSeriesSyncDirty(slug, info.index, title, author, doc.file, info.has_explicit_index)
            end
        end)
        if not ok then logger.warn("XRayPlugin: series update after edit failed: " .. tostring(err)) end
    end

    if not keep_underlines and self.clearEntityUnderlines then
        self:clearEntityUnderlines()
        local settings = self.ai_helper and self.ai_helper.settings or {}
        if settings.entity_footnotes_enabled == true and self.scanBookForEntities then
            UIManager:nextTick(function()
                if not self.destroyed then self:scanBookForEntities() end
            end)
        end
    end

    -- Push updated graph to companion website after entity edits (not deletes;
    -- deleteEntity handles that separately to avoid a double push).
    if not self._entity_was_deleted and self.syncCompanionNow then
        self._entity_was_deleted = nil
        if self._companion_push_cb and UIManager.unschedule then
            UIManager:unschedule(self._companion_push_cb)
        end
        local cb
        cb = function()
            if self._companion_push_cb ~= cb then return end
            self._companion_push_cb = nil
            if not self.destroyed then
                pcall(function() self:syncCompanionNow() end)
            end
        end
        self._companion_push_cb = cb
        UIManager:scheduleIn(2, cb)
    end

    local menu = self[LIST_MENUS[category]]
    if menu and menu.prepareItems then
        menu.raw_items = self[category] -- a fetch may have replaced the table since it opened
        menu:prepareItems()
        menu:buildUI()
        UIManager:setDirty(menu, "ui")
    end
end

function M:deleteEntity(entity)
    ensureBookData(self)
    if not self:canDeleteEntries() then return false end
    local category, index = self:findEntityLocation(entity)
    if not category then return false end

    local item = self[category][index]
    local aliases = {}
    for _, a in ipairs(item.aliases or {}) do table.insert(aliases, a) end
    for _, a in ipairs(item.match_names or {}) do table.insert(aliases, a) end
    local story_id = storyOf(self, item)
    table.remove(self[category], index)

    self.book_data.deleted_entities = self.book_data.deleted_entities or {}
    table.insert(self.book_data.deleted_entities, {
        category = category,
        name = item.name,
        aliases = aliases, -- a copy: the cache writer cannot store one table twice
        story_id = story_id,
        story_title = item.story_title,
        entity = item,
    })
    self._entity_was_deleted = true
    self:afterEntriesChanged(category)
    -- Remove deleted character from the in-memory series graph without forcing a full rebuild
    if self._series_graph and self._series_graph.people then
        local target = (item.name or ""):lower():gsub("%s+", " ")
        for id, person in pairs(self._series_graph.people) do
            local pname = (person.name or ""):lower():gsub("%s+", " ")
            if pname == target then
                self._series_graph.people[id] = nil
            end
        end
        -- Remove associations referencing removed people
        local filtered = {}
        for _, a in ipairs(self._series_graph.associations or {}) do
            if self._series_graph.people[a.from] and self._series_graph.people[a.to] then
                table.insert(filtered, a)
            end
        end
        self._series_graph.associations = filtered
        -- Remove families referencing removed people
        local filtered_fams = {}
        for id, fam in pairs(self._series_graph.families or {}) do
            local ok = true
            if fam.husb and not self._series_graph.people[fam.husb] then ok = false end
            if fam.wife and not self._series_graph.people[fam.wife] then ok = false end
            for _, c in ipairs(fam.children or {}) do
                local cid = (type(c) == "table") and c.id or c
                if cid and not self._series_graph.people[cid] then ok = false end
            end
            if ok then filtered_fams[id] = fam end
        end
        self._series_graph.families = filtered_fams
        if self.getSeriesGraphStore and self.getSeriesGraphContext then
            local store = self:getSeriesGraphStore()
            local ctx = self:getSeriesGraphContext()
            if store and ctx then store:save(ctx.slug, self._series_graph) end
        end
    end

    -- Push updated graph to companion website after character deletion
    if self.syncCompanionNow then
        UIManager:scheduleIn(1, function()
            if not self.destroyed then
                pcall(function() self:syncCompanionNow({ force = true }) end)
            end
        end)
    end
    return true
end

function M:restoreDeletedEntry(index)
    local deleted = self:getDeletedEntries()
    local tomb = table.remove(deleted, index)
    if not tomb then return false end
    if #deleted == 0 then self.book_data.deleted_entities = nil end

    local category = tomb.category
    self[category] = self[category] or {}
    local existing
    for _, item in ipairs(self[category]) do
        if norm(item.name) == norm(tomb.name) and sameStory(item.story_id, tomb.story_id) then
            existing = item
            break
        end
    end
    if existing then
        if self.mergeEntityTemporalData then self:mergeEntityTemporalData(existing, tomb.entity) end
    elseif tomb.entity then
        table.insert(self[category], tomb.entity)
    end
    self:afterEntriesChanged(category)
    return true
end

-- The reader looked up a deleted entry on purpose, so bring it back before merging the result
function M:restoreDeletedByLookup(item, category, story_id)
    local restored = false
    local deleted = self:getDeletedEntries()
    for i = #deleted, 1, -1 do
        local tomb = deleted[i]
        if tomb.category == category and matchesDeletion(self, tomb, item, story_id) then
            restored = self:restoreDeletedEntry(i) or restored
        end
    end
    return restored
end

-- ── Field edits ─────────────────────────────────────────────────────────────

local function fieldLabel(loc, field, category)
    if field == "description" then
        if category == "terms" then return loc:t("edit_field_definition") or "Definition" end
        if category == "historical_figures" then return loc:t("edit_field_biography") or "Biography" end
        return loc:t("edit_field_description") or "Description"
    end
    if field == "role" then return loc:t("edit_field_role") or "Role" end
    if field == "status" then return loc:t("edit_field_status") or "Status" end
    if field == "occupation" then return loc:t("edit_field_occupation") or "Occupation" end
    if field == "first_mention" then return loc:t("edit_field_first_mention") or "First mention" end
    if field == "birth_date" then return loc:t("edit_field_birth_date") or "Birth date" end
    if field == "birth_place" then return loc:t("edit_field_birth_place") or "Birth place" end
    if field == "death_date" then return loc:t("edit_field_death_date") or "Death date" end
    if field == "death_place" then return loc:t("edit_field_death_place") or "Death place" end
    if field == "quotes" then return loc:t("edit_field_quotes") or "Quotes" end
    if field == "aliases" then return loc:t("edit_field_aliases") or "Aliases" end
    return loc:t("edit_field_gender") or "Gender"
end

function M:getEditableFields(category)
    return FIELDS[category] or {}
end

-- The text the reader currently sees for a field
function M:getFieldValue(entity, field)
    local value
    if field == "description" then
        value = self:resolveDescriptionForPage(entity)
    elseif field == "role" or field == "status" then
        local role, status = self:resolveEntityState(entity)
        if field == "role" then value = role or entity.role else value = status or entity.status end
    else
        value = self:resolveEntityDetail(entity, field)
    end
    if field == "aliases" then
        local v = entity.aliases
        if type(v) == "table" then return table.concat(v, ", ") end
        return v or ""
    end
    if type(value) == "table" then
        value = table.concat(value, ", ")
    end
    if field == "description" and (value == nil or value == "") then
        -- Nothing is unlocked at this page: the popup then shows the stored text, so edit that
        value = entity.description or entity.biography or entity.definition
    end
    return value or ""
end

local function currentPosition(self)
    local page = tonumber(self.getReadingProgressPage and self:getReadingProgressPage() or self:getCurrentDocPage()) or 1
    local chapter = tonumber(self:getCurrentChapterIndex(page)) or 1
    local first, last = self:getChapterPageBounds(chapter)
    local pct
    if first and last and last > first then
        pct = math.max(0, math.min(1, (page - first) / (last - first)))
    end
    return { chapter_index = chapter, page_hint = page, chapter_pct = pct, ch_start_page = first, ch_end_page = last }
end

-- AI data the reader has not reached was written without this edit, so set it aside.
-- The earliest record stays, marked stale, so earlier pages never fall back to later text.
local function hideAheadData(self, item, position)
    local full_book = self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book"
    for _, key in ipairs({ "states", "history" }) do
        local kept = {}
        for i, record in ipairs(item[key] or {}) do
            local ahead
            if full_book then
                ahead = self:isPositionAfter(record, position)
            else
                local gate = record
                if key == "history" then gate = { page = record.page } end
                ahead = not self:isPositionGateUnlocked(gate, position.chapter_index, position.page_hint,
                    { is_state_update = i > 1 })
            end
            if ahead and i > 1 then
                if not record.rebuilt then
                    item.ai_hidden = item.ai_hidden or {}
                    item.ai_hidden[key] = item.ai_hidden[key] or {}
                    table.insert(item.ai_hidden[key], record)
                end
            else
                if ahead then record.stale = true end
                table.insert(kept, record)
            end
        end
        if item[key] then item[key] = kept end
    end
end

function M:applyFieldEdit(entity, field, value)
    ensureBookData(self)
    if not self:canDeleteEntries() then return false end
    local category, index = self:findEntityLocation(entity)
    if not category then return false end
    local allowed = false
    for _, name in ipairs(self:getEditableFields(category)) do
        if name == field then allowed = true end
    end
    if not allowed or type(value) ~= "string" then return false end

    local item = self[category][index]
    value = value:match("^%s*(.-)%s*$")
    if value == self:getFieldValue(item, field) then return false end
    if value == "" and field == "description" then return false end

    local position = currentPosition(self)
    hideAheadData(self, item, position)

    item.user_edits = item.user_edits or {}
    local record
    for _, e in ipairs(item.user_edits) do
        if e.chapter_index == position.chapter_index and e.page_hint == position.page_hint then record = e end
    end
    if not record then
        record = position
        record.fields = {}
        table.insert(item.user_edits, record)
    end
    if field == "aliases" then
        local list = {}
        for part in (value or ""):gmatch("[^,]+") do
            local t = part:match("^%s*(.-)%s*$")
            if t and t ~= "" then table.insert(list, t) end
        end
        item.aliases = list
        self:afterEntriesChanged(category, true)
        if self.onEntryContentEdited then self:onEntryContentEdited(item, category) end
        return true
    end
    record.fields[field] = value
    self:afterEntriesChanged(category, true)
    if self.onEntryContentEdited then self:onEntryContentEdited(item, category) end
    return true
end

-- The listed entry and its category, or nil when it cannot be changed
function M:getEditableEntry(entity)
    ensureBookData(self)
    if not self:canDeleteEntries() then return nil end
    local category, index = self:findEntityLocation(entity)
    if not category then return nil end
    return self[category][index], category
end

function M:getCurrentPosition()
    return currentPosition(self)
end

-- Remove every edit and bring back the AI data they hid
function M:resetEntityEdits(entity)
    ensureBookData(self)
    if not self:canDeleteEntries() then return false end
    local category, index = self:findEntityLocation(entity)
    if not category then return false end
    local item = self[category][index]
    if not (item.user_edits or item.name_backup) then return false end
    local renamed = item.name_backup ~= nil
    local old_name = item.name

    if self.cancelEntityRebuild then self:cancelEntityRebuild() end
    item.pending_rebuild = nil
    for _, key in ipairs({ "states", "history" }) do
        -- Drop what a rebuild wrote, then bring the original AI records back
        if item[key] then
            local original = {}
            for _, record in ipairs(item[key]) do
                if not record.rebuilt then table.insert(original, record) end
            end
            item[key] = original
        end
        local hidden = item.ai_hidden and item.ai_hidden[key]
        if hidden then
            item[key] = item[key] or {}
            for _, record in ipairs(hidden) do table.insert(item[key], record) end
            table.sort(item[key], function(a, b) return self:isPositionAfter(b, a) end)
        end
        for _, record in ipairs(item[key] or {}) do record.stale = nil end
    end
    item.user_edits, item.ai_hidden = nil, nil
    if renamed and self.restoreEntityNames then
        self:restoreEntityNames(item)
        if self.migrateStoryPresence and old_name ~= item.name then
            self:migrateStoryPresence(old_name, item.name)
        end
    end
    self:afterEntriesChanged(category, not renamed)
    return true
end

function M:collectEditedEntries()
    local result = {}
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(self[category] or {}) do
            if item.user_edits or item.name_backup then table.insert(result, { category = category, item = item }) end
        end
    end
    return result
end

-- After a full fetch: move edits onto the new entries, or keep the old entry if it was left out
function M:carryEditsOver(edited)
    for _, record in ipairs(edited or {}) do
        local category, old = record.category, record.item
        local match
        for _, item in ipairs(self[category] or {}) do
            if sameStory(item.story_id, old.story_id)
               and (namesMatch(self, item.name, old.name) or hasName(old.aliases, norm(item.name))) then
                match = item
                break
            end
        end
        if not match then
            self[category] = self[category] or {}
            table.insert(self[category], old)
        elseif match ~= old then
            match.user_edits = old.user_edits
            match.pending_rebuild = old.pending_rebuild
            if old.name_backup then
                -- Keep the user's names; the new entry may know the entry by an older one
                local incoming = match.name
                match.name = old.name
                match.aliases = match.aliases or {}
                local known = { [norm(old.name)] = true }
                for _, a in ipairs(match.aliases) do known[norm(a)] = true end
                local extra = {}
                for _, a in ipairs(old.aliases or {}) do table.insert(extra, a) end
                if not hasName(old.match_names, norm(incoming)) then table.insert(extra, incoming) end
                for _, a in ipairs(extra) do
                    if not known[norm(a)] then
                        table.insert(match.aliases, a)
                        known[norm(a)] = true
                    end
                end
                if self.mergeNameChoices then self:mergeNameChoices(match, old) end
            end
            -- The new data was written without the edits, so it must not override them
            for _, key in ipairs({ "states", "history" }) do
                for _, r in ipairs(match[key] or {}) do r.stale = true end
            end
        end
    end
end

-- args: title, input, long (full-screen editor), on_save(value), on_done
local function showInput(self, args)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    local function close()
        UIManager:close(dialog)
        if args.on_done then args.on_done() end
    end
    local buttons = {{
        {
            text = self.loc:t("cancel") or "Cancel",
            id = "close", -- the Back key presses this
            callback = close,
        },
        {
            text = self.loc:t("edit_save") or "Save",
            is_enter_default = not args.long,
            callback = function()
                args.on_save(dialog:getInputText())
                close()
            end,
        },
    }}
    if args.long then
        -- Plain buttons for moving through the text, so the scrollbar is never needed
        table.insert(buttons, 1, {
            {
                text = self.loc:t("edit_page_up") or "Page up",
                callback = function() dialog._input_widget:scrollUp() end,
            },
            {
                text = self.loc:t("edit_page_down") or "Page down",
                callback = function() dialog._input_widget:scrollDown() end,
            },
        })
    end
    dialog = InputDialog:new{
        modal = true,
        title = args.title,
        input = args.input,
        fullscreen = args.long,
        condensed = args.long,
        allow_newline = args.long,
        cursor_at_end = not args.long, -- long text opens at its beginning
        buttons = buttons,
    }
    UIManager:show(dialog)
    if dialog.onShowKeyboard then dialog:onShowKeyboard() end
end

function M:showFieldEditor(entity, field, on_done)
    local category = self:findEntityLocation(entity)
    if not category then return end
    showInput(self, {
        title = fieldLabel(self.loc, field, category),
        input = self:getFieldValue(entity, field),
        long = field == "description",
        on_save = function(value) self:applyFieldEdit(entity, field, value) end,
        on_done = on_done,
    })
end

local DETAIL_VIEWS = {
    characters = "showCharacterDetails",
    historical_figures = "showHistoricalFigureDetails",
    locations = "showLocationDetails",
    terms = "showTermDetails",
}

-- Stays open while fields are edited; leaving it returns to the card
function M:showEditMenu(entity, opts)
    local ButtonDialog = require("ui/widget/buttondialog")
    local category, index = self:findEntityLocation(entity)
    if not category then return end
    entity = self[category][index] -- the card may have been showing a copy
    local page
    local function refresh() page.refresh() end
    local function showDetails()
        local view = DETAIL_VIEWS[category]
        if self[view] then self[view](self, entity, opts) end
        -- Several fixes made on the page lead to one rebuild, started once it is closed
        if self.runPendingRebuilds then
            UIManager:nextTick(function()
                if not self.destroyed then self:runPendingRebuilds() end
            end)
        end
    end

    local function confirmReset()
        local confirm
        confirm = ButtonDialog:new{
            modal = true,
            title = self.loc:t("edit_reset_confirm", entity.name or "???")
                or "Remove all your edits to %s and restore the AI version?",
            buttons = {{
                {
                    text = self.loc:t("cancel") or "Cancel",
                    callback = function() UIManager:close(confirm) end,
                },
                {
                    text = self.loc:t("restore_button") or "Restore",
                    callback = function()
                        UIManager:close(confirm)
                        self:resetEntityEdits(entity)
                        refresh()
                    end,
                },
            }},
        }
        UIManager:show(confirm)
    end

    -- The description gets its own block below the short fields
    local function content()
        local fields, description = {}, nil
        for _, row in ipairs(self.getNameRows and self:getNameRows(entity, refresh) or {}) do
            table.insert(fields, row)
        end
        for _, field in ipairs(self:getEditableFields(category)) do
            local value = self:getFieldValue(entity, field)
            if value == "" then value = self.loc:t("edit_not_set") or "Not set" end
            local row = {
                label = fieldLabel(self.loc, field, category),
                value = value,
                callback = function() self:showFieldEditor(entity, field, refresh) end,
            }
            if field == "description" then
                row.button = self.loc:t("edit_description_button") or "Edit description"
                description = row
            else
                table.insert(fields, row)
            end
        end
        local changed = entity.user_edits or entity.name_backup
        return fields, description, changed and confirmReset or nil
    end

    page = self:showEditPage{
        title = function() return (self.getDisplayName and self:getDisplayName(entity)) or entity.name or "???" end,
        content = content,
        rtl = self.isRTL and self:isRTL(),
        on_back = showDetails,
    }
    return page
end

-- ── What AI requests are told ───────────────────────────────────────────────

-- Existing entries as sent with an update: edited ones carry the text the reader sees,
-- not the stored AI text the edit replaced
function M:getPromptEntries(list)
    if type(list) ~= "table" then return list end
    local result = {}
    for i, item in ipairs(list) do
        if item.user_edits then
            local copy = {}
            for k, v in pairs(item) do copy[k] = v end
            local desc = self:getFieldValue(item, "description")
            local key = (item.biography and "biography") or (item.definition and "definition") or "description"
            copy[key], copy.description = desc, desc
            local role = self:getFieldValue(item, "role")
            if role ~= "" then copy.role = role end
            copy.history = nil -- the prompt would otherwise quote the replaced text
            result[i] = copy
        else
            result[i] = item
        end
    end
    return result
end

-- The reader's corrections, in full, for any request that rewrites entries. Empty when none apply.
function M:getReaderCorrections(story_id)
    local lines = {}
    local page = self.getReadingProgressPage and self:getReadingProgressPage() or self:getCurrentDocPage()
    local chapter = self:getCurrentChapterIndex(page)
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(self[category] or {}) do
            if sameStory(item.story_id, story_id) then
                local facts = {}
                for _, field in ipairs(FIELDS[category]) do
                    local edit = item.user_edits and self:getUserEdit(item, field, chapter, page)
                    if edit then table.insert(facts, field .. ": " .. edit.fields[field]) end
                end
                for _, alias in ipairs(item.rejected_aliases or {}) do
                    table.insert(facts, "is NOT known as \"" .. alias .. "\"")
                end
                if #facts > 0 then
                    table.insert(lines, "- " .. tostring(item.name) .. " | " .. table.concat(facts, " | "))
                end
            end
        end
    end
    if #lines == 0 then return "" end
    return "READER'S CORRECTIONS:\nThe reader fixed the entries below. Treat these as facts. Every description "
        .. "you write for them must keep this information, add new developments to it, and never contradict it.\n"
        .. table.concat(lines, "\n")
end

-- Button for the detail card and list popup, or nil when the entry cannot be edited
function M:getEditButton(entity, opts)
    if not self:canDeleteEntries() or not self:findEntityLocation(entity) then return nil end
    return {
        id = "xray_edit",
        text = " ",
        label = self.loc:t("edit_entry") or "Edit",
        callback = function()
            if self.active_details_dialog then
                UIManager:close(self.active_details_dialog)
                self.active_details_dialog = nil
            end
            self:showEditMenu(entity, opts)
        end,
    }
end

-- Put Edit and Delete on a row of their own with Close
function M:addEntryButtons(rows, entity, opts)
    local icons = {}
    for _, button in ipairs({ self:getEditButton(entity, opts) or false, self:getDeleteButton(entity) or false }) do
        if button then table.insert(icons, button) end
    end
    self:addIconRow(rows, icons)
end

function M:addIconRow(rows, icons)
    local last = rows[#rows]
    if not last then return end
    icons = icons or {}
    local close = table.remove(last)
    if not close then return end
    if #last == 0 then table.remove(rows) end
    table.insert(icons, close)
    table.insert(rows, icons)
end

-- KOReader buttons only take its own icon names, so swap our SVGs in once the dialog exists
function M:applyButtonIcons(dialog)
    if not dialog or not dialog.getButtonById then return end
    local ImageWidget = require("ui/widget/imagewidget")
    local Screen = require("device").screen
    local source = debug.getinfo(1, "S").source or ""
    local dir = source:match("^@?(.*[/\\])") or "plugins/xray.koplugin/"
    for id, file in pairs({ xray_edit = "edit-3.svg", xray_delete = "trash-2.svg", xray_close = "x.svg" }) do
        local button = dialog:getButtonById(id)
        if button and button.label_container then
            local size = Screen:scaleBySize(id == "xray_close" and 40 or 28)
            local icon = ImageWidget:new{
                file = dir .. "assets/" .. file,
                width = size,
                height = size,
                scale_factor = 0,
                is_icon = true,
                alpha = true,
            }
            if button.label_widget and button.label_widget.free then button.label_widget:free() end
            button.label_widget = icon
            button.label_container[1] = icon
            -- Now an icon button: KOReader's tap flash inverts a text label's fgcolor, which an image lacks
            button.text = nil
        end
    end
end

function M:confirmDeleteEntry(entity)
    local ButtonDialog = require("ui/widget/buttondialog")
    local InfoMessage = require("ui/widget/infomessage")
    local name = (self.getDisplayName and self:getDisplayName(entity)) or entity.name or "???"
    local dialog
    dialog = ButtonDialog:new{
        modal = true,
        title = self.loc:t("delete_entry_confirm", name)
            or "Delete %s?\n\nAI updates will not add it back. You can restore it from Maintenance > Deleted Entries.",
        buttons = {{
            {
                text = self.loc:t("cancel") or "Cancel",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = self.loc:t("delete_entry") or "Delete",
                callback = function()
                    UIManager:close(dialog)
                    if self.active_details_dialog then
                        UIManager:close(self.active_details_dialog)
                        self.active_details_dialog = nil
                    end
                    if self:deleteEntity(entity) then
                        UIManager:show(InfoMessage:new{
                            text = self.loc:t("entry_deleted", name) or "%s deleted.",
                            timeout = 3,
                        })
                    end
                end,
            },
        }},
    }
    UIManager:show(dialog)
end

-- Button for the detail cards, or nil when the entry cannot be deleted
function M:getDeleteButton(entity)
    if not self:canDeleteEntries() or not self:findEntityLocation(entity) then return nil end
    return {
        id = "xray_delete",
        text = " ", -- replaced by an icon once the dialog is built
        label = self.loc:t("delete_entry") or "Delete",
        callback = function() self:confirmDeleteEntry(entity) end,
    }
end

function M:showDeletedEntries()
    local InfoMessage = require("ui/widget/infomessage")
    local ButtonDialog = require("ui/widget/buttondialog")
    if self.deleted_menu then
        UIManager:close(self.deleted_menu)
        self.deleted_menu = nil
    end

    local deleted = self:getDeletedEntries()
    local events = self.getDeletedTimelineChoices and self:getDeletedTimelineChoices() or {}
    if #deleted == 0 and #events == 0 then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("deleted_entries_empty") or "No deleted entries.",
            timeout = 3,
        })
        return
    end

    local items = {}
    for _, tomb in ipairs(deleted) do
        local shown = (tomb.entity and self.getDisplayName and self:getDisplayName(tomb.entity)) or tomb.name
        local detail = categoryLabel(self.loc, tomb.category)
        if tomb.story_title then detail = detail .. ", " .. tomb.story_title end
        table.insert(items, {
            text = string.format("%s (%s)", shown or "???", detail),
            callback = function()
                local dialog
                dialog = ButtonDialog:new{
                    modal = true,
                    title = self.loc:t("restore_entry_confirm", shown) or "Restore %s?",
                    buttons = {{
                        {
                            text = self.loc:t("cancel") or "Cancel",
                            callback = function() UIManager:close(dialog) end,
                        },
                        {
                            text = self.loc:t("restore_button") or "Restore",
                            is_enter_default = true,
                            callback = function()
                                UIManager:close(dialog)
                                -- Look the entry up again: the list may have changed since it was drawn
                                for i, current in ipairs(self:getDeletedEntries()) do
                                    if current == tomb then
                                        self:restoreDeletedEntry(i)
                                        break
                                    end
                                end
                                if self.deleted_menu then
                                    UIManager:close(self.deleted_menu)
                                    self.deleted_menu = nil
                                end
                                if #self:getDeletedEntries() > 0
                                   or (self.getDeletedTimelineChoices and #self:getDeletedTimelineChoices() > 0) then
                                    self:showDeletedEntries()
                                end
                            end,
                        },
                    }},
                }
                UIManager:show(dialog)
            end,
        })
    end

    for _, record in ipairs(events) do
        table.insert(items, {
            text = string.format("%s (%s)", record.chapter or "???", self.loc:t("edit_field_event") or "Event"),
            callback = function()
                local dialog
                dialog = ButtonDialog:new{
                    modal = true,
                    title = self.loc:t("restore_entry_confirm", record.chapter or "") or "Restore %s?",
                    buttons = {{
                        {
                            text = self.loc:t("cancel") or "Cancel",
                            callback = function() UIManager:close(dialog) end,
                        },
                        {
                            text = self.loc:t("restore_button") or "Restore",
                            is_enter_default = true,
                            callback = function()
                                UIManager:close(dialog)
                                self:restoreTimelineEvent(record)
                                if self.deleted_menu then
                                    UIManager:close(self.deleted_menu)
                                    self.deleted_menu = nil
                                end
                                if #self:getDeletedEntries() > 0 or #self:getDeletedTimelineChoices() > 0 then
                                    self:showDeletedEntries()
                                end
                            end,
                        },
                    }},
                }
                UIManager:show(dialog)
            end,
        })
    end

    self.deleted_menu = self:newMenu("deleted_menu", {
        title = self.loc:t("menu_deleted_entries") or "Deleted Entries",
        item_table = items,
    })
    UIManager:show(self.deleted_menu)
end

return M
