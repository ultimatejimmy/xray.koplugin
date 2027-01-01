require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Library, Reader, Writer = require("xray_library"), require("xray_reader"), require("xray_writer")

if not SQ3.available then
    describe("the two doors of the library", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

-- docs/plan-screens.md, step 2
describe("the two doors of the library", function()
    local ONE, TWO = "/books/one.epub", "/books/two.epub"
    local file, id
    local function at(chapter, share) return { chapter = chapter, at = share or 0 } end
    local function count() return Library.with(function(store) return store:find("device", { id = store.device })[1].received end) end
    local function edit(place, one)
        local made, why = Writer.write(TWO, place, { one })
        return made and made[1], why
    end
    local function person(place, fields, from_here) return edit(place, { kind = "person", person = id.karl, fields = fields, from_here = from_here }) end

    before_each(function()
        file = os.tmpname():gsub("\\", "/") .. ".sqlite3"
        Library.options = { SQ3 = SQ3, path = file, wal = false }
        Reader.forget()
        id = {}
        Library.with(function(store)
            store:write(function()
                store:put("series", { id = "saga", title = "Saga" })
                for number, path in ipairs({ ONE, TWO }) do
                    local book = "b" .. number
                    store:put("book", { id = book, title = "Volume " .. number, series_id = "saga", series_number = number })
                    store:put("story", { id = book .. "#1", book_id = book, number = 1 })
                    store:put("housekeeping", { owner = book, key = "path", value = path })
                    for chapter = 1, 9 do store:put("chapter", { id = book .. "#1/" .. chapter, story_id = book .. "#1", number = chapter }) end
                end
                local function row(name, book, chapter, values)
                    values.known_story, values.known_chapter, values.known_at, values.source = "b" .. book .. "#1", chapter, 0, values.source or "import"
                    if values.text then values.key = values.text:lower() end
                    return store:add(name, values)
                end
                for _, name in ipairs({ "karl", "nora" }) do
                    id[name] = store:add("entity", { scope_kind = "series", scope_id = "saga" })
                    row("name", name == "karl" and 1 or 2, 1, { entity_id = id[name], text = name == "karl" and "Karl" or "Nora", kind = "main" })
                    row("fact", name == "karl" and 1 or 2, 1, { entity_id = id[name], field = "kind", value = "person" })
                end
                row("name", 2, 2, { entity_id = id.karl, text = "the Fox", kind = "alias" })
                row("name", 2, 7, { entity_id = id.karl, text = "the King", kind = "alias" })
                row("fact", 1, 3, { entity_id = id.karl, field = "description", value = "A boy of the port." })
                row("fact", 2, 2, { entity_id = id.karl, field = "description", value = "A guest." })
                row("fact", 2, 7, { entity_id = id.karl, field = "description", value = "He is crowned." })
                row("fact", 2, 2, { entity_id = id.karl, field = "role", value = "guest" })
                row("fact", 2, 3, { entity_id = id.karl, field = "role", value = "guest" })
                row("fact", 2, 2, { entity_id = id.karl, field = "quote", value = "Good evening." })
            end)
        end)
    end)
    after_each(function()
        Library.options = {}
        Reader.forget()
        os.remove(file)
    end)

    it("shows a sheet as it is at the place of the reader", function()
        local sheet = Reader.sheet(TWO, at(4), id.karl)
        assert.are.equal("Karl", sheet.name)
        assert.are.same({ "the Fox" }, sheet.aliases)
        assert.are.equal("A guest.", sheet.text)
        assert.are.equal("guest", sheet.role)
        assert.are.same({ "Good evening." }, sheet.quotes)
        assert.are.equal(1, #sheet.earlier)
        assert.are.equal("A boy of the port.", sheet.earlier[1].text)
        assert.are.equal("Volume 1", sheet.earlier[1].title)
        assert.are.equal("He is crowned.", Reader.sheet(TWO, at(7), id.karl).text)
        assert.are.equal("He is crowned.", Reader.sheet(TWO, { chapter = 1, at = 0, whole = true }, id.karl).text)
        -- In the first volume, nothing of the second
        assert.is_nil(Reader.sheet(ONE, at(9), id.nora))
        assert.are.same({}, Reader.sheet(ONE, at(9), id.karl).aliases)
        assert.is_nil(Reader.sheet("/books/none.epub", at(1), id.karl))
    end)

    it("gives the words of this volume first, each once, and the sex from the start", function()
        Library.with(function(store)
            for _, one in ipairs({ { 1, 4, "quote", "Long ago." }, { 2, 3, "quote", "Good  evening." }, { 2, 8, "sex", "M" } }) do
                store:add("fact", { entity_id = id.karl, field = one[3], value = one[4], known_story = "b" .. one[1] .. "#1", known_chapter = one[2], known_at = 0, source = "ai" })
            end
        end)
        local sheet = Reader.sheet(TWO, at(4), id.karl)
        assert.are.same({ "Good evening.", "Long ago." }, sheet.quotes)
        assert.are.equal("M", sheet.details.sex)
    end)

    it("says why it has no answer", function()
        local sheet, why = Reader.sheet(TWO, at(0), id.nora)
        assert.is_nil(sheet)
        assert.are.equal("not met", why)
        sheet, why = Reader.sheet(TWO, at(4), { person = "I9999" })
        assert.is_nil(sheet)
        assert.is_nil(why)
    end)

    describe("the entry a sheet shows", function()
        local plugin, page
        before_each(function()
            page = 450
            Library.open_path = TWO
            Library.place_of = function() return { page_of = function(chapter, share) return math.floor(100 * chapter + 99 * share + 0.5) end } end
            local data = Library.load(TWO)
            plugin = setmetatable({ characters = data.characters, historical_figures = data.historical_figures, book_data = data, ui = { document = { file = TWO } },
                ai_helper = { settings = {} }, getSpoilerPage = function() return page end,
                getCurrentChapterIndex = function(_, at_page) return math.floor((at_page or page) / 100) end,
                getChapterPageBounds = function(_, chapter) return 100 * chapter, 100 * chapter + 99 end }, { __index = require("xray_shown") })
        end)
        after_each(function() Library.open_path, Library.place_of = nil, nil end)
        local function karl() for _, one in ipairs(plugin.characters) do if one.entity_id == id.karl then return one end end end

        it("is what the library says at this page", function()
            local shown = plugin:shownFromLibrary(karl())
            assert.are.equal("Karl", shown.name)
            assert.are.equal("A guest.\n\n[From Book 1] A boy of the port.", shown.description)
            assert.are.equal("guest", shown.role)
            assert.is_nil(shown.states)
            assert.are.equal(shown, require("xray_sheet").enrichCharacter(plugin, shown))
            page = 700
            assert.is_not_nil(plugin:shownFromLibrary(karl()).description:find("He is crowned.", 1, true))
        end)

        it("is false for somebody who has not been met", function()
            page = 50
            for _, one in ipairs(plugin.characters) do
                if one.entity_id == id.nora then assert.is_false(plugin:shownFromLibrary(one)) end
            end
        end)

        it("waits for a change that is not written yet", function()
            local entry, flushed = karl(), 0
            for _, state in ipairs(entry.states) do if state.chapter_index < 7 then state.description = "A cook." end end
            assert.is_nil(plugin:shownFromLibrary(entry)) -- it cannot be written: the old way
            plugin.cache_manager = { flushAsyncSaves = function()
                flushed = flushed + 1
                Library.save(TWO, plugin.book_data)
            end }
            for _ = 1, 2 do assert.are.equal(1, (plugin:shownFromLibrary(entry).description:find("A cook.", 1, true))) end
            assert.are.equal(1, flushed)
        end)

        it("changes a value that was said twice in a row", function()
            local entry = karl()
            for _, state in ipairs(entry.states) do state.role = "host" end
            assert.is_true(Library.save(TWO, plugin.book_data))
            assert.are.equal("host", Reader.sheet(TWO, at(4), id.karl).role)
            for _, one in ipairs(Library.peek(TWO).characters) do if one.entity_id == id.karl then assert.are.equal("host", one.role) end end
        end)

        it("leaves to the old way what is not a person of the library", function()
            assert.is_nil(plugin:shownFromLibrary({ name = "Somebody" }))
            assert.is_nil(plugin:shownFromLibrary({ name = "Dawn", is_timeline = true }))
            Library.open_path = ONE
            assert.is_nil(plugin:shownFromLibrary(karl()))
        end)
    end)

    it("lists who is known, and says who this volume names", function()
        local list = Reader.list(TWO, at(1), "person")
        assert.are.equal(2, #list)
        assert.are.equal("Karl", list[1].name)
        assert.is_false(list[1].here)
        assert.is_true(list[2].here)
        assert.is_true(Reader.list(TWO, at(2), "person")[1].here)
        assert.are.equal(1, #Reader.list(ONE, at(1), "person"))
    end)

    it("never gives an old answer after a change", function()
        assert.are.equal("guest", Reader.sheet(TWO, at(4), id.karl).role)
        person(at(4), { traits = { role = "host" } })
        assert.are.equal("host", Reader.sheet(TWO, at(4), id.karl).role)
    end)

    it("corrects everywhere, or from here on", function()
        person(at(4), { traits = { role = "cook" } })
        assert.are.equal("cook", Reader.sheet(TWO, at(2), id.karl).role)
        person(at(5), { traits = { role = "captain" } }, true)
        assert.are.equal("cook", Reader.sheet(TWO, at(4), id.karl).role)
        assert.are.equal("captain", Reader.sheet(TWO, at(5), id.karl).role)
        local before = count()
        person(at(5), { traits = { role = " captain " } })
        assert.are.equal(before, count())
        person(at(5), { traits = { role = "" } })
        assert.is_nil(Reader.sheet(TWO, at(5), id.karl).role)
    end)

    it("keeps a death for its chapter, and a birth for the whole story", function()
        person(at(5), { death = { date = "1317" }, birth = { date = "1290", place = "Port" } })
        assert.are.equal("dead", Reader.sheet(TWO, at(5), id.karl).status)
        assert.is_nil(Reader.sheet(TWO, at(4), id.karl).status)
        person(at(6), { death = false })
        local sheet = Reader.sheet(TWO, at(6), id.karl)
        assert.are.equal("alive", sheet.status)
        assert.is_nil(sheet.details.death_date)
        assert.are.equal("1290", sheet.details.birth_date)
    end)

    -- The AI knows from history when a real person died, and may say it long before the story does
    it("shows no death the story has not told, whatever the date says", function()
        local function say(field, value, chapter, book, source)
            Library.with(function(store)
                store:write(function()
                    store:add("fact", { entity_id = id.karl, field = field, value = value, known_story = "b" .. (book or 2) .. "#1",
                        known_chapter = chapter, known_at = 0, source = source or "import" })
                end)
            end)
            Reader.forget()
        end
        local function shown(chapter, whole)
            local sheet = Reader.sheet(TWO, { chapter = chapter, at = 0, whole = whole }, id.karl)
            return { sheet.status, sheet.details.death_date, sheet.details.death_place }
        end
        say("death_date", "1322", 3)
        say("death_place", "Port", 3)
        assert.are.same({}, shown(4)) -- nobody said whether he lives
        say("status", "alive", 2)
        assert.are.same({ "alive" }, shown(4))
        assert.are.same({ "alive", "1322", "Port" }, shown(4, true))
        say("status", "deceased", 6)
        assert.are.same({ "alive" }, shown(5))
        assert.are.same({ "deceased", "1322", "Port" }, shown(6))
        -- said once more by mistake, then he does come back
        say("status", "alive", 7)
        assert.are.same({ "dead", "1322", "Port" }, shown(7))
        say("status", "alive", 8)
        assert.are.same({ "alive" }, shown(8))
        -- what the reader writes is theirs
        say("death_date", "1323", 8, 2, "reader")
        assert.are.same({ "alive", "1323" }, shown(8))
    end)

    it("does not call somebody dead for a namesake of an earlier volume", function()
        Library.with(function(store)
            store:write(function()
                for book, status in ipairs({ "dead", "alive" }) do
                    store:add("fact", { entity_id = id.karl, field = "status", value = status, known_story = "b" .. book .. "#1", known_chapter = 2,
                        known_at = 0, source = "import" })
                end
            end)
        end)
        Reader.forget()
        assert.are.equal("alive", Reader.sheet(TWO, at(4), id.karl).status)
    end)

    it("remembers a death of the volume before, when this one begins with an old sheet", function()
        Library.with(function(store)
            store:write(function()
                for _, one in ipairs({ { "status", "dead", 1, 8 }, { "death_date", "1316", 1, 8 }, { "status", "alive", 2, 0 }, { "status", "alive", 2, 1 } }) do
                    store:add("fact", { entity_id = id.karl, field = one[1], value = one[2], known_story = "b" .. one[3] .. "#1", known_chapter = one[4],
                        known_at = 0, source = "import" })
                end
            end)
        end)
        Reader.forget()
        local sheet = Reader.sheet(TWO, at(4), id.karl)
        assert.are.equal("dead", sheet.status)
        assert.are.equal("1316", sheet.details.death_date)
    end)

    it("keeps where the story first uses each name, for the website", function()
        local json, key_of = require("json"), require("xray_met_names").nameAsSaid
        local function kept()
            local out = {}
            Library.with(function(store)
                for _, row in ipairs(store:find("housekeeping", { key = "names_met" })) do out[row.owner] = json.decode(row.value).names end
            end)
            return out
        end
        assert.are.equal(4, #Library.personNames(TWO)) -- Karl, the Fox, the King, Nora
        assert.is_false(Library.hasNamesMet())
        local volumes = { [1] = { karl = 2.5, ["the king"] = false }, [2] = { karl = 1.1, ["the fox"] = 3.25, ["the king"] = false } }
        assert.are.equal(2, Library.keepNamesMet(TWO, volumes, 2, key_of))
        assert.is_true(Library.hasNamesMet())
        assert.are.same({ "b1#1", 2, 0.5 }, kept()[id.karl]["Karl"]) -- the earliest volume
        assert.are.same({ "b2#1", 3, 0.25 }, kept()[id.karl]["the Fox"])
        assert.is_nil(kept()[id.karl]["the King"])
        assert.is_nil(next(kept()[id.nora])) -- looked for, in vain
        assert.are.equal(0, Library.keepNamesMet(TWO, volumes, 2, key_of)) -- nothing new, nothing written
        volumes[2]["the king"] = 7
        assert.are.equal(1, Library.keepNamesMet(TWO, volumes, 2, key_of))
        assert.are.same({ "b2#1", 7, 0 }, kept()[id.karl]["the King"])
        local sent = json.decode(Library.with(function(store) return require("xray_companion_rows").rowsCurrent(store) end))
        local count = 0
        for _, row in ipairs(sent.housekeeping.rows) do if row[2] == "names_met" then count = count + 1 end end
        assert.are.equal(2, count)
    end)

    it("tells what is known at the end of this chapter only, for whoever has its text", function()
        Library.with(function(store)
            store:write(function()
                for _, one in ipairs({ { "birth_date", "1416-05-14", 4 }, { "birth_place", "Arl", 5 }, { "occupation", "duke", 4 } }) do
                    store:add("fact", { entity_id = id.karl, field = one[1], value = one[2], known_story = "b2#1", known_chapter = one[3], known_at = 1, source = "import" })
                end
            end)
        end)
        local sheet = Reader.sheet(TWO, at(4, 0.2), id.karl)
        assert.is_nil(sheet.details.birth_date)
        assert.are.same({ birth_date = "1416-05-14" }, sheet.soon)
        assert.is_nil(Reader.sheet(TWO, at(3, 0.9), id.karl).soon)
        sheet = Reader.sheet(TWO, at(4, 1), id.karl)
        assert.are.equal("1416-05-14", sheet.details.birth_date)
        assert.is_nil(sheet.soon)
    end)

    it("puts a link and a birth where the text of the chapter tells them", function()
        local index = require("xray_evidence").index("Karl was born at Arl in May 1416, a friend of Nora from the cradle. " .. ("The rain went on. "):rep(80))
        Library.with(function(store)
            store:write(function()
                local function row(name, values)
                    values.known_story, values.known_chapter, values.known_at, values.source = "b2#1", 4, 1, values.source or "import"
                    return store:add(name, values)
                end
                row("fact", { entity_id = id.karl, field = "birth_date", value = "1416-05" })
                row("fact", { entity_id = id.nora, field = "birth_date", value = "1390" }) -- printed nowhere
                local tie = row("link", { kind = "tie", from_id = id.karl, to_id = id.nora, word_from = "friend / rival", passage = "a friend of Nora from the cradle" })
                row("link", { kind = "tie", from_id = id.karl, to_id = id.nora, word_from = "friend", part_of = tie })
                row("link", { kind = "tie", from_id = id.karl, to_id = id.nora, word_from = "rival", part_of = tie })
                row("link", { kind = "tie", from_id = id.nora, to_id = id.karl, word_from = "debtor", passage = "she owed him more than money" })
                row("link", { kind = "parent", from_id = id.karl, to_id = id.nora, passage = "a friend of Nora from the cradle", source = "reader" })
            end)
        end)
        assert.are.equal(4, Library.endOfChapter(TWO, 4))
        assert.are.equal(2, Library.placeByText(TWO, 4, index))
        assert.are.equal(2, Library.endOfChapter(TWO, 4))
        assert.are.equal(0, Library.placeByText(TWO, 4, index))
        assert.are.equal("1416-05", Reader.sheet(TWO, at(4, 0.2), id.karl).details.birth_date)
        Library.with(function(store)
            local view = require("xray_view").new(store, { story = "b2#1", chapter = 4, at = 0.2 })
            local seen = {}
            for _, link in ipairs(view:links("tie")) do seen[#seen + 1] = link.word_from .. (link.part_of and "*" or "") end
            table.sort(seen)
            assert.are.equal("friend / rival|friend*", table.concat(seen, "|"))
        end)
    end)

    it("knows the names the reader wrote", function()
        assert.is_nil(Reader.sheet(TWO, at(4), id.karl).own_names)
        person(at(4), { aliases = { "the Fox", "Old Karl" } })
        assert.are.same({ "Old Karl" }, Reader.sheet(TWO, at(4), id.karl).own_names)
    end)

    it("renames, takes a name out and puts it back", function()
        person(at(4), { name = "Karl Holt", aliases = { "Karl" } })
        local sheet = Reader.sheet(TWO, at(4), id.karl)
        assert.are.equal("Karl Holt", sheet.name)
        assert.are.same({ "Karl" }, sheet.aliases)
        person(at(5), { aliases = { "Karl", "The Fox" } })
        assert.are.same({ "the Fox", "Karl" }, Reader.sheet(TWO, at(5), id.karl).aliases)
    end)

    it("adds and removes somebody", function()
        local new = edit(at(4), { kind = "person", create = true, fields = { name = "Otto", sex = "M", occupation = "cook" } })
        assert.are.equal("Otto", Reader.sheet(TWO, at(4), new).name)
        assert.is_nil(Reader.sheet(TWO, at(3), new))
        -- The tree knows people by a number
        assert.is_not_nil(Library.with(function(store) return store:find("housekeeping", { owner = new, key = "person" })[1] end))
        edit(at(4), { kind = "delete", person = new })
        assert.is_nil(Reader.sheet(TWO, at(4), new))
    end)

    it("refuses a link that cannot be, and writes nothing of that save", function()
        local parent = { kind = "relation", action = "add", me = id.karl, other = id.nora, role = "parent" }
        assert.is_not_nil(edit(at(4), parent))
        local before = count()
        local made, why = edit(at(4), parent)
        assert.is_nil(made)
        assert.are.equal("already_there", why)
        made, why = Writer.write(TWO, at(4), { { kind = "person", person = id.karl, fields = { occupation = "cook" } },
            { kind = "relation", action = "add", me = id.nora, other = id.karl, role = "parent" } })
        assert.is_nil(made)
        assert.are.equal("circle", why)
        assert.are.equal(before, count())
        assert.is_nil(Reader.sheet(TWO, at(4), id.karl).details.occupation)
    end)
end)
