-- Names and aliases that depend on the reading position, and the user's changes to them.
--
-- entity.name                 the latest name
-- entity.name_history         { { name, from = gate? } } oldest first, only after "revealed here"
-- entity.alias_visible_from   alias -> gate (also used by the AI data)
-- entity.alias_hidden_from    alias -> gate from which the user says it is no longer used
-- entity.match_names          corrected spellings: still matched, never shown or searched
-- entity.rejected_aliases     wrong aliases: never accepted again
-- entity.name_backup          the AI's name and aliases, for undo

local UIManager = require("ui/uimanager")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""

local M = {}

local xray_utils = require(plugin_path .. "xray_utils")

local function norm(s)
    if type(s) ~= "string" then return "" end
    return xray_utils.nameKey(s)
end

local function indexOf(list, value)
    local target = norm(value)
    for i, v in ipairs(list or {}) do
        if norm(v) == target then return i end
    end
    return nil
end

local function removeName(list, value)
    local i = indexOf(list, value)
    while i do
        table.remove(list, i)
        i = indexOf(list, value)
    end
end

local function addName(list, value)
    if norm(value) ~= "" and not indexOf(list, value) then table.insert(list, value) end
end

local function isFullBook(self)
    return self.ai_helper and self.ai_helper.settings and self.ai_helper.settings.spoiler_setting == "full_book"
end

-- True when anything about the entry was changed by the user
function M:isEditedEntry(entity)
    return entity ~= nil and (entity.user_edits ~= nil or entity.name_backup ~= nil)
end

-- Position in the history of the name shown at this page
function M:getDisplayNameIndex(entity, current_page)
    local history = entity.name_history
    if not history then return nil end
    if isFullBook(self) then return #history end
    local page = tonumber(current_page) or tonumber(self.getSpoilerPage and self:getSpoilerPage() or self:getCurrentDocPage())
    local chapter = self:getCurrentChapterIndex(page)
    local best = 1
    for i, entry in ipairs(history) do
        if not entry.from or self:isPositionGateUnlocked(entry.from, chapter, page) then best = i end
    end
    return best
end

function M:getDisplayName(entity, current_page)
    if not entity then return nil end
    local index = self:getDisplayNameIndex(entity, current_page)
    if index and entity.name_history[index] then return entity.name_history[index].name end
    return entity.name
end

-- Every name the reader has met by this page, including ones no longer in use: what Find Mentions searches
function M:getMentionNames(entity, current_page)
    local shown = self:getDisplayName(entity, current_page)
    local names = {}
    addName(names, shown)
    local full_book = isFullBook(self)
    local page = tonumber(current_page) or tonumber(self.getSpoilerPage and self:getSpoilerPage() or self:getCurrentDocPage())
    local chapter = self:getCurrentChapterIndex(page)
    for _, alias in ipairs(entity.aliases or {}) do
        local gate = entity.alias_visible_from and entity.alias_visible_from[norm(alias)]
        if full_book or not gate or self:isPositionGateUnlocked(gate, chapter, page, { is_state_update = true }) then
            addName(names, alias)
        end
    end
    if full_book then addName(names, entity.name) end
    return names
end

-- False when `text` is only a name this entry does not go by at this page (underlines)
function M:isNameValidHere(entity, text, current_page)
    if not (entity.name_history or entity.alias_visible_from or entity.alias_hidden_from) then return true end
    local target = norm(text)
    local valid = { self:getDisplayName(entity, current_page) }
    for _, alias in ipairs(self:getUnlockedAliases(entity, nil, current_page)) do table.insert(valid, alias) end
    if indexOf(valid, target) then return true end

    local known = { entity.name }
    for _, alias in ipairs(entity.aliases or {}) do table.insert(known, alias) end
    for _, entry in ipairs(entity.name_history or {}) do table.insert(known, entry.name) end
    if indexOf(known, target) then return false end

    -- A part of a name, such as a surname: fine unless it only belongs to a name not in use here
    local function partOf(list)
        for _, name in ipairs(list) do
            if (" " .. norm(name) .. " "):find(" " .. target .. " ", 1, true) then return true end
        end
        return false
    end
    return partOf(valid) or not partOf(known)
end

-- A copy for the mention scanner; clears cached mentions when the set of names has changed
function M:getMentionView(entity)
    if not (entity.name_history or entity.alias_visible_from or entity.alias_hidden_from) then return entity end
    local names = self:getMentionNames(entity)
    local key = table.concat(names, "\n")
    if entity.mention_names_key ~= key then
        if entity.mention_names_key then entity.mentions, entity.last_mention_page = nil, nil end
        entity.mention_names_key = key
    end
    local view = {}
    for k, v in pairs(entity) do view[k] = v end
    view.name = table.remove(names, 1)
    view.aliases = names
    view.alias_visible_from, view.alias_hidden_from, view.name_history = nil, nil, nil
    return view
end

-- Incoming AI or series data: use the user's spelling and drop aliases the user rejected
function M:applyNameChoices(list, category, story_id)
    if type(list) ~= "table" then return list end
    local chosen = {}
    for _, living in ipairs(self[category] or {}) do
        if living.match_names or living.rejected_aliases then table.insert(chosen, living) end
    end
    if #chosen == 0 then return list end

    local result = {}
    for i, item in ipairs(list) do
        local current = item
        for _, living in ipairs(chosen) do
            local story = item.story_id or story_id
            if not story or not living.story_id or story == living.story_id then
                local corrected = indexOf(living.match_names, current.name) ~= nil
                if corrected or norm(current.name) == norm(living.name) or indexOf(living.aliases, current.name) then
                    -- Copy first: series data may be shared with the cache it came from
                    local copy = {}
                    for k, v in pairs(current) do copy[k] = v end
                    if corrected then copy.name = living.name end
                    if copy.aliases then
                        local aliases = {}
                        for _, alias in ipairs(copy.aliases) do
                            if not indexOf(living.rejected_aliases, alias) and not indexOf(living.match_names, alias) then
                                table.insert(aliases, alias)
                            end
                        end
                        copy.aliases = aliases
                    end
                    current = copy
                end
            end
        end
        result[i] = current
    end
    return result
end

-- ── Changes made by the user ───────────────────────────────────────────────

local function backup(entity)
    if entity.name_backup then return entity.name_backup end
    local aliases, gates = {}, {}
    for _, a in ipairs(entity.aliases or {}) do table.insert(aliases, a) end
    for k, v in pairs(entity.alias_visible_from or {}) do gates[k] = v end
    entity.name_backup = { name = entity.name, aliases = aliases, alias_visible_from = gates, added = {} }
    return entity.name_backup
end

-- Keep every earlier name as an alias, gate the ones revealed part way, and drop empty tables
local function tidy(entity)
    entity.aliases = entity.aliases or {}
    local history = entity.name_history
    if history then
        entity.name = history[#history].name
        for i = 1, #history - 1 do
            addName(entity.aliases, history[i].name)
            if history[i].from then
                entity.alias_visible_from = entity.alias_visible_from or {}
                entity.alias_visible_from[norm(history[i].name)] = history[i].from
            end
        end
        if #history < 2 then entity.name_history = nil end
    end
    removeName(entity.aliases, entity.name)
    for _, key in ipairs({ "alias_visible_from", "alias_hidden_from" }) do
        if entity[key] and not next(entity[key]) then entity[key] = nil end
    end
    for _, key in ipairs({ "match_names", "rejected_aliases" }) do
        if entity[key] and #entity[key] == 0 then entity[key] = nil end
    end
    entity.name_locked = true -- the AI may add names, but not replace this one
    entity._norm_name, entity._norm_aliases = nil, nil
    entity.mentions, entity.last_mention_page, entity.mention_names_key = nil, nil, nil
end

local function forget(entity, name)
    local low = norm(name)
    removeName(entity.rejected_aliases, name)
    removeName(entity.match_names, name)
    if entity.alias_hidden_from then entity.alias_hidden_from[low] = nil end
    if entity.alias_visible_from then entity.alias_visible_from[low] = nil end
end

local function trimmed(value)
    return type(value) == "string" and value:match("^%s*(.-)%s*$") or ""
end

-- scope "book": the old name was wrong everywhere. scope "here": the new name is revealed at this page.
function M:renameEntity(entity, new_name, scope)
    local item, category = self:getEditableEntry(entity)
    new_name = trimmed(new_name)
    if not item or new_name == "" then return false end
    local shown = self:getDisplayName(item)
    if new_name == shown then return false end

    local saved = backup(item)
    local old_latest = item.name
    local index = self:getDisplayNameIndex(item) or 1
    local history = item.name_history or { { name = item.name } }
    forget(item, new_name)
    item.aliases = item.aliases or {}

    if scope == "here" then
        local position = self:getCurrentPosition()
        local current = history[index]
        if current.from and current.from.chapter_index == position.chapter_index
           and current.from.page_hint == position.page_hint then
            current.name = new_name
        else
            table.insert(history, index + 1, { name = new_name, from = position })
        end
        -- The new name is unknown before this page
        item.alias_visible_from = item.alias_visible_from or {}
        item.alias_visible_from[norm(new_name)] = position
    else
        local old = history[index].name
        history[index].name = new_name
        item.match_names = item.match_names or {}
        if norm(old) ~= norm(new_name) then addName(item.match_names, old) end
        removeName(item.aliases, old)
        if item.alias_visible_from then item.alias_visible_from[norm(old)] = nil end
    end

    item.name_history = history
    item.name = history[#history].name
    if norm(old_latest) ~= norm(item.name) and scope == "here" then addName(item.aliases, old_latest) end
    addName(saved.added, new_name)
    tidy(item)

    if self.migrateStoryPresence and old_latest ~= item.name then
        self:migrateStoryPresence(old_latest, item.name)
    end
    if category == "characters" and self.pinReaderEdit then
        pcall(self.pinReaderEdit, self, item, "name", self:getDisplayName(item))
    end
    self:afterEntriesChanged(category)
    return true
end

-- The aliases an edit page lists: as the sheet, without those the book has not used yet
local function listed(self, entity)
    local aliases = self:getUnlockedAliases(entity)
    local _, category = self:getEditableEntry(entity)
    if category ~= "characters" or not self.namesMet then return aliases end
    local shown = self.shownFromLibrary and self:shownFromLibrary(entity)
    return self:namesMet(entity, aliases, shown and shown.own_names)
end

function M:addEntityAlias(entity, alias, scope)
    local item, category = self:getEditableEntry(entity)
    alias = trimmed(alias)
    if not item or alias == "" or norm(alias) == norm(item.name) then return false end
    -- Already listed and in use: nothing to do
    if indexOf(listed(self, item), alias) then return false end

    local saved = backup(item)
    forget(item, alias)
    item.aliases = item.aliases or {}
    addName(item.aliases, alias)
    if scope == "here" then
        item.alias_visible_from = item.alias_visible_from or {}
        item.alias_visible_from[norm(alias)] = self:getCurrentPosition()
    end
    addName(saved.added, alias)
    tidy(item)
    if category == "characters" and self.pinReaderEdit then pcall(self.pinReaderEdit, self, item, "aliases", item.aliases) end
    self:afterEntriesChanged(category)
    return true
end

-- scope "book": the alias was wrong. scope "here": it is no longer used from this page.
function M:removeEntityAlias(entity, alias, scope)
    local item, category = self:getEditableEntry(entity)
    if not item or not indexOf(item.aliases, alias) then return false end
    backup(item)
    if scope == "here" then
        item.alias_hidden_from = item.alias_hidden_from or {}
        item.alias_hidden_from[norm(alias)] = self:getCurrentPosition()
    else
        removeName(item.aliases, alias)
        if item.alias_visible_from then item.alias_visible_from[norm(alias)] = nil end
        if item.alias_hidden_from then item.alias_hidden_from[norm(alias)] = nil end
        item.rejected_aliases = item.rejected_aliases or {}
        addName(item.rejected_aliases, alias)
        -- A wrong alias may be an earlier name: take it out of the history too
        for i = #(item.name_history or {}) - 1, 1, -1 do
            if norm(item.name_history[i].name) == norm(alias) then table.remove(item.name_history, i) end
        end
        if item.name_history then item.name_history[1].from = nil end
    end
    tidy(item)
    if category == "characters" and self.pinReaderEdit then pcall(self.pinReaderEdit, self, item, "aliases", item.aliases) end
    self:afterEntriesChanged(category)
    -- Details may have been mixed up with whoever the alias belongs to
    if self.onEntryContentEdited then self:onEntryContentEdited(item, category) end
    return true
end

-- ── Screens ─────────────────────────────────────────────────────────────────

-- The standard X-Ray option card. choices = { { text, callback } }
function M:showChoiceCard(title, message, choices)
    local settings_card = require(plugin_path .. "xray_settings_card")
    local options = {}
    for i, choice in ipairs(choices) do options[i] = { text = choice[1], value = i } end
    local close
    close = settings_card.show(self, {
        modal = true,
        title = title,
        description = message,
        options = options,
        get_current_func = function() return nil end,
        save_func = function(value)
            close()
            choices[value][2]()
            return true
        end,
    })
end

local function askText(self, title, text, on_save)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        modal = true,
        title = title,
        input = text,
        buttons = {{
            {
                text = self.loc:t("cancel") or "Cancel",
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = self.loc:t("edit_save") or "Save",
                is_enter_default = true,
                callback = function()
                    local value = trimmed(dialog:getInputText())
                    UIManager:close(dialog)
                    if value ~= "" then on_save(value) end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    if dialog.onShowKeyboard then dialog:onShowKeyboard() end
end

function M:showNameEditor(entity, on_done)
    local shown = self:getDisplayName(entity)
    local label = self.loc:t("edit_field_name") or "Name"
    askText(self, label, shown, function(value)
        if value == shown then return end
        local function apply(scope)
            self:renameEntity(entity, value, scope)
            if on_done then on_done() end
        end
        self:showChoiceCard(label, self.loc:t("rename_scope_title", value) or "Change the name to %s?", {
            { self.loc:t("scope_correction") or "Correction (whole book)", function() apply("book") end },
            { self.loc:t("scope_revealed") or "Revealed here (from this page)", function() apply("here") end },
        })
    end)
end

-- A page like the editor's: one row per alias, and a button to add another
function M:showAliasEditor(entity, on_done)
    local label = self.loc:t("edit_field_aliases") or "Aliases"
    local page
    local function changed()
        page.refresh()
        if on_done then on_done() end
    end
    local function confirmRemove(alias)
        local function remove(scope)
            self:removeEntityAlias(entity, alias, scope)
            changed()
        end
        self:showChoiceCard(label, self.loc:t("alias_remove_title", alias) or "Remove the alias %s?", {
            { self.loc:t("alias_was_wrong") or "It was wrong", function() remove("book") end },
            { self.loc:t("alias_not_used") or "No longer used from here", function() remove("here") end },
        })
    end
    local function add()
        askText(self, self.loc:t("alias_add") or "Add alias", "", function(value)
            local function apply(scope)
                self:addEntityAlias(entity, value, scope)
                changed()
            end
            self:showChoiceCard(label, self.loc:t("alias_add_scope_title", value) or "Add the alias %s?", {
                { self.loc:t("scope_whole_book") or "Applies to whole book", function() apply("book") end },
                { self.loc:t("scope_revealed") or "Revealed here (from this page)", function() apply("here") end },
            })
        end)
    end

    page = self:showEditPage{
        title = function()
            return self.loc:t("alias_page_title", self:getDisplayName(entity)) or "Aliases of %s"
        end,
        rtl = self.isRTL and self:isRTL(),
        content = function()
            local rows = {}
            for _, alias in ipairs(listed(self, entity)) do
                table.insert(rows, {
                    label = alias,
                    value = self.loc:t("alias_remove_button") or "Remove",
                    callback = function() confirmRemove(alias) end,
                })
            end
            return rows, nil, nil, { text = self.loc:t("alias_add") or "Add alias", callback = add }
        end,
        on_back = on_done,
    }
    return page
end

function M:getNameRows(entity, on_done)
    local aliases = table.concat(listed(self, entity), ", ")
    if aliases == "" then aliases = "—" end
    return {
        {
            label = self.loc:t("edit_field_name") or "Name",
            value = self:getDisplayName(entity),
            callback = function() self:showNameEditor(entity, on_done) end,
        },
        {
            label = self.loc:t("edit_field_aliases") or "Aliases",
            value = aliases,
            callback = function() self:showAliasEditor(entity, on_done) end,
        },
    }
end

-- Undo name changes, keeping aliases the AI has added since
function M:restoreEntityNames(item)
    local saved = item.name_backup
    if not saved then return false end
    local aliases = {}
    for _, a in ipairs(saved.aliases) do addName(aliases, a) end
    for _, a in ipairs(item.aliases or {}) do
        if not indexOf(saved.added, a) then addName(aliases, a) end
    end
    local gates = item.alias_visible_from or {}
    for _, name in ipairs(saved.added) do gates[norm(name)] = nil end
    for k, v in pairs(saved.alias_visible_from) do gates[k] = v end

    item.name, item.aliases = saved.name, aliases
    removeName(item.aliases, item.name)
    item.alias_visible_from = next(gates) and gates or nil
    item.name_history, item.alias_hidden_from, item.match_names = nil, nil, nil
    item.rejected_aliases, item.name_locked, item.name_backup = nil, nil, nil
    item._norm_name, item._norm_aliases = nil, nil
    item.mentions, item.last_mention_page, item.mention_names_key = nil, nil, nil
    return true
end

-- Carry name changes from one record of an entry to another (merges and full fetches)
function M:mergeNameChoices(target, source)
    if not source.name_backup then return end
    if not target.name_backup then
        target.name_backup = source.name_backup
        target.name_history = source.name_history
        target.name_locked = source.name_locked
    end
    for _, key in ipairs({ "match_names", "rejected_aliases" }) do
        for _, v in ipairs(source[key] or {}) do
            target[key] = target[key] or {}
            addName(target[key], v)
        end
    end
    for _, key in ipairs({ "alias_hidden_from", "alias_visible_from" }) do
        for k, v in pairs(source[key] or {}) do
            target[key] = target[key] or {}
            target[key][k] = target[key][k] or v
        end
    end
    for _, a in ipairs(target.rejected_aliases or {}) do removeName(target.aliases, a) end
end

-- A copy without positions for later books: the latest name, and only aliases still in use
function M:stripNameChoices(copy)
    if not copy.name_backup then return copy end
    local aliases = {}
    for _, a in ipairs(copy.aliases or {}) do
        if not (copy.alias_hidden_from and copy.alias_hidden_from[norm(a)]) then table.insert(aliases, a) end
    end
    copy.aliases = aliases
    copy.name_history, copy.name_backup, copy.name_locked = nil, nil, nil
    copy.alias_hidden_from, copy.mention_names_key = nil, nil
    return copy
end

return M
