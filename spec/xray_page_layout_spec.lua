-- A split screen or another font size changes every page number of the book.
require("spec/spec_helper")
local main_plugin = dofile("xray.koplugin/main.lua")
local PersonLookup = require("xray_person_lookup")

local FULL = { { title = "I", page = 100 }, { title = "II", page = 142 }, { title = "III", page = 159 } }
local SPLIT = { { title = "I", page = 90 }, { title = "II", page = 128 }, { title = "III", page = 144 } }

describe("xray_page_layout_spec", function()
    local plugin, page

    local function layout(toc, pages)
        plugin._cached_toc, plugin._cached_toc_pages = toc, pages
        plugin.ui.document.getPageCount = function() return pages end
        plugin.ui.document.getToc = function() return toc end
        plugin._visibility_cache = nil
    end

    before_each(function()
        plugin = createMockPlugin()
        for k, v in pairs(main_plugin) do plugin[k] = v end
        plugin.log = function() end
        plugin.ai_helper = { settings = { spoiler_setting = "spoiler_free" } }
        plugin.getReadingProgressPage = function() return page end
        plugin.getSpoilerPage = function() return page end
        plugin.getCurrentTocIndex = function(self, p)
            local at = 1
            for i, entry in ipairs(self._cached_toc) do if entry.page <= p then at = i end end
            return at
        end
        plugin.characters = {}
        for i = 1, 3 do
            plugin.characters[i] = { name = "Known " .. i, visible_from = {
                chapter_index = 2, page_hint = 142 + i, chapter_pct = i / 16, ch_start_page = 142, ch_end_page = 158 } }
        end
        plugin.book_data = { characters = plugin.characters }
        page = 145
        layout(FULL, 453)
    end)

    it("leaves pages alone in the layout they were counted in", function()
        assert.are.equal(150, plugin:livePage(150, 2))
        assert.is_false(plugin:isPositionGateUnlocked({ chapter_index = 2, page_hint = 146 }, 2, 145))
        assert.is_true(plugin:isPositionGateUnlocked({ chapter_index = 2, page_hint = 145 }, 2, 145))
    end)

    it("finds the same passage when the page count changes", function()
        layout(SPLIT, 420)
        assert.are.equal(128, plugin:livePage(142, 2))
        assert.are.equal(143, plugin:livePage(158, 2))
        assert.is_true(plugin:isPositionGateUnlocked({ chapter_index = 2, page_hint = 142 }, 2, 131))
        -- Still hidden: the middle of the chapter has not been read
        assert.is_false(plugin:isPositionGateUnlocked({ chapter_index = 2, page_hint = 152 }, 2, 131))
    end)

    it("keeps the chapter summary and its people on the website in split screen", function()
        layout(SPLIT, 420)
        page = 131
        local store = require("xray_series_graph"):new()
        local ctx = { book_index = 4, chapter_index = 2, page = 131,
            is_gate_unlocked = function(gate) return plugin:isPositionGateUnlocked(gate, 2, 131) end }
        local slice = plugin:cacheSliceForSeriesGraph(plugin.book_data, 4, ctx, nil, store)
        assert.are.equal(3, #slice.characters)
        local graph = store:emptyGraph("s", "S")
        graph.chapter_narratives.x = { book_index = 4, chapter_index = 2, page = 142 }
        assert.is_not_nil(store:snapshotAt(graph, ctx).chapter_narratives.x)
    end)

    it("reads history entries that only hold a page and a title", function()
        layout(SPLIT, 420)
        assert.are.equal(128, plugin:livePageOfHistory({ page = 142, chapter = "II" }))
        local entity = { name = "A", description = "new", history = { { page = 142, chapter = "II", description = "old" } } }
        assert.are.equal("old", plugin:resolveAIDescription(entity, 131))
    end)

    it("moves the 'scanned up to' marker with the page count, without drifting", function()
        plugin.book_data.last_fetch_page = 150
        plugin:acknowledgePageLayout()
        assert.are.equal(150, plugin.book_data.last_fetch_page)
        layout(SPLIT, 420)
        assert.is_true(plugin:acknowledgePageLayout())
        local moved = plugin.book_data.last_fetch_page
        assert.is_true(moved > 128 and moved < 144)
        layout(FULL, 453)
        plugin:acknowledgePageLayout()
        local back = plugin.book_data.last_fetch_page
        assert.is_true(back >= 150 and back <= 151)
        for _ = 1, 5 do
            layout(SPLIT, 420); plugin:acknowledgePageLayout()
            layout(FULL, 453); plugin:acknowledgePageLayout()
        end
        assert.are.equal(back, plugin.book_data.last_fetch_page)
    end)

    it("asks for a new website snapshot when somebody appears in the middle of a chapter", function()
        plugin._companion_has_snapshot = true
        plugin._companion_last = { book_index = 4, chapter_index = 2, page = 143 }
        plugin._companion_snapshot_at = { book_index = 4, chapter_index = 2, met = 1 }
        assert.is_false(plugin:companionNeedsSnapshot({ book_index = 4, chapter_index = 2, page = 143 }))
        assert.is_true(plugin:companionNeedsSnapshot({ book_index = 4, chapter_index = 2, page = 144 }))
    end)
end)

describe("looking up one person", function()
    local plugin, sent
    local PASSAGE = "Il se tut. Mais le dauphin de Viennois, beau-frère de la reine Clémence et le plus désigné pour la défendre, avait déjà partie liée avec le comte de Poitiers. Suite."

    before_each(function()
        plugin = createMockPlugin()
        for k, v in pairs(main_plugin) do plugin[k] = v end
        plugin.log = function() end
        plugin.ai_helper = { settings = { spoiler_setting = "spoiler_free" } }
        plugin._cached_toc, plugin._cached_toc_pages = FULL, 453
        plugin.ui.document.getPageCount = function() return 453 end
        plugin.ui.document.getToc = function() return FULL end
        plugin.getReadingProgressPage = function() return 144 end
        plugin.getSpoilerPage = function() return 144 end
        plugin.getCurrentTocIndex = function(_, p) return (p or 144) >= 159 and 3 or 2 end
        plugin.lookup_manager = { showResult = function(_, item) sent = item end }
        plugin.cache_manager = { asyncSaveCache = function() end, loadCache = function() end }
        plugin.scheduleCompanionSync = function() end
        plugin.locations, plugin.terms, plugin.historical_figures, plugin.timeline = {}, {}, {}, {}
        plugin.characters = {
            { name = "Clémence de Hongrie", aliases = { "la reine Clémence" }, source = "series_prior" },
            { name = "Jean II de Viennois", aliases = { "le dauphin de Viennois" }, first_mention = "III",
              visible_from = { chapter_index = 3, page_hint = 164, chapter_pct = 0.1, ch_start_page = 159, ch_end_page = 178 },
              states = { { chapter_index = 3, page_hint = 164, chapter_pct = 0.1, ch_start_page = 159, ch_end_page = 178, description = "Au banquet." } } },
        }
        plugin.book_data = { series_index = 4, characters = plugin.characters,
            chapter_narratives = { a = { chapter_index = 2, start = "1316-07-16" } } }
    end)

    local function answer()
        return { is_valid = true, type = "historical_figure", passage = PASSAGE,
            item = { name = "Jean II, dauphin de Viennois", role = "Dauphin",
                biography = "Jean II de La Tour-du-Pin (vers 1280 - 1319), beau-frère de la reine Clémence." },
            relations = { { kind = "ASSO", type = "asso", from = "Jean II, dauphin de Viennois", to = "Clémence de Hongrie",
                from_role = "beau-frère", to_role = "belle-sœur", quote = "beau-frère de la reine Clémence" } } }
    end

    it("completes the person a later chapter had prepared instead of adding a second one", function()
        local merged
        plugin.mergeChapterDeltaRelations = function(_, delta, opts) merged = { delta, opts } end
        plugin:_processSingleWordResult(answer(), "le dauphin de Viennois", "text", 144)
        assert.are.equal(2, #plugin.characters)
        local jean = sent
        assert.are.equal("Jean II de Viennois", jean.name)
        assert.are.equal(2, jean.visible_from.chapter_index)
        assert.is_true(plugin:isEntityVisibleAtCurrentPosition(jean, 2, 144))
        assert.are.equal("ABT 1280", jean.birth_date)
        assert.is_nil(jean.death_date)
        assert.are.equal(1319, jean.pending_rich[1].death_year)
        assert.is_nil(jean.description:find("1319", 1, true))
        assert.is_not_nil(jean.first_mention:find("^Mais le dauphin"))
        assert.is_not_nil(jean.first_mention:find("Poitiers%.$"))
        assert.are.equal("Jean II de Viennois", merged[1].relations[1].from)
        assert.is_true(merged[2].append)
    end)

    it("shows the death once the story reaches that year", function()
        plugin.mergeChapterDeltaRelations = function() end
        plugin:_processSingleWordResult(answer(), "le dauphin de Viennois", "text", 144)
        plugin:applyPendingChapterRichFields()
        assert.is_nil(sent.death_date)
        plugin:applyPendingChapterRichFields()
        assert.is_nil(sent.death_date)
        plugin.book_data.chapter_narratives.b = { chapter_index = 2, start = "1319-03-01" }
        plugin:applyPendingChapterRichFields()
        assert.are.equal("1319", sent.death_date)
    end)

    it("keeps the links already stored for the chapter", function()
        plugin.book_data.chapter_relations = { ["4:2"] = { { from = "A", to = "B" } } }
        plugin.getSeriesGraphContext = function() return { slug = "s", book_index = 4, chapter_index = 2, page = 144 } end
        local store = require("xray_series_graph"):new()
        store.save = function() end
        plugin.getSeriesGraphStore = function() return store end
        plugin.loadOrCreateSeriesGraph = function(self) return store:emptyGraph("s", "S"), self:getSeriesGraphContext(), store end
        plugin:_processSingleWordResult(answer(), "le dauphin de Viennois", "text", 144)
        assert.are.equal(2, #plugin.book_data.chapter_relations["4:2"])
        assert.are.equal(142, plugin.book_data.chapter_relations["4:2"][2].visible_from.ch_start_page)
    end)

    it("does not confuse two people who share a title", function()
        assert.is_true(PersonLookup.sameName("Jean II de Viennois", "Jean II, dauphin de Viennois"))
        assert.is_false(PersonLookup.sameName("Jean de Viennois", "Jeanne de Viennois"))
    end)

    it("tells a life from a reign", function()
        assert.are.equal("ABT 1280", (PersonLookup.lifeSpan("vers 1280 – 1319")))
        assert.is_nil(PersonLookup.lifeSpan("règne 1290 - 1307"))
        local text, _, death = PersonLookup.takeLifeDates("Un baron, mort en 1319, puissant.", 1316)
        assert.are.equal("Un baron, puissant.", text)
        assert.are.equal("1319", death)
        assert.are.equal("Mort en 1314.", (PersonLookup.takeLifeDates("Mort en 1314.", 1316)))
    end)

    it("tells the model who is known and their family", function()
        plugin.getSeriesGraphStore = function() return nil end
        plugin.ai_helper.kinshipRulesInstruction = function() return "KIN" end
        local rules = plugin:personLookupRules("le dauphin de Viennois", PASSAGE)
        assert.is_not_nil(rules:find("Clémence de Hongrie (also: la reine Clémence)", 1, true))
        -- The name of somebody not met yet must not reach the answer
        assert.is_nil(rules:find("Jean II", 1, true))
    end)

    -- "Ce nom désigne quelqu'un d'autre"
    local function dauphins()
        table.insert(plugin.characters, 1, { name = "Jean II de la Tour du Pin", occupation = "Dauphin de Viennois", description = "Seigneur et dauphin.",
            visible_from = { chapter_index = 1, page_hint = 101, chapter_pct = 0.1, ch_start_page = 100, ch_end_page = 141 } })
        table.insert(plugin.characters, { name = "Jean II, dauphin de Viennois", aliases = { "dauphin de Viennois" },
            visible_from = { chapter_index = 2, page_hint = 144 } })
    end

    it("recognises the holder of a title under another name", function()
        dauphins()
        local found = plugin:findLookedUpPerson({ name = "Jean II, dauphin de Viennois", aliases = {} }, "le dauphin de Viennois")
        assert.are.equal("Jean II de la Tour du Pin", found.name)
        -- The son who will hold the title later is somebody else
        assert.is_nil(plugin:findLookedUpPerson({ name = "Guigues VIII", occupation = "Dauphin de Viennois", aliases = {} }, "Guigues"))
    end)

    it("corrects a wrong link without creating a person or losing the sheet", function()
        dauphins()
        local before = #plugin.characters
        local merged
        plugin.mergeChapterDeltaRelations = function(_, delta) merged = delta end
        plugin:_applyMentionCorrection({ same_person = false,
            item = { name = "Jean II, dauphin de Viennois", occupation = "Dauphin de Viennois", description = "Un seigneur." },
            relations = { { kind = "ASSO", from = "Jean II, dauphin de Viennois", to = "Clémence de Hongrie", from_role = "beau-frère" } } },
            "dauphin de Viennois", { "Viennois" }, 144, { passage = PASSAGE, start_xp = "/p[4].8" })
        assert.are.equal(before - 2, #plugin.characters)
        assert.are.equal("Jean II de la Tour du Pin", sent.name)
        assert.are.equal("Seigneur et dauphin.", sent.description)
        assert.are.equal("Jean II de la Tour du Pin", merged.relations[1].from)
        assert.are.equal("Jean II de la Tour du Pin", plugin.book_data.mention_bindings[1].chosen)
        assert.is_nil(next((plugin.book_data.chapter_narratives.b or {})))
        -- The same words, on another page number after a change of layout
        assert.is_not_nil(plugin:mentionBindingFor("dauphin de Viennois", { page = 130, start_xp = "/p[4].8" }))
        assert.is_nil(plugin:mentionBindingFor("dauphin de Viennois", { page = 144, start_xp = "/p[9].1" }))
    end)

    it("makes one person of the entries for the same number and title", function()
        dauphins()
        plugin.characters[#plugin.characters].history = { { page = 144, biography = "Jean II (vers 1280 - 1319), seigneur." } }
        plugin.mergeChapterDeltaRelations = function() end
        plugin:_applyMentionCorrection({ item = { name = "Jean II, dauphin de Viennois", occupation = "Dauphin de Viennois" } },
            "dauphin de Viennois", { "Viennois" }, 144, { passage = PASSAGE })
        local jeans = {}
        for _, person in ipairs(plugin.characters) do if person.name:find("^Jean") then jeans[#jeans + 1] = person end end
        assert.are.equal(1, #jeans)
        assert.are.equal("Jean II de la Tour du Pin", jeans[1].name)
        assert.are.equal("Seigneur et dauphin.", jeans[1].description)
        assert.are.equal(1319, jeans[1].pending_rich[1].death_year)
        assert.is_nil(jeans[1].history[1].biography:find("1319", 1, true))
        assert.are.equal(2, #plugin.book_data.entity_merges)
        -- What chapter III says stays hidden until then
        assert.is_nil(plugin:resolveDescriptionForPage(jeans[1], 144):find("banquet", 1, true))
    end)

    it("offers a partial match instead of opening it", function()
        local LookupManager = require("xray_lookupmanager")
        local UIManager = require("ui/uimanager")
        local old_show, dialog, opened = UIManager.show, nil, nil
        UIManager.show = function(_, widget) dialog = widget end
        plugin.locations = { { name = "Viennois" } }
        plugin.characters = {}
        local manager = LookupManager:new(plugin)
        manager.showResult = function(_, item) opened = item end
        manager:handleLookup("dauphin de Viennois")
        assert.is_nil(opened)
        assert.is_not_nil(dialog)
        manager:handleLookup("Viennois")
        UIManager.show = old_show
        assert.are.equal("Viennois", opened.name)
    end)

    it("places a bare page beside a known older layout", function()
        plugin.characters = { { name = "A", visible_from = { chapter_index = 2, page_hint = 150, chapter_pct = 0.25, ch_start_page = 146, ch_end_page = 162 } } }
        plugin.book_data.characters = plugin.characters
        assert.are.equal(142, plugin:livePage(144, 2))
    end)

    describe("the answer to a wrong name", function()
        local UIManager = require("ui/uimanager")
        local old_show, dialog

        before_each(function()
            old_show, dialog = UIManager.show, nil
            UIManager.show = function(_, widget) dialog = widget end
            plugin.mergeChapterDeltaRelations = function() end
            plugin.locations = { { name = "Viennois" } }
            plugin.characters[1].aliases = { "la reine Clémence", "Vincennes" }
        end)
        after_each(function() UIManager.show = old_show end)

        local function press(n)
            local args = dialog.args or dialog
            args.buttons[1][n].callback()
        end

        it("changes nothing when the reader cancels", function()
            local count = #plugin.characters
            plugin:reviewNameCorrection({ type = "location", item = { name = "Château de Vincennes" } }, "Vincennes", { "Clémence de Hongrie" }, 144, {})
            press(1)
            assert.are.equal(count, #plugin.characters)
            assert.are.equal(1, #plugin.locations)
            assert.are.equal("Vincennes", plugin.characters[1].aliases[2])
            assert.is_nil(plugin.book_data.mention_blocks)
            assert.is_nil(plugin.book_data.mention_bindings)
        end)

        it("asks before removing the wrong link", function()
            local broken = false
            plugin.breakWrongMentionLink = function() broken = true end
            plugin:correctMentionIdentity({ name = "Viennois" }, { lookup_text = "dauphin de Viennois", page = 144 })
            assert.is_false(broken)
        end)

        it("makes a place, not a person, when the name is a place", function()
            local count = #plugin.characters
            plugin:reviewNameCorrection({ type = "location", item = { name = "Château de Vincennes", description = "Résidence royale." } },
                "Vincennes", { "Clémence de Hongrie" }, 144, { start_xp = "/p[1].1" })
            press(2)
            assert.are.equal(count, #plugin.characters)
            assert.are.equal(2, #plugin.locations)
            assert.are.equal("Château de Vincennes", sent.name)
            assert.are.equal("Vincennes", sent.aliases[1])
            assert.are.equal(2, sent.visible_from.chapter_index)
            assert.are.equal(1, #plugin.characters[1].aliases)
            assert.are.equal("location", plugin:mentionBindingFor("Vincennes", { page = 9, start_xp = "/p[1].1" }).item_type)
        end)

        it("reuses a term that exists and keeps its text", function()
            plugin.terms = { { name = "Dauphiniet", definition = "Le fils." } }
            plugin:reviewNameCorrection({ type = "term", item = { name = "dauphiniet", description = "Autre." } }, "petit dauphin", { "Viennois" }, 144, {})
            press(2)
            assert.are.equal(1, #plugin.terms)
            assert.are.equal("Le fils.", plugin.terms[1].definition)
            assert.are.equal("petit dauphin", plugin.terms[1].aliases[1])
        end)

        it("still finds a known person, also from their family name", function()
            local count = #plugin.characters
            plugin:reviewNameCorrection({ item = { name = "Clémence de Hongrie" } }, "Hongrie", { "Viennois" }, 144, {})
            press(2)
            assert.are.equal(count, #plugin.characters)
            assert.are.equal("Clémence de Hongrie", sent.name)
        end)

        it("reports an answer that names the same entry", function()
            plugin:reviewNameCorrection({ type = "location", item = { name = "viennois" } }, "Viennois", { "Viennois" }, 144, {})
            assert.is_nil(plugin.book_data.mention_blocks)
        end)
    end)
end)
