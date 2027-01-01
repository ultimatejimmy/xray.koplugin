--[[
    xray_relations_page.lua
    The relationships of a person, on the tablet.

    1. The list: family, family by marriage, other links, in the same groups and order as the website.
    2. One link: who is what to whom, why, and through whom. It can be changed from there.
    3. "Link with…": any two people, or a person and another entry. With no link of their own, the
       shortest way from one to the other.
    4. Choosing somebody by typing a part of their name.
]]

local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local RelationLabels = require(plugin_path .. "xray_relation_labels")
local TextDialog = require(plugin_path .. "xray_text_dialog")
local GraphUI = require(plugin_path .. "xray_graph_ui")

local M = {}

local function t(self, key, fallback)
    local text = self.loc and self.loc.t and self.loc:t(key)
    if text and text ~= "" and text ~= key then return text end
    return fallback
end

local function present(value) return type(value) == "string" and value:match("%S") ~= nil end

local function fold(text) return RelationLabels.fold(utils:utf8Lower(text)) end

local function short(text, size)
    if #text <= size then return text end
    while size > 0 and (text:byte(size + 1) or 0) >= 0x80 and (text:byte(size + 1) or 0) < 0xC0 do size = size - 1 end
    return text:sub(1, size) .. "…"
end

local function say(text, timeout) UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 4 }) end

-- ── What a link says ────────────────────────────────────────────────────────

-- One entry per person and kind. A link the books tell from both sides has two rows.
local function entries_of(rows, other_id)
    local entries, known = {}, {}
    for _, row in ipairs(rows) do
        if not other_id or row.other_id == other_id then
            local kind = row.kind == "asso" and "other" or row.kind == "marriage" and "marriage" or "family"
            local entry = kind == "other" and known[row.other_id]
            if entry then
                table.insert(entry.rows, row)
            else
                entry = { kind = kind, other_id = row.other_id, rows = { row }, recorded = not row.derived }
                if kind == "other" then known[row.other_id] = entry end
                table.insert(entries, entry)
            end
        end
    end
    return entries
end

-- In one or two words, what the other person is to the one whose page it is
function M.relationWord(self, person, other, entry)
    local row = entry.rows[1]
    if entry.kind == "marriage" then return row.term_back.text end
    if entry.kind == "family" then
        local word = GraphUI.kinWord(self, other, row.role)
        return row.also_back and word .. " " .. t(self, "graph_and", "and") .. " " .. row.also_back.text or word
    end
    local mine, theirs
    for _, one in ipairs(entry.rows) do
        if present(one.between_label) then return one.between_label end
        local role = one.from_role or one.role
        if one.outgoing then
            mine, theirs = mine or role, theirs or one.to_role
        else
            theirs, mine = role, mine or one.to_role
        end
    end
    if present(theirs) then return theirs end
    return ("%s : %s"):format(person.name or "?", mine or "?")
end

-- The same in sentences, from both sides
function M.relationPhrases(self, person, other, entry)
    local out, seen = {}, {}
    local function add(text)
        local key = fold(text)
        if not seen[key] then
            seen[key] = true
            table.insert(out, text)
        end
    end
    local sentence = t(self, "graph_rel_sentence", "%s is %s of %s")
    local one, two = person.name or "?", other and other.name or "?"
    for _, row in ipairs(entry.rows) do
        add(GraphUI.relationSentence(self, person, other, row))
        if entry.kind ~= "other" then
            add(sentence:format(two, M.relationWord(self, person, other, entry), one))
        elseif not present(row.between_label) and present(row.to_role) then
            local from, to = two, one
            if not row.outgoing then from, to = one, two end
            add(sentence:format(from, row.to_role, to))
        end
    end
    return out
end

-- ── One link ────────────────────────────────────────────────────────────────

local function open_sheet(self, other, ctx, store, opts)
    -- A relative absent from this book's list still has a sheet in the series graph.
    local target = self:findBookCharacterForPerson(other) or GraphUI.characterFromGraphPerson(store:resolvePersonAt(other, ctx))
    if target then self:showCharacterDetails(target, opts) end
end

local function close_list(self)
    if self.active_graph_menu then pcall(UIManager.close, UIManager, self.active_graph_menu) end
    self.active_graph_menu = nil
end

-- at: { character, person, graph, ctx, store, opts }. entries: what links the two, as entries_of() gives it.
-- `searched`: opened from "Link with…".
function M:showRelationDetails(at, other, entries, searched)
    local person, graph, ctx, store = at.person, at.graph, at.ctx, at.store
    local parts, recorded = {}, {}
    for _, entry in ipairs(entries) do
        table.insert(parts, table.concat(M.relationPhrases(self, person, other, entry), "\n"))
        local notes, quotes = {}, {}
        for _, row in ipairs(entry.rows) do
            local quote = row.asso and store:quoteAt(row.asso, ctx)
            if present(row.note) then notes[row.note] = notes[row.note] or #parts end
            if present(quote) then quotes[quote] = quotes[quote] or #parts end
        end
        for note in utils.sortedPairs(notes) do table.insert(parts, note) end
        for quote in utils.sortedPairs(quotes) do table.insert(parts, "« " .. quote:gsub("^%s*«%s*", ""):gsub("%s*»%s*$", "") .. " »") end
        if entry.recorded then
            table.insert(recorded, entry)
        else
            -- Through whom: a relation by marriage is hard to follow otherwise
            local way = entry.rows[1].way
            local through = {}
            for i, id in ipairs(way and way.path or {}) do through[i] = graph.people[id] and graph.people[id].name or tostring(id) end
            if #through > 0 then table.insert(parts, table.concat(through, " → ")) end
            table.insert(parts, t(self, "graph_deduced_hint", "This link is deduced from recorded marriages, parents and siblings. To change it, change those."))
        end
    end

    local dialog
    local function button(text, work)
        return { text = text, callback = function()
            UIManager:close(dialog)
            if work then work() end
        end }
    end
    local function again() self:showCharacterRelationships(at.character, at.opts) end
    local buttons = {}
    for _, entry in ipairs(recorded) do
        local word = #recorded > 1 and " : " .. short(M.relationWord(self, person, other, entry), 30) or ""
        table.insert(buttons, {
            button(t(self, "graph_edit_relation", "Edit relation") .. word, function()
                close_list(self)
                self:editRelationDialog(at.character, other, entry.rows[1], person, graph, ctx, store, at.opts)
            end),
            button(t(self, "graph_remove_relation", "Remove") .. word, function()
                UIManager:show(require("ui/widget/confirmbox"):new{
                    text = t(self, "graph_remove_question", "Remove this link?") .. "\n\n" .. table.concat(M.relationPhrases(self, person, other, entry), "\n"),
                    ok_text = t(self, "graph_remove_relation", "Remove"),
                    cancel_text = t(self, "cancel", "Cancel"),
                    ok_callback = function()
                        for _, row in ipairs(entry.rows) do store:removeRelation(graph, person.id, row) end
                        if store:save(ctx.slug, graph) == false and self.log then self:log("xray: relationship removed in memory but SAVE TO DISK FAILED") end
                        if self.scheduleCompanionSync then pcall(function() self:scheduleCompanionSync() end) end
                        again()
                    end,
                })
            end),
        })
    end
    table.insert(buttons, {
        button(short(other.name or "?", 40), function()
            close_list(self)
            open_sheet(self, other, ctx, store, at.opts)
        end),
        button(t(self, "graph_fix_relation", "Fix with AI"), function()
            close_list(self)
            self:fixWithAI(at.character, { other = other, on_done = again })
        end),
    })
    local last = { button(t(self, "graph_add_relation", "Add relationship…"), function()
        close_list(self)
        self:showRelationshipTypeDialog(at.character, person, other, graph, ctx, store, at.opts)
    end) }
    if searched then
        table.insert(last, button(t(self, "graph_which_other", "Somebody else…"), function() self:askLinkWith(at.character, at.opts) end))
    end
    table.insert(last, button(t(self, "close", "Close")))
    table.insert(buttons, last)
    dialog = TextDialog.show{
        title = t(self, "link_edit_title", "%s and %s"):format(person.name or "?", other.name or "?"),
        text = table.concat(parts, "\n\n"), buttons = buttons,
    }
    return dialog
end

-- ── The list ────────────────────────────────────────────────────────────────

function M:showCharacterRelationships(character, opts)
    local person, graph, ctx, store = self:ensureSeriesGraphPerson(character)
    if not person then
        say(t(self, "graph_no_person", "This character is not in the series graph yet."), 3)
        return
    end
    local at = { character = character, person = person, graph = graph, ctx = ctx, store = store, opts = opts }
    local entries = entries_of(store:listRelations(graph, person.id, ctx))
    if self.log then self:log("xray: relationships of " .. tostring(person.id) .. ": " .. #entries) end

    local items = {}
    local menu
    table.insert(items, { text = t(self, "graph_which_link", "Link with…"), callback = function()
        close_list(self)
        self:askLinkWith(character, opts)
    end })
    table.insert(items, { text = t(self, "graph_add_relation", "Add relationship…"), separator = true, callback = function()
        close_list(self)
        self:showAddRelationshipDialog(character, person, graph, ctx, store, opts)
    end })

    if #entries == 0 then
        table.insert(items, { text = t(self, "graph_no_relations", "No relationships recorded at this point."), enabled = false, separator = true })
    end
    for _, group in ipairs({
        { "family", t(self, "graph_group_family", "Blood and family links") },
        { "marriage", t(self, "graph_group_marriage", "Family by marriage") },
        { "other", t(self, "graph_group_other", "Other links") },
    }) do
        local header = { text = group[2], bold = true, select_enabled = false }
        local count = 0
        for _, entry in ipairs(entries) do
            if entry.kind == group[1] then
                if count == 0 then table.insert(items, header) end
                count = count + 1
                local other = graph.people[entry.other_id] or { id = entry.other_id, name = entry.other_id }
                local function open()
                    -- Where the list was, to come back to it after a change
                    self.relations_place = { id = person.id, page = menu.page }
                    self:showRelationDetails(at, other, { entry })
                end
                table.insert(items, { text = other.name, mandatory = short(M.relationWord(self, person, other, entry), 60),
                    relation = entry, callback = open, hold_callback = open })
            end
        end
        header.mandatory = tostring(count)
        if count > 0 then items[#items].separator = true end
    end

    table.insert(items, { text = t(self, "graph_find_missing", "Look for missing links with AI (known sheets only)"), callback = function()
        close_list(self)
        if self.confirmGraphAnalyze then self:confirmGraphAnalyze(character, opts) end
    end })
    table.insert(items, { text = t(self, "graph_export_map", "See full chronological tree"), callback = function()
        close_list(self)
        self:showCompanionAddress()
    end })

    close_list(self)
    menu = require("ui/widget/menu"):new{
        title = (t(self, "graph_sheet_header", "%s — %s")):format(person.name or "?", ctx.series_name or ""),
        item_table = items,
        modal = true, -- above the list of entries the sheet may come from
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        onMenuHold = function(_, item) if item and item.hold_callback then item.hold_callback() end end,
        -- A tap on a line opens its link above the list, which stays
        onMenuSelect = function(_, item)
            if item and item.callback and item.select_enabled ~= false then item.callback() end
            return true
        end,
        close_callback = function() self.active_graph_menu = nil end,
    }
    self.active_graph_menu = menu
    UIManager:show(menu)
    local place = self.relations_place
    self.relations_place = nil
    if place and place.id == person.id and (place.page or 1) > 1 and menu.onGotoPage then
        menu:onGotoPage(math.min(place.page, menu.page_num or place.page))
    end
end

-- ── Choosing somebody ───────────────────────────────────────────────────────

-- People first, then places, historical figures and terms the reader has met.
local function choices_of(self, at, with_entries)
    local list, taken = {}, {}
    for _, other in ipairs(at.store:visiblePeople(at.graph, at.ctx)) do
        taken[utils.nameKey(other.name)] = true
        if other.id ~= at.person.id then table.insert(list, { name = other.name, aliases = other.aliases or {}, person = other }) end
    end
    if not with_entries then return list end
    for _, source in ipairs({
        { self.locations, "location", t(self, "place_kind", "Place") },
        { self.historical_figures, "historical", "" },
        { self.terms, "term", t(self, "menu_terms", "Terms") },
    }) do
        for _, item in ipairs(source[1] or {}) do
            if present(item.name) and not taken[utils.nameKey(item.name)]
                and (not self.isEntityVisibleAtCurrentPosition or self:isEntityVisibleAtCurrentPosition(item)) then
                table.insert(list, { name = self.getDisplayName and self:getDisplayName(item) or item.name, item = item, kind = source[2], label = source[3],
                    aliases = self.getUnlockedAliases and self:getUnlockedAliases(item) or item.aliases or {} })
            end
        end
    end
    return list
end

-- The choices having every word of `text` in their name, or in one of their other names.
function M.matchChoices(choices, text)
    local words = {}
    for word in fold(text):gmatch("%S+") do table.insert(words, word) end
    local function has_all(name)
        for _, word in ipairs(words) do if not name:find(word, 1, true) then return false end end
        return true
    end
    local first, second = {}, {}
    for _, choice in ipairs(choices) do
        choice.found_by = nil
        if has_all(fold(choice.name)) then
            table.insert(first, choice)
        else
            for _, alias in ipairs(choice.aliases) do
                if type(alias) == "string" and has_all(fold(alias)) then
                    choice.found_by = alias
                    table.insert(second, choice)
                    break
                end
            end
        end
    end
    for _, choice in ipairs(second) do table.insert(first, choice) end
    return first
end

function M:chooseByName(title, choices, on_pick, on_cancel)
    local ask, show
    show = function(list)
        local items = { { text = t(self, "graph_search_again", "Type a name…"), separator = true, bold = true } }
        local menu
        local function close()
            if self.active_graph_pick then UIManager:close(self.active_graph_pick) end
            self.active_graph_pick = nil
        end
        items[1].callback = function() close() ask("") end
        for _, choice in ipairs(list) do
            table.insert(items, { text = choice.name, mandatory = short(choice.found_by or choice.label or "", 50), callback = function()
                close()
                on_pick(choice)
            end })
        end
        menu = require("ui/widget/menu"):new{
            title = title, item_table = items, modal = true, is_borderless = true, is_popout = false, title_bar_fm_style = true,
            close_callback = function() self.active_graph_pick = nil end,
        }
        self.active_graph_pick = menu
        UIManager:show(menu)
    end
    ask = function(before)
        local dialog
        local function button(text, work, default)
            return { text = text, is_enter_default = default, callback = function()
                local typed = dialog:getInputText() or ""
                UIManager:close(dialog)
                work(typed)
            end }
        end
        dialog = require("ui/widget/inputdialog"):new{
            modal = true, title = title, input = before, allow_newline = false,
            input_hint = t(self, "graph_search_hint", "A part of the name or of another name"),
            buttons = { {
                button(t(self, "cancel", "Cancel"), function() if on_cancel then on_cancel() end end),
                button(t(self, "graph_search_all", "See everybody"), function() show(choices) end),
                button(t(self, "search", "Search"), function(typed)
                    local found = M.matchChoices(choices, typed)
                    if #found == 0 then
                        ask(typed)
                        say(t(self, "graph_search_none", "Nobody and nothing known here has “%s” in a name."):format(typed))
                    else
                        show(found)
                    end
                end, true),
            } },
        }
        UIManager:show(dialog)
        if dialog.onShowKeyboard then dialog:onShowKeyboard() end
    end
    ask("")
end

function M:showAddRelationshipDialog(character, person, graph, ctx, store, opts)
    local choices = choices_of(self, { person = person, graph = graph, ctx = ctx, store = store })
    if #choices == 0 then
        say(t(self, "graph_need_other_person", "Add another visible character before creating a relationship."), 3)
        return
    end
    self:chooseByName(t(self, "graph_pick_person", "Related character"), choices, function(choice)
        self:showRelationshipTypeDialog(character, person, graph.people[choice.person.id], graph, ctx, store, opts)
    end, function() self:showCharacterRelationships(character, opts) end)
end

-- ── "Link with…" ────────────────────────────────────────────────────────────

-- The sentences of `text` that have one of `names` in them
local function sentences_naming(text, names, out)
    text = tostring(text or ""):gsub("(%S%S%S[%.!%?])%s+", "%1\n")
    for sentence in text:gmatch("[^\n]+") do
        local padded = " " .. fold(sentence):gsub("[%p]", " ") .. " "
        for _, name in ipairs(names) do
            if padded:find(" " .. name .. " ", 1, true) then
                if not out[sentence] then
                    out[sentence] = true
                    table.insert(out, sentence)
                end
                break
            end
        end
    end
end

-- Full names, and the other names nobody else has
local function names_of(choice, choices)
    local owners = {}
    for _, one in ipairs(choices) do
        local seen = {}
        for _, alias in ipairs(one.aliases) do
            local key = type(alias) == "string" and fold(alias) or ""
            if not seen[key] then seen[key], owners[key] = true, (owners[key] or 0) + 1 end
        end
    end
    local function plain(name) return (fold(name):gsub("[%p]", " ")) end
    local names = { plain(choice.name) }
    for _, alias in ipairs(choice.aliases) do
        if type(alias) == "string" and #alias >= 4 and (owners[fold(alias)] or 0) <= 1 then table.insert(names, plain(alias)) end
    end
    return names
end

-- A person and a place, a term…: what their two sheets say of each other, as the reader sees them here
function M:showLinkWithEntry(at, choice, choices)
    local Sheet = require(plugin_path .. "xray_sheet")
    local view = at.store:resolvePersonAt(at.person, at.ctx) or at.person
    local sheet = self:findBookCharacterForPerson(at.person) or GraphUI.characterFromGraphPerson(view)
    local said = {}
    local function read(entity, kind, names)
        for _, field in ipairs(Sheet.fieldsFor(self, entity, kind)) do
            local found = {}
            sentences_naming(field.value, names, found)
            for _, sentence in ipairs(found) do
                -- "BORN: 1291, Naples" needs its label, a sentence does not
                table.insert(said, field.linkable and sentence or field.label .. " : " .. sentence)
            end
        end
    end
    read(sheet, "character", names_of(choice, choices))
    read(choice.item, choice.kind, names_of({ name = view.name, aliases = view.aliases or {} }, choices))

    local dialog
    local function button(text, work)
        return { text = text, callback = function()
            UIManager:close(dialog)
            if work then work() end
        end }
    end
    dialog = TextDialog.show{
        title = t(self, "link_edit_title", "%s and %s"):format(at.person.name or "?", choice.name),
        text = #said > 0 and table.concat(said, "\n\n")
            or t(self, "graph_entry_nothing", "Their two sheets do not speak of each other at this point."),
        buttons = {
            { button(short(choice.name, 40), function()
                local open = choice.kind == "location" and self.showLocationDetails or choice.kind == "term" and self.showTermDetails or self.showHistoricalFigureDetails
                if open then open(self, choice.item) end
            end), button(t(self, "graph_which_other", "Somebody else…"), function() self:askLinkWith(at.character, at.opts) end) },
            { button(t(self, "close", "Close")) },
        },
    }
    return dialog
end

function M:showLinkBetween(at, other)
    local graph, ctx, store = at.graph, at.ctx, at.store
    local entries = entries_of(store:listRelations(graph, at.person.id, ctx), other.id)
    if #entries > 0 then return self:showRelationDetails(at, other, entries, true) end

    local path = store:linkPath(graph, at.person.id, other.id, ctx)
    local parts = { t(self, "graph_no_direct_link", "No direct link between them is known at this point.") }
    if path then
        local names, steps = {}, {}
        for i, id in ipairs(path) do names[i] = graph.people[id].name end
        for i = 1, #path - 1 do
            local one, two = graph.people[path[i]], graph.people[path[i + 1]]
            local entry = entries_of(store:listRelations(graph, one.id, ctx), two.id)[1]
            steps[i] = "• " .. (entry and M.relationPhrases(self, one, two, entry)[1] or names[i] .. " — " .. names[i + 1])
        end
        table.insert(parts, t(self, "graph_link_through", "They are linked through others:") .. "\n" .. table.concat(names, " → "))
        table.insert(parts, table.concat(steps, "\n"))
    end
    local dialog
    local function button(text, work)
        return { text = text, callback = function()
            UIManager:close(dialog)
            if work then work() end
        end }
    end
    dialog = TextDialog.show{
        title = t(self, "link_edit_title", "%s and %s"):format(at.person.name or "?", other.name or "?"),
        text = table.concat(parts, "\n\n"),
        buttons = {
            { button(t(self, "graph_add_relation", "Add relationship…"), function()
                self:showRelationshipTypeDialog(at.character, at.person, other, graph, ctx, store, at.opts)
            end), button(t(self, "graph_search_link_ai", "Look for it in the book (AI)"), function()
                self:fixWithAI(at.character, { other = other, on_done = function() self:showCharacterRelationships(at.character, at.opts) end })
            end) },
            { button(short(other.name or "?", 40), function() open_sheet(self, other, ctx, store, at.opts) end),
              button(t(self, "graph_which_other", "Somebody else…"), function() self:askLinkWith(at.character, at.opts) end) },
            { button(t(self, "close", "Close")) },
        },
    }
    return dialog
end

function M:askLinkWith(character, opts)
    local person, graph, ctx, store = self:ensureSeriesGraphPerson(character)
    if not person then return say(t(self, "graph_no_person", "This character is not in the series graph yet."), 3) end
    local at = { character = character, person = person, graph = graph, ctx = ctx, store = store, opts = opts }
    local choices = choices_of(self, at, true)
    self:chooseByName(t(self, "graph_which_link_of", "%s: link with…"):format(person.name or "?"), choices, function(choice)
        if choice.item then return self:showLinkWithEntry(at, choice, choices) end
        self:showLinkBetween(at, graph.people[choice.person.id])
    end)
end

return M
