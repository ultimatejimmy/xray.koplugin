require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Library = require("xray_library")
local VolumeStore = require("xray_volume_store")

if not SQ3.available then
    describe("xray_library", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

local BOOK = "/books/two.epub"
local function place(chapter, share)
    return { chapter_index = chapter, chapter_pct = share, chapter_title = "Part " .. chapter, page_hint = 100 * (chapter + 1) + math.floor(99 * share + 0.5),
        ch_start_page = 100 * (chapter + 1), ch_end_page = 100 * (chapter + 1) + 99 }
end
local function state(chapter, share, text, role)
    local out = place(chapter, share)
    out.description, out.role, out.status, out.evidence = text, role, "alive", "proof; of " .. text
    return out
end
local function person(name, chapter, text, role, aliases)
    return { name = name, aliases = aliases or {}, visible_from = place(chapter, 0), states = { state(chapter, 0, text, role) } }
end
local function book()
    return { title = "Two", author = "Nobody", series = "The Saga", series_index = 2, series_slug = "saga", chapters_fetched = { ["Part 1_100"] = true },
        characters = { person("Karl", 1, "Karl, a guest.", "guest", { "the Fox" }), person("Nora", 2, "Nora arrives.", "nurse"), person("Otto", 1, "Otto cooks.", "cook") },
        locations = { { name = "Port", aliases = {}, lat = 1.25, lon = -2.5, geo_status = "ok", visible_from = place(1, 0), states = { state(1, 0, "A harbour.") } } },
        terms = { { name = "League", aliases = { "leagues" }, category = "Measure", definition = "A measure.", visible_from = place(2, 0.5) } },
        historical_figures = {},
        timeline = { { chapter = "Part 1", chapter_index = 1, chapter_pct = 0.2, event = "It begins.", date = "1310", place = "Port",
            moments = { { at = "1310", label = "Dawn", summary = "A knock.", place = "Port", characters = { "Karl", "Someone" } } } } },
        chapter_relations = { ["Part 1_100"] = { { from = "Karl", to = "Otto", kind = "ASSO" } } },
    }
end

-- What the reader could see of a book, in an order of its own
local function seen(data)
    local lines = {}
    local function gate(g) return g and string.format("%s/%.4f", tostring(g.chapter_index), g.chapter_pct or -1) or "-" end
    for _, list in ipairs({ "characters", "historical_figures", "locations", "terms" }) do
        for _, item in ipairs(data[list] or {}) do
            if item.source ~= "series_prior" then
                local parts = { list, item.name, gate(item.visible_from), "sex=" .. tostring(item.gender), "job=" .. tostring(item.occupation), "cat=" .. tostring(item.category),
                    "lat=" .. tostring(item.lat), "locked=" .. tostring(item.name_locked) }
                local names = {}
                for _, name in ipairs(item.aliases or {}) do names[#names + 1] = name:lower() .. "@" .. gate((item.alias_visible_from or {})[name:lower()]) end
                table.sort(names)
                parts[#parts + 1] = "names=" .. table.concat(names, ",")
                for _, one in ipairs(item.states or {}) do parts[#parts + 1] = gate(one) .. "=" .. tostring(one.description) .. "|" .. tostring(one.role) .. "|" .. tostring(one.evidence) end
                if not item.states then parts[#parts + 1] = gate(item.visible_from) .. "=" .. tostring(item.definition or item.description) .. "|nil|nil" end
                for _, one in ipairs(item.user_edits or {}) do for field, value in pairs(one.fields) do parts[#parts + 1] = "edit " .. gate(one) .. field .. "=" .. value end end
                local quotes = {}
                for _, one in ipairs(item.quotes or {}) do quotes[#quotes + 1] = one end
                table.sort(quotes)
                parts[#parts + 1] = "quotes=" .. table.concat(quotes, ",")
                lines[#lines + 1] = table.concat(parts, " ; ")
            end
        end
    end
    table.sort(lines)
    for _, event in ipairs(data.timeline or {}) do
        lines[#lines + 1] = "event " .. gate(event) .. event.event .. tostring(event.date) .. tostring(event.place) .. #(event.moments or {})
        for _, one in ipairs(event.moments or {}) do lines[#lines + 1] = one.label .. one.summary .. table.concat(one.characters or {}, ",") end
    end
    return table.concat(lines, "\n")
end

describe("xray_library", function()
    local file, saved, original = nil, 0, {}
    before_each(function()
        file = os.tmpname():gsub("\\", "/") .. ".sqlite3"
        Library.options = { SQ3 = SQ3, path = file, wal = false }
        for path in pairs(Library.sessions) do Library.sessions[path] = nil end
        original.loadFile, original.filesOfSeries = VolumeStore.loadFile, VolumeStore.filesOfSeries
        VolumeStore.loadFile = function() return nil end
        VolumeStore.filesOfSeries = function() return {} end
        original.oldFile = require("xray_cachemanager").oldFile
        require("xray_cachemanager").oldFile = function() return nil end
    end)
    after_each(function()
        Library.options = {}
        VolumeStore.loadFile, VolumeStore.filesOfSeries = original.loadFile, original.filesOfSeries
        require("xray_cachemanager").oldFile = original.oldFile
        for _, suffix in ipairs({ "", "-wal", "-shm", "-journal", ".day", ".day2" }) do os.remove(file .. suffix) end
    end)
    local function fresh() Library.sessions[BOOK] = nil return Library.load(BOOK) end
    local function changes() local r = Library.last_report return r.added + r.replaced + r.withdrawn + r.back + r.merged + r.deleted end
    local function find(data, name) for i, item in ipairs(data.characters) do if item.name == name then return item, i end end end

    it("notes the place of the reader in the book, forward and back", function()
        local before, place = Library.place_of, { chapter = 4, at = 0.5 }
        Library.place_of = function(path) return path == BOOK and { place = place } or {} end
        local function noted() return Library.with(function(store) return store:find("reading") end) end
        Library.save(BOOK, book())
        local rows = noted()
        assert.equals(1, #rows)
        assert.equals(4, rows[1].chapter)
        assert.equals(0.5, rows[1].at)
        place = { chapter = 2, at = 0 }
        Library.save(BOOK, fresh())
        assert.equals(2, noted()[1].chapter)
        assert.equals(1, #noted())
        Library.place_of = before
    end)

    it("places the moments of a chapter inside it, also those written before, and then writes nothing more", function()
        local data = book()
        data.timeline[1].chapter_pct = 1
        for i = 2, 4 do data.timeline[1].moments[i] = { at = "1310", label = "Hour " .. i, summary = "Then " .. i .. ".", characters = { "Karl" } } end
        Library.save(BOOK, data)
        local function places() return Library.with(function(store)
            local View, out = require("xray_view"), {}
            local story = store:find("story")[1].id
            local head = View.new(store, { story = story, chapter = 1, at = 1 }):events()[1]
            for _, share in ipairs({ 0, 0.2, 0.4, 0.99 }) do out[#out + 1] = #View.new(store, { story = story, chapter = 1, at = share }):partsOf(head.id) end
            local part = View.new(store, { story = story, chapter = 1, at = 1 }):partsOf(head.id)[2]
            return table.concat(out, " ") .. " " .. View.new(store, { story = story, chapter = 1, at = 1 }):saidIn(part.id, "who")[1]
        end) end
        assert.equals("1 2 3 4 Karl", places())
        -- As an earlier version had written them
        Library.with(function(store) store:write(function()
            store:_run('UPDATE "event" SET "known_at"=1 WHERE "part_of" IS NOT NULL', {}, 0)
            store:_run('UPDATE "event_entity" SET "known_at"=1', {}, 0)
            store:remove("housekeeping", { owner = "", key = "part_places" })
        end) end)
        Library._keys_of = nil
        assert.equals("1 2 3 4 Karl", places())
        local after = fresh()
        assert.equals(4, #after.timeline[1].moments)
        after.timeline[1].event = "It begins again."
        Library.save(BOOK, after)
        assert.equals("1 2 3 4 Karl", places())
        assert.equals(4, #fresh().timeline[1].moments)
    end)

    it("says whether a file is already that volume of that series, so that nothing is copied again", function()
        Library.save(BOOK, book())
        local slug, number = Library.with(function(store) local one = store:find("book")[1] return one.series_id, one.series_number end)
        assert.is_false(Library.keepsVolume(slug, number, BOOK)) -- the series itself is not kept yet
        Library.saveSeries(slug, { series_slug = slug, books = {}, book_paths = {} })
        assert.is_true(Library.keepsVolume(slug, number, BOOK))
        assert.is_false(Library.keepsVolume(slug, number + 1, BOOK))
        assert.is_false(Library.keepsVolume("other", number, BOOK))
        assert.is_false(Library.keepsVolume(slug, number, "/books/unknown.epub"))
    end)

    it("asks Lua to clean up sooner, and leaves a lower setting alone", function()
        local Memory, before = require("xray_memory"), collectgarbage("setpause", 200)
        Memory.keepLow()
        assert.equals(Memory.PAUSE, collectgarbage("setpause", 110))
        Memory.keepLow()
        assert.equals(110, collectgarbage("setpause", before))
    end)

    it("does not write once more, at every save, what is there twice", function()
        Library.save(BOOK, book())
        Library.with(function(store)
            local karl = store:find("name", { text = "Karl" })[1]
            for i = 1, 2 do
                store:add("fact", { entity_id = karl.entity_id, field = "quote", value = "Never.", source = "import", known_story = karl.known_story, known_chapter = i, known_at = 0 })
                store:add("name", { entity_id = karl.entity_id, text = "the Wolf", key = "the wolf", kind = "refused", source = "reader", known_story = karl.known_story, known_chapter = i, known_at = 0 })
            end
        end)
        local counts = {}
        for i = 1, 4 do
            local data = fresh()
            local karl = find(data, "Karl")
            assert.equals(1, #karl.quotes)
            assert.equals(1, #karl.rejected_aliases)
            karl.touched = i
            Library.save(BOOK, data)
            counts[i] = Library.with(function(store) return #store:find("fact") + #store:find("name") end)
        end
        assert.equals(counts[2], counts[4])
    end)

    it("keeps who and what is named in a chapter, by entity", function()
        Library.save(BOOK, book())
        local karl, port = Library.with(function(store)
            local a, b = store:find("name", { text = "Karl" })[1].entity_id, store:find("name", { text = "Port" })[1].entity_id
            store:put("housekeeping", { owner = a, key = "person", value = "I1" })
            return a, b
        end)
        assert.equals(2, Library.keepNamed(BOOK, { [1] = { people = { "@I1@", "@I99@" }, places = { "port" } }, [2] = { people = {} } }))
        assert.equals(0, Library.keepNamed(BOOK, { [2] = { people = {} } }))
        local rows = Library.with(function(store) return store:find("housekeeping", { key = "named" }) end)
        table.sort(rows, function(x, y) return x.owner < y.owner end)
        assert.equals(('{"people":["%s"],"places":["%s"]}'):format(karl, port), rows[1].value)
        assert.equals('{"people":[],"places":[]}', rows[2].value)
    end)

    it("makes the keys of names again, once, when the way to make them has changed", function()
        Library.save(BOOK, book())
        local function keys(work) return Library.with(function(store)
            if work then work(store) end
            local out = {}
            for i, row in ipairs(store:query({ "text", "key" }, "SELECT text, key FROM name ORDER BY id")) do out[i] = row.text .. "=" .. row.key end
            return table.concat(out, ",")
        end) end
        local right = keys()
        Library._keys_of = nil
        local wrong = keys(function(store) store:write(function()
            store:_run('UPDATE "name" SET "key"=?', { "OLD" }, 1)
            store:remove("housekeeping", { owner = "", key = "name_keys" })
        end) end)
        assert.is_true(wrong ~= right)
        Library._keys_of = nil
        assert.equals(right, keys())
    end)

    it("knows nothing of a book never analysed, and keeps a first analysis", function()
        assert.is_nil(Library.load(BOOK))
        assert.is_true(Library.save(BOOK, { characters = {}, chapters_fetched = {} }))
        assert.is_false(Library.has(BOOK))
        assert.is_true(Library.save(BOOK, book()))
        local data = fresh()
        assert.are.equal(seen(book()), seen(data))
        assert.are.equal("The Saga", data.series)
        assert.are.equal(2, data.series_index)
        assert.is_true(data.chapters_fetched["Part 1_100"])
        assert.are.equal("Otto", data.chapter_relations["Part 1_100"][1].to)
        assert.are.equal(-2.5, data.locations[1].lon)
    end)

    it("writes nothing when nothing changed, one entry when one did", function()
        Library.save(BOOK, book())
        local data = fresh()
        Library.save(BOOK, data)
        assert.are.equal(0, changes())
        find(data, "Karl").states[1].description = "Karl, a spy."
        data.last_fetch_page = 120
        Library.save(BOOK, data)
        assert.are.equal(1, Library.last_report.added)
        assert.are.equal(1, Library.last_report.replaced)
        assert.are.equal(120, fresh().last_fetch_page)
        assert.are.equal("Karl, a spy.", find(fresh(), "Karl").states[1].description)
        data.last_fetch_page = nil
        Library.save(BOOK, data)
        assert.is_nil(fresh().last_fetch_page)
    end)

    it("merges, and undoes the merge, with everything each one knew", function()
        Library.save(BOOK, book())
        local data = fresh()
        local before = seen(data)
        local karl = find(data, "Karl")
        local otto, at = find(data, "Otto")
        table.remove(data.characters, at)
        table.insert(karl.aliases, "Otto")
        data.entity_merges = { { category = "characters", keep = "Karl", name = "Karl", removed = "Otto", aliases = {}, entity = otto } }
        Library.save(BOOK, data)
        assert.are.equal(1, Library.last_report.merged)
        data = fresh()
        assert.are.equal(2, #data.characters)
        assert.are.equal("Otto", find(data, "Karl").aliases[2])
        -- undone from the record, as the menu does
        local back = data.entity_merges[1].entity
        data.entity_merges = nil
        table.insert(data.characters, back)
        find(data, "Karl").aliases = { "the Fox" }
        Library.save(BOOK, data)
        assert.are.equal(1, Library.last_report.back)
        assert.are.equal(before, seen(fresh()))
    end)

    it("parts an old merge without taking a name another volume gave", function()
        local one, two = book(), book()
        one.title, one.series_index = "One", 1
        one.characters = { person("Karl", 3, "Karl was young.", "page", { "Otto", "the Fox" }) }
        local otto = table.remove(two.characters, 3)
        two.characters[1].aliases = { "the Fox", "Otto" }
        two.entity_merges = { { category = "characters", keep = "Karl", removed = "Otto", name = "Karl", aliases = {}, entity = otto } }
        VolumeStore.loadFile = function(path) return { path = path, title = "Two", series_slug = "saga", series_index = 2, data = two } end
        VolumeStore.filesOfSeries = function()
            return { { path = "/books/one.epub", title = "One", series_index = 1, data = one }, { path = BOOK, title = "Two", series_index = 2, data = two } }
        end
        assert.are.equal(2, #fresh().characters)
        assert.is_true(Library.unmerge(BOOK, Library.joined()["otto"], "saga", { removed = "Otto" }))
        local data = fresh()
        assert.are.equal(3, #data.characters)
        assert.are.equal(1, #find(data, "Karl").aliases)
        assert.are.equal(2, #Library.peek("/books/one.epub").characters[1].aliases)
    end)

    it("deletes, and brings back", function()
        Library.save(BOOK, book())
        local data = fresh()
        local before = seen(data)
        local nora, at = find(data, "Nora")
        table.remove(data.characters, at)
        data.deleted_entities = { { name = "Nora", category = "characters", entity = nora } }
        Library.save(BOOK, data)
        assert.are.equal(1, Library.last_report.deleted)
        data = fresh()
        assert.is_nil(find(data, "Nora"))
        table.insert(data.characters, data.deleted_entities[1].entity)
        data.deleted_entities = nil
        Library.save(BOOK, data)
        assert.are.equal(before, seen(fresh()))
    end)

    it("takes an earlier version back, whose entries carry no number", function()
        Library.save(BOOK, book())
        local data = fresh()
        find(data, "Karl").states[1].description = "Damaged."
        table.remove(data.characters, 2)
        Library.save(BOOK, data)
        Library.save(BOOK, book())
        assert.are.equal(seen(book()), seen(fresh()))
        assert.are.equal(3, #fresh().characters)
    end)

    it("refuses to empty a book, and keeps everything when a write fails", function()
        Library.save(BOOK, book())
        assert.is_false(Library.save(BOOK, { title = "Two", characters = {}, locations = {}, terms = {}, timeline = {} }))
        local data = fresh()
        local before = seen(data)
        find(data, "Karl").states[1].description = "Karl, a spy."
        data.timeline[1].chapter = {}
        assert.is_false(Library.save(BOOK, data))
        assert.are.equal(before, seen(fresh()))
        data.timeline[1].chapter = "Part 1"
        assert.is_true(Library.save(BOOK, data))
        assert.are.equal("Karl, a spy.", find(fresh(), "Karl").states[1].description)
    end)

    it("starts again from nothing after a clearing, and does not bring the old files back", function()
        Library.save(BOOK, book())
        Library.clear(BOOK)
        VolumeStore.loadFile = function() return { path = BOOK, title = "Two", data = book() } end
        assert.is_nil(fresh())
        assert.is_nil(Library.series("saga"))
        Library.save(BOOK, book())
        assert.are.equal(seen(book()), seen(fresh()))
    end)

    it("brings a whole series over when one of its books opens, once", function()
        local one = book()
        one.title, one.series_index = "One", 1
        one.characters = { person("Karl", 3, "Karl was young.", "page") }
        local asked = 0
        VolumeStore.loadFile = function(path) return { path = path, title = "Two", series_slug = "saga", series_index = 2, data = book() } end
        VolumeStore.filesOfSeries = function()
            asked = asked + 1
            return { { path = "/books/one.epub", title = "One", series_index = 1, data = one }, { path = BOOK, title = "Two", series_index = 2, data = book() } }
        end
        assert.are.equal(seen(book()), seen(fresh()))
        assert.are.equal("Karl was young.", Library.load("/books/one.epub").characters[1].states[1].description)
        assert.are.equal(1, asked)
        local series = Library.series("saga")
        assert.are.equal("/books/one.epub", series.book_paths[1])
        assert.are.equal(3, #series.books[2].characters)
        assert.are.equal(find(fresh(), "Karl").entity_id, Library.load("/books/one.epub").characters[1].entity_id)
    end)

    it("keeps of a series what no book here holds", function()
        Library.save(BOOK, book())
        local series = Library.series("saga")
        series.books[1] = { title = "One", source = "roster", timeline = { { event = "Told by others." } } }
        series.book_paths[1], series.series_name = "/books/one.epub", "The Saga"
        assert.is_true(Library.saveSeries("saga", series))
        local stamp = Library.seriesStamp("saga")
        series = Library.series("saga")
        assert.are.equal("Told by others.", series.books[1].timeline[1].event)
        assert.are.equal("The Saga", series.series_name)
        assert.are.equal(3, #series.books[2].characters)
        Library.saveSeries("saga", series)
        assert.are.equal(stamp, Library.seriesStamp("saga"))
        local data = fresh()
        find(data, "Nora").occupation = "nurse"
        Library.save(BOOK, data)
        assert.are_not.equal(stamp, Library.seriesStamp("saga"))
    end)

    it("does not write a book whose file cannot be opened", function()
        Library.options.SQ3 = { open = function() error("disk full", 0) end }
        local data, problem = Library.load(BOOK)
        assert.is_nil(data)
        assert.is_not_nil(problem)
        assert.is_false(Library.save(BOOK, book()))
        Library.options.SQ3 = SQ3
    end)

    describe("behind the cache manager", function()
        local CacheManager, manager, UIManager, waiting, old = require("xray_cachemanager"), nil, require("ui/uimanager"), {}, {}
        before_each(function()
            os.execute("mkdir -p /tmp/two.sdr")
            manager = CacheManager:new()
            manager.getCachePath = function() return "/tmp/two.sdr/xray_cache.lua" end
            manager.ensureDirectory = function() return true end
            manager.scheduleVolumeSave = function() end
            waiting, old.schedule = {}, UIManager.scheduleIn
            UIManager.scheduleIn = function(_, delay, work) waiting[#waiting + 1] = { delay, work } end
        end)
        after_each(function()
            UIManager.scheduleIn = old.schedule
            CacheManager._pending_by_file = {}
            os.execute("rm -rf /tmp/two.sdr")
        end)

        it("writes a burst of saves once, and shows what waits", function()
            local data, answers = book(), 0
            for i = 1, 5 do
                data.characters[1].states[1].description = "Karl " .. i
                assert.is_true(manager:asyncSaveCache(BOOK, data, function(ok) if ok then answers = answers + 1 end end))
            end
            assert.is_false(Library.has(BOOK))
            assert.is_true(manager:isCacheSavePending(BOOK))
            assert.are.equal("Karl 5", manager:loadCache(BOOK).characters[1].states[1].description)
            local writes = 0
            for _, one in ipairs(waiting) do if one[1] == 1.5 then writes = writes + 1 one[2]() end end
            assert.are.equal(1, writes)
            assert.are.equal(5, answers)
            assert.is_false(manager:isCacheSavePending(BOOK))
            assert.are.equal("Karl 5", find(fresh(), "Karl").states[1].description)
        end)

        it("writes at once when the book closes", function()
            manager:asyncSaveCache(BOOK, book())
            manager:flushAsyncSaves()
            assert.is_true(Library.has(BOOK))
            for _, one in ipairs(waiting) do one[2]() end
            assert.are.equal(3, #fresh().characters)
        end)

        it("wakes nobody when nothing changed, or only the page", function()
            local data = book()
            manager:saveCache(BOOK, data)
            local before, written = Library.stamp(BOOK), 0
            manager.writeCacheStamp = function() written = written + 1 end
            manager:saveCache(BOOK, data)
            data.reading_progress_page = 250
            manager:saveCache(BOOK, data)
            assert.are.equal(0, written)
            assert.are.equal(before, Library.stamp(BOOK))
            assert.are.equal(250, Library.peek(BOOK).reading_progress_page)
            data.characters[1].states[1].description = "Karl, a spy."
            manager:saveCache(BOOK, data)
            assert.are.equal(1, written)
            assert.are_not.equal(before, Library.stamp(BOOK))
        end)

        it("keeps copies of earlier volumes out of the library", function()
            local data = book()
            table.insert(data.characters, 1, { name = "Old friend", source = "series_prior", description = "From before." })
            assert.is_true(manager:saveCache(BOOK, data))
            assert.are.equal(3, #Library.peek(BOOK).characters)
            assert.are.equal(4, #data.characters)
        end)
    end)

    -- Whatever is done to a book, what is read again from the file is what was saved
    it("gives back what was saved after hundreds of changes at random", function()
        local from, to = (os.getenv("XRAY_SEEDS") or "1-4"):match("(%d+)%-(%d+)") -- more: XRAY_SEEDS=1-60
        for seed = tonumber(from), tonumber(to) do
            math.randomseed(seed)
            Library.clear(BOOK)
            Library.save(BOOK, book())
            local data, count, graves, unions = fresh(), 0, {}, {}
            local function pick() return data.characters[math.random(#data.characters)] end
            local acts = {
                function() local s = pick().states s[math.random(#s)].description = "Text " .. math.random(1e6) end,
                function() local p = pick() local last = p.states[#p.states] table.insert(p.states, state(last.chapter_index + 1, math.random(0, 8) / 8, "Later " .. math.random(1e6), "role " .. math.random(4))) end,
                function() local s = pick().states if #s > 1 then table.remove(s, math.random(2, #s)) end end,
                function() count = count + 1 table.insert(data.characters, person("New " .. count, math.random(1, 9), "Here " .. count, "extra")) end,
                function() count = count + 1 table.insert(pick().aliases, "Alias " .. count) end,
                function() local p = pick() if #p.aliases > 0 then table.remove(p.aliases, math.random(#p.aliases)) end end,
                function() local p = pick() p.quotes = p.quotes or {} count = count + 1 table.insert(p.quotes, "Said " .. count) end,
                function() pick().occupation = "Job " .. math.random(50) end,
                function() pick().gender = math.random(2) == 1 and "homme" or "женщина" end,
                function()
                    local p = pick()
                    local first = p.states[1]
                    p.user_edits = { place(first.chapter_index, first.chapter_pct) }
                    p.user_edits[1].fields = { role = "Mine " .. math.random(50) }
                end,
                function() pick().user_edits = nil end,
                function()
                    if #data.characters < 3 then return end
                    local at = math.random(#data.characters)
                    local gone = table.remove(data.characters, at)
                    data.deleted_entities = data.deleted_entities or {}
                    table.insert(data.deleted_entities, { name = gone.name, category = "characters", entity = gone })
                end,
                function()
                    local list = data.deleted_entities
                    if list and #list > 0 then table.insert(data.characters, table.remove(list).entity) if #list == 0 then data.deleted_entities = nil end end
                end,
                function()
                    if #data.characters < 3 then return end
                    local gone = table.remove(data.characters, math.random(#data.characters))
                    local keep = pick()
                    data.entity_merges = data.entity_merges or {}
                    table.insert(data.entity_merges, { category = "characters", keep = keep.name, name = keep.name, removed = gone.name, aliases = gone.aliases, entity = gone })
                    local has = {}
                    for _, name in ipairs(keep.aliases) do has[name] = true end
                    for _, name in ipairs({ gone.name, unpack(gone.aliases) }) do if not has[name] then table.insert(keep.aliases, name) end end
                end,
                function() data.timeline[1].event = "Event " .. math.random(1e6) end,
                function() count = count + 1 table.insert(data.timeline, { chapter = "Part " .. count, chapter_index = count, chapter_pct = 1, event = "Told " .. count }) end,
                function() data.terms[1].definition = "Meaning " .. math.random(1e6) end,
                function() data = fresh() end, -- the book is closed and opened
                function() -- a merge, undone at once
                    if #data.characters < 3 then return end
                    Library.save(BOOK, data)
                    data = fresh()
                    local before = seen(data)
                    local gone = table.remove(data.characters, math.random(#data.characters))
                    local keep = pick()
                    for _, name in ipairs({ gone.name, unpack(gone.aliases) }) do table.insert(keep.aliases, name) end
                    for _, one in ipairs(gone.states) do table.insert(keep.states, one) end
                    keep.states[1].description = keep.states[1].description .. " And " .. gone.states[1].description
                    keep.occupation = "Both"
                    local old = data.entity_merges
                    data.entity_merges = { unpack(old or {}) }
                    table.insert(data.entity_merges, { category = "characters", keep = keep.name, name = keep.name, removed = gone.name, aliases = {}, entity = gone })
                    Library.save(BOOK, data)
                    assert.is_true(Library.unmerge(BOOK, gone.entity_id))
                    data = fresh()
                    if seen(data) ~= before then error("undone merge, seed " .. seed .. "\nBEFORE\n" .. before .. "\nAFTER\n" .. seen(data), 0) end
                    data.entity_merges = old
                end,
            }
            for step = 1, 60 do
                local act = math.random(#acts)
                acts[act]()
                assert.is_true(Library.save(BOOK, data))
                local wanted, got = seen(data), seen(Library.peek(BOOK))
                if wanted ~= got then
                    local a, b = {}, {}
                    for line in wanted:gmatch("[^\n]+") do a[line] = true end
                    for line in got:gmatch("[^\n]+") do b[line] = true end
                    local text = "seed " .. seed .. " step " .. step .. " act " .. act
                    for line in pairs(a) do if not b[line] then text = text .. "\n  saved: " .. line end end
                    for line in pairs(b) do if not a[line] then text = text .. "\n  read:  " .. line end end
                    error(text, 0)
                end
                Library.save(BOOK, data)
                assert.are.equal(0, changes())
            end
        end
    end)

    it("keeps a short name that is only hidden because two people share it", function()
        local data = book()
        data.characters = { person("Karl Holt", 1, "A guest.", "guest", { "Holt", "the Fox" }), person("Nora Holt", 1, "A nurse.", "nurse") }
        assert.is_true(Library.save(BOOK, data))
        data = Library.load(BOOK)
        local plugin = setmetatable({ characters = data.characters, historical_figures = {} }, { __index = require("xray_fetch") })
        for _ = 1, 2 do
            plugin:stripHomonymAliasesFromCharacters()
            assert.are.same({ "the Fox" }, data.characters[1].aliases)
            data.characters[1].states[1].role = data.characters[1].states[1].role .. "!"
            assert.is_true(Library.save(BOOK, data))
            assert.are.equal(0, Library.last_report.withdrawn)
            assert.are.same({ "the Fox" }, data.characters[1].aliases)
        end
        assert.are.same({ "Holt", "the Fox" }, Library.peek(BOOK).characters[1].aliases)
        -- Taken out by the reader: it does not come back with the others
        data.characters[1].rejected_aliases = { "Holt" }
        assert.is_true(Library.save(BOOK, data))
        assert.are.same({ "the Fox" }, Library.peek(BOOK).characters[1].aliases)
    end)

    it("does not say again a name taken out at another place on another device", function()
        local data = book()
        assert.is_true(Library.save(BOOK, data))
        Library.with(function(store)
            local first = store:find("name", { text = "the Fox" })[1]
            store:write(function()
                store:add("name", { entity_id = first.entity_id, text = "the Fox", key = first.key, kind = "refused", source = "reader",
                    known_story = first.known_story, known_chapter = 2, known_at = 0.5 })
            end)
        end)
        Library.sessions[BOOK] = nil
        data = Library.load(BOOK)
        data.characters[1].states[1].role = "host"
        assert.is_true(Library.save(BOOK, data))
        local count = Library.with(function(store) return #store:find("name", { kind = "refused" }) end)
        assert.are.equal(1, count)
    end)
end)
