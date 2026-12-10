-- spec/xray_entity_rebuild_spec.lua
-- Rebuilding one entry's later history after a correction
require("spec.spec_helper")
local UIManager = require("ui/uimanager")
local utils = require("xray_utils")
local modules = {
    require("xray_data"), require("xray_horizon"), require("xray_entity_edit"),
    require("xray_entity_names"), require("xray_entity_rebuild"),
}

describe("xray_entity_rebuild", function()
    local plugin, page, hero, queue, prompts, replies, texts, online
    local old_schedule, old_unschedule, old_online

    local function drain()
        local guard = 0
        while #queue > 0 do
            table.remove(queue, 1)()
            guard = guard + 1
            if guard > 100 then error("rebuild never finished") end
        end
    end

    local function descAt(p)
        page = p
        return plugin:resolveDescriptionForPage(hero, p)
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs(modules) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        page, queue, prompts, replies, online = 30, {}, {}, {}, true
        texts = function() return "Alice walked in." end
        old_schedule, old_unschedule, old_online = UIManager.scheduleIn, UIManager.unschedule, utils.isSilentNetworkAvailable
        UIManager.scheduleIn = function(_, _, fn) table.insert(queue, fn) return fn end
        UIManager.unschedule = function(_, fn)
            for i = #queue, 1, -1 do
                if queue[i] == fn then table.remove(queue, i) end
            end
        end
        utils.isSilentNetworkAvailable = function() return online end

        plugin.getCurrentDocPage = function() return page end
        plugin.getCurrentChapterIndex = function(_, p) return math.floor(((p or page) - 1) / 20) + 1 end
        plugin.getChapterPageBounds = function() return nil, nil end
        plugin.ui.document.getToc = function()
            local toc = {}
            for i = 1, 5 do toc[i] = { title = "Ch" .. i, page = (i - 1) * 20 + 1 } end
            return toc
        end
        plugin.ui.document.getPageCount = function() return 100 end
        plugin.chapter_analyzer = { getTextFromPageRange = function(_, _, s) return texts(s) end }
        plugin.cache_manager = {
            saveCache = function() return true end,
            asyncSaveCache = function() return true end,
            loadCache = function() return {} end,
            isReadOnly = function() return false end,
        }
        plugin.ai_helper = {
            settings = {},
            prompts = { entity_rebuild = "%s|%s|%s|%s|%s|%s" },
            hasApiKey = function() return true end,
            buildComprehensiveRequest = function(_, _, _, _, prompt)
                table.insert(prompts, prompt)
                return { prompt }
            end,
            makeRequestAsync = function() return 42 end,
            checkAsyncResult = function()
                if #replies > 0 then return table.remove(replies, 1) end
                return { updates = {} }
            end,
            cancelAsyncChild = function() end,
        }

        hero = {
            name = "Alice", description = "Latest",
            states = {
                { chapter_index = 1, page_hint = 5, description = "Early" },
                { chapter_index = 3, page_hint = 45, description = "Wrong later" },
                { chapter_index = 4, page_hint = 70, description = "Wrong latest" },
            },
        }
        plugin.characters = { hero }
        plugin.locations, plugin.terms, plugin.historical_figures = {}, {}, {}
        plugin.book_data = { characters = plugin.characters, last_fetch_page = 80 }
    end)

    after_each(function()
        UIManager.scheduleIn, UIManager.unschedule, utils.isSilentNetworkAvailable = old_schedule, old_unschedule, old_online
    end)

    it("reads a reply through the real response parser", function()
        local AIHelper = require("xray_aihelper")
        local helper = setmetatable({
            log = function() end,
            getFallbackStrings = function() return {} end,
        }, { __index = AIHelper })
        local data = helper:parseAIResponse([[```json
{"updates":[{"section":1,"page":45,"role":"Hero","status":"alive","description":"Parsed","evidence":"x"}]}
```]])
        assert.are.equal(1, data.updates[1].section)
        assert.are.equal("Parsed", data.updates[1].description)
    end)

    it("is queued by content edits but not by renaming", function()
        plugin:renameEntity(hero, "Alicia", "book")
        assert.is_nil(hero.pending_rebuild)
        plugin:applyFieldEdit(hero, "description", "My text")
        assert.are.equal(30, hero.pending_rebuild.page_hint)
        page = 50
        plugin:applyFieldEdit(hero, "role", "Spy")
        assert.are.equal(30, hero.pending_rebuild.page_hint) -- the earliest edit
    end)

    it("replaces the later history and keeps the user's edit", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        replies = { { updates = {
            { section = 2, page = 45, description = "Rebuilt at 45", role = "Hero" },
        } } }
        plugin:runPendingRebuilds()
        drain()
        assert.is_nil(hero.pending_rebuild)
        assert.are.equal("Early", descAt(10))
        assert.are.equal("My text", descAt(35))
        assert.are.equal("Rebuilt at 45", descAt(90))
        assert.is_not_nil(prompts[1]:find("My text", 1, true))
        -- Only generated pages after the edit are read: 31-80
        assert.is_not_nil(prompts[1]:find("pages 31-40", 1, true))
        assert.is_nil(prompts[1]:find("pages 81", 1, true))
    end)

    it("undo restores the AI history and drops the rebuilt records", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        replies = { { updates = { { section = 1, description = "Rebuilt" } } } }
        plugin:runPendingRebuilds()
        drain()
        plugin:resetEntityEdits(hero)
        assert.are.equal(3, #hero.states)
        assert.are.equal("Wrong latest", descAt(90))
        assert.is_nil(hero.pending_rebuild)
    end)

    it("shows the user's text and stays pending while offline or after a failure", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        online = false
        plugin:runPendingRebuilds()
        drain()
        assert.is_not_nil(hero.pending_rebuild)
        assert.are.equal("My text", descAt(90))
        online = true
        replies = { false }
        plugin:runPendingRebuilds()
        drain()
        assert.is_not_nil(hero.pending_rebuild)
        assert.are.equal(2, #hero.ai_hidden.states)
    end)

    it("waits while a chapter scan is running", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        plugin.is_sequential_scan_active = true
        plugin:runPendingRebuilds()
        assert.are.equal(0, #prompts)
        plugin.is_sequential_scan_active = false
        drain()
        assert.are.equal(1, #prompts)
    end)

    it("makes no request when no later chapter mentions the entry", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        texts = function() return "Nobody here." end
        plugin:runPendingRebuilds()
        drain()
        assert.are.equal(0, #prompts)
        assert.is_nil(hero.pending_rebuild)
    end)

    it("discards a running rebuild when the entry is edited again", function()
        plugin:applyFieldEdit(hero, "description", "My text")
        plugin:runPendingRebuilds()
        page = 40
        plugin:applyFieldEdit(hero, "description", "Second text")
        drain()
        assert.is_not_nil(hero.pending_rebuild)
        assert.is_nil(plugin._rebuild_job)
    end)

    it("rebuilds after a wrong alias is removed, hiding the old history only on success", function()
        hero.aliases = { "Ally" }
        plugin:removeEntityAlias(hero, "Ally", "book")
        assert.are.equal("Wrong latest", descAt(90))
        page = 30
        replies = { { updates = { { section = 1, description = "Without the mix-up" } } } }
        plugin:runPendingRebuilds()
        drain()
        assert.are.equal("Without the mix-up", descAt(90))
        assert.is_not_nil(prompts[1]:find("NOT known as", 1, true))
    end)
end)
