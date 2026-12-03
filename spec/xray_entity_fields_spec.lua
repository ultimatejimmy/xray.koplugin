-- spec/xray_entity_fields_spec.lua
-- Manual field edits: position gating, later AI data, undo, and carrying edits forward
require("spec.spec_helper")
local edit = require("xray_entity_edit")
local horizon = require("xray_horizon")
local data = require("xray_data")
local fetch = require("xray_fetch")
local edit_card = require("xray_edit_card")

describe("xray_entity_edit field edits", function()
    local plugin, page, hero

    local function state(chapter, p, desc, extra)
        local s = { chapter_index = chapter, page_hint = p, description = desc }
        for k, v in pairs(extra or {}) do s[k] = v end
        return s
    end

    local function descAt(p, entity)
        page = p
        return plugin:resolveDescriptionForPage(entity or hero, p)
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs({ data, fetch, horizon, edit, edit_card }) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        page = 50
        plugin.getCurrentDocPage = function() return page end
        plugin.getCurrentChapterIndex = function(_, p) return math.floor(((p or page) - 1) / 20) + 1 end
        plugin.getChapterPageBounds = function() return nil, nil end
        plugin.cache_manager = {
            saveCache = function() return true end,
            asyncSaveCache = function() return true end,
            loadCache = function() return {} end,
            isReadOnly = function() return false end,
        }
        hero = {
            name = "Alice", gender = "Unknown", occupation = "Clerk", role = "Latest role",
            description = "Latest text",
            states = {
                state(1, 5, "Early text", { role = "Early role" }),
                state(3, 45, "Wrong text", { role = "Wrong role" }),
                state(5, 90, "Future text", { role = "Future role" }),
            },
        }
        plugin.characters = { hero }
        plugin.locations, plugin.terms, plugin.historical_figures = {}, {}, {}
        plugin.book_data = { characters = plugin.characters }
    end)

    it("applies an edit from the reading position onward", function()
        assert.is_true(plugin:applyFieldEdit(hero, "description", "My text"))
        assert.are.equal("Early text", descAt(10))
        assert.are.equal("My text", descAt(50))
        assert.are.equal("My text", descAt(95)) -- the pre-generated text is hidden
        assert.are.equal(1, #hero.ai_hidden.states)
        assert.are.equal("Future text", hero.ai_hidden.states[1].description)
    end)

    it("lets AI data created after the edit take over", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        table.insert(hero.states, state(6, 110, "Newer text"))
        assert.are.equal("My text", descAt(100))
        assert.are.equal("Newer text", descAt(115))
    end)

    it("gates gender and occupation, which have no history of their own", function()
        plugin:applyFieldEdit(hero, "gender", "Female")
        page = 10
        assert.are.equal("Unknown", plugin:resolveEntityDetail(hero, "gender"))
        page = 60
        assert.are.equal("Female", plugin:resolveEntityDetail(hero, "gender"))
        assert.are.equal("Clerk", plugin:resolveEntityDetail(hero, "occupation"))
    end)

    it("resolves role and status through resolveEntityState", function()
        plugin:applyFieldEdit(hero, "role", "My role")
        plugin:applyFieldEdit(hero, "status", "dead")
        page = 60
        local role, status, desc = plugin:resolveEntityState(hero)
        assert.are.equal("My role", role)
        assert.are.equal("dead", status)
        assert.are.equal("Wrong text", desc)
    end)

    it("keeps a later edit when an earlier one is added", function()
        page = 70
        plugin:applyFieldEdit(hero, "description", "Late edit")
        page = 30
        plugin:applyFieldEdit(hero, "description", "Early edit")
        assert.are.equal("Early edit", descAt(60))
        assert.are.equal("Late edit", descAt(75))
    end)

    it("replaces an edit made again at the same position", function()
        plugin:applyFieldEdit(hero, "description", "One")
        plugin:applyFieldEdit(hero, "role", "Two")
        plugin:applyFieldEdit(hero, "description", "Three")
        assert.are.equal(1, #hero.user_edits)
        assert.are.equal("Three", descAt(50))
    end)

    it("works for entries that only have history", function()
        local place = { name = "London", description = "Latest", history = {
            { page = 5, description = "Early" }, { page = 90, description = "Future" },
        } }
        plugin.locations = { place }
        plugin:applyFieldEdit(place, "description", "Mine")
        assert.are.equal("Early", descAt(10, place))
        assert.are.equal("Mine", descAt(95, place))
    end)

    it("never lets pre-generated data win when every state is ahead", function()
        hero.states = { state(5, 90, "Future text") }
        plugin:applyFieldEdit(hero, "description", "Mine")
        assert.are.equal("Mine", descAt(95))
    end)

    it("restores the AI data on reset, keeping newer additions", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        table.insert(hero.states, state(6, 110, "Newer text"))
        assert.is_true(plugin:resetEntityEdits(hero))
        assert.is_nil(hero.user_edits)
        assert.is_nil(hero.ai_hidden)
        assert.are.equal(4, #hero.states)
        assert.are.equal("Wrong text", descAt(50))
        assert.are.equal("Future text", descAt(95))
    end)

    it("ignores unchanged text and fields the type does not have", function()
        assert.is_false(plugin:applyFieldEdit(hero, "description", "Wrong text"))
        local place = { name = "London", description = "City" }
        plugin.locations = { place }
        assert.is_false(plugin:applyFieldEdit(place, "gender", "Female"))
        assert.is_nil(hero.user_edits)
    end)

    it("offers no edit button for read-only data", function()
        plugin.cache_manager.isReadOnly = function() return true end
        assert.is_nil(plugin:getEditButton(hero))
        assert.is_false(plugin:applyFieldEdit(hero, "description", "My text"))
    end)

    local function withDialogs(typed, fn)
        local UIManager = require("ui/uimanager")
        local InputDialog = require("ui/widget/inputdialog")
        local old_show, old_new = UIManager.show, InputDialog.new
        local shown = {}
        UIManager.show = function(_, widget) table.insert(shown, widget) end
        InputDialog.new = function(_, args)
            args.getInputText = function() return typed end
            return args
        end
        local ok, err = pcall(fn, shown)
        UIManager.show, InputDialog.new = old_show, old_new
        if not ok then error(err) end
    end

    it("edits one sentence from the edit menu and returns to the card", function()
        hero.states[2].description = "First one. Second one."
        local viewed
        plugin.showCharacterDetails = function(_, entity) viewed = entity end
        withDialogs("Changed.", function(shown)
            local menu = plugin:showEditMenu({ name = "Alice" }, { source = "menu" }) -- a copy
            menu.rows[1].callback() -- Description
            local sentences = shown[#shown]
            assert.are.equal(2, #sentences.rows)
            sentences.rows[2].callback()
            local input = shown[#shown]
            input.buttons[1][3].callback() -- Save
            assert.are.equal("First one. Changed.", descAt(50))
            sentences = shown[#shown]
            sentences.buttons[2].callback() -- Done
            menu = shown[#shown]
            menu.buttons[#menu.buttons].callback() -- Close
        end)
        assert.are.equal(hero, viewed)
    end)

    it("adds and deletes sentences", function()
        hero.states[2].description = "First one. Second one."
        withDialogs("Third one.", function(shown)
            local sentences = plugin:showSentenceEditor(hero)
            sentences.buttons[1].callback() -- Add sentence
            shown[#shown].buttons[1][2].callback() -- Save
            assert.are.equal("First one. Second one. Third one.", descAt(50))
            shown[#shown].rows[1].callback()
            shown[#shown].buttons[1][1].callback() -- Delete
            assert.are.equal("Second one. Third one.", descAt(50))
        end)
    end)

    it("splits into sentences without losing text", function()
        local text = "Dr. J. Smith met Mrs. Jones. \"Why?\" she asked.\n\n[From Book 1] Old news!"
        local parts = plugin:splitSentences(text)
        assert.are.equal(3, #parts)
        assert.are.equal("Dr. J. Smith met Mrs. Jones.", parts[1].text)
        assert.are.equal("\"Why?\" she asked.", parts[2].text)
        assert.are.equal(text, plugin:joinSentences(parts))
        local cjk = "\227\129\130\227\128\130\227\129\132\227\128\130"
        assert.are.equal(2, #plugin:splitSentences(cjk))
        assert.are.equal(cjk, plugin:joinSentences(plugin:splitSentences(cjk)))
    end)

    it("keeps edits through a full fetch", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        page = 80
        plugin:finalizeXRayData({
            characters = { { name = "Alice", description = "Fresh AI text" } },
            locations = {}, terms = {}, timeline = {}, historical_figures = {},
        }, "Title", "Author", "", false, true, 80)
        assert.are.equal("My text", descAt(80, plugin.characters[1]))
    end)

    it("keeps an edited entry that a full fetch leaves out", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        plugin:finalizeXRayData({
            characters = { { name = "Bob", description = "New" } },
            locations = {}, terms = {}, timeline = {}, historical_figures = {},
        }, "Title", "Author", "", false, true, 80)
        local listed = {}
        for _, c in ipairs(plugin.characters) do listed[c.name] = true end
        assert.is_true(listed["Alice"])
        assert.is_true(listed["Bob"])
    end)

    it("keeps edits when duplicates are merged", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        local other = { name = "Alicia", description = "Dup" }
        local list = { other, hero }
        plugin:mergeEntryItems(list, other, hero)
        assert.are.equal(1, #other.user_edits)
    end)

    it("carries the edited text into later books", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        plugin:applyFieldEdit(hero, "gender", "Female")
        local copy = plugin:getSeriesReadyEntry(hero)
        assert.are.equal("My text", copy.description)
        assert.are.equal("Female", copy.gender)
        assert.is_nil(copy.user_edits)
        assert.is_nil(copy.ai_hidden)
        assert.are.equal("My text", copy.states[#copy.states].description)
        assert.are.equal("Wrong text", hero.states[2].description) -- the original is untouched
    end)

    it("does not discard an edited prior-series entry on re-import", function()
        local prior = { name = "Alice", source = "series_prior", source_book = 1, description = "Old" }
        plugin.characters = { prior }
        plugin:applyFieldEdit(prior, "description", "Mine")
        plugin:mergeSeriesContext({ books = { [1] = { title = "One", characters = {
            { name = "Alice", description = "Old" },
        } } } }, { index = 2, slug = "s" }, "", true)
        assert.are.equal(1, #plugin.characters)
        assert.is_not_nil(plugin.characters[1].user_edits)
    end)
end)
