--[[
    xray_reader_words.lua
    What the reader decides about the words underlined in the text. No AI request.

    said:  the reader selected a word and chose its sheet (or had it written by the AI). The word
           becomes one of the other names of that entry, so it is underlined everywhere.
    quiet: the reader does not want a word underlined, for people, places or terms. It leaves the
           other names of the entry when it was one of them, and can be brought back from the sheet.

    Kept with the corrections of the series, or in the book when it has none:
        { kind = "said" | "quiet", name = word, field = "person" | "location" | "term",
          other = name of the entry, had_alias = true (quiet), book_index (said) }
    They are applied again each time a book is loaded, as scans and other volumes write the names too.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")
local Store = require(plugin_path .. "xray_correction_store")

local M = {}

local MIN_LENGTH, MAX_LENGTH = 3, 80
local GROUP_OF = { character = "person", historical_figure = "person", historical = "person", location = "location", term = "term" }
local LISTS = {
    { "characters", "character", "person" },
    { "historical_figures", "historical_figure", "person" },
    { "locations", "location", "location" },
    { "terms", "term", "term" },
}

-- nameKey knows capitals without accents only
local function key_of(word)
    return utils.nameKey(utils:utf8Lower(tostring(word or "")))
end

-- —— Where decisions are kept ————————————————————————————————————————

local function slug_of(plugin)
    local ctx = plugin.getSeriesGraphContext and plugin:getSeriesGraphContext()
    local slug = ctx and ctx.slug or (plugin.book_data and plugin.book_data.series_slug)
    return type(slug) == "string" and slug ~= "" and slug or nil
end

local function entries(plugin)
    local slug = slug_of(plugin)
    return slug and Store.load(slug) or plugin.book_data and plugin.book_data.reader_words or {}
end

local function forget(plugin, kind, word, group)
    local list, slug, found = entries(plugin), slug_of(plugin), false
    for i = #list, 1, -1 do
        local entry = list[i]
        if entry.kind == kind and entry.field == group and key_of(entry.name) == key_of(word) then
            table.remove(list, i)
            found = true
        end
    end
    if found and slug then Store.save(slug, list) end
end

local function remember(plugin, entry)
    entry.at = os.time()
    forget(plugin, entry.kind, entry.name, entry.field)
    local slug = slug_of(plugin)
    if slug then return Store.add(slug, entry) end
    if not plugin.book_data then return end
    plugin.book_data.reader_words = plugin.book_data.reader_words or {}
    table.insert(plugin.book_data.reader_words, entry)
end

local function find_quiet(plugin, word, group)
    for _, entry in ipairs(entries(plugin)) do
        if entry.kind == "quiet" and entry.field == group and key_of(entry.name) == word then return entry end
    end
end

-- —— Names ——————————————————————————————————————————————————————————

local function alias_at(item, word)
    for i, alias in ipairs(type(item.aliases) == "table" and item.aliases or {}) do
        if key_of(alias) == word then return i end
    end
end

local function is_name_of(item, word)
    return key_of(item.name) == word or alias_at(item, word) ~= nil
end

local function add_alias(item, text)
    if is_name_of(item, key_of(text)) then return false end
    item.aliases = type(item.aliases) == "table" and item.aliases or {}
    table.insert(item.aliases, text)
    item._norm_name, item._norm_aliases = nil, nil
    return true
end

local function drop_alias(item, word)
    local dropped = false
    while alias_at(item, word) do
        table.remove(item.aliases, alias_at(item, word))
        dropped = true
    end
    if dropped then item._norm_name, item._norm_aliases = nil, nil end
    return dropped
end

local EDGES = { "%s", "%p", "\194\160", "\194\171", "\194\187", "\226\128[\144-\191]" }

-- "« d’Anna, »" is "Anna"
local function clean(text)
    text = tostring(text or ""):gsub("\194\173", ""):gsub("\194\160", " "):gsub("%s+", " ")
    local before
    repeat
        before = text
        for _, edge in ipairs(EDGES) do text = text:gsub("^" .. edge, ""):gsub(edge .. "$", "") end
        text = text:gsub("^[dlDL]'", ""):gsub("^[dlDL]\226\128\153", ""):gsub("'s$", ""):gsub("\226\128\153s$", "")
    until text == before
    return #text >= MIN_LENGTH and #text <= MAX_LENGTH and text or nil
end

-- The entry of the lists that a sheet shows, with its kind and the name of its list
local function stored(plugin, entity, group)
    for _, one in ipairs(LISTS) do
        for _, item in ipairs(plugin[one[1]] or {}) do
            if item == entity then return item, one[2], one[1] end
        end
    end
    for _, one in ipairs(group and LISTS or {}) do
        for _, item in ipairs(one[3] == group and plugin[one[1]] or {}) do
            if entity.name and item.name == entity.name then return item, one[2], one[1] end
        end
    end
end

-- Whether the word can also mean another entry, or is a title that names nobody
local function is_shared(plugin, word, item, group)
    if group == "person" and utils:isTitleAlone(word) then return true end
    local single = not word:find(" ", 1, true)
    for _, one in ipairs(LISTS) do
        for _, other in ipairs(plugin[one[1]] or {}) do
            if other ~= item and not (group == "person" and one[3] == "person" and key_of(other.name) == key_of(item.name)) then
                if is_name_of(other, word) then return true end
                if single and group == "person" and one[3] == "person" and (" " .. key_of(other.name):gsub("[%-']", " ") .. " "):find(" " .. word .. " ", 1, true) then
                    return true
                end
            end
        end
    end
    return false
end

-- —— Applied when a book is loaded ————————————————————————————————————

function M.applyToBook(data)
    if type(data) ~= "table" then return end
    local slug = data.series_slug
    local list = type(slug) == "string" and slug ~= "" and Store.load(slug) or data.reader_words or {}
    for _, entry in ipairs(list) do
        if entry.kind == "said" or (entry.kind == "quiet" and entry.had_alias) then
            local word, owner = key_of(entry.name), key_of(entry.other)
            -- A name learnt in a later volume says nothing in an earlier one
            local reached = (tonumber(data.series_index) or 1) >= (tonumber(entry.book_index) or 1)
            for _, one in ipairs(LISTS) do
                for _, item in ipairs(one[3] == entry.field and data[one[1]] or {}) do
                    if type(item) == "table" and key_of(item.name) == owner then
                        if entry.kind == "quiet" then drop_alias(item, word) elseif reached then add_alias(item, entry.name) end
                    end
                end
            end
        end
    end
end

-- —— Drawing ————————————————————————————————————————————————————————

-- What is left of the matches of a page. The same list when there is nothing to leave out
function M.filter(plugin, matches)
    local words
    for _, entry in ipairs(entries(plugin)) do
        if entry.kind == "quiet" then
            words = words or {}
            words[tostring(entry.field) .. "|" .. key_of(entry.name)] = true
        end
    end
    if not words then return matches end
    local kept = {}
    for _, match in ipairs(matches) do
        if not words[tostring(GROUP_OF[match.category]) .. "|" .. key_of(match.matched_text)] then kept[#kept + 1] = match end
    end
    return kept
end

local function is_found(plugin, word, group)
    for _, match in ipairs(plugin.entity_xp_matches or {}) do
        if GROUP_OF[match.category] == group and key_of(match.matched_text) == word then return true end
    end
    return false
end

-- Kept answers about names and pages are out of date
local function redraw(plugin)
    for _, key in ipairs({ "_entity_box_cache_sig", "_entity_underline_page_stash", "_visibility_cache", "_entity_name_index", "_bare_name_index",
        "_bare_claims", "_full_names", "_first_pages", "_sheet_mention_indexes" }) do plugin[key] = nil end
end

local function names_changed(plugin, list_name)
    if plugin.afterEntriesChanged then plugin:afterEntriesChanged(list_name, true) end
    if plugin.scheduleCompanionSync then pcall(function() plugin:scheduleCompanionSync() end) end
end

local function note(plugin, text)
    if plugin.log then plugin:log("XRayPlugin: " .. text) end
end

-- The words the reader selected in the text, as they are written there
function M.selected(plugin)
    local out = {}
    for _, entry in ipairs(entries(plugin)) do if entry.kind == "said" and type(entry.name) == "string" then out[#out + 1] = entry.name end end
    return out
end

-- —— Decisions ——————————————————————————————————————————————————————

-- This place only: the word means something else elsewhere
local function bind_here(plugin, text, item, kind, opts)
    opts = opts or {}
    if GROUP_OF[kind] == "person" then
        if plugin.saveMentionBinding then plugin:saveMentionBinding(text, item, opts) end
        return
    end
    local data, start_xp = plugin.book_data, opts.start_xp or opts.pos0
    if not data or not start_xp then return end
    local page = tonumber(opts.page) or plugin.getCurrentDocPage and plugin:getCurrentDocPage()
    data.mention_bindings = data.mention_bindings or {}
    table.insert(data.mention_bindings, { text = text, page = page, start_xp = start_xp, end_xp = opts.end_xp or opts.pos1, chosen = item.name, category = kind })
    if plugin._retargetEntityMentionOnPage then
        pcall(function() plugin:_retargetEntityMentionOnPage(text, item.name, page, { start_xp = start_xp }, kind) end)
    end
    if plugin.saveCurrentBookCache then plugin:saveCurrentBookCache(data) end
end

-- The reader said that `text` means this entry. Returns true, or false and "shared" when the word
-- could mean others too: only this place is changed then.
-- opts.no_search: the caller looks through the book for the names of the entry itself
function M.choose(plugin, text, entity, kind, opts)
    opts = opts or {}
    local name, group = clean(text), GROUP_OF[kind]
    if not name or not group or type(entity) ~= "table" then return false end
    local item, item_kind, list_name = stored(plugin, entity, group)
    if not item then return false end
    local word = key_of(name)
    if not is_name_of(item, word) and is_shared(plugin, word, item, group) then
        bind_here(plugin, text, item, item_kind, opts)
        return false, "shared"
    end
    if find_quiet(plugin, word, group) then forget(plugin, "quiet", word, group) end
    if add_alias(item, name) then
        remember(plugin, { kind = "said", name = name, field = group, other = item.name,
            book_index = tonumber(plugin.book_data and (plugin.book_data.series_index or plugin.book_data.book_index)) })
        note(plugin, "'" .. name .. "' is now a name of '" .. tostring(item.name) .. "'")
        names_changed(plugin, list_name)
    end
    redraw(plugin)
    if not opts.no_search and not is_found(plugin, word, group) and plugin.addEntityToUnderlines then
        plugin:addEntityToUnderlines(item, item_kind, name)
    end
    return true
end

-- The sheet opened at once for the selected word. A proper name becomes one of its names, as if it had been
-- chosen from a list; the sheet can take it back.
function M.opened(plugin, text, entity, kind, opts)
    local name, group = clean(text), GROUP_OF[kind]
    local item = name and group and type(entity) == "table" and stored(plugin, entity, group)
    if not item then return end
    local word = key_of(name)
    if is_name_of(item, word) then return M.ensure(plugin, text, entity, kind) end
    if group == "term" or utils:utf8Lower(name) == name or find_quiet(plugin, word, group) or is_found(plugin, word, group) then return end
    M.choose(plugin, text, entity, kind, opts)
end

-- The word is a name of this entry already, and was never looked for in the book
function M.ensure(plugin, text, entity, kind)
    local name, group = clean(text), GROUP_OF[kind]
    local item, item_kind
    if name and group and type(entity) == "table" then item, item_kind = stored(plugin, entity, group) end
    if not item or not plugin.entity_xp_matches or not plugin.addEntityToUnderlines then return end
    local word = key_of(name)
    if is_name_of(item, word) and not find_quiet(plugin, word, group) and not is_found(plugin, word, group) then
        -- A name already, written otherwise in the book: kept for the next search of the whole book
        if item.name ~= name then
            remember(plugin, { kind = "said", name = name, field = group, other = item.name,
                book_index = tonumber(plugin.book_data and (plugin.book_data.series_index or plugin.book_data.book_index)) })
        end
        plugin:addEntityToUnderlines(item, item_kind, name)
    end
end

-- Who is on the page and in the chapter, for the website
local function tell_companion(plugin)
    if plugin.companionNamesChanged then pcall(function() plugin:companionNamesChanged() end) end
end

function M.stop(plugin, text, entity, kind)
    local name, group = clean(text), GROUP_OF[kind]
    if not name or not group then return false end
    local item, _, list_name = stored(plugin, entity, group)
    if not item then return false end
    local word = key_of(name)
    local had_alias = alias_at(item, word) and item.aliases[alias_at(item, word)] or nil
    forget(plugin, "said", word, group)
    remember(plugin, { kind = "quiet", name = had_alias or name, field = group, other = item.name, had_alias = had_alias and true or nil })
    note(plugin, "'" .. name .. "' is no longer underlined")
    if had_alias then
        drop_alias(item, word)
        if plugin.dropWordUnderlines then plugin:dropWordUnderlines(word, item.name, group, key_of) end
    end
    names_changed(plugin, list_name)
    redraw(plugin)
    tell_companion(plugin)
    return true
end

function M.again(plugin, quiet, entity, kind)
    local group = GROUP_OF[kind]
    local item, item_kind, list_name = stored(plugin, entity, group)
    if not item then return end
    local restored = false
    for _, entry in ipairs(quiet) do
        forget(plugin, "quiet", entry.name, group)
        if entry.had_alias and key_of(entry.other) == key_of(item.name) then
            if add_alias(item, entry.name) then restored = true end
        end
        note(plugin, "'" .. entry.name .. "' is underlined again")
    end
    names_changed(plugin, list_name)
    redraw(plugin)
    tell_companion(plugin)
    if restored and plugin.addEntityToUnderlines then plugin:addEntityToUnderlines(item, item_kind) end
end

-- —— On a sheet ——————————————————————————————————————————————————————

local function text_of(plugin, id, fallback, word)
    local text = plugin.loc and plugin.loc.t and plugin.loc:t(id)
    if not text or text == "" or text == id then text = fallback end
    return (text:gsub("%%s", function() return word end))
end

-- { label, callback } for the sheet of an entry, nil when there is nothing to offer.
function M.button(plugin, entity, kind, opts, close)
    if not plugin or type(entity) ~= "table" or entity.is_timeline or entity.is_conversion then return nil end
    local item, item_kind = stored(plugin, entity, GROUP_OF[kind])
    if not item then return nil end
    local group = GROUP_OF[item_kind]
    local name = opts and opts.source == "in_text" and clean(opts.lookup_text) or nil
    local word = name and key_of(name)
    local function offer(id, fallback, shown, work)
        shown = utils:getTruncatedText(shown, 30)
        return { label = text_of(plugin, id, fallback, shown), callback = function()
            close()
            local message, message_fallback = work()
            if plugin.refreshEntityUnderlinesAfterSheet then plugin:refreshEntityUnderlinesAfterSheet() end
            require("ui/uimanager"):show(require("ui/widget/infomessage"):new{ text = text_of(plugin, message, message_fallback, shown), timeout = 4 })
        end }
    end

    local quiet, shown = {}, {}
    for _, entry in ipairs(entries(plugin)) do
        local key = key_of(entry.name)
        if entry.kind == "quiet" and entry.field == group
            and (key == word or not word and (key_of(entry.other) == key_of(item.name) or is_name_of(item, key))) then
            quiet[#quiet + 1], shown[#shown + 1] = entry, entry.name
        end
    end
    if #quiet > 0 then
        return offer("underline_word_again", "Underline “%s” again", table.concat(shown, ", "), function()
            M.again(plugin, quiet, item, item_kind)
            return "underline_word_again_done", "“%s” is underlined again."
        end)
    end
    if not name then return nil end
    if opts.start_xp or is_name_of(item, word) then
        return offer("underline_word_stop", "Do not underline “%s”", name, function()
            M.stop(plugin, name, item, item_kind)
            return "underline_word_stop_done", "“%s” is no longer underlined in this series. This sheet can bring it back."
        end)
    end
    return offer("underline_word_add", "Underline “%s”", name, function()
        local done = M.choose(plugin, name, item, item_kind, opts)
        if done then return "underline_word_add_done", "“%s” is now underlined and opens this sheet." end
        return "underline_word_shared", "“%s” can also mean something else. Only this place will open this sheet."
    end)
end

return M
