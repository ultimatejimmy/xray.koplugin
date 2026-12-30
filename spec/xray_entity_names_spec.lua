-- spec/xray_entity_names_spec.lua
-- Position-dependent names and aliases: renaming, alias changes, matching and undo
require("spec.spec_helper")
local modules = {
    require("xray_data"), require("xray_fetch"), require("xray_temporal_gates"), require("xray_horizon"),
    require("xray_entity_edit"), require("xray_entity_names"), require("xray_edit_page"),
}

describe("xray_entity_names", function()
    local plugin, page, hero

    local function at(p)
        page = p
        return plugin:getDisplayName(hero, p)
    end
    local function aliasesAt(p)
        page = p
        return table.concat(plugin:getUnlockedAliases(hero, nil, p), ",")
    end
    local function mentionsAt(p)
        page = p
        return table.concat(plugin:getMentionNames(hero, p), ",")
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs(modules) do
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
        hero = { name = "Jon Smyth", aliases = { "Johnny", "The Baker" }, description = "A man." }
        plugin.characters = { hero }
        plugin.locations, plugin.terms, plugin.historical_figures = {}, {}, {}
        plugin.book_data = { characters = plugin.characters }
    end)

    it("corrects a name everywhere and keeps the old spelling for matching only", function()
        assert.is_true(plugin:renameEntity(hero, "John Smith", "book"))
        assert.are.equal("John Smith", at(5))
        assert.are.equal("John Smith", at(90))
        assert.are.equal("Johnny,The Baker", aliasesAt(90))
        assert.are.equal("Jon Smyth", hero.match_names[1])
        assert.is_nil(mentionsAt(90):find("Jon Smyth", 1, true))
    end)

    it("reveals a new name from this page, showing the old one before it", function()
        plugin:renameEntity(hero, "Robert Galbraith", "here")
        assert.are.equal("Jon Smyth", at(10))
        assert.are.equal("Robert Galbraith", at(60))
        assert.are.equal("Johnny,The Baker", aliasesAt(10))
        assert.are.equal("Johnny,The Baker,Jon Smyth", aliasesAt(60))
        assert.is_nil(mentionsAt(10):find("Robert", 1, true))
        assert.is_not_nil(mentionsAt(60):find("Jon Smyth", 1, true))
        page = 10
        assert.is_false(plugin:isNameValidHere(hero, "Robert Galbraith", 10))
        assert.is_false(plugin:isNameValidHere(hero, "Galbraith", 10))
        assert.is_true(plugin:isNameValidHere(hero, "Smyth", 10))
    end)

    it("renaming before a reveal changes only the earlier name", function()
        plugin:renameEntity(hero, "Robert Galbraith", "here")
        page = 10
        plugin:renameEntity(hero, "John Smith", "book")
        assert.are.equal("John Smith", at(10))
        assert.are.equal("Robert Galbraith", at(60))
        assert.are.equal("Robert Galbraith", hero.name)
    end)

    it("removes a wrong alias everywhere and never accepts it again", function()
        plugin:removeEntityAlias(hero, "The Baker", "book")
        assert.are.equal("Johnny", aliasesAt(5))
        local incoming = plugin:filterDeletedItems({ { name = "Jon Smyth", aliases = { "The Baker", "Jo" } } }, "characters")
        assert.are.equal("Jo", table.concat(incoming[1].aliases, ","))
    end)

    it("stops using an alias from this page but still searches it", function()
        plugin:removeEntityAlias(hero, "The Baker", "here")
        assert.are.equal("Johnny,The Baker", aliasesAt(10))
        assert.are.equal("Johnny", aliasesAt(60))
        assert.is_not_nil(mentionsAt(60):find("The Baker", 1, true))
    end)

    it("adds an alias for the whole book or from this page", function()
        plugin:addEntityAlias(hero, "Jack", "book")
        plugin:addEntityAlias(hero, "The Ripper", "here")
        assert.are.equal("Johnny,The Baker,Jack", aliasesAt(10))
        assert.are.equal("Johnny,The Baker,Jack,The Ripper", aliasesAt(60))
    end)

    it("maps AI data using a corrected spelling onto the entry", function()
        plugin:renameEntity(hero, "John Smith", "book")
        plugin:mergeSequentialChapterDelta({
            character_state_updates = { { name = "Jon Smyth", description = "Now older." } },
        }, { toc_index = 4, page = 70 }, 4, true)
        assert.are.equal(1, #plugin.characters)
        assert.are.equal("John Smith", plugin.characters[1].name)
    end)

    it("does not let the AI rename an entry the user named", function()
        plugin:renameEntity(hero, "Bob", "book")
        plugin:promoteName(hero, "Bob The Builder Of Barns")
        assert.are.equal("Bob", hero.name)
        assert.is_not_nil(table.concat(hero.aliases, ","):find("Bob The Builder", 1, true))
    end)

    it("keeps name changes through a full fetch", function()
        plugin:renameEntity(hero, "John Smith", "book")
        plugin:removeEntityAlias(hero, "The Baker", "book")
        plugin:finalizeXRayData({
            characters = { { name = "Jon Smyth", aliases = { "The Baker" }, description = "Fresh." } },
            locations = {}, terms = {}, timeline = {}, historical_figures = {},
        }, "Title", "Author", "", false, true, 80)
        assert.are.equal(1, #plugin.characters)
        assert.are.equal("John Smith", plugin.characters[1].name)
        assert.is_nil(table.concat(plugin.characters[1].aliases, ","):find("The Baker", 1, true))
    end)

    it("restores the AI names on reset, keeping aliases added since", function()
        plugin:renameEntity(hero, "Robert Galbraith", "here")
        plugin:removeEntityAlias(hero, "The Baker", "book")
        table.insert(hero.aliases, "AI Nickname")
        assert.is_true(plugin:resetEntityEdits(hero))
        assert.are.equal("Jon Smyth", hero.name)
        assert.are.equal("Johnny,The Baker,AI Nickname", aliasesAt(5))
        assert.is_nil(hero.name_history)
        assert.is_nil(hero.rejected_aliases)
    end)

    it("renames and edits aliases from the editor page", function()
        local UIManager = require("ui/uimanager")
        local InputDialog = require("ui/widget/inputdialog")
        local old_show, old_new = UIManager.show, InputDialog.new
        local shown, typed, choices = {}, nil, nil
        UIManager.show = function(_, widget) table.insert(shown, widget) end
        InputDialog.new = function(_, args)
            args.getInputText = function() return typed end
            return args
        end
        plugin.showChoiceCard = function(_, _, _, list) choices = list end
        local ok, err = pcall(function()
            local editor = plugin:showEditMenu(hero, {})
            assert.are.equal("Jon Smyth", editor.fields[1].value)
            assert.are.equal("Johnny, The Baker", editor.fields[2].value)
            typed = "John Smith"
            editor.fields[1].callback()
            shown[#shown].buttons[1][2].callback() -- Save
            choices[1][2]() -- Correction
            assert.are.equal("John Smith", editor.fields[1].value)
            assert.is_not_nil(editor.reset)

            local list = plugin:showAliasEditor(hero, editor.refresh)
            assert.are.equal(2, #list.fields)
            list.fields[1].callback() -- Johnny
            choices[1][2]() -- It was wrong
            assert.are.equal(1, #list.fields)
            assert.are.equal("The Baker", editor.fields[2].value)

            typed = "Jack"
            list.footer.callback() -- Add alias
            shown[#shown].buttons[1][2].callback()
            choices[1][2]() -- Whole book
            assert.are.equal("The Baker, Jack", editor.fields[2].value)
        end)
        UIManager.show, InputDialog.new = old_show, old_new
        if not ok then error(err) end
    end)

    it("shows the option card over the editor", function()
        local UIManager = require("ui/uimanager")
        local old_show = UIManager.show
        local card
        UIManager.show = function(_, widget) card = widget end
        plugin.isRTL = function() return false end
        local ok, err = pcall(function()
            plugin:showChoiceCard("Name", "Change it?", { { "Yes", function() end } })
        end)
        UIManager.show = old_show
        if not ok then error(err) end
        assert.is_true(card.modal)
    end)

    it("blocks a deleted entry under any of its names", function()
        plugin:renameEntity(hero, "John Smith", "book")
        plugin:deleteEntity(hero)
        local res = plugin:filterDeletedItems({ { name = "Jon Smyth", aliases = { "John Smith" } } }, "characters")
        assert.are.equal(0, #res)
    end)

    it("gives later books the latest name without positions", function()
        plugin:renameEntity(hero, "Robert Galbraith", "here")
        plugin:removeEntityAlias(hero, "The Baker", "here")
        local copy = plugin:getSeriesReadyEntry(hero)
        assert.are.equal("Robert Galbraith", copy.name)
        assert.is_nil(copy.name_history)
        assert.is_nil(table.concat(copy.aliases, ","):find("The Baker", 1, true))
        assert.is_not_nil(hero.name_history)
    end)

    it("shows aliases once on the editor page", function()
        local UIManager = require("ui/uimanager")
        local old = UIManager.show
        UIManager.show = function() end
        local ok, err = pcall(function()
            local count = 0
            for _, row in ipairs(plugin:showEditMenu(hero, {}).fields) do
                if row.value == "Johnny, The Baker" then count = count + 1 end
            end
            assert.are.equal(1, count)
        end)
        UIManager.show = old
        if not ok then error(err) end
    end)

    it("keeps revealed names and aliases through a real save and load", function()
        plugin:renameEntity(hero, "John Smith", "here")
        plugin:addEntityAlias(hero, "Jack", "here")
        plugin:removeEntityAlias(hero, "Johnny", "here")
        local path = os.tmpname():gsub("[^/\\]*$", "") .. "xray_names_roundtrip_" .. tostring(os.time()) .. ".lua"
        local out = io.open(path, "w")
        out:write("return ")
        require("xray_cachemanager"):new():serializeToFile(out, { characters = { hero } }, "")
        out:close()
        local loaded = dofile(path).characters[1]
        os.remove(path)
        assert.are.equal("table", type(loaded.name_history[2].from))
        for alias, gate in pairs(hero.alias_visible_from) do
            assert.are.equal(gate.page_hint, (loaded.alias_visible_from[alias] or {}).page_hint, alias)
        end
        assert.is_not_nil(loaded.alias_hidden_from["johnny"])
    end)

    it("passes a new name on to the series graph", function()
        local pinned = {}
        plugin.pinReaderEdit = function(_, _, field, value) pinned[field] = value end
        plugin:renameEntity(hero, "John Smith", "book")
        assert.are.equal("John Smith", pinned.name)
        plugin:addEntityAlias(hero, "Jack", "book")
        assert.are.equal("table", type(pinned.aliases))
    end)
end)
