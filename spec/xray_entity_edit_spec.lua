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

        it("swaps its own icons into the built dialog", function()
            local buttons = { xray_edit = { label_container = {} }, xray_delete = { label_container = {} } }
            plugin:applyButtonIcons({ getButtonById = function(_, id) return buttons[id] end })
            assert.is_not_nil(buttons.xray_edit.label_container[1])
            assert.is_not_nil(buttons.xray_delete.label_container[1])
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
