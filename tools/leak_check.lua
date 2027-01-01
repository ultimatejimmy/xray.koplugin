--[[
    The test that never goes away (docs/data-model.md, section 5), on real books: at every chapter, nothing
    a view hands out may have been written down later than the place of the reader. The old files are read
    again here, without the import: for each text, the earliest place at which any of them says it.
    Prints numbers only. Same arguments as compare_store.lua.
]]
package.path = "xray.koplugin/?.lua;?.lua;" .. package.path
require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store, View, Import = require("xray_store"), require("xray_view"), require("xray_store_import")
local SeriesManager = require("xray_seriesmanager")
local graph = dofile(arg[1])
local volumes = {}
for i = 2, #arg do volumes[#volumes + 1] = { data = dofile(arg[i]).data } end
table.sort(volumes, function(a, b) return a.data.series_index < b.data.series_index end)
local store = Store.open(":memory:", { SQ3 = SQ3 })
local report = Import.run(store, volumes, { series = "series", graph = graph })

-- earliest[text] = volume * 1000 + chapter. Only gates that name a chapter are proof of anything.
local fold, earliest = Import.fold, {}
local function note(text, volume, gate)
    if type(text) ~= "string" or type(gate) ~= "table" or not tonumber(gate.chapter_index) then return end
    if tonumber(gate.book_index) and tonumber(gate.book_index) ~= volume then return end
    if SeriesManager.hasPriorSection(text) then text = SeriesManager.currentBookText(text) end
    local key, at = fold(text), volume * 1000 + gate.chapter_index
    if #key > 25 and (not earliest[key] or at < earliest[key]) then earliest[key] = at end
end
for v, volume in ipairs(volumes) do
    local data = volume.data
    local function sheet(item)
        for _, state in ipairs(item.states or {}) do note(state.description, v, state) note(state.change, v, state) end
        for _, one in ipairs(item.history or {}) do note(one.description or one.biography, v, one) end
        for _, one in ipairs(item.pending_rich or {}) do
            for _, value in pairs(one.src or {}) do note(value, v, one.gate) end
        end
        for field, gate in pairs(type(item.rich_from) == "table" and item.rich_from or {}) do note(item[field], v, gate) end
    end
    for _, list in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
        for _, item in ipairs(data[list] or {}) do sheet(item) end
    end
    for _, merge in ipairs(data.entity_merges or {}) do if merge.entity then sheet(merge.entity) end end
    for _, event in ipairs(data.timeline or {}) do
        note(event.event, v, event)
        for _, moment in ipairs(event.moments or {}) do note(moment.summary, v, event) end
    end
end

local looked, proved, leaks = 0, 0, {}
for v = 1, #volumes do
    local last = 0
    for _, chapter in ipairs(store:find("chapter", { story_id = report.stories[v] })) do last = math.max(last, chapter.number) end
    for chapter = 0, last do
        local view, here = View.new(store, { story = report.stories[v], chapter = chapter, at = 1 }), v * 1000 + chapter
        local function check(text, what)
            looked = looked + 1
            local at = type(text) == "string" and earliest[fold(text)]
            if at then
                proved = proved + 1
                if at > here then leaks[what] = (leaks[what] or 0) + 1 end
            end
        end
        for _, row in ipairs(view:rows("fact")) do check(row.value, row.field) end
        for _, row in ipairs(view:rows("event")) do check(row.summary, "event") end
    end
end
print(looked .. " texts handed out, " .. proved .. " with a known first place")
if next(leaks) then for what, n in pairs(leaks) do print("LEAK", n, what) end os.exit(1) end
print("no leak")
