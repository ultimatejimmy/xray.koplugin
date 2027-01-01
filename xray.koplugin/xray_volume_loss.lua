-- What a book's analysis lost between two saves, and what an earlier copy can give back.
--
-- Entries are compared by name, not counted: new ones must not hide the loss of old ones. An entry
-- the reader deleted, merged or renamed is not lost.
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local utils = require(plugin_path .. "xray_utils")

local M = {}

local CATEGORIES = { "characters", "historical_figures", "locations", "terms", "timeline" }
M.CATEGORIES = CATEGORIES

-- The reader is told from this many entries on; a copy is kept for fewer.
local TELL, KEEP = 5, 2
-- Texts, quotes and links inside the entries
local DETAILS_MIN, DETAILS_LEFT = 60, 0.7

local function title_of(category, item)
    return category == "timeline" and item.chapter or item.name
end

local function size(list) return type(list) == "table" and #list or 0 end

-- The chapter titles this volume has events or scan marks for
local function chapters_of(data)
    local titles = {}
    for _, event in ipairs(data.timeline or {}) do
        if type(event) == "table" and event.source ~= "series_prior" and type(event.chapter) == "string" then titles[event.chapter] = true end
    end
    for mark in pairs(type(data.chapters_fetched) == "table" and data.chapters_fetched or {}) do
        titles[tostring(mark):gsub("_%-?%d+$", "")] = true
    end
    return titles
end

-- Whether this volume itself says something of the entry. Older versions did not always mark the
-- copies made from earlier volumes, whose history then comes from the chapters of another book.
local function is_own(item, chapters)
    if type(item) ~= "table" then return false end
    if item.user_edits or item.name_backup then return true end
    if item.source == "series_prior" then return false end
    if (item.from_series or item.is_series) and item.source_book then
        local from = type(item.visible_from) == "table" and item.visible_from or {}
        if from.chapter_index ~= nil or size(item.states) > 0 then return true end
        for _, moment in ipairs(item.history or {}) do
            if type(moment) == "table" and moment.chapter and chapters[moment.chapter] then return true end
        end
        return false
    end
    return true
end

local function details(data)
    local count, chapters = 0, chapters_of(data)
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(data[category] or {}) do
            if is_own(item, chapters) then count = count + size(item.states) + size(item.history) + size(item.quotes) end
        end
    end
    for _, links in pairs(type(data.chapter_relations) == "table" and data.chapter_relations or {}) do count = count + size(links) end
    return count
end

-- { details = n, names = { characters = { "Anna Reed", ... }, ... } }
function M.outline(data)
    local outline, chapters = { details = details(data), names = {} }, chapters_of(data)
    for _, category in ipairs(CATEGORIES) do
        local names = {}
        for _, item in ipairs(data[category] or {}) do
            local title = is_own(item, chapters) and title_of(category, item)
            if type(title) == "string" and title ~= "" then names[#names + 1] = title end
        end
        outline.names[category] = names
    end
    return outline
end

function M.writeOutline(path, outline)
    local lines = { "details\t" .. tostring(outline.details) }
    for _, category in ipairs(CATEGORIES) do
        for _, name in ipairs(outline.names[category] or {}) do
            lines[#lines + 1] = category .. "\t" .. name:gsub("[\r\n\t]+", " ")
        end
    end
    local f = io.open(path, "w")
    if not f then return false end
    f:write(table.concat(lines, "\n"), "\n")
    f:close()
    return true
end

function M.readOutline(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local outline = { details = 0, names = {} }
    for _, category in ipairs(CATEGORIES) do outline.names[category] = {} end
    for line in f:lines() do
        local kind, value = line:gsub("\r$", ""):match("^([^\t]+)\t(.*)$")
        if kind == "details" then outline.details = tonumber(value) or 0
        elseif outline.names[kind] then table.insert(outline.names[kind], value) end
    end
    f:close()
    return outline
end

-- Every name under which `data` still has an entry of its own, or knows why it has none. A copy
-- from an earlier volume does not count: it holds nothing of what this volume tells.
local function accounted(data)
    local known, chapters = {}, chapters_of(data)
    local function add(category, name)
        if type(name) == "string" and name ~= "" then known[category .. "|" .. utils.nameKey(name)] = true end
    end
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(data[category] or {}) do
            if is_own(item, chapters) then
                add(category, title_of(category, item))
                for _, list in ipairs({ item.aliases or {}, item.match_names or {}, item.rejected_aliases or {} }) do
                    for _, name in ipairs(list) do add(category, name) end
                end
                if type(item.name_backup) == "table" then add(category, item.name_backup.name) end
                for _, old in ipairs(type(item.name_history) == "table" and item.name_history or {}) do
                    add(category, type(old) == "table" and old.name or old)
                end
            end
        end
    end
    for _, gone in ipairs(type(data.deleted_entities) == "table" and data.deleted_entities or {}) do add(tostring(gone.category), gone.name) end
    for _, merge in ipairs(type(data.entity_merges) == "table" and data.entity_merges or {}) do
        add(merge.category or "characters", merge.removed)
        add(merge.category or "characters", merge.keep)
    end
    for _, choice in ipairs(type(data.deleted_timeline) == "table" and data.deleted_timeline or {}) do
        add("timeline", type(choice) == "table" and choice.chapter or choice)
    end
    return known
end

-- Names still listed, but only as a copy from an earlier volume
local function listed_as_copy(data)
    local names, chapters = {}, chapters_of(data)
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(category ~= "timeline" and data[category] or {}) do
            if type(item) == "table" and type(item.name) == "string" and not is_own(item, chapters) then
                names[category .. "|" .. utils.nameKey(item.name)] = true
            end
        end
    end
    return names
end

-- `before` is an outline. Returns nil when nothing is missing, or
-- { names = { characters = {...} }, total, faded, faded_total, details = true|nil, tell = true|nil }
-- `faded`: entries still listed, that lost what this volume said of them.
function M.compare(before, data)
    local known, copies = accounted(data), listed_as_copy(data)
    local loss = { names = {}, total = 0, faded = {}, faded_total = 0 }
    for _, category in ipairs(CATEGORIES) do
        for _, name in ipairs(before.names[category] or {}) do
            local key = category .. "|" .. utils.nameKey(name)
            if not known[key] then
                local target, count = loss.names, "total"
                if copies[key] then target, count = loss.faded, "faded_total" end
                target[category] = target[category] or {}
                table.insert(target[category], name)
                loss[count] = loss[count] + 1
            end
        end
    end
    if before.details >= DETAILS_MIN and details(data) < before.details * DETAILS_LEFT then loss.details = true end
    local all = loss.total + loss.faded_total
    if all < KEEP and not loss.details then return nil end
    loss.tell = all >= TELL or loss.details or nil
    return loss
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do
        if type(key) ~= "string" or key:sub(1, 1) ~= "_" then out[key] = copy(item) end
    end
    return out
end
M.copy = copy

-- Some old entries only know their chapter through their history. Without it they would show from
-- the first page. Returns false when the place cannot be found.
local function give_place(item, places)
    local from = type(item.visible_from) == "table" and item.visible_from or {}
    if from.chapter_index then return true end
    local first
    local function consider(chapter, page)
        if chapter and (not first or chapter < first.chapter_index) then first = { chapter_index = chapter, page_hint = page } end
    end
    for _, state in ipairs(item.states or {}) do consider(tonumber(state.chapter_index), tonumber(state.page_hint)) end
    for _, moment in ipairs(item.history or {}) do
        if type(moment) == "table" then consider(places[moment.chapter or ""], tonumber(moment.page)) end
    end
    if first then item.visible_from = first end
    return first ~= nil
end

-- What `earlier` has and `data` lacks, as copies: { characters = {...}, ..., relations, chapters,
-- total, faded = { characters = {...} }, faded_total }
function M.missing(earlier, data)
    local known, chapters, earlier_chapters = accounted(data), chapters_of(data), chapters_of(earlier)
    -- Known here only as the alias of somebody from an earlier volume: it would come back twice
    for _, category in ipairs(CATEGORIES) do
        for _, item in ipairs(data[category] or {}) do
            if type(item) == "table" and not is_own(item, chapters) then
                for _, alias in ipairs(item.aliases or {}) do
                    if type(alias) == "string" and utils.nameKey(alias) ~= utils.nameKey(item.name) then known[category .. "|" .. utils.nameKey(alias)] = true end
                end
            end
        end
    end
    local places = {}
    for _, event in ipairs(earlier.timeline or {}) do
        if type(event) == "table" and event.source ~= "series_prior" and event.chapter then places[event.chapter] = tonumber(event.chapter_index) end
    end
    local copies = listed_as_copy(data)
    local out = { total = 0, faded = {}, faded_total = 0, relations = {}, narratives = {}, chapters = {} }
    for _, category in ipairs(CATEGORIES) do
        out[category], out.faded[category] = {}, {}
        for _, item in ipairs(earlier[category] or {}) do
            local title = is_own(item, earlier_chapters) and title_of(category, item)
            local key = type(title) == "string" and category .. "|" .. utils.nameKey(title)
            if key and title ~= "" and not known[key] then
                known[key] = true
                local back = copy(item)
                -- A copy from an earlier volume with no place here could tell too much: it stays out
                if category == "timeline" or give_place(back, places) or not back.source_book then
                    if copies[key] then
                        table.insert(out.faded[category], back)
                        out.faded_total = out.faded_total + 1
                    else
                        table.insert(out[category], back)
                        out.total = out.total + 1
                    end
                end
            end
        end
    end
    for field, target in pairs({ chapter_relations = out.relations, chapter_narratives = out.narratives }) do
        local now = type(data[field]) == "table" and data[field] or {}
        for key, value in pairs(type(earlier[field]) == "table" and earlier[field] or {}) do
            local held = now[key]
            if held == nil or (type(held) == "table" and next(held) == nil and type(value) == "table" and next(value) ~= nil) then target[key] = copy(value) end
        end
    end
    local fetched = type(data.chapters_fetched) == "table" and data.chapters_fetched or {}
    for key, value in pairs(type(earlier.chapters_fetched) == "table" and earlier.chapters_fetched or {}) do
        if value and not fetched[key] then out.chapters[key] = value end
    end
    return out
end

-- Put `missing` into the lists of `data`. With `with_faded`, an entry that is still listed gets
-- back what this volume said of it: it takes the place of the copy an earlier volume left.
function M.putBack(missing, data, with_faded)
    local chapters = chapters_of(data)
    for _, category in ipairs(CATEGORIES) do
        local list = data[category] or {}
        data[category] = list
        local place = {}
        for i, item in ipairs(list) do
            if type(item) == "table" and not is_own(item, chapters) and category ~= "timeline" then place[utils.nameKey(item.name)] = i end
        end
        for _, item in ipairs(missing[category]) do table.insert(list, item) end
        for _, item in ipairs(with_faded and missing.faded[category] or {}) do
            local i = place[utils.nameKey(item.name)]
            if i then
                item.graph_id = list[i].graph_id or item.graph_id
                list[i] = item
            else
                table.insert(list, item)
            end
        end
    end
    for field, source in pairs({ chapter_relations = missing.relations, chapter_narratives = missing.narratives, chapters_fetched = missing.chapters }) do
        if next(source) ~= nil then
            data[field] = data[field] or {}
            for key, value in pairs(source) do data[field][key] = value end
        end
    end
end

-- Put a whole earlier version in the place of this book's own analysis. The copies of earlier
-- volumes stay, except those the version has an entry for.
function M.replaceWith(earlier, data)
    local fresh, chapters, earlier_chapters = copy(earlier), chapters_of(data), chapters_of(earlier)
    for _, category in ipairs(CATEGORIES) do
        local names, list = {}, {}
        for _, item in ipairs(fresh[category] or {}) do
            if is_own(item, earlier_chapters) then
                table.insert(list, item)
                local title = title_of(category, item)
                if type(title) == "string" then names[utils.nameKey(title)] = true end
            end
        end
        for _, item in ipairs(data[category] or {}) do
            local title = type(item) == "table" and title_of(category, item)
            if type(item) == "table" and not is_own(item, chapters) and not (type(title) == "string" and names[utils.nameKey(title)]) then table.insert(list, item) end
        end
        data[category] = list
    end
    for _, field in ipairs({ "chapter_relations", "chapter_narratives", "chapters_fetched", "chapters_enriched", "deleted_entities",
        "deleted_timeline", "entity_merges", "last_fetch_page", "last_fetch_xpointer" }) do
        data[field] = fresh[field]
    end
end

return M
