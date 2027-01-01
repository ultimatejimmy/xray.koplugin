-- spec/xray_entity_edit_spec.lua
-- Manual deletion of X-Ray entries: deleting, blocking re-adds, and restoring
require("spec.spec_helper")
local edit = require("xray_entity_edit")
local data = require("xray_data")
local fetch = require("xray_fetch")
local SeriesManager = require("xray_seriesmanager")

describe("xray_entity_edit", function()
    local plugin, saves

    local function names(list)
        local res = {}
        for _, item in ipairs(list or {}) do table.insert(res, item.name) end
        return table.concat(res, ",")
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs({ data, fetch, require("xray_temporal_gates"), edit }) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        saves = 0
        plugin.cache_manager = {
            saveCache = function() return true end,
            asyncSaveCache = function() saves = saves + 1; return true end,
            loadCache = function() return {} end,
            isReadOnly = function(_, d) return d ~= nil and d.read_only == true end,
        }
        plugin.characters = {
            { name = "Alice Vance", aliases = { "Agent Vance" }, description = "Hero",
              states = { { chapter_index = 1, page_hint = 1, description = "Hero" } } },
            { name = "Bob", description = "Sidekick" },
        }
        plugin.locations = { { name = "London", description = "City" } }
        plugin.terms = {}
        plugin.historical_figures = {}
        plugin.book_data = {
            characters = plugin.characters,
            locations = plugin.locations,
            terms = plugin.terms,
            historical_figures = plugin.historical_figures,
        }
    end)

    describe("deleteEntity", function()
        it("removes the entry, remembers it and saves", function()
            local bob = plugin.characters[2]
            assert.is_true(plugin:deleteEntity(bob))
            assert.are.equal("Alice Vance", names(plugin.characters))
            assert.are.equal("Alice Vance", names(plugin.book_data.characters))
            local deleted = plugin.book_data.deleted_entities
            assert.are.equal(1, #deleted)
            assert.are.equal("characters", deleted[1].category)
            assert.are.equal("Bob", deleted[1].name)
            assert.are.equal(1, saves)
        end)

        it("does not share the alias table with the stored entry", function()
            local alice = plugin.characters[1]
            plugin:deleteEntity(alice)
            local tomb = plugin.book_data.deleted_entities[1]
            assert.are_not.equal(tomb.aliases, tomb.entity.aliases)
        end)

        it("finds the right entry when given a copy", function()
            assert.is_true(plugin:deleteEntity({ name = "london" }))
            assert.are.equal(0, #plugin.locations)
        end)

        local function with_graph()
            local store = require("xray_series_graph"):new()
            store.save = function() return true end
            local graph = store:emptyGraph("s", "S")
            for id, name in pairs({ I1 = "Louis X", I2 = "Father", I3 = "Mother", I4 = "Brother", I5 = "Bob" }) do
                graph.people[id] = { id = id, name = name, aliases = id == "I1" and { "Hutin" } or {} }
            end
            graph.families = { F1 = { id = "F1", husb = "I2", wife = "I3", children = { "I1", { id = "I4" }, "I5" } } }
            graph.associations = { { from = "I5", to = "I1", rela = "Ally" }, { from = "I4", to = "I1", rela = "Rival" } }
            plugin._series_graph = graph
            plugin.getSeriesGraphStore = function() return store end
            plugin.getSeriesGraphContext = function() return { slug = "s" } end
            return graph, store
        end

        it("takes a deleted character out of the graph and keeps everybody else's links", function()
            local graph = with_graph()
            plugin:deleteEntity(plugin.characters[2]) -- Bob
            assert.is_nil(graph.people.I5)
            assert.are.equal("I2", graph.families.F1.husb)
            assert.are.equal(2, #graph.families.F1.children)
            assert.are.equal(1, #graph.associations)
        end)

        it("never touches a person when a term with the same alias is deleted", function()
            local graph, store = with_graph()
            plugin.terms = { { name = "Hutin" } }
            plugin.book_data.terms = plugin.terms
            assert.is_true(plugin:deleteEntity(plugin.terms[1]))
            require("xray_graph_ui").finishSeriesGraphRebuild(plugin, graph, { slug = "s" }, store)
            assert.is_not_nil(graph.people.I1)
        end)

        it("deletes a character known only from the series graph", function()
            local graph = with_graph()
            assert.is_true(plugin:deleteEntity({ id = "I4", name = "Brother", source = "series_graph" }))
            assert.is_nil(graph.people.I4)
            assert.are.equal(2, #plugin.characters)
            assert.is_true(plugin:restoreDeletedEntry(1))
            assert.are.equal(2, #plugin.characters)
        end)

        it("drops the entry's underlines without scanning the book again", function()
            for k, v in pairs(require("xray_entityscanner")) do plugin[k] = v end
            local scans = 0
            plugin.scanBookForEntities = function() scans = scans + 1 end
            plugin.saveEntityCache = function() return true end
            plugin.ui.document.getPageFromXPointer = function() return 1 end
            plugin.ai_helper.settings = { entity_footnotes_enabled = true }
            plugin.entity_xp_matches = {
                { start_xp = "a", category = "character", entity_name = "Bob", matched_text = "Bob", page = 1 },
                { start_xp = "b", category = "location", entity_name = "London", matched_text = "London", page = 1 },
            }
            plugin:deleteEntity(plugin.characters[2])
            assert.are.equal(1, #plugin.entity_xp_matches)
            assert.are.equal("London", plugin.entity_xp_matches[1].entity_name)
            assert.are.equal(0, scans)
        end)

        it("returns false for an unknown entry", function()
            assert.is_false(plugin:deleteEntity({ name = "Nobody" }))
            assert.are.equal(0, saves)
        end)

        it("refuses read-only caches and offers no button", function()
            plugin.book_data.read_only = true
            local bob = plugin.characters[2]
            assert.is_nil(plugin:getDeleteButton(bob))
            assert.is_false(plugin:deleteEntity(bob))
            assert.are.equal("Alice Vance,Bob", names(plugin.characters))
        end)

        it("puts Edit and Delete on their own row with Close", function()
            local rows = { { { text = "Mentions" }, { text = "Close" } } }
            plugin:addEntryButtons(rows, plugin.characters[1])
            assert.are.equal(2, #rows)
            assert.are.equal("Mentions", rows[1][1].text)
            assert.are.equal(1, #rows[1])
            assert.are.equal("xray_edit", rows[2][1].id)
            assert.are.equal("xray_delete", rows[2][2].id)
            assert.are.equal("Close", rows[2][3].text)
        end)

        it("still puts Close on its own row when the entry cannot be edited", function()
            plugin.book_data.read_only = true
            local rows = { { { text = "Mentions" }, { text = "Close", id = "xray_close" } } }
            plugin:addEntryButtons(rows, plugin.characters[1])
            assert.are.equal(2, #rows)
            assert.are.equal("Mentions", rows[1][1].text)
            assert.are.equal("xray_close", rows[2][1].id)
        end)

        it("swaps its own icons into the built dialog", function()
            local buttons = {
                xray_edit = { label_container = {} },
                xray_delete = { label_container = {} },
                xray_close = { label_container = {} },
            }
            plugin:applyButtonIcons({ getButtonById = function(_, id) return buttons[id] end })
            assert.is_not_nil(buttons.xray_edit.label_container[1])
            assert.is_not_nil(buttons.xray_delete.label_container[1])
            assert.is_not_nil(buttons.xray_close.label_container[1])
        end)

        it("makes swapped buttons icon buttons so the tap flash does not invert a missing fgcolor", function()
            local buttons = {
                xray_edit = { text = "Edit", label_container = {} },
                xray_delete = { text = "Delete", label_container = {} },
            }
            plugin:applyButtonIcons({ getButtonById = function(_, id) return buttons[id] end })
            for _, button in pairs(buttons) do
                -- KOReader's Button:_doFeedbackHighlight calls label_widget.fgcolor:invert() whenever text is set
                assert.is_nil(button.text)
                assert.are.equal(button.label_container[1], button.label_widget)
            end
        end)

        it("offers a button for a known entry", function()
            assert.is_not_nil(plugin:getDeleteButton(plugin.characters[1]))
            assert.is_nil(plugin:getDeleteButton({ name = "Nobody" }))
        end)
    end)

    describe("restoreDeletedEntry", function()
        it("puts the entry back with its history", function()
            plugin:deleteEntity(plugin.characters[1])
            assert.is_true(plugin:restoreDeletedEntry(1))
            assert.are.equal("Bob,Alice Vance", names(plugin.characters))
            assert.are.equal(1, #plugin.characters[2].states)
            assert.is_nil(plugin.book_data.deleted_entities)
        end)

        it("does not duplicate an entry that exists again", function()
            plugin:deleteEntity(plugin.characters[2])
            table.insert(plugin.characters, { name = "Bob", description = "New" })
            plugin:restoreDeletedEntry(1)
            assert.are.equal("Alice Vance,Bob", names(plugin.characters))
        end)
    end)

    describe("filterDeletedItems", function()
        before_each(function()
            plugin:deleteEntity(plugin.characters[1]) -- Alice Vance
        end)

        it("blocks the deleted name, ignoring case", function()
            local res = plugin:filterDeletedItems({ { name = "alice vance" }, { name = "Carol" } }, "characters")
            assert.are.equal("Carol", names(res))
        end)

        it("blocks a return under an old alias only when it still names the entry", function()
            local res = plugin:filterDeletedItems({
                { name = "Agent Vance", aliases = { "Alice Vance" } },
            }, "characters")
            assert.are.equal(0, #res)
            res = plugin:filterDeletedItems({ { name = "Agent Vance", aliases = {} } }, "characters")
            assert.are.equal(1, #res)
        end)

        it("leaves other categories alone", function()
            local res = plugin:filterDeletedItems({ { name = "Alice Vance" } }, "terms")
            assert.are.equal(1, #res)
        end)

        it("lets an alias of a living entry through", function()
            table.insert(plugin.characters, { name = "Alicia", aliases = { "Alice Vance" } })
            local res = plugin:filterDeletedItems({ { name = "Alice Vance" } }, "characters")
            assert.are.equal(1, #res)
            res = plugin:filterDeletedItems({ { name = "Alice Vance" } }, "characters", nil, true)
            assert.are.equal(0, #res)
        end)

        it("keeps anthology stories apart", function()
            plugin.book_data.deleted_entities[1].story_id = "s1"
            local res = plugin:filterDeletedItems({ { name = "Alice Vance" } }, "characters", "s2")
            assert.are.equal(1, #res)
            res = plugin:filterDeletedItems({ { name = "Alice Vance", story_id = "s1" } }, "characters", "s2")
            assert.are.equal(0, #res)
        end)
    end)

    describe("merge paths", function()
        before_each(function()
            plugin:deleteEntity(plugin.characters[2]) -- Bob
        end)

        it("chapter updates do not add a deleted entry back", function()
            plugin:mergeSequentialChapterDelta({
                new_characters = { { name = "Bob", description = "Again" } },
                character_state_updates = { { name = "Bob", description = "Again" } },
            }, { toc_index = 2, page = 20 }, 2, true)
            assert.are.equal("Alice Vance", names(plugin.characters))
        end)

        for _, is_update in ipairs({ true, false }) do
            it("fetches do not add a deleted entry back (update=" .. tostring(is_update) .. ")", function()
                plugin:finalizeXRayData({
                    characters = { { name = "Bob", description = "Again" }, { name = "Carol", description = "New" } },
                    locations = {}, terms = {}, timeline = {}, historical_figures = {},
                }, "Title", "Author", "", is_update, true, 10)
                local listed = names(plugin.characters)
                assert.is_not_nil(listed:find("Carol"))
                assert.is_nil(listed:find("Bob"))
                assert.are.equal("Bob", plugin.book_data.deleted_entities[1].name)
            end)
        end

        it("series imports skip entries deleted in this book or a later prior book", function()
            plugin.characters = { plugin.characters[1] }
            plugin:mergeSeriesContext({
                books = {
                    [1] = { title = "One", characters = {
                        { name = "Bob", description = "Old" },
                        { name = "Dora", description = "Old" },
                        { name = "Eve", description = "Old" },
                    } },
                    [2] = { title = "Two", characters = {},
                        deleted_entities = { { category = "characters", name = "Dora" } } },
                },
            }, { index = 3, slug = "s" }, "", true)
            assert.are.equal("Alice Vance,Eve", names(plugin.characters))
        end)

        it("a single word lookup restores the entry the reader asked for", function()
            assert.is_true(plugin:restoreDeletedByLookup({ name = "Bob" }, "characters"))
            assert.are.equal("Alice Vance,Bob", names(plugin.characters))
            assert.are.equal("Sidekick", plugin.characters[2].description)
            assert.is_nil(plugin.book_data.deleted_entities)
        end)
    end)

    describe("series cache sync", function()
        it("records deletions without the entry data", function()
            plugin:deleteEntity(plugin.characters[2])
            local sm = SeriesManager:new()
            local stored
            sm.loadSeriesCache = function() return stored end
            sm.saveSeriesCache = function(_, _, d) stored = d; return true end
            plugin.book_data.title = "Two"
            sm:syncBookToSeriesCache("s", 2, plugin.book_data, "two.epub", true)
            local deleted = stored.books[2].deleted_entities
            assert.are.equal("Bob", deleted[1].name)
            assert.is_nil(deleted[1].entity)
        end)
    end)
end)
