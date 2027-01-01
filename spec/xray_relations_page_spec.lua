require("spec/spec_helper")
local xray_ui = require("xray_ui")

describe("The relationships page", function()
    local plugin, store, graph, ctx, removed

    local function last() return _G.ui_tracker.last_shown end
    local function buttons()
        local out = {}
        for _, line in ipairs(last().args.buttons_table) do for _, button in ipairs(line) do out[button.text] = button end end
        return out
    end
    local function rows()
        local out = {}
        for _, item in ipairs(plugin.active_graph_menu.args.item_table) do out[item.text] = item end
        return out
    end

    before_each(function()
        plugin = createMockPlugin()
        for k, v in pairs(xray_ui) do plugin[k] = v end
        _G.ui_tracker.shown, _G.ui_tracker.last_shown, _G.ui_tracker.closed = {}, nil, {}
        store = require("xray_series_graph"):new()
        store.save = function() return true end
        graph = store:emptyGraph("saga", "Saga")
        ctx = { book_index = 1, chapter_index = 5, slug = "saga" }
        local function person(id, name, sex, aliases, chapter)
            graph.people[id] = { id = id, name = name, sex = sex, aliases = aliases or {}, visible_from = { book_index = 1, chapter_index = chapter or 1 } }
        end
        person("I1", "Anna Reed", "F")
        person("I2", "Élodie Reed", "F", { "The Widow" })
        person("I3", "Tom Cole", "M")
        person("I4", "Marc Cole", "M")
        person("I5", "Paul Stone", "M", { "The Captain" })
        person("I6", "Hugh Late", "M", nil, 9)
        person("I7", "Nora Alone", "F")
        graph.families = {
            F1 = { id = "F1", wife = "I2", children = { "I1" } },
            F2 = { id = "F2", wife = "I1", husb = "I3", children = {} },
            F3 = { id = "F3", husb = "I4", children = { "I3" } },
        }
        graph.associations = {
            { from = "I1", to = "I5", rela = "Cook", to_role = "Master", note = "She feeds the crew.", quote = "Anna cooked for them all.", visible_from = { book_index = 1, chapter_index = 2 } },
            { from = "I5", to = "I1", rela = "Master", to_role = "Cook", visible_from = { book_index = 1, chapter_index = 2 } },
            { from = "I5", to = "I6", rela = "Friend", visible_from = { book_index = 1, chapter_index = 9 } },
        }
        plugin.characters = {}
        plugin.locations = { { name = "Dover", description = "A harbour. Anna Reed was born here. It rains." }, { name = "Calais", description = "A town." } }
        plugin.terms, plugin.historical_figures = {}, {}
        plugin.ensureSeriesGraphPerson = function(_, c) return graph.people[c.id or "I1"], graph, ctx, store end
    end)

    it("groups the links as the website does, with what each person is", function()
        plugin:showCharacterRelationships({ id = "I1" }, {})
        local texts = {}
        for _, item in ipairs(plugin.active_graph_menu.args.item_table) do
            if item.relation or item.select_enabled == false then table.insert(texts, item.text .. "=" .. tostring(item.mandatory)) end
        end
        assert.are.equal("Blood and family links=2|Élodie Reed=mother|Tom Cole=husband|Family by marriage=1|Marc Cole=father-in-law|Other links=1|Paul Stone=Master",
            table.concat(texts, "|"))
    end)

    it("opens one link with both sides and its proof, over the list", function()
        plugin:showCharacterRelationships({ id = "I1" }, {})
        local menu = plugin.active_graph_menu
        rows()["Paul Stone"].callback()
        assert.are.equal(menu, plugin.active_graph_menu)
        local text = last().args.text
        for _, part in ipairs({ "Anna Reed is cook of Paul Stone", "Paul Stone is", "She feeds the crew.", "« Anna cooked for them all. »" }) do
            assert.truthy(text:find(part, 1, true))
        end
        buttons()["Remove"].callback()
        assert.are.equal("ConfirmBox", last().type)
        assert.are.equal(3, #graph.associations) -- nothing before the answer
        last().args.ok_callback()
        assert.are.equal(1, #graph.associations) -- both directions
    end)

    it("finds a person by a part of the name, without accents, or by another name", function()
        local Page = require("xray_relations_page")
        local choices = { { name = "Élodie Reed", aliases = { "The Widow" } }, { name = "Paul Stone", aliases = { "The Captain" } } }
        assert.are.equal("Élodie Reed", Page.matchChoices(choices, "reed elo")[1].name)
        local found = Page.matchChoices(choices, "CAPT")
        assert.are.equal(1, #found)
        assert.are.equal("The Captain", found[1].found_by)
        assert.are.equal(0, #Page.matchChoices(choices, "nobody"))
    end)

    it("asks for a name before adding a link, and never offers somebody not met yet", function()
        local InputDialog, real = require("ui/widget/inputdialog"), nil
        real = InputDialog.new
        local typed = "stone"
        InputDialog.new = function(_, o) return { type = "InputDialog", args = o, getInputText = function() return typed end } end
        local picked
        plugin.showRelationshipTypeDialog = function(_, _, _, other) picked = other.name end
        local ok, why = pcall(function()
            plugin:showAddRelationshipDialog({ id = "I1" }, graph.people.I1, graph, ctx, store, {})
            local dialog = last()
            assert.are.equal("InputDialog", dialog.type)
            assert.is_true(dialog.args.modal)
            dialog.args.buttons[1][3].callback()
            plugin.active_graph_pick.args.item_table[2].callback()
            assert.are.equal("Paul Stone", picked)
            dialog.args.buttons[1][2].callback()
            for _, item in ipairs(plugin.active_graph_pick.args.item_table) do assert.are_not.equal("Hugh Late", item.text) end
        end)
        InputDialog.new = real
        if not ok then error(why, 0) end
    end)

    it("says how two people are linked, through others when they have no link of their own", function()
        local at = { character = { id = "I2" }, person = graph.people.I2, graph = graph, ctx = ctx, store = store }
        assert.are.equal("I2,I1,I5", table.concat(store:linkPath(graph, "I2", "I5", ctx), ","))
        plugin:showLinkBetween(at, graph.people.I5)
        assert.truthy(last().args.text:find("Élodie Reed → Anna Reed → Paul Stone", 1, true))
        assert.truthy(last().args.text:find("Anna Reed is cook of Paul Stone", 1, true))
        assert.truthy(buttons()["Add relationship…"])
        plugin:showLinkBetween(at, graph.people.I1)
        assert.truthy(last().args.text:find("Élodie Reed is mother of Anna Reed", 1, true))
        assert.is_nil(store:linkPath(graph, "I2", "I7", ctx))
        assert.is_nil(store:linkPath(graph, "I2", "I6", ctx)) -- not met yet
        plugin:showLinkBetween(at, graph.people.I7)
        assert.truthy(last().args.text:find("No direct link", 1, true))
    end)

    it("shows what two sheets say of each other for a place", function()
        local at = { character = { id = "I1" }, person = graph.people.I1, graph = graph, ctx = ctx, store = store }
        local function choice(i) return { name = plugin.locations[i].name, item = plugin.locations[i], kind = "location", aliases = {} } end
        plugin:showLinkWithEntry(at, choice(1), {})
        assert.truthy(last().args.text:find("Anna Reed was born here.", 1, true))
        assert.is_nil(last().args.text:find("It rains", 1, true))
        plugin:showLinkWithEntry(at, choice(2), {})
        assert.truthy(last().args.text:find("do not speak", 1, true))
    end)
end)
