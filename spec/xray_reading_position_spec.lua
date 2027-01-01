require("spec/spec_helper")

describe("the reading position", function()
    local UIManager = require("ui/uimanager")
    local h, toc, pages, shown, waiting, original

    local function host(last_title, data)
        toc = { { title = "I One", page = 1 }, { title = "II Two", page = 21 }, { title = "III Three", page = 41 }, { title = "IV Four", page = 61 } }
        if last_title then table.insert(toc, { title = last_title, page = 81 }) end
        pages = 100
        h = setmetatable({ page = 10, characters = { {} }, book_data = data or {}, _reader_ready = true,
            ui = { link = { location_stack = {} }, document = {}, handleEvent = function(_, event) h.sent = event end },
        }, { __index = function(_, key)
            return require("xray_reading_position")[key] or require("xray_horizon")[key] or require("xray_page_layout")[key]
        end })
        h._getFlatToc = function() return toc end
        h.getCurrentDocPage = function() return h.page end
        h.ui.document.getPageFromXPointer = function(_, x) return tonumber(x) end
        h.ui.document.getPageCount = function() return pages end
        return h
    end
    local function go(page)
        h.page = page
        h:syncReadingProgress(page)
        h:considerReadingQuestion()
        return h:getReadingProgressPage()
    end
    local function turn_to(page) while h.page < page do go(h.page + 1) end return h:getReadingProgressPage() end
    local function settle()
        local cb = waiting
        waiting = nil
        if cb then cb() end
        local dialog = shown
        shown = nil
        return dialog
    end

    before_each(function()
        original = { UIManager.show, UIManager.scheduleIn, UIManager.close, UIManager.unschedule }
        shown, waiting = nil, nil
        UIManager.show = function(_, w) shown = w end
        UIManager.close = function() end
        UIManager.scheduleIn = function(_, _, cb) waiting = cb end
        UIManager.unschedule = function(_, cb) if waiting == cb then waiting = nil end end
    end)
    after_each(function() UIManager.show, UIManager.scheduleIn, UIManager.close, UIManager.unschedule = original[1], original[2], original[3], original[4] end)

    it("follows the pages that are turned, one or two at a time, through every chapter", function()
        host()
        assert.are.equal(10, go(10))
        assert.are.equal(30, turn_to(30))
        assert.are.equal(32, go(32))
        assert.are.equal(75, turn_to(75))
        assert.is_nil(settle())
    end)

    it("stays where it was after a jump, and asks", function()
        host()
        go(10)
        assert.are.equal(10, go(65))
        local dialog = settle()
        assert.is_truthy(dialog.title:find("« I One », and this is « IV Four »", 1, true))
        dialog.buttons[2][1].callback() -- only looking
        assert.are.equal(10, go(66))
        assert.is_nil(settle())
        assert.are.equal(10, go(10))
        assert.are.equal(11, go(11))
    end)

    it("asks again when the reader goes on reading there, and believes the answer", function()
        host()
        go(10)
        go(65)
        settle().buttons[2][1].callback()
        for page = 66, 69 do go(page) assert.is_nil(settle()) end
        go(70)
        settle().buttons[1][1].callback()
        assert.are.equal(70, h:getReadingProgressPage())
        assert.are.equal(71, go(71))
        assert.is_false(h:isReadingAway())
    end)

    it("does not ask while the reader is still moving, and can lead back", function()
        host()
        go(10)
        go(40)
        go(65)
        go(12)
        assert.is_nil(settle())
        go(65)
        settle().buttons[3][1].callback()
        assert.is_not_nil(h.sent)
        assert.are.equal(12, h:getReadingProgressPage())
    end)

    it("lets the reader look back and return without a question", function()
        host()
        go(10)
        turn_to(50)
        assert.are.equal(5, go(5))
        assert.are.equal(50, go(50))
        assert.is_nil(settle())
    end)

    it("ends with the story, not with the notes", function()
        for _, title in ipairs({ "Bibliographie", "Glossaire", "Annexes", "Remerciements", "Du même auteur", "Postface", "Notes",
            "Note de l'auteur", "Table des matières", "Chronologie", "Index", "RÉPERTOIRE", "Acknowledgments", "Danksagung" }) do
            host(title)
            go(10)
            assert.are.equal(10, go(85))
            assert.is_nil(settle()) -- no question in the end matter
            assert.are.equal(11, go(11))
            turn_to(80)
            assert.are.equal(80, turn_to(84))
        end
    end)

    it("does not take an opening glossary for the end of the book", function()
        host()
        table.insert(toc, 1, { title = "Glossaire", page = 1 })
        toc[2].page = 8
        go(1)
        assert.are.equal(30, turn_to(30))
        assert.is_nil(h:firstEndMatterPage())
    end)

    it("goes on after notes placed between two chapters", function()
        host()
        toc[3].title = "Notes"
        go(10)
        assert.are.equal(40, turn_to(50))
        assert.are.equal(65, turn_to(65))
        assert.is_nil(settle())
    end)

    it("treats notes without a title like any other jump", function()
        host()
        go(10)
        h.ui.document.isLinkToFootnote = function() return false end
        h:rememberFootnoteJump({ xpointer = "85", from_xpointer = "x" })
        assert.are.equal(10, go(85))
        settle().buttons[2][1].callback()
        assert.are.equal(10, go(10))
    end)

    describe("when the book is opened again", function()
        local kept
        local function open(page, data)
            host(nil, data)
            h.ui.doc_settings = { readSetting = function() return kept end, saveSetting = function(_, _, value) kept = value end }
            h.page = page
            h:loadReadingPosition()
            return go(page)
        end
        before_each(function() kept = nil end)

        it("asks nothing, although the cache holds an older page", function()
            assert.are.equal(10, open(10))
            turn_to(50)
            assert.are.equal(50, open(50, { reading_progress_page = 12 }))
            assert.is_nil(settle())
            assert.are.equal(51, go(51))
        end)

        it("starts from the page on the screen the first time", function()
            assert.are.equal(70, open(70, { reading_progress_page = 12, last_fetch_page = 12 }))
            assert.is_nil(settle())
        end)

        it("still knows that the reader was only looking", function()
            open(10)
            go(65)
            assert.are.equal(10, open(65))
            assert.is_not_nil(settle())
        end)

        it("does not invent data for a book that has none", function()
            host()
            h.book_data, h.characters = nil, {}
            h:loadReadingPosition()
            assert.is_nil(h.book_data)
            assert.are.equal(65, go(65))
        end)

        it("still knows that the reader was in the notes", function()
            open(10)
            table.insert(toc, { title = "Notes", page = 81 })
            go(85)
            assert.is_true(kept.away)
            assert.are.equal(10, kept.page)
        end)

        it("takes the page on the screen when the pages were numbered anew meanwhile", function()
            open(10)
            turn_to(50)
            kept.pages = 50
            assert.are.equal(97, open(97))
            assert.is_nil(settle())
        end)
    end)

    it("remembers it when the book is closed elsewhere than where it is read", function()
        host()
        go(10)
        go(65)
        local data = h.book_data
        host(nil, data)
        assert.are.equal(10, go(65))
        assert.is_not_nil(settle())
    end)

    it("is not lost when the pages are numbered anew", function()
        host()
        go(10)
        turn_to(50)
        local function relay(factor)
            pages = pages * factor
            for i, entry in ipairs(toc) do toc[i] = { title = entry.title, page = math.floor((entry.page - 1) * factor) + 1 } end
        end
        relay(2)
        assert.are.equal(104, go(104)) -- the same passage; counted by hand it would be page 99
        assert.is_nil(settle())
        go(180)
        relay(0.5)
        assert.is_true(go(90) <= 54) -- a jump stays a jump
        assert.is_true(h:isReadingAway())
    end)

    it("does not bother the reader of a book without data", function()
        host()
        h.characters = {}
        go(10)
        assert.are.equal(65, go(65))
        assert.is_nil(settle())
    end)
end)
