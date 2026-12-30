require("spec/spec_helper")

describe("Merging by hand", function()
    local plugin, shown, UIManager, original, menu, store, graph, Store, files

    before_each(function()
        UIManager, Store = require("ui/uimanager"), require("xray_correction_store")
        original = { show = UIManager.show, close = UIManager.close, load = Store.load, save = Store.save }
        shown, files = {}, {}
        UIManager.show = function(_, widget) table.insert(shown, widget) end
        UIManager.close = function() end
        Store.load = function(slug) files[slug or "?"] = files[slug or "?"] or {}; return files[slug or "?"] end
        Store.save = function(slug, list) files[slug] = list; return true end
        store = require("xray_series_graph"):new()
        store.save = function() return true end
        graph = store:emptyGraph("saga", "Saga")
        local sources = { require("xray_merge_picker"), require("xray_duplicates"), require("xray_data"), require("xray_graph_ui") }
        plugin = setmetatable({
            loc = { t = function(_, key) return key end },
            characters = {
                { name = "Tom Hale", aliases = {}, role = "Sailor", description = "A sailor." },
                { name = "Émile Orval", aliases = { "The Limper" }, description = "A limping man." },
                { name = "Anna Reed", aliases = {}, gender = "female", description = "" },
                { name = "Old Crow", aliases = { "Crow" }, gender = "male", description = "" },
            },
            terms = { { name = "Bailiff", definition = "An officer.", aliases = {} }, { name = "Bailiffs", definition = "Officers of the lord.", aliases = { "the watch" } } },
            book_data = {}, _series_graph = graph, log = function() end,
            getSeriesGraphStore = function() return store end,
            getSeriesGraphContext = function() return { slug = "saga", book_index = 1, chapter_index = 1 } end,
            showCharacters = function() end, showTerms = function() end,
            afterEntriesChanged = function(self, name) self.saved = name end, series_manager = {},
            newMenu = function(_, _, args)
                menu = args
                args.switchItemTable = function(self, _, rows, at) self.item_table, self.at = rows, at end
                return args
            end,
        }, { __index = function(_, key) for _, source in ipairs(sources) do if source[key] ~= nil then return source[key] end end end })
        store:feedFromBook(graph, { characters = plugin.characters }, { book_index = 1 })
    end)
    after_each(function()
        UIManager.show, UIManager.close, Store.load, Store.save = original.show, original.close, original.load, original.save
    end)

    local function row(text)
        for _, item in ipairs(menu.item_table) do if item.text:find(text, 1, true) then return item end end
    end
    local function labels()
        local out = {}
        for i = 3, #menu.item_table do table.insert(out, menu.item_table[i].text) end
        return table.concat(out, ",")
    end
    local function button(dialog, text)
        for _, line in ipairs(dialog.buttons or dialog.args.buttons_table) do for _, b in ipairs(line) do if b.text == text then return b end end end
    end

    it("finds entries by any word of a name, without accents or case", function()
        local entries = plugin:mergeEntriesList(plugin.characters, "characters")
        assert.are.equal("Anna Reed", entries[1].name)
        assert.are.equal("Émile Orval", entries[2].name)
        local Picker = require("xray_merge_picker")
        assert.are.equal("Émile Orval", Picker.filterMergeEntries(entries, "orval emile")[1].name)
        assert.are.equal("Émile Orval", Picker.filterMergeEntries(entries, "LIMPER")[1].name)
        assert.are.equal(0, #Picker.filterMergeEntries(entries, "limper sailor"))
        assert.are.equal(4, #Picker.filterMergeEntries(entries, " "))
    end)

    it("merges any number of ticked entries into the one chosen, whose name stays", function()
        plugin:showMergePicker(plugin.characters, "characters")
        assert.is_true(menu.modal) -- the entry list stays on top of anything that is not
        row("Tom Hale").callback()
        assert.are.equal(-1, menu.at)
        assert.are.equal("☑  Tom Hale — Sailor", menu.item_table[3].text)
        row("Émile Orval").callback()
        row("Old Crow").callback()
        row("Émile Orval").callback()
        row("Émile Orval").callback()
        menu.item_table[2].callback()
        button(shown[#shown], "Tom Hale").callback()
        assert.are.equal(2, #plugin.characters)
        assert.are.equal("Tom Hale", plugin.characters[1].name)
        assert.are.equal("characters", plugin.saved)
        local person = store:findPersonByName(graph, "Old Crow")
        assert.are.equal("Tom Hale", person.name)
        assert.are.equal(2, #plugin.book_data.entity_merges)
        assert.is_true(plugin.book_data.entity_merges[1].keep_name)
    end)

    it("warns before merging people who cannot be the same", function()
        plugin:showMergePicker(plugin.characters, "characters")
        row("Anna Reed").callback()
        row("Old Crow").callback()
        menu.item_table[2].callback()
        button(shown[#shown], "Anna Reed").callback()
        assert.are.equal(4, #plugin.characters)
        assert.truthy(shown[#shown].title:find("a man, the other a woman", 1, true))
        button(shown[#shown], "Merge anyway").callback()
        assert.are.equal(3, #plugin.characters)
    end)

    it("merges terms with their definitions", function()
        plugin:showMergePicker(plugin.terms, "terms")
        assert.are.equal("☐  Bailiff,☐  Bailiffs", labels())
        row("Bailiff").callback()
        row("Bailiffs").callback()
        menu.item_table[2].callback()
        button(shown[#shown], "Bailiff").callback()
        assert.are.equal(1, #plugin.terms)
        assert.truthy(plugin.terms[1].definition:find("An officer.", 1, true))
        assert.truthy(plugin.terms[1].definition:find("Officers of the lord.", 1, true))
        assert.are.equal("Bailiffs,the watch", table.concat(plugin.terms[1].aliases, ","))
        plugin.terms = { { name = "Bailiff", definition = "New.", aliases = {} }, { name = "Bailiffs", definition = "New too.", aliases = {} } }
        plugin:applyEntityMerges()
        assert.are.equal(1, #plugin.terms)
        assert.are.equal("Bailiff", plugin.terms[1].name)
    end)

    it("remembers in the whole series that two entries are not the same", function()
        local tom, crow = plugin.characters[1], plugin.characters[4]
        plugin:rejectDuplicatePair(tom, crow)
        plugin.book_data = {} -- another volume
        assert.is_true(plugin:isPairRejected(crow, tom))
        assert.are.equal("Tom Hale / Old Crow", plugin:differentPairs()[1])
        assert.are.equal(0, #plugin:filterValidDuplicatePairs(plugin.characters, { { primary = "Old Crow", secondary = "Tom Hale" } }))
    end)

    it("does not pay for an automatic check when nothing is new", function()
        assert.is_true(plugin:hasUncheckedEntries(plugin.characters, "characters"))
        plugin:markEntriesChecked(plugin.characters, "characters")
        assert.is_false(plugin:hasUncheckedEntries(plugin.characters, "characters"))
        table.insert(plugin.characters, { name = "New Face" })
        assert.is_true(plugin:hasUncheckedEntries(plugin.characters, "characters"))
    end)
end)
