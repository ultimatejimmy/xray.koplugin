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

    it("tells an entry that is gone from one that only lost its notes", function()
        save(book(people(1, 12)))
        local now = people(1, 4)
        for i = 5, 9 do table.insert(now, { name = "Person " .. i, source = "series_prior", description = "from volume 1" }) end
        save(book(now))
        assert.are.equal(3, told[1].loss.total)
        assert.are.equal(5, told[1].loss.faded_total)
        assert.are.equal("Person 10", told[1].loss.names.characters[1])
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

    it("keeps a limited number of copies of each kind", function()
        for i = 1, 13 do
            save(book(people(i * 10, i * 10 + 8)))
        end
        local _, lost = reasons():gsub("lost", "")
        assert.are.equal(10, lost)
        cm:clearCache(BOOK)
        assert.are.equal("cleared", VolumeStore.versions(BOOK)[1].reason)
        for i = 1, 7 do
            save(book(people(1, 6 + i)))
            cm:clearCache(BOOK)
        end
        local _, cleared = reasons():gsub("cleared", "")
        assert.are.equal(5, cleared)
        assert.are.equal(13, VolumeStore.versions(BOOK)[1].characters) -- the newest stay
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
        local version = VolumeStore.versions(BOOK)[1]
        -- Person 3 is still listed, as volume 1 knows them: not missing, only without the notes
        local TextDialog, shown = require("xray_text_dialog"), nil
        local show = TextDialog.show
        TextDialog.show = function(args) shown = args return {} end
        plugin.isEntityVisibleAtCurrentPosition = function() return true end
        plugin:showBookVersion(version)
        TextDialog.show = show
        local gone, noted = shown.text:match("^(.-)still in the book(.*)$")
        assert.truthy(gone:find("Person 4", 1, true))
        assert.is_nil(gone:find("Person 3", 1, true))
        assert.truthy(noted:find("Person 3", 1, true))
        assert.are.equal(3, #shown.buttons)
        assert.are.equal(6, plugin:putBackFromVersion(version))
        for _, person in ipairs(plugin.characters) do
            if person.name == "Person 3" then assert.are.equal("from volume 1", person.description) end
        end
        assert.are.equal(1, plugin:putBackFromVersion(version, true))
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

    it("names nobody from a chapter the reader has not reached", function()
        local before = book(people(1, 20), { chapter_relations = {} })
        for i = 11, 20 do before.characters[i].visible_from = { chapter_index = 9 } end
        table.insert(before.timeline, { chapter = "IX", chapter_index = 9, page = 90, event = "e" })
        save(before)
        local now = book(people(1, 2))
        save(now)
        local plugin = open_book(now)
        plugin.getReadingProgressPage = function() return 20 end
        plugin.getCurrentChapterIndex = function() return 3 end
        plugin.isEntityVisibleAtCurrentPosition = function(_, item) return item.visible_from.chapter_index <= 3 end
        local TextDialog, texts = require("xray_text_dialog"), {}
        local show = TextDialog.show
        TextDialog.show = function(args) table.insert(texts, args.text) return {} end
        plugin:showBookLoss(BOOK, "Book", told[1].loss)
        plugin:showBookVersion(VolumeStore.versions(BOOK)[1])
        plugin:showBookLoss("/other.epub", "Other", told[1].loss)
        TextDialog.show = show
        for i = 1, 2 do
            assert.truthy(texts[i]:find("Person 3", 1, true))
            assert.is_nil(texts[i]:find("Person 11", 1, true))
            assert.is_nil(texts[i]:find("IX", 1, true))
            assert.truthy(texts[i]:find("11 from chapters", 1, true))
        end
        assert.is_nil(texts[3]:find("Person", 1, true)) -- another book: only the number
    end)

    it("gives an old entry the chapter its history knows", function()
        local before = book({}, { timeline = { { chapter = "IX", chapter_index = 9, page = 90, event = "e" } }, chapters_fetched = { ["IX_90"] = true } })
        before.locations = {
            { name = "Harbour", source_book = 1, from_series = true, history = { { chapter = "IX", page = 92 } } },
            { name = "Mill" },
        }
        local missing = Loss.missing(before, book({}))
        assert.are.equal(9, missing.locations[1].visible_from.chapter_index)
        assert.are.equal("Mill", missing.locations[2].name)
        before.timeline[1].chapter_index = nil
        assert.are.equal("Mill", Loss.missing(before, book({})).locations[1].name)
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
