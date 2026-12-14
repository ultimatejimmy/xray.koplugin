-- xray_temporal_gates_spec.lua
require("spec.spec_helper")

describe("xray_temporal_gates", function()
    local UIManager = require("ui/uimanager")
    local plugin, search_calls, hits_by_term, orig_ffiutil, orig_scheduleIn, orig_unschedule
    local scheduled, pipe, is_done, terminated, fail_fork

    local function run_next()
        local fn = table.remove(scheduled, 1)
        assert.is_not_nil(fn, "nothing scheduled")
        fn()
    end

    before_each(function()
        plugin = createMockPlugin()
        for _, name in ipairs({ "xray_data", "xray_fetch", "xray_temporal_gates" }) do
            for k, v in pairs(require(name)) do plugin[k] = v end
        end

        search_calls = 0
        hits_by_term = {}
        plugin.ui.document.findAllText = function(_, pat)
            search_calls = search_calls + 1
            local hits = {}
            for term, pages in pairs(hits_by_term) do
                if pat:find(term, 1, true) then
                    for _, p in ipairs(pages) do
                        table.insert(hits, { matched_text = term, start = p })
                    end
                end
            end
            return hits
        end
        plugin.ui.document.getPageFromXPointer = function(_, xp) return xp end
        plugin.saved = 0
        plugin.saveCurrentBookCache = function(self_p) self_p.saved = self_p.saved + 1 end
        plugin.characters, plugin.historical_figures, plugin.locations, plugin.terms = {}, {}, {}, {}

        scheduled, pipe, is_done, terminated, fail_fork = {}, "", true, nil, false
        orig_scheduleIn, orig_unschedule = UIManager.scheduleIn, UIManager.unschedule
        UIManager.scheduleIn = function(_, _, fn) table.insert(scheduled, fn) end
        UIManager.unschedule = function(_, fn)
            for i = #scheduled, 1, -1 do
                if scheduled[i] == fn then table.remove(scheduled, i) end
            end
        end

        _G.XRAY_DISABLE_GATE_SUBPROCESS = false -- ffi/util is faked below
        orig_ffiutil = package.loaded["ffi/util"]
        package.loaded["ffi/util"] = {
            runInSubProcess = function(child_fn)
                if fail_fork then return false, "fork failed" end
                child_fn(4242, "write_fd")
                return 4242, "read_fd"
            end,
            writeToFD = function(_, data) pipe = pipe .. data end,
            isSubProcessDone = function() return is_done end,
            terminateSubProcess = function(pid) terminated = pid; is_done = true end,
            readAllFromFD = function() return pipe end,
        }
    end)

    after_each(function()
        _G.XRAY_DISABLE_GATE_SUBPROCESS = true
        package.loaded["ffi/util"] = orig_ffiutil
        UIManager.scheduleIn, UIManager.unschedule = orig_scheduleIn, orig_unschedule
    end)

    describe("seedGatesFromExisting", function()
        it("copies the gate of the entity the incoming one merges into", function()
            plugin.characters = { { name = "Scrooge", visible_from = { chapter_index = 1, page_hint = 2 } } }
            local batch = { characters = { { name = "Ebenezer Scrooge", aliases = { "Scrooge" } } } }
            plugin:seedGatesFromExisting(batch)
            assert.are.equal(2, batch.characters[1].visible_from.page_hint)
            assert.are_not.equal(plugin.characters[1].visible_from, batch.characters[1].visible_from)
        end)

        it("falls back to the earliest history page", function()
            plugin.locations = { { name = "London", history = { { page = 40 }, { page = 12 } } } }
            local batch = { locations = { { name = "london" } } }
            plugin:seedGatesFromExisting(batch)
            assert.are.equal(12, batch.locations[1].visible_from.page_hint)
        end)

        it("ignores untouched prior-book entries", function()
            plugin.characters = { { name = "Kaladin", source = "series_prior", history = { { page = 900 } } } }
            local batch = { characters = { { name = "Kaladin" } } }
            plugin:seedGatesFromExisting(batch)
            assert.is_nil(batch.characters[1].visible_from)
        end)

        it("does not seed across anthology stories", function()
            plugin.isAnthologyMode = function() return true end
            plugin.resolveEntityStory = function() return nil end
            plugin.characters = { { name = "John", story_id = "a", visible_from = { page_hint = 3 } } }
            local batch = { characters = { { name = "John", story_id = "b" } } }
            plugin:seedGatesFromExisting(batch, { story_id = "b" })
            assert.is_nil(batch.characters[1].visible_from)
        end)
    end)

    describe("merge", function()
        it("never searches the book for an update of known and new names", function()
            local batch = { characters = {}, locations = {}, historical_figures = {}, terms = {}, timeline = {} }
            for i = 1, 35 do
                local name = "Person" .. i
                table.insert(plugin.characters, { name = name, description = "old",
                    visible_from = { chapter_index = 1, page_hint = i } })
                table.insert(batch.characters, { name = name, description = "new" })
            end
            table.insert(batch.characters, { name = "Newcomer", description = "just arrived" })

            plugin.cache_manager = { asyncSaveCache = function() return true end, loadCache = function() return {} end }
            plugin.scheduleGateRefinement = function() end
            plugin:finalizeXRayData(batch, "Title", "Author", "", true, true, 200, 150)

            assert.are.equal(0, search_calls)
            local by_name = {}
            for _, c in ipairs(plugin.characters) do by_name[c.name] = c end
            assert.are.equal(7, by_name.Person7.visible_from.page_hint)
            assert.are.equal(150, by_name.Newcomer.visible_from.page_hint)
            assert.is_true(by_name.Newcomer.visible_from.provisional)
        end)
    end)

    describe("refinement", function()
        local function provisional(name, win_start, win_end)
            return {
                name = name,
                visible_from = { chapter_index = 1, page_hint = win_start, provisional = true,
                    window_start = win_start, window_end = win_end },
                states = { { page_hint = win_start, evidence = "First appearance", description = "d" } },
            }
        end

        local function refine()
            local targets = plugin:_collectProvisionalEntities()
            plugin:applyGateRefinement(targets, plugin:_computeGatePages(targets))
        end

        it("prefers the first hit inside the window, then any earlier hit", function()
            plugin.characters = { provisional("Marley", 50, 100), provisional("Fezziwig", 50, 100),
                provisional("Nobody", 50, 100) }
            hits_by_term = { Marley = { 10, 60, 70 }, Fezziwig = { 30, 120 } }
            refine()
            assert.are.equal(60, plugin.characters[1].visible_from.page_hint)
            assert.are.equal(60, plugin.characters[1].states[1].page_hint)
            assert.are.equal("d", plugin.characters[1].states[1].description)
            assert.are.equal(30, plugin.characters[2].visible_from.page_hint)
            assert.are.equal(50, plugin.characters[3].visible_from.page_hint)
            for _, c in ipairs(plugin.characters) do assert.is_nil(c.visible_from.provisional) end
        end)

        it("keeps gates provisional when the search fails", function()
            plugin.characters = { provisional("Marley", 50, 100) }
            plugin.ui.document.findAllText = function() error("boom") end
            refine()
            assert.is_true(plugin.characters[1].visible_from.provisional)
        end)

        it("applies the child process result and saves", function()
            plugin.characters = { provisional("Marley", 50, 100) }
            hits_by_term = { Marley = { 61 } }
            plugin:scheduleGateRefinement()
            assert.are.equal(0, search_calls)
            run_next() -- start child
            run_next() -- poll
            assert.are.equal(61, plugin.characters[1].visible_from.page_hint)
            assert.are.equal(1, plugin.saved)
            assert.is_nil(plugin._gate_refine_pid)
        end)

        it("terminates the child on cancel", function()
            plugin.characters = { provisional("Marley", 50, 100) }
            is_done = false
            plugin:scheduleGateRefinement()
            run_next()
            plugin:_cancelGateRefinement("test")
            assert.are.equal(4242, terminated)
            assert.is_nil(plugin._gate_refine_pid)
            assert.is_nil(plugin._gate_refine_poll_fn)
        end)

        it("waits while another background child is running", function()
            plugin.characters = { provisional("Marley", 50, 100) }
            plugin._entity_scan_in_progress = true
            plugin:scheduleGateRefinement()
            run_next()
            assert.is_nil(plugin._gate_refine_pid)
            assert.are.equal(1, #scheduled)
        end)

        it("waits while a mention scan child is running", function()
            plugin.characters = { provisional("Marley", 50, 100) }
            plugin._mention_scan_pid = 4321
            plugin:scheduleGateRefinement()
            run_next()
            assert.is_nil(plugin._gate_refine_pid)
            assert.are.equal(1, #scheduled)
        end)

        it("never searches on the UI thread when it cannot fork", function()
            plugin.characters = { provisional("Marley", 50, 100) }
            fail_fork = true
            plugin:scheduleGateRefinement()
            run_next()
            assert.are.equal(0, search_calls)
            assert.is_true(plugin.characters[1].visible_from.provisional)
        end)
    end)
end)
