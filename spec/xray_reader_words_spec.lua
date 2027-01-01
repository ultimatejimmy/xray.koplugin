require("spec/spec_helper")

describe("words the reader underlines or not", function()
    local Words = require("xray_reader_words")
    local Store = require("xray_correction_store")
    local Scanner = require("xray_entityscanner")
    local before_load, before_save, list

    before_each(function()
        list = {}
        before_load, before_save = Store.load, Store.save
        Store.load = function(slug) return slug and list or {} end
        Store.save = function() return true end
    end)
    after_each(function() Store.load, Store.save = before_load, before_save end)

    local function match(text, category, name) return { matched_text = text, category = category or "term", entity_name = name or "Leggings" } end

    local function plugin(slug)
        local p = { searched = {}, changed = {}, bound = {}, log = function() end, ui = { document = { file = "/book.epub" } },
            book_data = { series_slug = slug, series_index = 2 },
            characters = { { name = "Anna Reed", aliases = { "Miss Reed" } }, { name = "Tom Hale", aliases = {} }, { name = "Tom Cole", aliases = {} } },
            historical_figures = {}, locations = { { name = "Brest" } },
            terms = { { name = "Leggings", aliases = { "Low", "Élan" } } }, entity_xp_matches = {} }
        p.addEntityToUnderlines = function(_, item, kind) table.insert(p.searched, item.name .. "/" .. kind) end
        p.afterEntriesChanged = function(_, category) table.insert(p.changed, category) end
        p.saveMentionBinding = function(_, text, item) table.insert(p.bound, text .. " = " .. item.name) end
        p.dropWordUnderlines = function(_, word) p.dropped = word end
        return p
    end

    it("makes the chosen word a name of the entry and looks for it, for every kind", function()
        local p = plugin("a_series")
        assert.is_true(Words.choose(p, "« la Rousse, »", p.characters[1], "character", {}))
        assert.are.equal("la Rousse", p.characters[1].aliases[2])
        assert.is_true(Words.choose(p, "the harbour", p.locations[1], "location", {}))
        assert.are.equal("the harbour", p.locations[1].aliases[1])
        assert.is_true(Words.choose(p, "hose", p.terms[1], "term", {}))
        assert.are.equal("Anna Reed/character|Brest/location|Leggings/term", table.concat(p.searched, "|"))
        assert.are.equal("characters|locations|terms", table.concat(p.changed, "|"))
        assert.are.equal(3, #list)
        -- Known already: nothing is written again
        p.entity_xp_matches = { match("Hose") }
        assert.is_true(Words.choose(p, "Hose", p.terms[1], "term", {}))
        assert.are.equal(3, #p.searched)
        assert.are.equal(3, #list)
    end)

    it("makes a name of the word whose sheet opened at once", function()
        local p = plugin("a_series")
        Words.opened(p, "Lady Anna", p.characters[1], "character", {})
        assert.are.equal("Lady Anna", p.characters[1].aliases[2])
        assert.are.equal(1, #list)
        -- A name already: looked for only
        Words.opened(p, "miss Reed", p.characters[1], "character", {})
        assert.are.equal("Lady Anna|miss Reed", table.concat(Words.selected(p), "|")) -- as the book writes it
        assert.are.equal(2, #p.searched)
        -- Not a proper name, a term, or a word the reader has refused
        Words.opened(p, "the tall one", p.characters[1], "character", {})
        Words.opened(p, "Hose", p.terms[1], "term", {})
        Words.stop(p, "Lady Anna", p.characters[1], "character")
        Words.opened(p, "Lady Anna", p.characters[1], "character", {})
        assert.are.equal("Miss Reed", table.concat(p.characters[1].aliases, ","))
        assert.are.equal(2, #p.searched)
    end)

    it("tells the website when a word is no longer underlined", function()
        local p = plugin("a_series")
        local told = 0
        p.companionNamesChanged = function() told = told + 1 end
        Words.stop(p, "Anna Reed", p.characters[1], "character")
        assert.are.equal(1, told)
    end)

    it("keeps a word that can mean others, or a title, to this place", function()
        local p = plugin("a_series")
        for _, word in ipairs({ "Tom", "le roi", "Miss Reed", "Brest" }) do
            local done, why = Words.choose(p, word, p.characters[2], "character", {})
            assert.is_false(done)
            assert.are.equal("shared", why)
        end
        assert.are.equal(0, #p.characters[2].aliases)
        assert.are.equal(0, #list)
        assert.are.equal("Tom = Tom Hale", p.bound[1])
        assert.is_false((Words.choose(p, "a", p.terms[1], "term", {})))
    end)

    it("takes the word away from the names of the entry, and gives it back", function()
        local p = plugin("a_series")
        local all = { match("low"), match("leggings"), match("low", "character") }
        assert.are.equal(all, Words.filter(p, all))
        assert.is_true(Words.stop(p, "low", p.terms[1], "term"))
        assert.are.equal("Élan", p.terms[1].aliases[1])
        assert.is_nil(p.terms[1].aliases[2])
        assert.are.equal("low", p.dropped)
        assert.are.equal(2, #Words.filter(p, all))
        assert.is_true(Words.stop(p, "élan", p.terms[1], "term"))
        assert.are.equal(0, #p.terms[1].aliases)

        local back = Words.button(p, p.terms[1], "term", { source = "menu" }, function() end)
        assert.are.equal("Underline “Low, Élan” again", back.label)
        back.callback()
        assert.are.equal("Low|Élan", table.concat(p.terms[1].aliases, "|"))
        assert.are.equal("Leggings/term", p.searched[1])
        assert.are.equal(0, #list)
        assert.are.equal(3, #Words.filter(p, all))
    end)

    it("chooses again what was left alone", function()
        local p = plugin("a_series")
        Words.stop(p, "Miss Reed", p.characters[1], "character")
        assert.are.equal(0, #p.characters[1].aliases)
        Words.choose(p, "Miss Reed", p.characters[1], "character", {})
        assert.are.equal("Miss Reed", p.characters[1].aliases[1])
        assert.are.equal(1, #list)
        assert.are.equal("said", list[1].kind)
        Words.stop(p, "miss reed", p.characters[1], "character")
        assert.are.equal(1, #list)
        assert.are.equal("quiet", list[1].kind)
    end)

    it("holds when the book is loaded again, and in the family tree", function()
        list = { { kind = "said", name = "hose", field = "term", other = "Leggings", book_index = 2 },
            { kind = "quiet", name = "Low", field = "term", other = "Leggings", had_alias = true },
            { kind = "quiet", name = "Miss Reed", field = "person", other = "Anna Reed", had_alias = true } }
        local function book(index)
            return { series_slug = "a_series", series_index = index, characters = { { name = "Anna Reed", aliases = { "Miss Reed" } } }, terms = { { name = "Leggings", aliases = { "Low" } } } }
        end
        local data = book(2)
        Words.applyToBook(data)
        assert.are.equal("hose", table.concat(data.terms[1].aliases, "|"))
        assert.are.equal(0, #data.characters[1].aliases)
        data = book(1) -- the word was learnt in a later volume
        Words.applyToBook(data)
        assert.are.equal(0, #data.terms[1].aliases)
        local people = { { name = "Anna Reed", aliases = { "Miss Reed", "Annie" } }, { name = "hose", aliases = { "x" } } }
        Store.applyToPeople(list, people)
        assert.are.equal("Annie", table.concat(people[1].aliases, "|"))
        assert.are.equal("x", people[2].aliases[1])
    end)

    it("is kept in the book when there is no series", function()
        local p = plugin(nil)
        Words.choose(p, "hose", p.terms[1], "term", {})
        assert.are.equal("said", p.book_data.reader_words[1].kind)
        Words.stop(p, "hose", p.terms[1], "term")
        assert.are.equal(1, #p.book_data.reader_words)
        assert.are.equal(0, #Words.filter(p, { match("hose") }))
    end)

    it("offers on the sheet what fits the word it was opened from", function()
        local p = plugin("a_series")
        local function label(item, kind, opts) return (Words.button(p, item, kind, opts, function() end) or {}).label end
        assert.are.equal("Do not underline “low”", label(p.terms[1], "term", { source = "in_text", lookup_text = "low" }))
        assert.are.equal("Do not underline “Anna”", label(p.characters[1], "character", { source = "in_text", lookup_text = "Anna", start_xp = "/p.1" }))
        assert.are.equal("Underline “hose”", label(p.terms[1], "term", { source = "in_text", lookup_text = "hose" }))
        assert.is_nil(label(p.terms[1], "term", { source = "menu" }))
        assert.is_nil(label({ name = "Nobody" }, "character", { source = "in_text", lookup_text = "Nobody" }))
        assert.is_nil(label({ name = "Chapter", is_timeline = true }, nil, nil))
    end)

    it("looks for a known name that was never looked for", function()
        local p = plugin("a_series")
        Words.ensure(p, "low", p.terms[1], "term")
        assert.are.equal(1, #p.searched)
        p.entity_xp_matches = { match("low") }
        Words.ensure(p, "low", p.terms[1], "term")
        Words.ensure(p, "hose", p.terms[1], "term")
        assert.are.equal(1, #p.searched)
    end)

    it("is respected when a page is drawn", function()
        local p = setmetatable({ ui = { document = { getCurrentPage = function() return 1 end } }, terms = {}, book_data = { reader_words = {
            { kind = "quiet", name = "low", field = "term", other = "Leggings" } } } }, { __index = Scanner })
        p.entity_xp_matches = { match("low") }
        p.entity_matches_by_page = {}
        local asked = 0
        p._isEntityAllowedByVisibility = function() asked = asked + 1 return true end
        p:_resolveEntityHighlightBoxes(1)
        assert.are.equal(0, asked)
    end)

    it("chooses from the list of a selected word", function()
        local ButtonDialog, shown = require("ui/widget/buttondialog"), nil
        local before = ButtonDialog.new
        ButtonDialog.new = function(_, o) shown = o return o end
        local p = plugin("a_series")
        p.loc = { t = function(_, key) return key end }
        p.showTermDetails = function() end
        local manager = require("xray_lookupmanager"):new(p)
        manager.lookupAll = function() return { { item = p.terms[1], item_type = "term", score = 40 }, { item = p.locations[1], item_type = "location", score = 30 } } end
        manager:handleLookup("hose", "/p.1", "/p.5", {})
        ButtonDialog.new = before
        shown.buttons[1][1].callback()
        assert.are.equal("hose", p.terms[1].aliases[3])
    end)
end)
