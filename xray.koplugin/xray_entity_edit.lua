-- Manual deletion and restoring of X-Ray entries

local UIManager = require("ui/uimanager")
local logger = require("logger")

local M = {}

local CATEGORIES = { "characters", "historical_figures", "locations", "terms" }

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
    if type(list) ~= "table" or #self:getDeletedEntries() == 0 then return list end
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

-- Update the screen, underlines, saved cache and series record after entries change
local function afterEntriesChanged(self, category)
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

    if self.clearEntityUnderlines then
        self:clearEntityUnderlines()
        local settings = self.ai_helper and self.ai_helper.settings or {}
        if settings.entity_footnotes_enabled == true and self.scanBookForEntities then
            UIManager:nextTick(function()
                if not self.destroyed then self:scanBookForEntities() end
            end)
        end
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
    afterEntriesChanged(self, category)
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
    afterEntriesChanged(self, category)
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

function M:confirmDeleteEntry(entity)
    local ButtonDialog = require("ui/widget/buttondialog")
    local InfoMessage = require("ui/widget/infomessage")
    local name = entity.name or "???"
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
        text = self.loc:t("delete_entry") or "Delete",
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
    if #deleted == 0 then
        UIManager:show(InfoMessage:new{
            text = self.loc:t("deleted_entries_empty") or "No deleted entries.",
            timeout = 3,
        })
        return
    end

    local items = {}
    for _, tomb in ipairs(deleted) do
        local detail = categoryLabel(self.loc, tomb.category)
        if tomb.story_title then detail = detail .. ", " .. tomb.story_title end
        table.insert(items, {
            text = string.format("%s (%s)", tomb.name or "???", detail),
            callback = function()
                local dialog
                dialog = ButtonDialog:new{
                    modal = true,
                    title = self.loc:t("restore_entry_confirm", tomb.name) or "Restore %s?",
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
                                if #self:getDeletedEntries() > 0 then self:showDeletedEntries() end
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
