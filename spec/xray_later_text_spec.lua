-- Nothing learnt in a later chapter may be shown, exported or sent.
require("spec/spec_helper")
local main_plugin = dofile("xray.koplugin/main.lua")
local RichFields = require("xray_rich_fields")

describe("xray_later_text_spec", function()
    local plugin, store, graph, ctx
    local LATER = { chapter_index = 11, page_hint = 164, chapter_pct = 0.1, ch_start_page = 152, ch_end_page = 165 }

    before_each(function()
        plugin = createMockPlugin()
        for k, v in pairs(main_plugin) do plugin[k] = v end
        plugin.log = function() end
        plugin.ai_helper = { settings = { spoiler_setting = "spoiler_free" } }
        plugin.getSpoilerPage = function() return 137 end
        plugin.getReadingProgressPage = plugin.getSpoilerPage
        plugin.getCurrentChapterIndex = function() return 10 end
        plugin.getChapterPageBounds = function(_, n) if n == 10 then return 136, 151 elseif n == 11 then return 152, 165 end end
        store = require("xray_series_graph"):new()
        graph = store:emptyGraph("s", "S")
        ctx = { slug = "s", book_index = 4, chapter_index = 10, page = 137,
            is_gate_unlocked = function(gate) return plugin:isPositionGateUnlocked(gate, 10, 137) end }
        plugin.getSeriesGraphStore = function() return store end
        plugin.getSeriesGraphContext = function() return ctx end
        plugin.loadOrCreateSeriesGraph = function() return graph, ctx, store end
        local state = { description = "Joue à chat perché.", role = "Fiancé" }
        for k, v in pairs(LATER) do state[k] = v end
        plugin.characters = { { name = "Guigues", role = "Fiancé", description = "Joue à chat perché.", opinions = "Protège Isabelle.",
            first_mention = "XI", visible_from = LATER, states = { state } } }
        plugin.book_data = { series_index = 4, characters = plugin.characters }
    end)

    it("shows what the family tree already told instead of the later sheet", function()
        graph.people.I1 = { id = "I1", name = "Guigues", description = "Fils du dauphin.", visible_from = { book_index = 4, chapter_index = 3, page_hint = 39 } }
        local shown = plugin:personForReading(plugin.characters[1])
        assert.are.equal("Fils du dauphin.", shown.description)
        assert.is_nil(shown.opinions)
    end)

    it("shows nobody when the reader has not met them", function()
        assert.is_nil(plugin:personForReading(plugin.characters[1]))
        graph.people.I1 = { id = "I1", name = "Guigues", visible_from = { book_index = 4, chapter_index = 11, page_hint = 164 } }
        assert.is_nil(plugin:personForReading(plugin.characters[1]))
        plugin.ai_helper.settings.spoiler_setting = "full_book"
        assert.are.equal(plugin.characters[1], plugin:personForReading(plugin.characters[1]))
    end)

    it("never puts the latest text in the place of a locked one", function()
        local guigues = plugin.characters[1]
        assert.is_nil(plugin:readableText(guigues))
        local view = {}
        for k, v in pairs(guigues) do view[k] = v end
        plugin:hideUnreached(view, guigues)
        assert.is_nil(view.description)
        assert.is_nil(view.role)
        -- An entry without any dated text keeps its own
        assert.are.equal("Plain.", plugin:readableText({ name = "B", description = "Plain." }))
    end)

    it("remembers the chapter of each detail", function()
        local person = { name = "Eudes", occupation = "Duc" }
        RichFields.mergeCharacterRichFields(person, { opinions = "Avant." }, { book_index = 4, chapter_index = 9, page_hint = 124 })
        RichFields.mergeCharacterRichFields(person, { decisive_actions = "Quitte la salle." }, { book_index = 4, chapter_index = 11, page_hint = 164 })
        local view = plugin:hideUnreached({ occupation = person.occupation, opinions = person.opinions, decisive_actions = person.decisive_actions }, person)
        assert.are.equal("Duc", view.occupation)
        assert.are.equal("Avant.", view.opinions)
        assert.is_nil(view.decisive_actions)
    end)

    it("feeds the tree and the website with the text of the reader's place", function()
        local early = { chapter_index = 9, page_hint = 124, chapter_pct = 0, ch_start_page = 124, ch_end_page = 135, description = "Avant.", role = "Comte" }
        local late = { chapter_index = 11, page_hint = 164, chapter_pct = 0.9, ch_start_page = 152, ch_end_page = 165, description = "Après, bien plus long que le premier.", role = "Régent" }
        plugin.characters = { { name = "Philippe", role = "Régent", description = late.description, opinions = "Plus tard.", visible_from = early,
            rich_from = { opinions = { chapter_index = 11, page_hint = 164 } }, states = { early, late } } }
        plugin.book_data.characters = plugin.characters
        plugin:feedSeriesGraphPeople(graph, ctx, store, { index = 4 }, plugin.book_data)
        local _, person = next(graph.people)
        assert.are.equal("Avant.", person.description)
        assert.is_nil(person.opinions)
        assert.are.equal(person.id, plugin.characters[1].graph_id)
        local _, sent = next(store:snapshotAt(graph, ctx).people)
        assert.are.equal("Avant.", sent.description)
        assert.are.equal("Comte", sent.role)
    end)

    it("compares volumes before chapters", function()
        assert.is_true(plugin:isPositionGateUnlocked({ book_index = 3, chapter_index = 30 }, 10, 137))
        assert.is_false(plugin:isPositionGateUnlocked({ book_index = 5, chapter_index = 1 }, 10, 137))
    end)

    it("dates an imported person by the first chapter that speaks of them", function()
        graph.people.I1 = { id = "I1", name = "A", visible_from = { book_index = 4, chapter_index = 1 }, states = { { book_index = 4, chapter_index = 12, page_hint = 170 } } }
        store:dateImportedPeople(graph)
        assert.is_false(store:isPersonVisible(graph.people.I1, ctx))
    end)
end)
