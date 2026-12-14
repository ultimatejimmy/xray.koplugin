-- xray_mention_pages_spec.lua
require("spec.spec_helper")
local pages = require("xray_mention_pages")

-- Mock document: page i starts at xpointer "xp<i>"; the chapter spans start..end xpointers
local function mockDoc(page_texts, opts)
    opts = opts or {}
    local doc = { calls = 0 }
    local function idx(xp) return tonumber(xp:match("^xp(%d+)$")) end
    doc.getPageCount = function() return #page_texts end
    doc.getPageXPointer = function(_, p) if p > #page_texts + 1 then return "" end return "xp" .. p end
    doc.getPageFromXPointer = function(_, xp) return idx(xp) end
    doc.getTextFromXPointers = function(_, a, b)
        doc.calls = doc.calls + 1
        if opts.fail_text then error("boom") end
        -- like the engine: one character between two equal positions
        if a == b then return "?" end
        local out = {}
        for p = idx(a), idx(b) - 1 do out[#out + 1] = page_texts[p] end
        return table.concat(out)
    end
    return doc
end

describe("xray_mention_pages", function()
    describe("isSupported", function()
        it("accepts xpointers and rejects page: pointers", function()
            local doc = mockDoc({ "a" })
            assert.is_true(pages:isSupported(doc, "xp1"))
            assert.is_false(pages:isSupported(doc, "page:3"))
            assert.is_false(pages:isSupported(doc, nil))
            assert.is_false(pages:isSupported({}, "xp1"))
        end)
    end)

    describe("build and pageAt", function()
        local texts = { "Frodo met Sam. ", "They walked on. Frodo sighed. ", "", "Sam ended it." }
        local doc, raw, map
        before_each(function()
            doc = mockDoc(texts)
            raw = table.concat(texts, "", 1, 3)
            map = pages:build(doc, raw, "xp1", "xp4")
        end)

        it("maps matches on the first, middle and last page", function()
            assert.is_not_nil(map)
            assert.are.equal(1, pages:pageAt(map, raw:find("Frodo", 1, true)))
            assert.are.equal(2, pages:pageAt(map, raw:find("Frodo sighed", 1, true)))
            assert.are.equal(2, pages:pageAt(map, #raw))
        end)

        it("puts the first character of a page on that page", function()
            assert.are.equal(2, pages:pageAt(map, #texts[1] + 1))
            assert.are.equal(1, pages:pageAt(map, #texts[1]))
        end)

        it("skips an empty page without losing the offset", function()
            local doc2 = mockDoc({ "ab", "", "cd" })
            local m = pages:build(doc2, "abcd", "xp1", "xp3")
            assert.is_not_nil(m)
            assert.are.equal(1, pages:pageAt(m, 2))
            assert.are.equal(3, pages:pageAt(m, 3))
        end)

        it("allows a newline in the chapter text that the page chunks drop", function()
            local doc2 = mockDoc({ "ab", "cd" })
            local m = pages:build(doc2, "ab\ncd", "xp1", "xp3")
            assert.is_not_nil(m)
            assert.are.equal(1, pages:pageAt(m, 2))
            assert.are.equal(2, pages:pageAt(m, 5))
        end)
    end)

    it("ends cleanly when the chapter ends exactly where a page starts", function()
        -- The last page piece runs from the end position to itself; the engine gives "?" for that
        local doc = mockDoc({ "ab", "cd", "ef" })
        local map = pages:build(doc, "abcd", "xp1", "xp3")
        assert.is_not_nil(map)
        assert.are.equal(3, #map)
        assert.are.equal(1, pages:pageAt(map, 1))
        assert.are.equal(2, pages:pageAt(map, 3))
        assert.are.equal(2, pages:pageAt(map, 4))
    end)

    it("returns nil when the page texts do not match the chapter text", function()
        local doc = mockDoc({ "abc", "def" })
        assert.is_nil(pages:build(doc, "abcXYZ", "xp1", "xp3"))
    end)

    it("returns nil when a document call fails", function()
        local doc = mockDoc({ "abc" }, { fail_text = true })
        assert.is_nil(pages:build(doc, "abc", "xp1", "xp2"))
        assert.is_nil(pages:build(mockDoc({ "abc" }), "abc", "xp1", "nonsense"))
    end)

    it("calls yield_fn between pages only when one is given", function()
        local texts = {}
        for i = 1, 6 do texts[i] = "page" .. i .. " " end
        local doc = mockDoc(texts)
        local raw = table.concat(texts)
        assert.is_not_nil(pages:build(doc, raw, "xp1", "xp7"))
        local yielded = 0
        local real_clock = os.clock
        local t = 0
        os.clock = function() t = t + 0.05; return t end
        assert.is_not_nil(pages:build(doc, raw, "xp1", "xp7", function() yielded = yielded + 1 end))
        os.clock = real_clock
        assert.is_true(yielded > 0)
    end)

    describe("getDocumentEnd", function()
        it("walks to the last position and stops when it repeats", function()
            local doc = mockDoc({ "a", "b" })
            local steps = { xp2 = "w1", w1 = "w2", w2 = "w2" }
            doc.getNextVisibleWordEnd = function(_, xp) return steps[xp] end
            assert.are.equal("w2", pages:getDocumentEnd(doc))
        end)

        it("returns the last page start when the engine cannot walk", function()
            assert.are.equal("xp2", pages:getDocumentEnd(mockDoc({ "a", "b" })))
        end)
    end)
end)
