--[[
    The safety net of docs/plan-screens.md: what the screens show of every entry of a library, at
    several places of every volume.
    luajit tools/screen_record.lua <library> [--volume=n] [--record=<file>] [--against=<file>] [--where=<difference>]
    Always: the screens of today against xray_reader.lua, in numbers.
    --record keeps what the screens show in a file (private: it holds the texts of the book);
    --against says how many lines changed since such a record.
]]
package.path = "xray.koplugin/?.lua;?.lua;" .. package.path
require("spec/spec_helper")
local Library, Export, Import = require("xray_library"), require("xray_store_export"), require("xray_store_import")
local Horizon, Layout, Rich = require("xray_horizon"), require("xray_page_layout"), require("xray_rich_fields")
local SeriesManager, Reader = require("xray_seriesmanager"), require("xray_reader")
local file, options = nil, {}
for _, value in ipairs(arg) do
    local name, said = value:match("^%-%-(%w+)=(.*)$")
    if name then options[name] = said else file = value end
end
Library.options = { SQ3 = dofile("spec/support/sqlite.lua"), path = file, wal = false }

local fold = Import.fold
local LISTS = { "characters", "historical_figures", "locations", "terms" }
local DETAILS = { "occupation", "physical_traits", "mental_traits", "opinions", "decisive_actions", "birth_date", "birth_place", "death_date", "death_place", "age", "gender" }
local function first_page(chapter) return 1000 * (chapter + 1) end
local function page_of(chapter, at) return math.floor(first_page(chapter) + 100 * at + 0.5) end
local function none(text) return (not text or text == "---") and "" or text end
local function own(text)
    text = none(text)
    if not SeriesManager.hasPriorSection(text) then return fold(text) end
    local mine = SeriesManager.currentBookText(text)
    return mine == text and "" or fold(mine)
end

local function screens(data)
    local plugin = setmetatable({ book_data = data, ai_helper = { settings = { spoiler_setting = "spoiler_free" } } },
        { __index = function(_, key) return Layout[key] or Horizon[key] end })
    function plugin:getChapterPageBounds(chapter) return first_page(chapter), first_page(chapter) + 100 end
    function plugin:getCurrentChapterIndex(page) return math.floor((page or self.page) / 1000) - 1 end
    function plugin:getSpoilerPage() return self.page end
    function plugin:livePageOfHistory(entry) return entry.page_hint or entry.page end
    return plugin
end
local function shown(plugin, item, list, chapter)
    if not plugin:isEntityVisibleAtCurrentPosition(item, chapter, plugin.page) then return nil end
    local role, status = plugin:resolveEntityState(item, chapter, plugin.page)
    local person = list == "characters"
    local whole = none(plugin:resolveDescriptionForPage(item, plugin.page))
    local out = { name = fold(item.name), text = own(whole), role = person and fold(role or "") or "", status = person and fold(status or "alive") or "", aliases = {} }
    for _, one in ipairs(plugin:getUnlockedAliases(item, chapter, plugin.page)) do out.aliases[fold(one)] = true end
    out.whole = whole
    if person then
        local copy = {}
        for key, value in pairs(item) do copy[key] = value end
        Rich.dropUnreached(copy, item, function(gate) return plugin:isPositionGateUnlocked(gate, chapter, plugin.page) end)
        for _, field in ipairs(DETAILS) do
            out[field] = fold(none(copy[field] and plugin:resolveEntityDetail(setmetatable({ [field] = copy[field] }, { __index = item }), field, plugin.page)))
        end
    end
    return out
end
local function door(sheet, list)
    if not sheet then return nil end
    local person = list == "characters"
    local out = { name = fold(sheet.name), text = fold(sheet.text or ""), role = person and fold(sheet.role or "") or "", status = person and fold(sheet.status or "alive") or "", aliases = {} }
    for _, names in ipairs({ sheet.aliases, sheet.hidden }) do for _, one in ipairs(names) do out.aliases[fold(one)] = true end end
    out.sex = sheet.details.sex
    for _, field in ipairs(person and DETAILS or {}) do out[field] = fold(sheet.details[field] or "") end
    return out
end

local books = Library.with(function(store)
    local out = {}
    for _, book in ipairs(store:query({ "id", "number" }, "SELECT id, series_number FROM book ORDER BY series_number")) do
        book.path = store:find("housekeeping", { owner = book.id, key = "path" })[1].value
        book.last = store:query({ "n" }, "SELECT max(number) FROM chapter WHERE story_id=?", book.id .. "#1")[1].n or 0
        out[#out + 1] = book
    end
    return out
end)

local counts, where, lines, asked, known = {}, {}, {}, 0, 0
for v, book in ipairs(books) do
    if not options.volume or tonumber(options.volume) == v then
        for chapter = 0, book.last do
            local at = ({ 0, 0.5, 1 })[chapter % 3 + 1]
            local data = Library.with(function(store)
                return Export.open(store, store:find("book", { id = book.id })[1], { place = { chapter = chapter, at = at }, page_of = page_of }):volume()
            end)
            local plugin = screens(data)
            plugin.page = page_of(chapter, at)
            local place, twice = { chapter = chapter, at = at }, {}
            for _, list in ipairs(LISTS) do for _, item in ipairs(data[list]) do twice[item.entity_id] = (twice[item.entity_id] or 0) + 1 end end
            for _, list in ipairs(LISTS) do
                for i, item in ipairs(data[list]) do
                    -- A third of the entries at each place: all of them are seen within three chapters
                    if (i + math.floor(chapter / 3)) % 3 == 0 then
                        asked = asked + 1
                        local a = shown(plugin, item, list, chapter)
                        if options.record or options.against then
                            local parts = {}
                            for key, value in pairs(a or {}) do
                                if type(value) == "table" then local names = {} for name in pairs(value) do names[#names + 1] = name end table.sort(names) value = table.concat(names, "|") end
                                parts[#parts + 1] = key .. "=" .. value
                            end
                            table.sort(parts)
                            lines[#lines + 1] = (("%d %d %s %s %s"):format(v, chapter, list, item.entity_id, table.concat(parts, "; ")):gsub("%s+", " "))
                        end
                        local sheet = Reader.sheet(book.path, place, item.entity_id)
                        local b = door(sheet, list)
                        local function say(what)
                            if twice[item.entity_id] > 1 then what = what .. " (two sheets)" end
                            counts[what] = counts[what] or {}
                            counts[what][v] = (counts[what][v] or 0) + 1
                            if what == options.where and #where < 12 then
                                where[#where + 1] = ("volume %d chapter %d at %.1f %s"):format(v, chapter, at, item.entity_id)
                            end
                        end
                        if a then known = known + 1 end
                        local first = sheet and sheet.first
                        if first and first.story == book.id .. "#1" and (first.chapter > chapter or first.chapter == chapter and first.at > at) then say("SHOWN TOO EARLY") end
                        -- The word is of a later place, the letter is known already: the screen says it in its own words
                        if a and b and b.gender == "" and b.sex then b.gender = a.gender end
                        if not a and b then say("seen: no -> yes") elseif a and not b then say("seen: yes -> no")
                        elseif a then
                            for key, value in pairs(a) do
                                if key == "aliases" then
                                    for name in pairs(value) do if not b.aliases[name] and name ~= b.name then say("alias missing") end end
                                    for name in pairs(b.aliases) do if not value[name] and name ~= a.name then say("alias more") end end
                                elseif key ~= "whole" and value ~= b[key] then
                                    say(key .. (value == "" and " more" or b[key] == "" and " missing" or " other"))
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end
print(asked .. " entries looked at, " .. known .. " of them shown")
local order = {}
for what in pairs(counts) do order[#order + 1] = what end
table.sort(order)
for _, what in ipairs(order) do
    local line = {}
    for v = 1, #books do line[v] = ("%6d"):format(counts[what][v] or 0) end
    print(table.concat(line) .. "  " .. what)
end
for _, one in ipairs(where) do print("  " .. one) end
if options.against then
    local before, changed = {}, 0
    for line in io.lines(options.against) do before[line] = true end
    for _, line in ipairs(lines) do if before[line] then before[line] = nil else changed = changed + 1 end end
    local gone = 0
    for _ in pairs(before) do gone = gone + 1 end
    print(changed .. " lines new or changed, " .. gone .. " no longer there")
end
if options.record then
    local out = assert(io.open(options.record, "wb"))
    out:write(table.concat(lines, "\n"), "\n")
    out:close()
end
