require("spec/spec_helper")

describe("people named in a chapter", function()
    local People = require("xray_chapter_people")
    local Companion = require("xray_companion")
    local host, people
    local ctx = { slug = "s", book_index = 2, chapter_index = 3 }

    local function hit(text, name, page, category)
        return { matched_text = text, entity_name = name, page = page, category = category or "character", start_xp = "x" .. page }
    end

    before_each(function()
        people = {
            I1 = { id = "I1", name = "Anna de Clairval", aliases = { "Anna" } },
            I2 = { id = "I2", name = "Tom Hale", aliases = { "Captain Hale", "Tom" } },
            I3 = { id = "I3", name = "Tom Reed", aliases = { "Tom" } },
        }
        host = setmetatable({ getCurrentChapterIndex = function(_, page) return math.ceil(page / 10) end }, { __index = People })
        host.entity_xp_matches = {
            hit("Anna de Clairval", "Anna de Clairval", 5), hit("Captain Hale", "Tom Hale", 21), hit("Anna", "Anna de Clairval", 25),
            hit("Tom", "Tom", 22), hit("Not Met", "Not Met", 23), hit("Tom Reed", "Tom Reed", 35), hit("Harbour", "Harbour", 24, "location"),
        }
    end)

    it("are found by the names of the text, up to the reader's chapter", function()
        local named = host:peopleNamedByChapter(people, ctx)
        assert.are.same({ "@I1@" }, named[1])
        assert.are.same({ "@I1@", "@I2@" }, named[3]) -- "Tom" alone could be either: nobody
        assert.is_nil(named[4])
    end)

    it("are not guessed from a description or a shared first name", function()
        people.I3.aliases = { "The lame man", "Tom" }
        host.entity_xp_matches = { hit("The lame man", "Tom Reed", 21), hit("Tom", "Tom Reed", 22), hit("Reed", "Tom Hale", 23), hit("Anna de Clairval", "Anna de Clairval", 11) }
        assert.are.same({ "@I3@" }, host:peopleNamedByChapter(people, ctx)[3]) -- "Reed": only one can be called so
        host.characters = { { name = "Mark Reed" }, { name = "Tom Reed" } } -- the reader has not met Mark yet
        assert.is_nil(host:peopleNamedByChapter(people, ctx)[3])
        host.characters, host.entity_xp_matches[3] = nil, nil
        assert.is_nil(host:peopleNamedByChapter(people, ctx)[3])
    end)

    it("have a first page in the reader's chapter", function()
        host.getChapterPageBounds = function() return 21, 30 end
        host.characters = { { name = "Tom Hale", aliases = { "Captain Hale", "Old Hale" } } }
        local pages = host:firstPagesInChapter(ctx)
        assert.are.equal(21, pages["tom hale"])
        assert.are.equal(21, pages["old hale"])
        assert.is_nil(pages["anna de clairval"]) -- only by first name here
        assert.are.equal(pages, host:firstPagesInChapter(ctx))
    end)

    it("go to the chapters of the open book only", function()
        local sidecar = { books = { { index = 1, chapters = { { chapter_index = 3 } } }, { index = 2, chapters = { { chapter_index = 1 }, { chapter_index = 2 }, { chapter_index = 3 } } } } }
        assert.is_true(host:addNamedPeople(sidecar, people, ctx))
        assert.is_nil(sidecar.books[1].chapters[1].named)
        assert.are.same({ "@I1@" }, sidecar.books[2].chapters[1].named)
        assert.is_nil(sidecar.books[2].chapters[2].named)
        host.entity_xp_matches = nil
        assert.is_false(host:addNamedPeople(sidecar, people, ctx))
    end)

    it("are sent once the text is known, and only once", function()
        for name, fn in pairs(Companion) do if host[name] == nil then host[name] = fn end end
        host._companion_has_snapshot, host._companion_last = true, { book_index = 2, chapter_index = 3 }
        host._companion_snapshot_at = { book_index = 2, chapter_index = 3 }
        assert.is_true(host:companionNeedsSnapshot(ctx))
        host._companion_snapshot_at.named = true
        assert.is_false(host:companionNeedsSnapshot(ctx))
        host._companion_snapshot_at.named, host.entity_xp_matches = nil, nil
        assert.is_false(host:companionNeedsSnapshot(ctx))
    end)
end)
