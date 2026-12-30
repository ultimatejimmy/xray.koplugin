require("spec/spec_helper")
local Passages = require("xray_passages")

describe("Passages about a person", function()
    local filler = ("The rain went on for hours over the empty harbour and nobody spoke. "):rep(40)
    local anna = { name = "Anna Reed", aliases = { "Mrs Cole", "the captain", "Annie" } }
    local others = { anna, { name = "Tom Reed", aliases = { "the captain" } }, { name = "Jonas Hale", aliases = {} } }

    local function chapters(...)
        local out = {}
        for i, text in ipairs({ ... }) do table.insert(out, { book_index = 1, chapter_index = i, title = "C" .. i, text = text }) end
        return out
    end

    it("takes the paragraphs around a name and joins those that touch", function()
        local text = filler .. "\nHis mother waited.\nAnna Reed opened the door.\nTom ran in.\n" .. filler .. "\nAnnie laughed."
        local found = Passages.collect(chapters(text, "Nobody here.", "MRS COLE left."), anna, others)
        assert.are.equal(3, #found)
        assert.truthy(found[1].text:find("His mother waited", 1, true))
        assert.truthy(found[1].text:find("Tom ran in", 1, true))
        assert.is_true(#found[1].text < 2600)
        assert.are.equal("Annie", found[2].names[1])
        assert.are.equal(3, found[3].chapter_index)
        found = Passages.collect(chapters("Anna Reed spoke. Annie left. " .. ("x "):rep(100) .. "Mrs Cole slept."), anna, others)
        assert.are.equal(1, #found)
        assert.are.equal(3, found[1].mentions)
    end)

    it("does not match inside other words, whatever the apostrophe or the accents", function()
        local person = { name = "Zoé d’Orval", aliases = { "Zo" } }
        assert.are.equal(0, #Passages.collect(chapters("Azoé d'Orvalle passed."), { name = "Zoé d’Orval" }, {}))
        assert.are.equal(1, #Passages.collect(chapters("ZOÉ D'ORVAL passed."), person, {}))
        assert.are.equal(1, #Passages.collect(chapters("花子は太郎を見た。"), { name = "太郎" }, {}))
    end)

    it("leaves out a name somebody else has, unless nothing else is found", function()
        assert.are.equal(0, #Passages.collect(chapters("Annie came. " .. filler), { name = "Tom Reed", aliases = {} }, others))
        local tom = others[2]
        local found = Passages.collect(chapters("Anna Reed saw the captain."), tom, { tom, anna, { name = "Lee", aliases = { "the captain" } } })
        assert.are.equal(1, #found)
        assert.are.equal("the captain", found[1].names[1])
    end)

    it("falls back on part of the name", function()
        local found = Passages.collect(chapters("Young Hale was late."), { name = "Jonas Hale", aliases = {} }, {})
        assert.are.equal(1, #found)
    end)

    it("does not make one passage of a whole chapter", function()
        local text = ("Anna Reed walked on. The rain fell.\n"):rep(500)
        local found = Passages.collect(chapters(text), anna, others)
        assert.is_true(#found >= 5)
        for i, passage in ipairs(found) do
            assert.is_true(#passage.text <= 3000)
            if i > 1 then assert.is_true(passage.from > found[i - 1].to) end
        end
        assert.is_true(Passages.size(found) <= #text)
    end)

    it("keeps the first passages and the telling ones within the budget", function()
        local list = {}
        for i = 1, 60 do
            table.insert(list, "Anna Reed walked home." .. (i == 40 and " Her mother was Jonas Hale's sister." or "") .. filler)
        end
        local found = Passages.collect(chapters(unpack(list)), anna, others)
        assert.are.equal(60, #found)
        local chosen, cut = Passages.choose(found, { budget = 8000, note = "wrong mother", person = anna, others = others })
        assert.is_true(cut)
        assert.is_true(Passages.size(chosen) <= 8000)
        local seen = {}
        for _, passage in ipairs(chosen) do seen[passage.chapter_index] = true end
        assert.is_true(seen[1] and seen[4] and seen[40])
        assert.are.equal(1, #Passages.naming(found, others[3], others))
    end)
end)
