-- spec/xray_entity_fields_spec.lua
-- Manual field edits: position gating, later AI data, undo, and carrying edits forward
require("spec.spec_helper")
local edit = require("xray_entity_edit")
local horizon = require("xray_horizon")
local data = require("xray_data")
local fetch = require("xray_fetch")
local edit_page = require("xray_edit_page")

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
        for _, mod in ipairs({ data, fetch, require("xray_temporal_gates"), horizon, edit, edit_page }) do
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

    it("gates a job, which has no history of its own, and corrects the gender everywhere: it never changes", function()
        local typed = page
        plugin:applyFieldEdit(hero, "gender", "Female")
        plugin:applyFieldEdit(hero, "occupation", "Judge")
        page = 10
        assert.are.equal("Female", plugin:resolveEntityDetail(hero, "gender"))
        assert.are.equal("Clerk", plugin:resolveEntityDetail(hero, "occupation"))
        page = 60
        assert.are.equal("Judge", plugin:resolveEntityDetail(hero, "occupation"))
        page = typed
        plugin:resetEntityEdits(hero)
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

    it("offers an empty box, not a later text, when nothing is unlocked at this page", function()
        hero.states = { state(5, 90, "Future text") }
        page = 10
        assert.are.equal("", plugin:getFieldValue(hero, "description"))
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

    it("edits the whole description from the editor page and returns to the card", function()
        local viewed
        plugin.showCharacterDetails = function(_, entity) viewed = entity end
        withDialogs("New first. New second.", function(shown)
            local UIManager = require("ui/uimanager")
            local old_close, closed = UIManager.close, {}
            UIManager.close = function(_, widget) closed[widget] = true end
            local page = plugin:showEditMenu({ name = "Alice" }, { source = "menu" }) -- a copy
            assert.are.equal(10, #page.fields)
            page.description.callback()
            local box = shown[#shown]
            assert.is_true(box.fullscreen)
            assert.are.equal("Wrong text", box.input)
            box.buttons[2][2].callback() -- Save
            assert.are.equal("New first. New second.", descAt(50))
            -- The page stayed open under the editor and now shows the new text
            assert.is_nil(closed[page])
            assert.are.equal("New first. New second.", page.description.value)
            assert.is_not_nil(page.reset)
            page.back()
            assert.is_true(closed[page])
            UIManager.close = old_close
        end)
        assert.are.equal(hero, viewed)
    end)

    it("pages through long text with buttons, and Cancel changes nothing", function()
        withDialogs("Discarded", function(shown)
            plugin:showFieldEditor(hero, "description")
            local box = shown[#shown]
            local moves = {}
            box._input_widget = {
                scrollUp = function() table.insert(moves, "up") end,
                scrollDown = function() table.insert(moves, "down") end,
            }
            box.buttons[1][2].callback()
            box.buttons[1][1].callback()
            assert.are.equal("down,up", table.concat(moves, ","))
            box.buttons[2][1].callback() -- Cancel
            assert.is_nil(hero.user_edits)
        end)
    end)

    it("keeps short fields in a small box", function()
        withDialogs("Baker", function(shown)
            plugin:showFieldEditor(hero, "occupation")
            local box = shown[#shown]
            assert.is_falsy(box.fullscreen)
            assert.are.equal(1, #box.buttons)
            box.buttons[1][2].callback()
            assert.are.equal("Baker", plugin:resolveEntityDetail(hero, "occupation"))
        end)
    end)

    it("sends the edited text with an update, not the text it replaced", function()
        hero.history = { { page = 5, description = "Early" }, { page = 45, description = "Wrong text" } }
        plugin:applyFieldEdit(hero, "description", "My text")
        local sent = plugin:getPromptEntries(plugin.characters)
        assert.are.equal("My text", sent[1].description)
        assert.is_nil(sent[1].history)
        assert.are.equal("Latest text", hero.description) -- the stored entry is untouched
    end)

    it("tells chapter scans the whole correction", function()
        local long = "My correction. " .. string.rep("More detail. ", 40) .. "The end of it."
        plugin:applyFieldEdit(hero, "description", long)
        local manifest = plugin:buildCompactEntityManifest()
        assert.is_not_nil(manifest:find("READER'S CORRECTIONS", 1, true))
        assert.is_not_nil(manifest:find("The end of it.", 1, true))
    end)

    it("leaves out corrections made further on than the reader", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        page = 10
        assert.are.equal("", plugin:getReaderCorrections())
    end)

    it("adds the corrections to a prompt", function()
        local AIHelper = require("xray_aihelper")
        local helper = setmetatable({
            log = function() end,
            settings = {},
            prompts = { author_only = "Book %s" },
            getTargetLanguageMandate = function() return "LANG" end,
        }, { __index = AIHelper })
        local prompt = helper:createPrompt("T", "A", { reader_corrections = "READER SAYS X" }, "author_only")
        assert.is_not_nil(prompt:find("READER SAYS X", 1, true))
    end)

    it("keeps edited entries when the data is rebuilt", function()
        local ui = require("xray_ui")
        plugin:applyFieldEdit(hero, "description", "My text")
        table.insert(plugin.characters, { name = "Unedited" })
        ui._clearAIData(plugin)
        assert.are.equal(1, #plugin.characters)
        assert.are.equal("Alice", plugin.characters[1].name)
        assert.are.equal(plugin.characters, plugin.book_data.characters)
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

    describe("on the character sheet", function()
        local Sheet = require("xray_sheet")
        local labels = {
            role = "ROLE", status = "STATUS", occupation = "OCCUPATION", gender = "SEX", birth_date = "BIRTH",
            birth_place = "BIRTH", death_date = "DEATH", death_place = "DEATH", first_mention = "FIRST MENTION",
            quotes = "QUOTES", description = "DESCRIPTION",
        }
        local typed = {
            role = "Queen", status = "dead", occupation = "Regent", gender = "Female", birth_date = "1293",
            birth_place = "Naples", death_date = "1328", death_place = "Paris", first_mention = "She came in.",
            quotes = "One line.\nAnother line.", description = "My own text.",
        }
        local expected = { status = "Deceased", quotes = "« One line. »\n« Another line. »", first_mention = "« She came in. »" }
        local person

        local function sheet(entity)
            local copy = {}
            for k, v in pairs(entity) do copy[k] = v end
            local role, status, desc = plugin:resolveEntityState(entity)
            copy.role, copy.status, copy.description = role, status, desc
            local shown = {}
            for _, f in ipairs(Sheet.fieldsFor(plugin, copy, "character")) do shown[f.label] = f.value end
            return shown
        end

        before_each(function()
            local texts = { status_dead = "Deceased", status_alive = "Alive", birth_about = "vers " }
            plugin.loc = { t = function(_, key) return texts[key] end, getLanguage = function() return "fr" end }
            person = { name = "Alice", sex = "M", occupation = "Graph job", birth_date = "ABT 1290", birth_place = "Graph town",
                death_date = "1400", death_place = "Graph grave", first_mention = "Graph mention", quotes = { "Graph quote, with a comma" } }
            plugin.loadOrCreateSeriesGraph = function()
                return { people = { I1 = person } }, {}, { findPersonByName = function() return person end }
            end
        end)

        it("shows what is on the sheet, including what only the series graph knows", function()
            assert.are.equal("Graph town", plugin:getFieldValue(hero, "birth_place"))
            assert.are.equal("vers 1290", plugin:getFieldValue(hero, "birth_date"))
            assert.are.equal("Graph quote, with a comma", plugin:getFieldValue(hero, "quotes"))
        end)

        it("applies every field, and keeps it through a real save and load", function()
            local root = os.tmpname():gsub("[^/\\]*$", "")
            local path = root .. "xray_edit_roundtrip_" .. tostring(os.time()) .. ".lua"
            for _, field in ipairs(plugin:getEditableFields("characters")) do
                assert.is_true(plugin:applyFieldEdit(hero, field, typed[field]), field)
                assert.are.equal(typed[field], plugin:getFieldValue(hero, field), field)
            end
            local out = io.open(path, "w")
            out:write("return ")
            require("xray_cachemanager"):new():serializeToFile(out, { characters = plugin.characters }, "")
            out:close()
            local loaded = dofile(path)
            os.remove(path)
            plugin.characters = loaded.characters
            for _, entity in ipairs({ hero, loaded.characters[1] }) do
                local shown = sheet(entity)
                for field, label in pairs(labels) do
                    local want = expected[field] or typed[field]
                    assert.truthy((shown[label] or ""):find(want, 1, true), field .. ": " .. tostring(shown[label]))
                end
                assert.is_nil((shown.QUOTES):find("Graph", 1, true))
            end
        end)

        it("empties a field for good instead of taking it back from the graph", function()
            for _, field in ipairs({ "occupation", "gender", "birth_date", "birth_place", "death_date", "death_place", "first_mention", "quotes" }) do
                if plugin:getFieldValue(hero, field) ~= "" then assert.is_true(plugin:applyFieldEdit(hero, field, ""), field) end
                assert.are.equal("", plugin:getFieldValue(hero, field), field)
            end
            local shown = sheet(hero)
            for _, label in ipairs({ "SEX", "OCCUPATION", "BIRTH", "DEATH", "FIRST MENTION", "QUOTES" }) do
                assert.is_nil(shown[label], label)
            end
        end)

        it("keeps an estimated birth date estimated, and later story text untouched", function()
            assert.is_false(plugin:applyFieldEdit(hero, "birth_date", "vers 1290"))
            assert.is_true(plugin:applyFieldEdit(hero, "birth_date", "vers 1295"))
            assert.are.equal("ABT 1295", hero.user_edits[1].fields.birth_date)
            assert.are.equal("vers 1295", plugin:getFieldValue(hero, "birth_date"))
            assert.are.equal(3, #hero.states)
            assert.is_nil(hero.pending_rebuild)
        end)

        it("applies a birth correction to the whole book, the last one typed winning", function()
            page = 70
            plugin:applyFieldEdit(hero, "birth_place", "Naples")
            page = 10
            assert.are.equal("Naples", plugin:getFieldValue(hero, "birth_place"))
            assert.is_true(plugin:applyFieldEdit(hero, "birth_place", "Rome"))
            page = 80
            assert.are.equal("Rome", plugin:getFieldValue(hero, "birth_place"))
        end)

        it("wins over an edit made further on when positions are ignored", function()
            plugin.ai_helper = { settings = { spoiler_setting = "full_book" } }
            page = 70
            plugin:applyFieldEdit(hero, "role", "Later")
            page = 30
            assert.is_true(plugin:applyFieldEdit(hero, "role", "Now"))
            assert.are.equal("Now", plugin:getFieldValue(hero, "role"))
        end)

        it("offers status and gender as choices, and marks the AI's own spelling", function()
            local card = package.loaded["xray_settings_card"] or require("xray_settings_card")
            local old, args = card.show, nil
            card.show = function(_, a) args = a return function() end end
            hero.states[2].status = "deceased"
            hero.gender = "masculin"
            local ok, err = pcall(function()
                local refreshed
                plugin:showFieldEditor(hero, "status", function() refreshed = true end)
                assert.are.equal(2, #args.options)
                assert.are.equal("Deceased", args.options[2].text)
                assert.are.equal("dead", args.get_current_func())
                args.save_func("dead")
                assert.is_nil(hero.user_edits) -- the same choice again changes nothing
                args.save_func("alive")
                assert.is_true(refreshed)
                assert.are.equal("alive", plugin:getFieldValue(hero, "status"))
                plugin:showFieldEditor(hero, "gender")
                assert.are.equal("Male", args.get_current_func())
            end)
            card.show = old
            if not ok then error(err) end
        end)
    end)

    it("passes edits on to the series graph, and records a batch without saving", function()
        local pinned, saved = {}, 0
        plugin.pinReaderEdit = function(_, _, field, value) pinned[field] = value end
        plugin.unpinReaderEdits = function() pinned = {} end
        plugin.afterEntriesChanged = function() saved = saved + 1 end
        plugin:applyFieldEdit(hero, "quotes", "One.\nTwo.")
        assert.are.equal("Two.", pinned.quotes[2])
        assert.are.equal(1, saved)
        assert.is_true(plugin:applyFieldEdit(hero, "role", "Baker", { batch = true }))
        assert.are.equal("Baker", plugin:getFieldValue(hero, "role"))
        assert.are.equal(1, saved)
        assert.is_nil(pinned.role)
        assert.is_nil(hero.pending_rebuild)
        plugin:resetEntityEdits(hero)
        assert.is_nil(next(pinned))
    end)

    it("puts the rows on as many pages as they need, each reachable once", function()
        for _, count in ipairs({ 3, 12, 40 }) do
            local rows = {}
            for i = 1, count do rows[i] = { label = "Row " .. i, value = "v", callback = function() end } end
            local overlay = plugin:showEditPage{ title = "T", content = function()
                return rows, { label = "D", value = "text", button = "Edit", callback = function() end }
            end }
            local seen, described = {}, 0
            for p = 1, overlay.page_count do
                assert.are.equal(p, overlay.page_no)
                for i = overlay.shown_rows[1], overlay.shown_rows[2] do seen[i] = (seen[i] or 0) + 1 end
                if overlay.shows_description then described = described + 1 end
                overlay.onSwipe(overlay, nil, { direction = "west" })
            end
            for i = 1, count do assert.are.equal(1, seen[i], count .. " rows, row " .. i) end
            assert.are.equal(1, described)
        end
    end)
end)
