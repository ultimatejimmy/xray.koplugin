-- xray_volume_store_spec.lua
-- The AI analysis of a book must survive losing its cache, being renumbered, and bad saves
require("spec.spec_helper")
local VolumeStore = require("xray_volume_store")
local CacheManager = require("xray_cachemanager")
local SeriesManager = require("xray_seriesmanager")

describe("xray_volume_store", function()
    local root = "tmp_volume_store"
    local iron, males = root .. "/Le Roi de fer.epub", root .. "/La Loi des Mâles.epub"
    local orig_dir, orig_load, orig_save, cm, sm, series

    local function shell(command)
        os.execute(command)
    end
    local function make_dir(path)
        if package.config:sub(1, 1) == "\\" then path = path:gsub("/", "\\") end
        shell("mkdir " .. path)
    end
    local function remove_root()
        if package.config:sub(1, 1) == "\\" then shell("if exist " .. root .. " rmdir /s /q " .. root)
        else shell("rm -rf " .. root) end
    end
    local function touch(path)
        local f = io.open(path, "w")
        f:write("x")
        f:close()
    end
    local function entries(prefix, n, source)
        local list = {}
        for i = 1, n do list[i] = { name = prefix .. i, description = "d" .. i, source = source } end
        return list
    end
    local function book(title, prefix, n)
        return {
            title = title, book_title = title, series_slug = "rois",
            characters = entries(prefix, n), locations = {}, terms = {}, historical_figures = entries(prefix .. "h", 1),
            timeline = { { chapter = "I", page = 5, event = "e" } },
            chapters_fetched = { ["I_5"] = true },
        }
    end

    before_each(function()
        remove_root()
        make_dir(root)
        make_dir(root .. "/books")
        make_dir(root .. "/books/history")
        touch(iron)
        touch(males)
        orig_dir = VolumeStore.dir
        VolumeStore.dir = function() return root .. "/books" end
        cm = CacheManager:new()
        cm.getCachePath = function(_, path) return path .. ".cache.lua" end
        cm.ensureDirectory = function() return true end
        CacheManager._volume_dirty, CacheManager._volume_timer = {}, {}
        sm = SeriesManager:new()
        series = { series_slug = "rois", books = {}, book_paths = {} }
        orig_load, orig_save = sm.loadSeriesCache, sm.saveSeriesCache
        sm.loadSeriesCache = function() return series end
        sm.saveSeriesCache = function() return true end
    end)

    after_each(function()
        VolumeStore.dir = orig_dir
        sm.loadSeriesCache, sm.saveSeriesCache = orig_load, orig_save
        remove_root()
    end)

    it("rebuilds a lost cache without losing anything the AI found", function()
        local data = book("La Loi des Mâles", "c", 3)
        table.insert(data.characters, { name = "Earlier", source = "series_prior" })
        table.insert(data.characters, { name = "Corrected", source = "series_prior", user_edits = { role = "x" } })
        assert.is_true(cm:saveCache(males, data))
        os.remove(males .. ".cache.lua")

        local again = CacheManager:new()
        again.getCachePath, again.ensureDirectory = cm.getCachePath, cm.ensureDirectory
        local rebuilt = again:loadCache(males)
        assert.are.equal(4, #rebuilt.characters)
        assert.are.equal("Corrected", rebuilt.characters[4].name)
        assert.are.equal(1, #rebuilt.historical_figures)
        assert.is_true(rebuilt.chapters_fetched["I_5"])
        assert.is_nil(rebuilt.series_prior_stamps)
        -- The working copy is back on disk too.
        assert.is_not_nil(again:readCache(males))
    end)

    it("rebuilds a damaged cache, and falls back to the previous record", function()
        cm:saveCache(males, book("La Loi des Mâles", "c", 3))
        cm:saveCache(males, book("La Loi des Mâles", "c", 4))
        for _, path in ipairs({ males .. ".cache.lua", (VolumeStore.locate(males)) }) do
            local f = io.open(path, "w")
            f:write("return { characters = {")
            f:close()
        end
        cm:forgetLoadedCache(males)
        assert.are.equal(3, #cm:loadCache(males).characters)
    end)

    it("creates the record of a cache that has none yet", function()
        local save = cm.saveVolume
        cm.saveVolume = function() return true end
        cm:saveCache(males, book("La Loi des Mâles", "c", 3))
        cm.saveVolume = save
        assert.is_nil(VolumeStore.meta(males))
        cm:loadCache(males)
        cm:flushAsyncSaves()
        assert.are.equal(5, VolumeStore.meta(males).count)
    end)

    it("does not bring a cleared book back, but keeps its analysis in history", function()
        cm:saveCache(males, book("La Loi des Mâles", "c", 3))
        local archived
        local archive = VolumeStore.archive
        VolumeStore.archive = function(...) archived = archive(...) return archived end
        cm:clearCache(males)
        VolumeStore.archive = archive
        assert.is_nil(cm:loadCache(males))
        assert.are.equal(3, #require("xray_utils").loadLuaTableFile(archived).data.characters)
    end)

    it("refuses an empty analysis and archives a record that shrinks a lot", function()
        cm:saveVolume(males, book("La Loi des Mâles", "c", 30))
        assert.is_false(cm:saveVolume(males, { characters = {}, chapters_fetched = { a = true } }))
        assert.are.equal(30, #VolumeStore.load(males).data.characters)
        local reason
        local archive = VolumeStore.archive
        VolumeStore.archive = function(path, why) reason = why return archive(path, why) end
        cm:saveVolume(males, book("La Loi des Mâles", "c", 5))
        VolumeStore.archive = archive
        assert.are.equal("replaced", reason)
        assert.are.equal(5, #VolumeStore.load(males).data.characters)
    end)

    it("keeps two books with the same file name apart", function()
        make_dir(root .. "/other")
        local twin = root .. "/other/Le Roi de fer.epub"
        touch(twin)
        cm:saveVolume(iron, book("A", "a", 2))
        cm:saveVolume(twin, book("B", "b", 3))
        assert.are.equal("a1", VolumeStore.load(iron).data.characters[1].name)
        assert.are.equal("b1", VolumeStore.load(twin).data.characters[1].name)
    end)

    it("never gives one volume's analysis to another when the numbers change", function()
        -- Volume 1 is known only from the series file, as in older versions.
        local first = book("Le Roi de fer", "iron", 12)
        series.books[1], series.book_paths[1] = {
            title = "Le Roi de fer", characters = first.characters, locations = {}, terms = {}, timeline = first.timeline,
        }, iron
        -- La Loi des Mâles is wrongly saved as volume 1, then corrected to 4.
        local fourth = book("La Loi des Mâles", "males", 3)
        sm:syncBookToSeriesCache("rois", 1, fourth, males, true)
        assert.are.equal("males1", series.books[1].characters[1].name)
        sm:syncBookToSeriesCache("rois", 4, fourth, males, true)
        sm:syncBookToSeriesCache("rois", 1, {
            title = "Le Roi de fer", characters = {}, locations = {}, terms = {}, timeline = {}, source = "roster",
        }, iron, true)

        assert.are.equal("Le Roi de fer", series.books[1].title)
        assert.are.equal(12, #series.books[1].characters)
        assert.are.equal("iron1", series.books[1].characters[1].name)
        assert.are.equal("males1", series.books[4].characters[1].name)
        -- Its chapters count as read, so they are not sent to the AI again.
        assert.is_true(VolumeStore.load(iron).data.chapters_fetched["I_5"])
    end)

    it("rebuilds the series file from the volumes, keeping AI timeline summaries", function()
        cm:saveVolume(iron, (function() local b = book("Le Roi de fer", "iron", 4) b.series_index = 1 return b end)())
        cm:saveVolume(males, (function() local b = book("La Loi des Mâles", "males", 3) b.series_index = 4 return b end)())
        local records = { VolumeStore.load(iron), VolumeStore.load(males) }
        local orig = VolumeStore.ofSeries
        VolumeStore.ofSeries = function(slug) return slug == "rois" and records or {} end
        series.books[1] = { title = "Le Roi de fer", timeline = { { event = "summary" } }, timeline_summarized = true }
        series.book_paths[1] = iron
        series.books[2], series.book_paths[2] = { title = "No record", characters = entries("old", 2) }, root .. "/other.epub"
        sm.saveSeriesCache = function(_, _, data) series = data return true end
        local plugin = { loc = { t = function() return nil end }, series_manager = sm,
            getCurrentSeriesInfo = function() return { slug = "rois", name = "Rois" } end }
        assert.is_true(require("xray_series_ui").rebuildSeriesIndex(plugin))
        VolumeStore.ofSeries = orig
        assert.are.equal(4, #series.books[1].characters)
        assert.are.equal("summary", series.books[1].timeline[1].event)
        assert.are.equal(3, #series.books[4].characters)
        assert.are.equal(males, series.book_paths[4])
        assert.are.equal(2, #series.books[2].characters)
    end)
end)
