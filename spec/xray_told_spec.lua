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
