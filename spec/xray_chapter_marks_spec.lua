require("spec/spec_helper")
local Horizon = require("xray_horizon")

describe("Which chapters were scanned", function()
    local plugin, toc

    before_each(function()
        toc = { { title = "PART ONE", page = 3 }, { title = "I The Harbour", page = 5 }, { title = "II The Gate", page = 40 }, { title = "III The Mill", page = 70 } }
        for i, entry in ipairs(toc) do entry.toc_index = i end
        plugin = setmetatable({
            chapters_fetched = { ["I The Harbour_5"] = true },
            timeline = { { chapter = "II The Gate", chapter_index = 2, page = 40 }, { chapter = "Old", chapter_index = 3, page = 70, source = "series_prior" } },
            _getFlatToc = function() return toc end,
            narrativeChapterForTocIndex = function(_, index) return index - 1 end,
        }, { __index = Horizon })
    end)
    local function scanned(title, page, index) return plugin:isChapterScanned({ title = title, page = page, toc_index = index }) end

    it("knows them after the font or the orientation changed every page", function()
        assert.is_true(scanned("I The Harbour", 9, 2))   -- by title
        assert.is_true(scanned("II The Gate", 77, 3))    -- by number
        assert.is_false(scanned("III The Mill", 130, 4)) -- the event is from an earlier volume
    end)

    it("handles a chapter that is cut in parts on one page size and not on the other", function()
        assert.is_true(scanned("I The Harbour (2/3)", 60, 2))
        plugin.chapters_fetched = { ["III The Mill (1/2)_70"] = true }
        assert.is_true(scanned("III The Mill (1/2)", 99, 4))
        assert.is_false(scanned("III The Mill (2/2)", 160, 4))
        assert.is_false(scanned("III The Mill", 99, 4))
        plugin.chapters_fetched["III The Mill (2/2)_100"] = true
        assert.is_true(scanned("III The Mill", 99, 4))
        assert.is_true(scanned("III The Mill (3/3)", 180, 4))
    end)

    it("does not trust a title that several chapters have", function()
        toc = { { title = "Chapter 1", page = 5 }, { title = "Chapter 2", page = 20 }, { title = "Chapter 1", page = 60 } }
        plugin.chapters_fetched, plugin.timeline = { ["Chapter 1_5"] = true }, {}
        assert.is_true(scanned("Chapter 1", 5, 1))
        assert.is_false(scanned("Chapter 1", 90, 3))
        plugin.timeline = { { chapter_index = 1, page = 5 } }
        plugin.narrativeChapterForTocIndex = function(_, index) return index end
        assert.is_true(scanned("Chapter 1", 8, 1))
        assert.is_false(scanned("Chapter 1", 90, 3))
    end)
end)
