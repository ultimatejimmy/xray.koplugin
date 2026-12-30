require("spec/spec_helper")

-- Work that was done for nothing: paid requests, endless writing, and the wait before a window.
describe("no work for nothing", function()
    local UIManager = require("ui/uimanager")

    describe("a chapter already scanned", function()
        local plugin
        before_each(function()
            plugin = setmetatable({ normalizeChapterName = function(_, name) return name:lower() end,
                narrativeChapterForTocIndex = function(_, index) return index end }, { __index = require("xray_fetch") })
        end)

        it("is known by its title when the pages were numbered anew", function()
            local toc = { { title = "I One", page = 5 }, { title = "II Two", page = 15 } }
            plugin.timeline = { { chapter = "II Two", chapter_index = 2, page = 22 } }
            assert.is_true(plugin:chapterHasEvent({ title = "II Two", page = 15, index = 2 }, toc))
            assert.is_false(plugin:chapterHasEvent({ title = "I One", page = 5, index = 1 }, toc))
        end)

        it("is told from another chapter of the same name by its number", function()
            local toc = { { title = "Chapter 1", page = 5 }, { title = "Chapter 1", page = 50 } }
            plugin.timeline = { { chapter = "Chapter 1", chapter_index = 1, page = 9 } }
            assert.is_true(plugin:chapterHasEvent({ title = "Chapter 1", page = 5, index = 1 }, toc))
            assert.is_false(plugin:chapterHasEvent({ title = "Chapter 1", page = 50, index = 2 }, toc))
        end)
    end)

    it("asks nothing for the title page of a part", function()
        local Plugin = dofile("xray.koplugin/main.lua")
        local fetched, original = 0, UIManager.scheduleIn
        UIManager.scheduleIn = function(_, _, fn) fn() end
        local function visit(container)
            local plugin = setmetatable({ auto_fetch_enabled = true, _reader_ready = true, chapters_fetched = {}, timeline = {}, ai_helper = { settings = {} },
                ui = { document = {} }, log = function() end, triggerBackgroundMergeFetch = function() fetched = fetched + 1 end,
                _getFlatToc = function() return { { title = "Second Part", page = 5 }, { title = "I One", page = 7 } } end,
                isTocChapterContainer = function(_, entry) return container and entry.title == "Second Part" end,
            }, { __index = function(_, key)
                if key:find("^schedule") or key:find("Companion") or key == "syncReadingProgress" or key == "getReadingProgressPage"
                    or key == "applyPendingChapterRichFields" or key == "considerReadingQuestion" then return nil end
                return Plugin[key]
            end })
            plugin:onPageUpdate(5)
        end
        local ok, err = pcall(function() visit(false) visit(true) end)
        UIManager.scheduleIn = original
        if not ok then error(err) end
        assert.are.equal(1, fetched)
    end)

    it("does not estimate a birth that verified facts call unknown, nor go round for ever", function()
        local Rich, Facts = require("xray_rich_fields"), require("xray_reference_facts")
        local original, schedule = Facts.forSeries, UIManager.scheduleIn
        Facts.forSeries = function() return { by_name = { ["tom hale"] = { birth = false }, ["anna reed"] = {} } } end
        local tasks, saves = {}, 0
        UIManager.scheduleIn = function(_, _, fn) table.insert(tasks, fn) end
        local tom, anna = { name = "Tom Hale", age = "20" }, { name = "Anna Reed", age = "30" }
        local plugin = setmetatable({ characters = { tom, anna, { name = "Mark Cole" } },
            book_data = { chapter_narratives = { ["1:1"] = { date = "1316-07-16" } } },
            saveCurrentBookCache = function() saves = saves + 1 anna.birth_date = nil end, -- something undoes it
            spreadBirthEstimates = function() end, locateRealPlaces = function() end }, { __index = Rich })
        plugin:scheduleReadingEnrichment()
        local rounds = 0
        while #tasks > 0 and rounds < 20 do rounds = rounds + 1 table.remove(tasks, 1)() end
        Facts.forSeries, UIManager.scheduleIn = original, schedule
        assert.is_nil(tom.birth_date)
        assert.is_true(saves <= 2)
        assert.is_true(rounds < 6)
    end)

    describe("the update of the website", function()
        local Companion = require("xray_companion")
        local plugin, tasks, sent, finished, here, original
        before_each(function()
            tasks, sent, finished, here = {}, {}, nil, { slug = "s", book_index = 1, chapter_index = 3, page = 30 }
            original = UIManager.scheduleIn
            UIManager.scheduleIn = function(_, _, fn) table.insert(tasks, fn) end
            local store = { snapshotAt = function() return { people = { I1 = { name = "Anna" } } } end }
            plugin = setmetatable({ ui = { document = {} }, log = function() end,
                companionConfigured = function() return true end, companionSettings = function() return { url = "http://pc", token = "t", live = true } end,
                getSeriesGraphContext = function() local copy = {} for k, v in pairs(here) do copy[k] = v end return copy end,
                ensureCompanionGraph = function() return {}, nil, store end, companionDataSignature = function() return "sig" end,
                companionPeopleMet = function() return 1 end, addPagePeople = function(_, payload, ctx) payload.page_people = { ctx.page } end,
                buildCompanionSnapshotPayload = function(_, _, ctx, _, made) made.pause() return { page = ctx.page, snap = made.snap } end,
                httpPostJsonAsync = function(_, _, payload) table.insert(sent, payload) end, noteSyncStep = function() end,
            }, { __index = Companion })
            plugin:syncCompanionNow({ force = true, snapshot = true, inline = true, on_done = function(ok, reason) finished = { ok, reason } end })
        end)
        after_each(function() UIManager.scheduleIn = original end)
        local function step(count) for _ = 1, count do local task = table.remove(tasks, 1) if task then task() end end end

        it("is made in several steps, and tells the page of the moment it leaves", function()
            step(3)
            assert.are.equal(0, #sent) -- the screen can be drawn in between
            assert.are.equal(1, #tasks)
            here.page = 31
            step(10)
            assert.are.equal(1, #sent)
            assert.are.equal(31, sent[1].page)
            assert.are.same({ 31 }, sent[1].page_people)
        end)

        it("is dropped and asked for again when the reader is in another chapter", function()
            step(3)
            here.chapter_index = 4
            step(10)
            assert.are.equal(0, #sent)
            assert.are.same({ false, "moved" }, finished)
            assert.is_true(plugin._companion_snapshot_pending)
        end)

        it("stops with the book, and says so when something breaks", function()
            step(2)
            plugin.ui.document = {}
            step(10)
            assert.are.same({ false, "destroyed" }, finished)
            local reason
            plugin:runInSteps(function() error("broken", 0) end, function(why) reason = why end)
            step(1)
            assert.are.equal("broken", reason)
        end)
    end)

    describe("the people of the page", function()
        local Companion = require("xray_companion")
        local plugin, tasks, sent, original, names, saving
        before_each(function()
            tasks, sent, names, saving, original = {}, {}, nil, nil, UIManager.scheduleIn
            UIManager.scheduleIn = function(_, delay, fn) table.insert(tasks, { delay, fn }) end
            local ctx = { slug = "s", book_index = 1, chapter_index = 3, page = 30 }
            plugin = setmetatable({ log = function() end, _series_graph = { people = {} }, getSeriesGraphStore = function() return {} end,
                companionConfigured = function() return true end, companionSettings = function() return { url = "http://pc", token = "t", live = true } end,
                getSeriesGraphContext = function() return ctx end, companionNeedsSnapshot = function() return false end,
                companionDataSignature = function() return "sig" end, buildCompanionManifest = function() return { page = 30 } end,
                peopleOnPage = function() return names end, companionLacksNamed = function() return false end,
                httpPostJsonAsync = function(_, _, payload, _, callback) table.insert(sent, payload) callback(200, {}) end,
                cache_manager = { isCacheSavePending = function() return saving end, whenCacheSaved = function() end },
                companionCachePaths = function() return { "book" } end,
                _companion_last = { book_index = 1, chapter_index = 3, page = 29, data_sig = "sig" },
            }, { __index = Companion })
        end)
        after_each(function() UIManager.scheduleIn = original end)
        local function run() while #tasks > 0 do table.remove(tasks, 1)[2]() end end

        it("follow by themselves when the text was searched after the page was sent", function()
            plugin:scheduleCompanionSync()
            run()
            assert.are.equal(1, #sent)
            assert.is_nil(sent[1].page_people)
            names = { "@I1@" }
            plugin:companionNamesFound()
            run()
            assert.are.equal(2, #sent) -- although the page is the same
            assert.are.same({ "@I1@" }, sent[2].page_people)
            plugin:companionNamesFound()
            run()
            assert.are.equal(2, #sent)
        end)

        it("are sent even while the book is saved without end", function()
            saving = true
            plugin:scheduleCompanionSync()
            table.remove(tasks, 1)[2]()
            assert.are.equal(0, #sent)
            assert.is_true(tasks[1][1] <= 6)
            run()
            assert.are.equal(1, #sent)
        end)
    end)

    it("prepares a text once to find a thousand entries in it", function()
        local Rich = require("xray_rich_fields")
        local people = { { name = "Anna Reed", aliases = { "Anna" } }, { name = "Tom Hale", aliases = { "Tom" } }, { name = "Li" }, { name = "Anna", aliases = {} } }
        local named = Rich.mentionFinder("Anna  Reed met Tom’s friend Li.", people)
        assert.is_true(named(people[1]))
        assert.is_true(named(people[2]))
        assert.is_false(named(people[3])) -- too short to mean anything
        assert.is_false(Rich.mentionFinder("Anna Reed left.", people)({ name = "Another", aliases = { "Anna" } })) -- part of a longer name
        assert.is_true(Rich.entityMentionedInText(people[2], "tom hale", people))
        local moments = Rich.mapMomentCharacters({ { characters = { "tom", "Anna Reed", "Nobody" } } }, { I1 = people[1], I2 = people[2] })
        assert.are.same({ "@I2@", "@I1@", "Nobody" }, moments[1].characters)
    end)

    it("does not walk through the whole plugin to prepare the links of a sheet", function()
        local UI = require("xray_ui")
        local looked = 0
        local book = setmetatable({}, { __index = function() looked = looked + 1 return nil end })
        local link = { type = "ScrollHtmlWidget", plugin = book }
        local dialog = { plugin = book, { { link, plugin = book } }, _added_widgets = { { type = "ScrollHtmlWidget" } } }
        UI.bindSheetLinkDialog({}, dialog, dialog)
        assert.are.equal(dialog, link.dialog)
        assert.are.equal(dialog, dialog._added_widgets[1].dialog)
        assert.are.equal(0, looked)
    end)

    it("works out the importance of an entry once, however long the list", function()
        local EntityList = require("xray_entity_list")
        local asked, items = 0, {}
        for i = 1, 200 do items[i] = { name = "Person " .. i, role = i % 3 == 0 and "Protagonist" or "Minor", states = { { chapter_index = i % 9 } } } end
        local list = setmetatable({ mode = "characters", raw_items = items, sort_mode = "importance", plugin = {
            ai_helper = { settings = { spoiler_setting = "spoiler_free" } },
            resolveEntityState = function(_, entity) asked = asked + 1 return entity.role end } }, { __index = EntityList })
        list:prepareItems()
        assert.are.equal(200, #list.items)
        assert.are.equal("Protagonist", list.items[1].role)
        assert.are.equal(200, asked)
    end)
end)
