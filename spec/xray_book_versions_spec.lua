require("spec/spec_helper")

describe("earlier versions of a book", function()
    local utils = require("xray_utils")
    local VolumeStore = require("xray_volume_store")
    local CacheManager = require("xray_cachemanager")
    local Loss = require("xray_volume_loss")
    local Versions = require("xray_book_versions")
    local BOOK = "/tmp/xray_versions/Book.epub"
    local cm, dir, told, clock, real_time, real_date

    local function people(from, to)
        local list = {}
        for i = from, to do table.insert(list, { name = "Person " .. i, description = "d" .. i, visible_from = { chapter_index = 1 } }) end
        return list
    end
    local function book(characters, extra)
        local data = { book_title = "Book", characters = characters, locations = {}, terms = {}, historical_figures = {},
            timeline = { { chapter = "I", page = 5, event = "e" } }, chapters_fetched = { ["I_5"] = true } }
        for k, v in pairs(extra or {}) do data[k] = v end
        return data
    end
    local function save(data) clock = clock + 60 return cm:saveVolume(BOOK, data) end
    local function reasons()
        local list = {}
        for _, version in ipairs(VolumeStore.versions(BOOK)) do table.insert(list, version.reason) end
        return table.concat(list, ",")
    end

    before_each(function()
        os.execute("rm -rf /tmp/xray_versions")
        os.execute("mkdir -p /tmp/xray_versions/books/history")
        local f = io.open(BOOK, "w") f:write("x") f:close()
        dir, VolumeStore.dir = VolumeStore.dir, function() return "/tmp/xray_versions/books" end
        cm = CacheManager:new()
        cm.getCachePath = function(_, path) return path .. ".cache.lua" end
        cm.ensureDirectory = function() return true end
        CacheManager._volume_dirty, CacheManager._volume_timer = {}, {}
        told = {}
        VolumeStore.on_loss = function(path, title, loss) table.insert(told, { path = path, title = title, loss = loss }) end
        clock, real_time, real_date = 1800000000, os.time, os.date
        os.time = function(t) return t and real_time(t) or clock end
        os.date = function(format, t) return real_date(format, t or clock) end
    end)
    after_each(function()
        os.time, os.date = real_time, real_date
        VolumeStore.dir, VolumeStore.on_loss = dir, nil
    end)

    it("notices lost entries even when as many new ones came", function()
        save(book(people(1, 20)))
        save(book(people(1, 21)))
        assert.are.equal(0, #told)
        save(book(people(11, 40)))
        assert.are.equal(1, #told)
        assert.are.equal(10, told[1].loss.total)
        assert.are.equal("Person 1", told[1].loss.names.characters[1])
        assert.are.equal("Book", told[1].title)
        local versions = VolumeStore.versions(BOOK)
        assert.are.equal("lost", versions[1].reason)
        assert.are.equal(21, versions[1].characters)
        save(book(people(11, 40)))
        assert.are.equal(1, #told) -- told once
    end)

    it("does not call a deletion, a merge or a new name a loss", function()
        save(book(people(1, 12)))
        local after = people(1, 6)
        after[1].name, after[1].aliases = "Person One", { "Person 1" }
        after[2].name, after[2].name_backup = "Second", { name = "Person 2" }
        save(book(after, {
            deleted_entities = { { category = "characters", name = "Person 7" }, { category = "characters", name = "Person 8" } },
            entity_merges = { { category = "characters", keep = "Person 3", removed = "Person 9" }, { keep = "Person 3", removed = "Person 10" },
                { category = "characters", keep = "Person 3", removed = "Person 11" }, { category = "characters", keep = "Person 3", removed = "Person 12" } },
        }))
        assert.are.equal(0, #told)
        assert.are.equal("", (reasons():gsub("daily", "")))
    end)

    it("notices texts and quotes that vanish from entries that stay", function()
        local rich = people(1, 10)
        for _, person in ipairs(rich) do person.quotes = { "a", "b", "c", "d", "e", "f", "g", "h" } end
        save(book(rich))
        save(book(people(1, 10)))
        assert.is_true(told[1].loss.details)
        assert.are.equal(0, told[1].loss.total)
    end)

    it("does not save a big loss it cannot copy first", function()
        save(book(people(1, 20)))
        local archive = VolumeStore.archive
        VolumeStore.archive = function() return nil end
        assert.is_false(save(book(people(1, 5))))
        VolumeStore.archive = archive
        assert.are.equal(20, #VolumeStore.load(BOOK).data.characters)
    end)

    it("ignores unmarked copies of earlier volumes", function()
        local copies = people(30, 40)
        for _, person in ipairs(copies) do
            person.visible_from, person.from_series, person.source_book, person.history = nil, true, 1, { { chapter = "Elsewhere", page = 3 } }
        end
        local all = people(1, 5)
        for _, person in ipairs(copies) do table.insert(all, person) end
        save(book(all))
        save(book(people(1, 5)))
        assert.are.equal(0, #told)
        copies[1].history[1].chapter = "I"
        assert.are.equal(6, #Loss.outline(book(all)).names.characters)
    end)

    it("keeps a limited number of copies, and every cleared one", function()
        for i = 1, 13 do
            save(book(people(i * 10, i * 10 + 8)))
        end
        local _, lost = reasons():gsub("lost", "")
        assert.are.equal(10, lost)
        cm:clearCache(BOOK)
        assert.are.equal("cleared", VolumeStore.versions(BOOK)[1].reason)
    end)

    local function open_book(data)
        local plugin = setmetatable({ ui = { document = { file = BOOK } }, cache_manager = cm, book_data = data,
            characters = data.characters, locations = data.locations, terms = data.terms, historical_figures = data.historical_figures,
            timeline = data.timeline, chapters_fetched = data.chapters_fetched }, { __index = Versions })
        plugin.afterEntriesChanged = function(self, category) self.book_data[category] = self[category] end
        plugin.scheduleRebuildSeriesGraphFromCaches = function(self) self.rebuilt = true end
        return plugin
    end

    it("puts back what is missing and keeps what is new", function()
        local before = book(people(1, 12), { chapter_relations = { ["1:1"] = { { from = "Person 1", to = "Person 2" } } } })
        save(before)
        local now = book(people(9, 14), { chapter_relations = {}, deleted_entities = { { category = "characters", name = "Person 2" } } })
        now.characters[1].description = "newer"
        table.insert(now.characters, { name = "Person 3", source = "series_prior", graph_id = "I7", description = "from volume 1" })
        save(now)
        local plugin = open_book(now)
        assert.are.equal(7, plugin:putBackFromVersion(VolumeStore.versions(BOOK)[1]))
        local by_name = {}
        for _, person in ipairs(plugin.characters) do
            assert.is_nil(by_name[person.name])
            by_name[person.name] = person
        end
        assert.are.equal("newer", by_name["Person 9"].description)
        assert.is_nil(by_name["Person 2"])
        assert.are.equal("d3", by_name["Person 3"].description)
        assert.are.equal("I7", by_name["Person 3"].graph_id)
        assert.truthy(by_name["Person 14"])
        assert.are.equal(1, #plugin.book_data.chapter_relations["1:1"])
        assert.is_true(plugin.rebuilt)
        assert.truthy(reasons():find("before-restore", 1, true))
    end)

    it("replaces everything, without calling that a loss, and can be undone", function()
        save(book(people(1, 20)))
        local now = book(people(15, 60))
        save(now)
        told = {}
        local plugin = open_book(now)
        local target
        for _, version in ipairs(VolumeStore.versions(BOOK)) do if version.reason == "lost" then target = version end end
        assert.is_true(plugin:replaceWithVersion(target))
        assert.are.equal(20, #plugin.characters)
        save(plugin.book_data)
        assert.are.equal(0, #told)
        assert.are.equal(20, #VolumeStore.load(BOOK).data.characters)
        for _, version in ipairs(VolumeStore.versions(BOOK)) do if version.reason == "before-restore" then target = version end end
        plugin:replaceWithVersion(target)
        assert.are.equal(46, #plugin.characters)
        save(plugin.book_data)
        save(book(people(15, 40)))
        assert.are.equal(1, #told) -- watched again afterwards
    end)

    it("shows the loss, the list and one version", function()
        save(book(people(1, 20)))
        local now = book(people(15, 30))
        save(now)
        local plugin = open_book(now)
        plugin:showBookLoss(BOOK, "Book", told[1].loss)
        assert.truthy(plugin._loss_dialog)
        plugin:showBookLoss("/other.epub", "Other", { total = 0, names = {}, details = true })
        assert.is_true(plugin:showBookVersions())
        plugin:showBookVersion(VolumeStore.versions(BOOK)[1])
        os.execute("rm -rf /tmp/xray_versions/books/history")
        os.execute("rm -f /tmp/xray_versions/books/Book.lua.prev")
        assert.is_false(plugin:showBookVersions())
    end)
end)
