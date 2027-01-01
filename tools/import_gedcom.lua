-- Host helper: import a site-dialect GEDCOM snapshot into a series graph file.
-- Usage:
--   luajit tools/import_gedcom.lua <graph.lua> <file.ged> [out.graph.lua] [book_index]

local graph_path = arg[1]
local ged_path = arg[2]
local out_path = arg[3] or graph_path
local book_index = tonumber(arg[4]) or 1

if not graph_path or not ged_path then
    io.stderr:write("Usage: luajit tools/import_gedcom.lua <graph.lua> <file.ged> [out.graph.lua] [book_index]\n")
    os.exit(1)
end

package.path = package.path .. ";xray.koplugin/?.lua;./xray.koplugin/?.lua"
package.loaded["logger"] = {
    info = function() end, warn = function() end, err = function() end,
    error = function() end, debug = function() end,
}
package.loaded["datastorage"] = {
    getSettingsDir = function() return "/tmp/koreader/settings" end,
    getDataDir = function() return "/tmp/koreader/data" end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path)
        local f = io.open(path, "r")
        if f then f:close(); return { mode = "file" } end
        return nil
    end,
    mkdir = function() return true end,
}
package.loaded["lfs"] = package.loaded["libs/libkoreader-lfs"]
package.loaded["device"] = {
    getModel = function() return "host" end,
    isAndroid = function() return false end,
    isKindle = function() return false end,
    isPocketBook = function() return false end,
    isKobo = function() return false end,
    isKoboV2 = function() return false end,
    screen = { scaleBySize = function(_, n) return n end },
}
package.loaded["util"] = {}

local Gedcom = require("xray_gedcom")
local SeriesGraph = require("xray_series_graph")

local store = SeriesGraph:new()
local graph
local f = io.open(graph_path, "r")
if f then
    f:close()
    local ok, data = pcall(dofile, graph_path)
    if ok and type(data) == "table" then
        graph = data
        graph.families = graph.families or {}
        graph.associations = graph.associations or {}
        graph.people = graph.people or {}
    end
end
graph = graph or store:emptyGraph("series", "Series")

local snapshots = Gedcom.listChapterSnapshots(ged_path)
local parsed_list = {}
local latest
for _, snap in ipairs(snapshots) do
    local parsed, err = Gedcom.parseFile(snap)
    if not parsed then
        io.stderr:write("Parse failed: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    parsed.chapter_index = parsed.chapter_index or Gedcom.chapterFromPath(snap)
    table.insert(parsed_list, parsed)
    latest = parsed
end

local first_seen = store:firstSeenFromSnapshots(parsed_list)
local stats
graph, stats = store:importParsedGedcom(graph, latest, {
    book_index = book_index,
    import_chapter = latest.chapter_index or Gedcom.chapterFromPath(ged_path) or 1,
    first_seen = first_seen,
})

-- Save using the same serializer as the plugin, but to an arbitrary path.
local orig = store.getGraphPath
store.getGraphPath = function() return out_path end
local saved = store:save(graph.series_slug or "series", graph)
store.getGraphPath = orig
if not saved then
    io.stderr:write("Failed to save graph to " .. tostring(out_path) .. "\n")
    os.exit(1)
end

local people, families, associations = 0, 0, #(latest.associations or {})
for _ in pairs(latest.people or {}) do people = people + 1 end
for _ in pairs(latest.families or {}) do families = families + 1 end

print(string.format("Imported %s", ged_path))
print(string.format("GEDCOM people=%d families=%d associations=%d", people, families, associations))
print(string.format("created=%d matched=%d enriched=%d fam_imported=%d asso_imported=%d skipped=%d",
    stats.people_created or 0, stats.people_matched or 0, stats.people_enriched or 0,
    stats.families or 0, stats.associations or 0, stats.skipped or 0))

local function show_rels(name)
    local person = store:findPersonByName(graph, name)
    if not person then
        print(name .. ": not in graph")
        return
    end
    local rels = store:listRelations(graph, person.id, { full_book = true, book_index = 99 })
    print(string.format("%s (%s): %d relation(s)", person.name, person.id, #rels))
    for _, row in ipairs(rels) do
        local other = graph.people[row.other_id]
        print(string.format("  %s %s: %s", row.kind, row.role, other and other.name or row.other_id))
    end
end

show_rels("Louis X de France")
show_rels("Louis de Navarre")
show_rels("Clémence de Hongrie")
show_rels("Philippe IV le Bel")
