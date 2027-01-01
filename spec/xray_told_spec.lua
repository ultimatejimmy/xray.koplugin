require("spec/spec_helper")
local Told, Evidence = require("xray_told"), require("xray_evidence")

describe("where a chapter tells a birth", function()
    local filler = (" The rain went on and nobody came to the door of the inn."):rep(20)
    local first = "Edric, son of the late duke, was born in the night of 13 to 14 May 1416, at the castle of Arl."
    local function person(more)
        local out = { name = "Edric the Younger", aliases = { "Edric" }, birth_date = "1416-05-14", birth_place = "Castle of Arl", first_mention = first }
        for k, v in pairs(more or {}) do out[k] = v end
        return out
    end

    it("finds the year near the name, and the sentence", function()
        local index = Evidence.index(filler .. first .. filler)
        local found = Told.where(index, person())
        for _, field in ipairs(Told.FIELDS) do
            assert.is_true(found[field] / #index > 0.4 and found[field] / #index < 0.75, field)
        end
    end)

    it("says nothing of what the text does not print", function()
        assert.are.same({}, Told.where(Evidence.index(filler), person()))
        assert.are.same({}, Told.where(Evidence.index("In 1416 the bridge fell." .. filler .. "Edric laughed."), person()))
        assert.is_nil(Told.where(Evidence.index(first), person({ birth_date = "ABT 1416" })).birth_date)
        assert.is_nil(Told.where(Evidence.index(first), person({ birth_place = "Brest" })).birth_place)
        assert.are.same({}, Told.where(nil, person()))
    end)

    it("does not trust words that come several times", function()
        local index = Evidence.index("He came back to the inn at night. " .. filler .. "He came back to the inn with Nora and the old dog.")
        local at = Evidence.where(index, "He came back to the inn with Nora and the young dog")
        assert.is_true(at / #index > 0.9)
        assert.is_nil(Evidence.where(Evidence.index("one two three four. one two three five."), "one two three six"))
    end)

    it("places a link of a scan where its proof is", function()
        local delta = { relations = { { from = "Edric", to = "Nora", quote = first }, { from = "Edric", to = "Tom", quote = "never said in there" } } }
        Told.mark(delta, Evidence.index(first .. filler))
        local stamped = require("xray_series_graph"):new():stampChapterRelationGates(delta.relations, { book_index = 2, chapter_index = 3, page_hint = 40 })
        assert.is_true(stamped[1].visible_from.chapter_pct < 0.2)
        assert.is_nil(stamped[1].visible_from.page_hint)
        assert.are.equal(3, stamped[1].visible_from.chapter_index)
        assert.are.equal(40, stamped[2].visible_from.page_hint)
    end)

    it("reads the chapter once for what earlier scans left at its end", function()
        local Library, analyzer = require("xray_library"), require("xray_chapteranalyzer")
        local before = { Library.endOfChapter, Library.placeByText, Library.open_path, analyzer.getTextFromPageRange }
        local left, reads, redrawn = 2, 0, 0
        Library.open_path = "/b.epub"
        Library.endOfChapter = function() return left end
        Library.placeByText = function(_, chapter, index) assert.are.equal(5, chapter); assert.truthy(index:find("edric", 1, true)); left = 1; return 1 end
        analyzer.getTextFromPageRange = function(_, _, from, to) reads = reads + 1; assert.are.equal(10, from); assert.are.equal(21, to); return first end
        local plugin = { ui = { document = { file = "/b.epub" } }, getSpoilerPage = function() return 12 end, getCurrentChapterIndex = function() return 5 end,
            getChapterPageBounds = function() return 10, 20 end, showTakenRows = function() redrawn = redrawn + 1 end }
        local ok, why = pcall(function()
            assert.are.equal(1, Told.placeChapter(plugin))
            assert.are.equal(0, Told.placeChapter(plugin))
            assert.are.equal(1, reads)
            assert.are.equal(1, redrawn)
            left = 3 -- a new scan
            Told.placeChapter(plugin)
            assert.are.equal(2, reads)
        end)
        Library.endOfChapter, Library.placeByText, Library.open_path, analyzer.getTextFromPageRange = before[1], before[2], before[3], before[4]
        if not ok then error(why, 0) end
    end)

    it("is noted by a scan, and the detail is known from there", function()
        local Rich = require("xray_rich_fields")
        local index = Evidence.index(first .. filler)
        local delta = { new_characters = { { name = "Edric", birth = { date = "1416-05-14", place = "Arl" }, evidence = first, occupation = "duke" }, { name = "Nora" } } }
        Told.mark(delta, index)
        local one = delta.new_characters[1]
        assert.is_true(one.told_at.birth_date < 0.2)
        assert.is_nil(delta.new_characters[2].told_at)
        local character = { name = "Edric" }
        Rich.mergeCharacterRichFields(character, one, { book_index = 1, chapter_index = 3, page_hint = 40 })
        assert.are.equal(one.told_at.birth_date, character.rich_from.birth_date.chapter_pct)
        assert.are.equal(3, character.rich_from.birth_date.chapter_index)
        assert.is_nil(character.rich_from.birth_date.page_hint)
        assert.are.equal(40, character.rich_from.occupation.page_hint) -- as before
    end)
end)
