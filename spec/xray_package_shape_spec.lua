require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")

-- The website reads the package as it was before the library. On 31 December the places came with an empty
-- table where the key used to be missing: {} in JSON, where the page expects a list, and nothing was drawn.
describe("the package for the website, made from the library", function()
    if not SQ3.available then skip("all of it", "no SQLite library on this computer") return end
    local Library, Places = require("xray_library"), require("xray_places")
    local SeriesGraph, RichFields = require("xray_series_graph"), require("xray_rich_fields")
    -- Always were {} when empty, and the page knows it
    local KNOWN = { ["people/*/events"] = true, ["people/*/quotes"] = true, ["books/*/chapters/*/narrative/travels"] = true,
        ["books/*/chapters/*/narrative/travels/*/characters"] = true, ["books/*/chapters/*/narrative/moments"] = true,
        ["books/*/chapters/*/narrative/moments/*/characters"] = true, places = true, books = true, ["books/*/chapters"] = true, ["people/*/aliases"] = true, pair_labels = true, removed_links = true }
    local function empty_tables(value, path, out)
        if type(value) ~= "table" then return out end
        if next(value) == nil and not KNOWN[path] then out[#out + 1] = path end
        for key, one in pairs(value) do
            local step = (type(key) == "number" or path == "people") and "*" or tostring(key)
            empty_tables(one, path == "" and step or path .. "/" .. step, out)
        end
        return out
    end
    local file, before
    before_each(function()
        file = os.tmpname():gsub("\\", "/") .. ".sqlite3"
        Library.options = { SQ3 = SQ3, path = file, wal = false }
        for path in pairs(Library.sessions) do Library.sessions[path] = nil end
        local Volumes, Cache = require("xray_volume_store"), require("xray_cachemanager")
        before = { Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile }
        Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile = function() end, function() return {} end, function() end
    end)
    after_each(function()
        local Volumes, Cache = require("xray_volume_store"), require("xray_cachemanager")
        Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile = before[1], before[2], before[3]
        Library.options = {}
        for _, suffix in ipairs({ "", "-journal", ".day", ".day2" }) do os.remove(file .. suffix) end
    end)

    it("has no empty list the page does not know, and says the volume of each earlier place", function()
        local function gate(chapter) return { chapter_index = chapter, chapter_pct = 0, page_hint = 10 * chapter, ch_start_page = 10 * chapter, ch_end_page = 10 * chapter + 9 } end
        local function volume(number, people, places)
            local data = { title = "V" .. number, author = "N", series_index = number, series_slug = "sh", chapters_fetched = {}, characters = {}, locations = {}, terms = {},
                timeline = { { chapter = "One", chapter_index = 1, chapter_pct = 1, event = "It begins.", moments = { { at = "1310", label = "Dawn", summary = "A knock." } } } } }
            for i, name in ipairs(people) do data.characters[i] = { name = name, aliases = {}, visible_from = gate(1), states = { { chapter_index = 1, chapter_pct = 0, description = name .. " is here." } } } end
            for i, name in ipairs(places) do data.locations[i] = { name = name, aliases = i == 1 and { "The " .. name } or {}, lat = i, lon = 2, geo_status = "ok", visible_from = gate(1), states = { { chapter_index = 1, chapter_pct = 0, description = "A place." } } } end
            return data
        end
        local paths = { "/books/sh1.epub", "/books/sh2.epub" }
        Library.save(paths[1], volume(1, { "Hugo" }, { "Port", "Mill" }))
        Library.save(paths[2], volume(2, { "Nora" }, { "Tower", "Bridge" }))
        local loaded = {}
        for i, path in ipairs(paths) do Library.sessions[path] = nil loaded[path] = Library.load(path) end

        local plugin = setmetatable({ locations = loaded[paths[2]].locations }, { __index = Places })
        plugin.seriesBookCaches = function() return { { index = 1, path = paths[1] }, { index = 2, path = paths[2] } } end
        plugin.cache_manager = { loadCache = function(_, path) return loaded[path] end }
        local ctx = { slug = "sh", series_name = "S", book_index = 2, chapter_index = 3, page = 35 }
        ctx.places = plugin:collectCompanionPlaces(ctx)
        local store = SeriesGraph:new()
        local graph = store:emptyGraph("sh", "S")
        for i, path in ipairs(paths) do
            store:feedFromBook(graph, loaded[path], { slug = "sh", book_index = i })
            store:feedChapterNarratives(graph, loaded[path], { slug = "sh", book_index = i })
        end
        local sidecar = RichFields.buildSidecar(store:snapshotAt(graph, ctx), ctx)
        assert.equals("", table.concat(empty_tables(sidecar, "", {}), " "))
        local by = {}
        for _, place in ipairs(sidecar.places) do by[place.name] = place end
        assert.equals(1, by.Port.source_book)
        assert.equals("The Port", by.Port.aliases[1])
        assert.is_nil(by.Mill.aliases)
        assert.is_nil(by.Tower.source_book)
    end)
end)
