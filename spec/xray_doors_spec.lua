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
                    values.known_story, values.known_chapter, values.known_at, values.source = "b" .. book .. "#1", chapter, 0, values.source or "ai"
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

    it("renames, takes a name out and puts it back", function()
        person(at(4), { name = "Karl Holt", aliases = { "Karl" } })
        local sheet = Reader.sheet(TWO, at(4), id.karl)
        assert.are.equal("Karl Holt", sheet.name)
        assert.are.same({ "Karl" }, sheet.aliases)
        person(at(5), { aliases = { "Karl", "The Fox" } })
        assert.are.same({ "Karl", "the Fox" }, Reader.sheet(TWO, at(5), id.karl).aliases)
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
