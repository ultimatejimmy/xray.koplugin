--[[
    Step 7 of docs/plan-implementation.md: today's screens fed by the old files, against the same screens fed
    by the store, at three places of every chapter. Prints numbers only.
    luajit tools/compare_screens.lua <graph file> <volume file> ... [--volume=n] [--where=<difference>]
]]
package.path = "xray.koplugin/?.lua;?.lua;" .. package.path
require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store, Draft, Import, Export = require("xray_store"), require("xray_store_draft"), require("xray_store_import"), require("xray_store_export")
local Horizon, Layout, Rich = require("xray_horizon"), require("xray_page_layout"), require("xray_rich_fields")
local SeriesManager = require("xray_seriesmanager")
local files, only, where = {}, nil, nil
for _, value in ipairs(arg) do
    if value:sub(1, 9) == "--volume=" then only = tonumber(value:sub(10))
    elseif value:sub(1, 8) == "--where=" then where = value:sub(9) else files[#files + 1] = value end
end
local graph = dofile(table.remove(files, 1))
local volumes = {}
for i, path in ipairs(files) do volumes[i] = { data = dofile(path).data } end
table.sort(volumes, function(a, b) return a.data.series_index < b.data.series_index end)
local store, trace = Store.open(":memory:", { SQ3 = SQ3 }), {}
local draft = Draft.new()
local report = Import.run(draft, volumes, { series = "series", graph = graph, trace = trace })
local _, ids = draft:finish():apply(store, report.stories)

local fold = Import.fold
local function first_page(chapter) return 1000 * (chapter + 1) end
local function own(text)
    if not text or text == "---" then return "" end
    if not SeriesManager.hasPriorSection(text) then return fold(text) end
    local mine = SeriesManager.currentBookText(text)
    return mine == text and "" or fold(mine)
end
local function today(data, places)
    local plugin = setmetatable({ book_data = data, ai_helper = { settings = { spoiler_setting = "spoiler_free" } } },
        { __index = function(_, key) return Layout[key] or Horizon[key] end })
    function plugin:getChapterPageBounds(chapter) return first_page(chapter), first_page(chapter) + 100 end
    function plugin:getCurrentChapterIndex(page) return math.floor((page or self.page) / 1000) - 1 end
    function plugin:getSpoilerPage() return self.page end
    function plugin:livePageOfHistory(entry)
        local chapter = tonumber(entry.chapter_index) or places.by_title[fold(entry.chapter)] or (places:of(entry) or {}).chapter
        if not chapter then return first_page(places.last) + 100 end
        return self:livePage(entry.page_hint or entry.page, chapter, entry.ch_start_page, entry.ch_end_page)
    end
    return plugin
end
local DETAILS = { "occupation", "physical_traits", "mental_traits", "opinions", "decisive_actions", "first_mention",
    "birth_date", "birth_place", "death_date", "death_place", "age", "gender" }
local function shown(plugin, item, list, chapter)
    if not item then return nil end
    if not plugin:isEntityVisibleAtCurrentPosition(item, chapter, plugin.page) then return { seen = false } end
    local role, status = plugin:resolveEntityState(item, chapter, plugin.page)
    local out = { seen = true, name = fold(item.name), text = own(plugin:resolveDescriptionForPage(item, plugin.page)),
        role = list == "characters" and fold(role or "") or "", status = list == "characters" and fold(status or "alive") or "" }
    local names = {}
    for _, one in ipairs(plugin:getUnlockedAliases(item, chapter, plugin.page)) do names[fold(one)] = true end
    out.aliases = names
    if list == "characters" then
        local copy = {}
        for key, value in pairs(item) do copy[key] = value end
        Rich.dropUnreached(copy, item, function(gate) return plugin:isPositionGateUnlocked(gate, chapter, plugin.page) end)
        for _, field in ipairs(DETAILS) do
            local value = copy[field] and plugin:resolveEntityDetail(setmetatable({ [field] = copy[field] }, { __index = item }), field, plugin.page)
            value = fold(value or "")
            out["detail " .. field] = value == "---" and "" or value
        end
    end
    return out
end

local counts, asked, which = {}, 0, {}
for v, volume in ipairs(volumes) do
    if not only or only == v then
        local data, places = volume.data, Import.Places.new(volume.data)
        local book = store:find("book", { id = store:find("story", { id = report.stories[v] })[1].book_id })[1]
        local old_plugin = today(data, places)
        for chapter = 0, places.last do
            for _, share in ipairs({ 0, 0.5, 1 }) do
                local page = first_page(chapter) + 100 * share
                -- Made anew at each chapter only: details hold one value at a time
                local made = Export.open(store, book, { place = { chapter = chapter, at = share },
                    page_of = function(c, at) return math.floor(first_page(c) + 100 * at + 0.5) end }):volume()
                local new_plugin = today(made, places)
                old_plugin.page, new_plugin.page = page, page
                old_plugin._visibility_cache_key, new_plugin._visibility_cache_key = nil, nil
                local by_id = {}
                for _, list in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
                    for _, item in ipairs(made[list]) do by_id[list .. item.entity_id] = item end
                end
                local number = 0
                for _, list in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
                    for _, item in ipairs(data[list] or {}) do
                        number = number + 1
                        local function say(what)
                            counts[what] = counts[what] or {}
                            counts[what][v] = (counts[what][v] or 0) + 1
                            if what == where then which[number .. " " .. list] = (which[number .. " " .. list] or "") .. " " .. (chapter + share) end
                        end
                        asked = asked + 1
                        local placed = item.visible_from ~= nil
                        local a, b = shown(old_plugin, item, list, chapter), shown(new_plugin, by_id[list .. ids[trace[item]]], list, chapter)
                        if not b then say(item.from_series and "copy of an earlier volume, no longer in this file" or "absent")
                        elseif a.seen ~= b.seen then say((placed and "" or "no place - ") .. (a.seen and "hidden: shown before" or "SHOWN: hidden before"))
                        elseif a.seen then
                            for key, value in pairs(a) do
                                if key == "aliases" then
                                    for name in pairs(value) do if not b.aliases[name] and name ~= b.name then say("alias missing") end end
                                    for name in pairs(b.aliases) do if not value[name] and name ~= a.name then say("alias more") end end
                                elseif value ~= b[key] then
                                    say((placed and "" or "no place - ") .. key .. (value == "" and " more" or b[key] == "" and " missing" or " other"))
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end
print(asked .. " entries looked at")
local order = {}
for what in pairs(counts) do order[#order + 1] = what end
table.sort(order)
for _, what in ipairs(order) do
    local line = {}
    for v = 1, #volumes do line[v] = string.format("%6d", counts[what][v] or 0) end
    print(table.concat(line) .. "  " .. what)
end
if where then local n = 0 for key, at in pairs(which) do n = n + 1 if n <= 14 then print("  entry " .. key .. " at" .. at:sub(1, 80)) end end print(n .. " entries") end
