require("spec/spec_helper")

describe("Fix with AI", function()
    local Fix, Edits, Store, SeriesGraph, store, graph, ctx, plugin, files, original, shown, UIManager

    local PASSAGE = "Tom, her younger brother, was waiting for Anna Reed by the gate. She was thirty that spring of 1841, a baker like her aunt Marta Cole. "
        .. "Nobody but strangers called her Mrs Cole: that was Marta's name."
    local FIRST = "It was Anna Reed who found the boat that morning, before anybody else was awake."

    local function id_of(name) return store:findPersonByPrimaryName(graph, name).id end
    local function links(a, b)
        local out = {}
        for _, item in ipairs(store:linksBetween(graph, id_of(a), id_of(b))) do table.insert(out, item.link) end
        return table.concat(out, ",")
    end
    local function job(over)
        local person = graph.people[id_of("Anna Reed")]
        local out = {
            character = plugin.characters[1], person = person, graph = graph, store = store, ctx = ctx, note = "",
            values = plugin:currentFixValues(plugin.characters[1], person, ctx, store), people = {}, refused = {}, names = {},
            chapters = { { book_index = 1, chapter_index = 1, text = FIRST }, { book_index = 1, chapter_index = 2, text = PASSAGE } },
            passages = {
                { chapter = 1, book_index = 1, chapter_index = 1, text = FIRST, from = 1, names = { "Anna Reed" } },
                { chapter = 2, book_index = 1, chapter_index = 2, text = PASSAGE, from = 1, names = { "Anna Reed" } },
            },
        }
        for k, v in pairs(over or {}) do out[k] = v end
        return out
    end
    local function read(changes, over, not_about)
        return plugin:readFixAnswer({ changes = changes, not_about = not_about }, job(over))
    end
    local BROTHER = "Tom, her younger brother, was waiting"

    before_each(function()
        Fix, Edits, Store = require("xray_fix_ai"), require("xray_companion_edits"), require("xray_correction_store")
        SeriesGraph, UIManager = require("xray_series_graph"), require("ui/uimanager")
        original = { load = Store.load, save = Store.save, show = UIManager.show, close = UIManager.close }
        files, shown = {}, {}
        Store.load = function(slug) files[slug or "?"] = files[slug or "?"] or {}; return files[slug or "?"] end
        Store.save = function(slug, list) files[slug] = list; return true end
        UIManager.show = function(_, widget) table.insert(shown, widget) end
        UIManager.close = function() end
        store = SeriesGraph:new()
        store.save = function(self, slug, g) self:applyReferenceFacts(slug, g); return true end
        graph = store:emptyGraph("saga", "Saga")
        ctx = { slug = "saga", book_index = 1, chapter_index = 3, page = 30 }
        plugin = setmetatable({
            book_data = { series_index = 1 },
            characters = {
                { name = "Anna Reed", aliases = { "Mrs Cole" }, occupation = "Sailor", birth_date = "ABT 1820", first_mention = "Tom, her younger brother, was waiting for Anna Reed", visible_from = { book_index = 1, chapter_index = 1 } },
                { name = "Tom Reed", aliases = { "Tom" }, visible_from = { book_index = 1, chapter_index = 1 } },
                { name = "Marta Cole", aliases = {}, visible_from = { book_index = 1, chapter_index = 1 } },
            },
            getSeriesGraphStore = function() return store end,
            getSeriesGraphContext = function() return ctx end,
            ensureCompanionGraph = function() return graph, ctx, store end,
            newMenu = function(_, _, args) return args end,
            log = function() end,
        }, { __index = function(_, key) return Fix[key] or Edits[key] end })
        store:feedFromBook(graph, { characters = plugin.characters }, { book_index = 1 })
        store:addParentChild(graph, id_of("Anna Reed"), id_of("Tom Reed"), { visible_from = { book_index = 1, chapter_index = 1 } })
    end)
    after_each(function()
        Store.load, Store.save = original.load, original.save
        UIManager.show, UIManager.close = original.show, original.close
    end)

    it("completes a sheet from the page being read, in one request", function()
        local analyzer = require("xray_chapteranalyzer")
        local manager = require("ui/network/manager")
        local range, online, asked = analyzer.getTextFromPageRange, manager.runWhenOnline, nil
        analyzer.getTextFromPageRange = function(_, _, from, to) return from == 29 and to == 30 and ("x"):rep(600) .. " It was " or from == 30 and to == 31 and PASSAGE or nil end
        manager.runWhenOnline = function(_, work) work() end
        plugin.ui = { document = {} }
        plugin.getCurrentDocPage = function() return 30 end
        plugin.getCurrentChapterIndex = function() return 3 end
        plugin.ensureSeriesGraphPerson = function() return graph.people[id_of("Anna Reed")], graph, ctx, store end
        plugin.ai_helper = { buildComprehensiveRequest = function(_, _, _, _, prompt) asked = prompt return nil, nil, "stop here" end }
        local ok, why = pcall(function() plugin:completeFromPage(plugin.characters[1], {}) end)
        analyzer.getTextFromPageRange, manager.runWhenOnline = range, online
        if not ok then error(why, 0) end
        assert.truthy(asked:find("COMPLETE THE SHEET", 1, true))
        assert.truthy(asked:find("It was Tom, her younger brother", 1, true)) -- the sentence began on the page before
        assert.truthy(asked:find(("x"):rep(600), 1, true)) -- all of that page
        assert.truthy(asked:find("- Tom Reed (Tom)", 1, true)) -- the name the notes know them by
        assert.truthy(asked:find("- Marta Cole\n", 1, true))
        assert.truthy(asked:find("chapter 3", 1, true))
        assert.is_nil(plugin:fixPrompt(job()):find("COMPLETE THE SHEET", 1, true))
    end)

    it("offers to look earlier in the book when the pages had nothing more", function()
        plugin:offerBookSearch(job({ complete = true }), { "unknown person Victor Lang", "no proof" })
        local dialog = shown[#shown]
        local title = (dialog.args or dialog).title
        assert.truthy(title:find("Victor Lang", 1, true))
        assert.is_nil(title:find("no proof", 1, true))
        -- The reader chose the pages: an answer that says they are about somebody else does not empty it
        local change = { { type = "field", field = "occupation", value = "Baker", quote = "a baker like her aunt Marta Cole" } }
        assert.are.equal(1, #read(change, { complete = true }, { "P2" }))
    end)

    it("shows only what a passage about this person proves", function()
        local changes, dropped = read({
            { type = "field", field = "occupation", value = "Baker", quote = "a baker like her aunt Marta Cole" },
            { type = "field", field = "birth_place", value = "Dover", quote = "she was born in Dover" },
            { type = "field", field = "occupation", value = "sailor", quote = BROTHER }, -- already so
            { type = "field", field = "password", value = "x", quote = BROTHER },
            { type = "add_link", other = "Victor Lang", link = "spouse", quote = BROTHER },
            { type = "add_alias", alias = "Tom Reed", quote = BROTHER },
        })
        assert.are.equal(1, #changes)
        assert.are.equal("Sailor", changes[1].before)
        assert.are.equal("Baker", changes[1].after)
        assert.are.equal(2, changes[1].chapter_index)
        assert.is_true(changes[1].accepted)
        assert.are.equal(5, #dropped)
        assert.are.equal(0, #read({ { type = "field", field = "occupation", value = "Baker", quote = "a baker like her aunt Marta Cole" } }, nil, { "P2" }))
    end)

    it("replaces a wrong link and applies everything accepted as the reader's own", function()
        local changes = read({
            { type = "remove_link", other = "Tom Reed", link = "child", quote = BROTHER },
            { type = "add_link", other = "Tom", link = "sibling", quote = BROTHER },
            { type = "add_link", other = "Marta Cole", link = "other", role = "niece", other_role = "aunt", quote = "a baker like her aunt Marta Cole" },
            { type = "field", field = "birth_date", value = "1811", quote = "She was thirty that spring of 1841" },
            { type = "remove_alias", alias = "Mrs Cole", quote = "Nobody but strangers called her Mrs Cole" },
            { type = "first_mention", quote = "It was Anna Reed who found the boat that morning" },
        })
        assert.are.equal(5, #changes) -- the removal is part of the new link
        assert.truthy(changes[1].before:find("parent of", 1, true))
        assert.truthy(changes[1].after:find("sibling of", 1, true))
        assert.are.equal(5, plugin:applyFixChanges(job(), changes))
        local anna = graph.people[id_of("Anna Reed")]
        assert.are.equal("sibling", links("Anna Reed", "Tom Reed"))
        assert.are.equal("other,other", links("Anna Reed", "Marta Cole"))
        assert.are.equal("1811", anna.birth_date)
        assert.are.equal("It was Anna Reed who found the boat that morning", anna.first_mention)
        assert.are.equal(0, #anna.aliases)
        -- The books are fed in again: what the reader approved stays.
        store:feedFromBook(graph, { characters = plugin.characters }, { book_index = 1 })
        assert.are.equal("1811", graph.people[id_of("Anna Reed")].birth_date)
        assert.are.equal(0, #graph.people[id_of("Anna Reed")].aliases)
    end)

    it("takes a first mention only when it comes earlier", function()
        local later = { type = "first_mention", quote = "Nobody but strangers called her Mrs Cole" }
        assert.are.equal(0, #read({ later }))
        plugin.characters[1].first_mention = "a sentence of an earlier volume that was not searched"
        assert.are.equal(0, #read({ { type = "first_mention", quote = "It was Anna Reed who found the boat" } }))
        assert.are.equal(1, #read({ { type = "first_mention", quote = "It was Anna Reed who found the boat" } }, { from_start = true }))
    end)

    it("leaves what the reader chose unchecked", function()
        local anna = graph.people[id_of("Anna Reed")]
        anna.pins = { occupation = { value = "Sailor" } }
        store:markPairEdited(graph, anna.id, id_of("Tom Reed"))
        local changes = read({
            { type = "field", field = "occupation", value = "Baker", quote = "a baker like her aunt Marta Cole" },
            { type = "add_link", other = "Tom Reed", link = "sibling", quote = BROTHER },
        })
        assert.are.equal(2, #changes)
        assert.is_false(changes[1].accepted)
        assert.is_false(changes[2].accepted)
    end)

    it("remembers what was refused, here and in later scans", function()
        local proposal = {
            { type = "field", field = "description", value = "A baker from the harbour who found the boat", quote = "a baker like her aunt Marta Cole" },
            { type = "remove_alias", alias = "Mrs Cole", quote = "Nobody but strangers called her Mrs Cole" },
        }
        local changes = read(proposal)
        changes[1].accepted, changes[2].accepted = false, false
        assert.are.equal(0, plugin:applyFixChanges(job(), changes))
        local refused = plugin:refusedChanges("saga", "Anna Reed")
        assert.are.equal(2, #refused)
        proposal[1].value = "A baker of the harbour, who found the boat" -- other words, same thing
        assert.are.equal(0, #read(proposal, { refused = refused }))
        assert.is_true(Store.wasRefused(files.saga, { kind = "alias", name = "Anna Reed", alias = "Mrs Cole" }))
        assert.is_false(Store.wasRefused(files.saga, { kind = "alias", name = "Anna Reed", alias = "Annie" }))
        assert.truthy(plugin:fixPrompt(job({ refused = refused })):find("ALREADY REFUSED", 1, true))
    end)

    it("trusts the reader's note, and says where the change comes from", function()
        local raw = { type = "field", field = "birth_date", value = "1812", from_note = true, quote = "" }
        assert.are.equal(0, #read({ raw }))
        local changes = read({ raw }, { note = "born in 1812" })
        assert.is_true(changes[1].from_note)
        assert.is_nil(changes[1].quote)
    end)

    it("asks about one link only when opened from a relationship", function()
        local tom = graph.people[id_of("Tom Reed")]
        local prompt = plugin:fixPrompt(job({ other = tom }))
        assert.truthy(prompt:find("- Tom Reed | child", 1, true))
        assert.is_nil(prompt:find("- occupation:", 1, true))
        assert.truthy(prompt:find("[P2 | volume 1, chapter 2 | found by: Anna Reed]", 1, true))
        local changes = read({
            { type = "field", field = "occupation", value = "Baker", quote = "a baker like her aunt Marta Cole" },
            { type = "add_link", other = "her brother", link = "sibling", quote = BROTHER },
        }, { other = tom })
        assert.are.equal(1, #changes)
        assert.are.equal("Tom Reed", changes[1].other)
    end)

    it("lets the reader go through the changes and apply the checked ones", function()
        local current = job()
        local changes = read({
            { type = "field", field = "occupation", value = "Baker", quote = "a baker like her aunt Marta Cole" },
            { type = "field", field = "birth_date", value = "1811", quote = "She was thirty that spring of 1841" },
        })
        plugin:showFixChanges(current, changes)
        shown[1].item_table[1].callback()
        assert.truthy(shown[2].args.text:find("BEFORE\nSailor", 1, true))
        shown[2].args.buttons_table[1][1].callback() -- refuse, and on to the next one
        assert.truthy(shown[3].args.text:find("1811", 1, true))
        shown[3].args.buttons_table[1][2].callback()
        assert.truthy(shown[4].item_table[1].text:find("☐", 1, true))
        assert.truthy(shown[4].item_table[3].text:find("Apply the 1 checked", 1, true))
        shown[4].item_table[3].callback()
        assert.are.equal("1811", graph.people[id_of("Anna Reed")].birth_date)
        assert.are.equal("Sailor", graph.people[id_of("Anna Reed")].occupation)
        assert.are.equal(1, #files.saga)
    end)
end)
