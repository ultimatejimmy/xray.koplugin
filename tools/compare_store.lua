--[[
    Step 5 of docs/plan-implementation.md: what the plugin shows today against what the new store would
    show, at three places of every chapter of every volume. Prints codes and numbers only, never a text:
    the data may hold chapters the reader has not reached.

    luajit tools/compare_store.lua <graph file> <volume file> ... (files of settings/xray/books)
    --where=<difference>   also prints which entries, by number, and at which chapters
    --volume=<n>           compares that one only
]]
package.path = "xray.koplugin/?.lua;?.lua;" .. package.path
require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store, View, Import = require("xray_store"), require("xray_view"), require("xray_store_import")
local Horizon, Layout, Rich = require("xray_horizon"), require("xray_page_layout"), require("xray_rich_fields")
local SeriesManager = require("xray_seriesmanager")

local files, where, only = {}, nil, nil
for _, value in ipairs(arg) do
    if value:sub(1, 8) == "--where=" then where = value:sub(9)
    elseif value:sub(1, 9) == "--volume=" then only = tonumber(value:sub(10)) else files[#files + 1] = value end
end
local graph = dofile(table.remove(files, 1))
local volumes = {}
for i, path in ipairs(files) do volumes[i] = { data = dofile(path).data } end
table.sort(volumes, function(a, b) return a.data.series_index < b.data.series_index end)

local store = Store.open(":memory:", { SQ3 = SQ3 })
local trace = {}
local report = Import.run(store, volumes, { series = "series", graph = graph, trace = trace })

-- Today's code, on an invented layout: chapter c starts at page 1000 * (c + 1) and has 101 pages
local function first_page(chapter) return 1000 * (chapter + 1) end
local function today(data)
    local plugin = setmetatable({ book_data = data, ai_helper = { settings = { spoiler_setting = "spoiler_free" } }, titles = {} },
        { __index = function(_, key) return Layout[key] or Horizon[key] end })
    local places = Import.Places.new(data)
    plugin.last = places.last
    function plugin:getChapterPageBounds(chapter) return first_page(chapter), first_page(chapter) + 100 end
    function plugin:getCurrentChapterIndex(page) return math.floor((page or self.page) / 1000) - 1 end
    function plugin:getSpoilerPage() return self.page end
    -- The table of contents of the book knows every title; here they come from the data
    function plugin:livePageOfHistory(entry)
        local chapter = tonumber(entry.chapter_index) or places.by_title[Import.fold(entry.chapter)]
            or (places:of(entry) or {}).chapter
        if not chapter then return first_page(plugin.last) + 100 end
        return self:livePage(entry.page_hint or entry.page, chapter, entry.ch_start_page, entry.ch_end_page)
    end
    return plugin
end

local differences, asked, examples, about = {}, 0, {}, {}
-- The bones of an entry: positions, never a word of it
local function bones(item, list)
    local function gate(g)
        if type(g) ~= "table" then return "-" end
        return tostring(g.book_index and "b" .. g.book_index .. ":" or "") .. tostring(g.chapter_index) .. "/"
            .. (g.chapter_pct and string.format("%.2f", g.chapter_pct) or "p" .. tostring(g.page_hint or g.page))
    end
    local out = { list, "seen " .. gate(item.visible_from) }
    for i, state in ipairs(item.states or {}) do if i < 5 then out[#out + 1] = "state " .. gate(state) end end
    if item.history and #item.history > 0 then out[#out + 1] = "history " .. #item.history .. " from " .. gate(item.history[1]) end
    if item.from_series then out[#out + 1] = "series" end
    if item.source_book then out[#out + 1] = "source " .. tostring(item.source_book) end
    if item.user_edits then out[#out + 1] = "edited" end
    if type(item.rich_visible_from) == "table" and next(item.rich_visible_from) then out[#out + 1] = "rich " .. gate(item.rich_visible_from) end
    return table.concat(out, ", ")
end
local function differ(what, volume, chapter, number, item)
    differences[what] = differences[what] or {}
    differences[what][volume] = (differences[what][volume] or 0) + 1
    if what == where then
        local key = volume .. " " .. number
        examples[key] = (examples[key] or "") .. " " .. chapter
        about[key] = item
    end
end
local fold = Import.fold
local function own(text)
    if not text or text == "---" then return "" end
    if not SeriesManager.hasPriorSection(text) then return fold(text) end
    local mine = SeriesManager.currentBookText(text)
    return mine == text and "" or fold(mine)
end

local DETAILS = { occupation = 1, physical_traits = 1, mental_traits = 1, opinions = 1, decisive_actions = 1, first_mention = 1,
    birth_date = 1, birth_place = 1, death_date = 1, death_place = 1, age = 1 }

for v, volume in ipairs(volumes) do
    local data, story, plugin = volume.data, report.stories[v], today(volume.data)
    for chapter = 0, (only and only ~= v) and -1 or plugin.last do
        local shared = {}
        for _, list in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
            for _, item in ipairs(data[list] or {}) do if trace[item] then shared[trace[item]] = (shared[trace[item]] or 0) + 1 end end
        end
        for _, share in ipairs({ 0, 0.5, 1 }) do
            plugin.page = first_page(chapter) + 100 * share
            plugin._visibility_cache_key = nil
            local later = View.new(store, { story = story, chapter = chapter, at = 1 })
            local view = View.new(store, { story = story, chapter = chapter, at = share + 0.0005 })
            local function name(what) return what end
            local number = 0
            for _, list in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
                for _, item in ipairs(data[list] or {}) do
                    number = number + 1
                    local entity = trace[item]
                    asked = asked + 1
                    local old_seen = plugin:isEntityVisibleAtCurrentPosition(item, chapter, plugin.page)
                    local new_seen = view:isKnown(entity)
                    -- Something of this volume, not of an earlier one
                    local here = false
                    for _, row in ipairs(view:_grouped("name")[view:one(entity)] or {}) do if row.known_story == story then here = true end end
                    local positioned = item.visible_from or (item.states and #item.states > 0) or (item.history and #item.history > 0)
                    -- Two entries of one person: each shows what the other one knows
                    local alone = {}
                    for _, row in ipairs(view:rows("name")) do if view:one(row.entity_id) == view:one(entity) then alone[row.entity_id] = true end end
                    alone[entity] = nil
                    local joined = next(alone) ~= nil or shared[entity] and shared[entity] > 1
                    local older = not item.visible_from and not (item.states and #item.states > 0) and positioned
                    local function say(what, row, late)
                        if joined then what = "two entries joined - " .. what
                        elseif not positioned then what = "no position, shown at once today - " .. what
                        elseif older and old_seen then what = "history only, name shown at once today - " .. what
                        elseif row and row.known_story ~= story then what = "learnt in an earlier volume - " .. what
                        elseif late and late() then what = "a little later in the same chapter - " .. what end
                        differ(what, v, chapter + share, number, bones(item, list))
                    end
                    if old_seen and not new_seen then
                        say("hidden: shown today", nil, function() return later:isKnown(entity) end)
                    elseif new_seen and not old_seen then
                        say(here and "SHOWN: hidden today" or "shown: known from an earlier volume")
                    elseif old_seen then
                        local role, status, _ = plugin:resolveEntityState(item, chapter, plugin.page)
                        local text = own(plugin:resolveDescriptionForPage(item, plugin.page))
                        local field = list == "historical_figures" and "biography" or "description"
                        local new_text = fold(view:fact(entity, field, story) or "")
                        if text ~= new_text then
                            say(text == "" and "text: none of this volume today" or new_text == "" and "text: missing" or "text: another one",
                                nil, function() return fold(later:fact(entity, field, story) or "") == text end)
                        end
                        if positioned and here then
                            if role and fold(role) ~= fold(view:fact(entity, "role") or "") and list ~= "terms" and list ~= "locations" then
                                say("role", nil, function() return fold(later:fact(entity, "role") or "") == fold(role) end) end
                            if status and fold(status) ~= fold(view:fact(entity, "status") or "alive") then say("status") end
                        end
                        local names, now = {}, {}
                        for _, one in ipairs(view:names(entity)) do names[fold(one)] = true end
                        if not names[fold(item.name)] then say("name: missing") end
                        for _, one in ipairs(plugin:getUnlockedAliases(item, chapter, plugin.page)) do
                            now[fold(one)] = true
                            if fold(one) ~= "" and not names[fold(one)] then say("alias: missing") end
                        end
                        if list == "characters" then
                            local shown = {}
                            for key, value in pairs(item) do shown[key] = value end
                            Rich.dropUnreached(shown, item, function(gate) return plugin:isPositionGateUnlocked(gate, chapter, plugin.page) end)
                            for detail in pairs(DETAILS) do
                                local before = shown[detail] and plugin:resolveEntityDetail(setmetatable({ [detail] = shown[detail] }, { __index = item }), detail, plugin.page)
                                local after, row = view:fact(entity, detail)
                                before, after = fold(before or ""), fold(after or "")
                                if before == "---" then before = "" end
                                if before ~= after then
                                    say("detail " .. (before == "" and "shown: hidden today" or after == "" and "hidden: shown today" or "another one"), row,
                                        function() return fold(later:fact(entity, detail) or "") == before end)
                                end
                            end
                        end
                    end
                end
            end
            -- Events
            local told = {}
            for _, event in ipairs(view:events(story)) do if event.note ~= "life" then told[(event.title or "") .. "\0" .. (event.summary or "")] = true end end
            for i, event in ipairs(data.timeline or {}) do
                local old = plugin:isTimelineEventVisible(event, chapter, plugin.page, { is_spoiler_free = true })
                local new = told[(event.chapter or "") .. "\0" .. (event.event or "")] or false
                asked = asked + 1
                if old ~= new then differ(old and "event hidden: shown today" or "EVENT SHOWN: hidden today", v, chapter + share, -i, string.format("event %s/%s pages %s-%s", tostring(event.chapter_index), tostring(event.chapter_pct), tostring(event.page), tostring(event.end_page))) end
            end
        end
    end
end

print(asked .. " questions")
local order = {}
for what in pairs(differences) do order[#order + 1] = what end
table.sort(order)
for _, what in ipairs(order) do
    local line = {}
    for v = 1, #volumes do line[v] = string.format("%6d", differences[what][v] or 0) end
    print(table.concat(line) .. "  " .. what)
end
if where then
    local keys = {}
    for key in pairs(examples) do keys[#keys + 1] = key end
    table.sort(keys)
    print(#keys .. " entries")
    for i, key in ipairs(keys) do if i <= 14 then print("  " .. key .. " [" .. about[key] .. "] at" .. examples[key]:sub(1, 60)) end end
end
