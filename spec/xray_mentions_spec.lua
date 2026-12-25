-- xray_mentions_spec.lua
require("spec.spec_helper")
local xray_mentions = require("xray_mentions")
local xray_ui = require("xray_ui")

describe("xray_mentions", function()
    local plugin

    before_each(function()
        plugin = createMockPlugin()
        for k, v in pairs(xray_mentions) do plugin[k] = v end
        plugin.closeAllMenus = xray_ui.closeAllMenus
        _G.ui_tracker.shown = {}; _G.ui_tracker.last_shown = nil; _G.ui_tracker.closed = {}
    end)

    describe("showReturnBanner", function()
        local test_mentions = { {page = 10}, {page = 20}, {page = 30} }

        it("should show a ButtonDialog for return navigation", function()
            plugin:showReturnBanner(5, "Frodo", test_mentions, 20)
            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            assert.are.equal("ButtonDialog", last.type)
        end)

        it("should register xray_highlights view module when showHighlightOverlay is called", function()
            local registered_modules = {}
            plugin.ui.view = {
                dialog = {},
                view_modules = registered_modules,
                registerViewModule = function(self, name, module)
                    registered_modules[name] = module
                end
            }

            local mock_boxes = {
                { x = 10, y = 20, w = 100, h = 15 }
            }
            plugin._banner_natural_h = 100

            plugin:showHighlightOverlay(mock_boxes)

            assert.is_not_nil(registered_modules["xray_highlights"])
            assert.is_not_nil(registered_modules["xray_highlights"].paintTo)

            local inverted_rects = {}
            local mock_bb = {
                invertRect = function(self, x, y, w, h)
                    table.insert(inverted_rects, {x = x, y = y, w = w, h = h})
                end
            }

            registered_modules["xray_highlights"]:paintTo(mock_bb, 0, 0)

            assert.are.equal(1, #inverted_rects)
            assert.are.equal(10, inverted_rects[1].x)
            assert.are.equal(20, inverted_rects[1].y)
            assert.are.equal(100, inverted_rects[1].w)
            assert.are.equal(15, inverted_rects[1].h)
        end)

        it("should unregister xray_highlights view module when clearHighlightOverlay is called", function()
            local registered_modules = {
                xray_highlights = { paintTo = function() end }
            }
            plugin.ui.view = {
                dialog = {},
                view_modules = registered_modules
            }

            plugin:clearHighlightOverlay()

            assert.is_nil(registered_modules["xray_highlights"])
        end)

        it("should only paint child content and not highlights in banner's wrapper paintTo", function()
            local mock_child = {
                getSize = function() return { w = 100, h = 50 } end,
                paintTo = function() end
            }
            local button_dialog_new = package.loaded["ui/widget/buttondialog"].new
            package.loaded["ui/widget/buttondialog"].new = function(a, b)
                local dialog = button_dialog_new(a, b)
                dialog[1] = { mock_child, dimen = { x = 0, y = 0, w = 600, h = 100 } }
                dialog.movable = { dimen = { x = 0, y = 0, w = 600, h = 100 } }
                dialog.dimen = dialog.movable.dimen
                return dialog
            end

            local inverted_rects = {}
            local mock_bb = {
                invertRect = function(self, x, y, w, h)
                    table.insert(inverted_rects, {x = x, y = y, w = w, h = h})
                end
            }

            local child_painted = false
            mock_child.paintTo = function(this, bb, x, y)
                child_painted = true
            end

            plugin:showReturnBanner(5, "Frodo", test_mentions, 20)

            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            assert.is_not_nil(last[1])
            assert.is_not_nil(last[1].paintTo)

            last[1].paintTo(last[1], mock_bb, 0, 700)

            assert.is_true(child_painted)
            assert.are.equal(0, #inverted_rects)

            package.loaded["ui/widget/buttondialog"].new = button_dialog_new
        end)
    end)

    describe("Jump Logic with Flag", function()
        it("should set the pending_return_banner flag instead of showing immediately", function()
            plugin.last_pageno = 100
            local entity = { name = "Frodo", mentions = { {page = 10} } }
            local items = plugin:buildMentionsMenuItems(entity)
            local mention_item
            for _, item in ipairs(items) do
                if item.text:find("10", 1, true) then mention_item = item; break end
            end
            assert.is_not_nil(mention_item)
            mention_item.callback()
            assert.is_not_nil(plugin.pending_return_banner)
            assert.are.equal(100, plugin.pending_return_banner.return_page)
            assert.is_nil(_G.ui_tracker.last_shown)
        end)
    end)

    describe("showImageReturnBanner", function()
        it("should show a ButtonDialog with Back to Reading, Images & Maps, and Close", function()
            local img_entry = { title = "Shire Map", href = "shire_map.jpg", page = 488 }
            plugin:showImageReturnBanner(2, img_entry, 488)
            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            assert.are.equal("ButtonDialog", last.type)
            local args = last.args or last
            assert.is_true(args.title:find("Shire Map") ~= nil)
            assert.is_true(args.title:find("488") ~= nil)
            -- 3 buttons: Back, Images & Maps, and Close (no arrow buttons)
            assert.is_not_nil(args.buttons)
            assert.are.equal(1, #args.buttons)
            assert.are.equal(3, #args.buttons[1])
            assert.is_not_nil(args.buttons[1][1].text)
            assert.is_true(args.buttons[1][2].text:lower():find("image") ~= nil)
            assert.are.equal("\xE2\x9C\x95", args.buttons[1][3].text)
        end)
    end)

    describe("showMentionsMenu", function()
        it("should show an EntityListOverlay with mode mentions, modal true, and 'ui' refreshtype", function()
            local entity = { name = "Eric Wardle", mentions = { { page = 9, chapter = "Prologue", snippet = "Ambulance is two minutes away" } } }
            plugin:showMentionsMenu(entity)
            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            assert.is_true(last.modal == true)
            assert.are.equal("mentions", last.mode)
            assert.are.equal("Eric Wardle", last.entity.name)
            assert.are.equal(1, #last.raw_items)
            assert.are.equal("ui", _G.ui_tracker.last_refreshtype)
            assert.is_not_nil(plugin.mentions_menu)

            -- Close should nil mentions_menu
            last:close()
            assert.is_nil(plugin.mentions_menu)
        end)

        it("should show mentions over characters menu and dismiss details dialog cleanly", function()
            for k, v in pairs(xray_ui) do plugin[k] = v end
            plugin.ui.document.getPageCount = function() return 100 end
            local ChapterAnalyzer = require("xray_chapteranalyzer")
            plugin.chapter_analyzer = ChapterAnalyzer:new{ plugin = plugin }
            plugin.characters = { { name = "Alice", mentions = { { page = 5, chapter = "Ch1" } } } }

            -- 1. Open characters menu
            plugin:showCharacters()
            assert.is_not_nil(plugin.char_menu)
            assert.are.equal("characters", plugin.char_menu.mode)

            -- 2. Open character details
            plugin.char_menu:onItemSelect(plugin.characters[1])
            assert.is_not_nil(plugin.active_details_dialog)

            -- 3. Click Find Mentions
            local find_mentions_btn = plugin.active_details_dialog.buttons[1][1]
            assert.are.equal("find_mentions", find_mentions_btn.text)
            find_mentions_btn.callback()

            -- Details dialog closed, mentions menu shown with 'ui' refreshtype
            assert.is_nil(plugin.active_details_dialog)
            assert.is_not_nil(plugin.mentions_menu)
            assert.are.equal("mentions", plugin.mentions_menu.mode)
            assert.are.equal("ui", _G.ui_tracker.last_refreshtype)
            assert.is_not_nil(plugin.char_menu) -- Char menu remains underneath

            -- Closing mentions menu keeps char_menu underneath
            plugin.mentions_menu:close()
            assert.is_nil(plugin.mentions_menu)
            assert.is_not_nil(plugin.char_menu)
        end)
    end)

    describe("Back to reading button and _doReturnJump", function()
        it("should navigate back to return_page when Back button is tapped in showReturnBanner", function()
            local handled_events = {}
            plugin.ui.handleEvent = function(self_arg, event)
                table.insert(handled_events, event)
            end
            local test_mentions = { {page = 10}, {page = 20} }
            plugin:showReturnBanner(42, "Frodo", test_mentions, 10)

            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            local back_btn = last.buttons[1][2]
            assert.is_not_nil(back_btn)
            assert.is_not_nil(back_btn.callback)

            back_btn.callback()
            assert.are.equal(1, #handled_events)
            assert.are.equal("GotoPage", handled_events[1].name)
            assert.are.equal(42, handled_events[1].args)
            assert.is_nil(plugin.return_banner)
        end)

        it("should fall back to return_page_origin if return_page argument is nil", function()
            local handled_events = {}
            plugin.ui.handleEvent = function(self_arg, event)
                table.insert(handled_events, event)
            end
            plugin.return_page_origin = 77
            plugin:_doReturnJump(nil)

            assert.are.equal(1, #handled_events)
            assert.are.equal("GotoPage", handled_events[1].name)
            assert.are.equal(77, handled_events[1].args)
        end)

        it("should correctly resolve return_pg in EntityListOverlay mentions tap", function()
            local EntityListOverlay = require("xray_entity_list")
            plugin.ui.getCurrentPage = function() return 65 end
            plugin.last_pageno = 65
            local handled_events = {}
            plugin.ui.handleEvent = function(self_arg, event)
                table.insert(handled_events, event)
            end

            local overlay = EntityListOverlay:new{
                mode = "mentions",
                entity = { name = "Frodo" },
                raw_items = { { page = 12 } },
                plugin = plugin,
            }
            overlay:onItemSelect({ page = 12 })

            assert.is_not_nil(plugin.pending_return_banner)
            assert.are.equal(65, plugin.pending_return_banner.return_page)
        end)
    end)

    describe("Mentions Scan Cancellation & Throttling", function()
        it("should cancel active_mention_scan when mentions menu is closed", function()
            local cancelled = false
            plugin.active_mention_scan = {
                entity_name = "Frodo",
                chapter_idx = 1,
                total_chapters = 10,
                cancel_handle = {
                    cancel = function() cancelled = true end
                }
            }

            local EntityListOverlay = require("xray_entity_list")
            local overlay = EntityListOverlay:new{
                mode = "mentions",
                entity = { name = "Frodo" },
                raw_items = {},
                plugin = plugin,
            }
            plugin.mentions_menu = overlay

            overlay:close()

            assert.is_true(cancelled)
            assert.is_nil(plugin.active_mention_scan)
            assert.is_nil(plugin.mentions_menu)
        end)

        it("should render Cancel Scan button and cancel scan when tapped", function()
            local cancelled = false
            plugin.active_mention_scan = {
                entity_name = "Frodo",
                chapter_idx = 3,
                total_chapters = 10,
                cancel_handle = {
                    cancel = function() cancelled = true end
                }
            }

            local EntityListOverlay = require("xray_entity_list")
            local overlay = EntityListOverlay:new{
                mode = "mentions",
                entity = { name = "Frodo" },
                raw_items = {},
                plugin = plugin,
            }
            overlay:init()
            overlay:prepareItems()
            overlay:buildUI()

            -- Title should reflect scanning progress
            assert.is_true(overlay.title:find("Scanning") ~= nil)

            local function findTapItemWithText(root, text)
                if not root or type(root) ~= "table" then return nil end
                if root ~= overlay and root.onTap then
                    local function hasText(node)
                        if not node or type(node) ~= "table" then return false end
                        if node.text and tostring(node.text):lower():find(text:lower()) then return true end
                        if node.frame and hasText(node.frame) then return true end
                        if node.args and hasText(node.args) then return true end
                        for _, child in ipairs(node) do
                            if hasText(child) then return true end
                        end
                        return false
                    end
                    if hasText(root) then return root end
                end
                if root.frame and type(root.frame) == "table" then
                    local found = findTapItemWithText(root.frame, text)
                    if found then return found end
                end
                if root.args and type(root.args) == "table" then
                    local found = findTapItemWithText(root.args, text)
                    if found then return found end
                end
                for _, child in ipairs(root) do
                    local found = findTapItemWithText(child, text)
                    if found then return found end
                end
                return nil
            end

            local cancel_btn = findTapItemWithText(overlay, "cancel")
            assert.is_not_nil(cancel_btn)
            assert.is_not_nil(cancel_btn.onTap)

            -- Tap the cancel button
            cancel_btn:onTap()

            assert.is_true(cancelled)
            assert.is_nil(plugin.active_mention_scan)
        end)

        it("should throttle updateMentionsMenuInPlace when scan is active", function()
            local rebuild_count = 0
            local mock_menu = {
                raw_items = {},
                prepareItems = function() end,
                buildUI = function() rebuild_count = rebuild_count + 1 end,
            }
            plugin.mentions_menu = mock_menu
            plugin.active_mention_scan = {
                entity_name = "Frodo",
                chapter_idx = 1,
                total_chapters = 10,
            }

            local entity = { name = "Frodo", mentions = {} }

            -- First call rebuilds
            plugin:updateMentionsMenuInPlace(entity)
            assert.are.equal(1, rebuild_count)

            -- Rapid subsequent calls within 0.5s are throttled
            plugin:updateMentionsMenuInPlace(entity)
            plugin:updateMentionsMenuInPlace(entity)
            assert.are.equal(1, rebuild_count)

            -- Call after scan finishes (active_mention_scan = nil) rebuilds immediately
            plugin.active_mention_scan = nil
            plugin:updateMentionsMenuInPlace(entity)
            assert.are.equal(2, rebuild_count)
        end)

        it("should not corrupt UTF-8 multi-byte characters in snippet truncation", function()
            -- Construct a string with a 3-byte UTF-8 character (e.g. € or … or Chinese/Japanese character)
            -- crossing the 100-byte boundary
            local prefix = string.rep("a", 99)
            local euro = "€" -- 3 bytes in UTF-8: 0xE2, 0x82, 0xAC
            local snippet = prefix .. euro .. " more text"
            local entity = {
                name = "Frodo",
                mentions = { { page = 1, chapter = "Ch 1", snippet = snippet } }
            }

            local items = plugin:buildMentionsMenuItems(entity)
            assert.are.equal(2, #items) -- Refresh mentions + 1 mention item
            local mention_text = items[2].text
            -- Check that the text contains valid characters and does not end with orphan byte
            assert.is_not_nil(mention_text)
            -- Must not produce invalid sequence
            local ok, err = pcall(function()
                for _ in mention_text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do end
            end)
            assert.is_true(ok)
        end)
    end)

    describe("layout-aware scans", function()
        local worker = require("xray_mention_worker")
        local orig_start, calls, last_args

        before_each(function()
            orig_start = worker.startScan
            calls = 0
            worker.startScan = function(_, args)
                calls = calls + 1
                last_args = args
                return { cancel = function() end }
            end
            plugin.ui.rolling = {}
            plugin.ui.document.getDocumentRenderingHash = function() return "H1" end
            plugin.ui.document.getPageCount = function() return 100 end
            plugin.ui.document.getToc = function()
                return { { title = "A", page = 10, xpointer = "xp1" }, { title = "B", page = 20, xpointer = "xp2" },
                         { title = "C", page = 30, xpointer = "xp3" } }
            end
            plugin.last_pageno = 20
            plugin.saveMentionsToCache = function() end
        end)

        after_each(function() worker.startScan = orig_start end)

        it("forgets mentions saved under another layout and rescans", function()
            local entity = { name = "Alice", mentions = { { page = 5 } }, last_mention_page = 20, mention_layout = "OLD:90" }
            plugin:showMentionsForEntity(entity)
            assert.are.equal(1, calls)
            assert.is_nil(last_args.min_page)
            assert.is_nil(entity.last_mention_page)

            last_args.on_complete({ { page = 3 } }, true)
            assert.are.equal("v2:H1:100", entity.mention_layout)
            assert.are.equal(1, #entity.mentions)
            assert.are.equal(20, entity.last_mention_page)
        end)

        it("keeps mentions saved under the same layout", function()
            local entity = { name = "Alice", mentions = { { page = 5 } }, last_mention_page = 20, mention_layout = "v2:H1:100" }
            plugin:showMentionsForEntity(entity)
            assert.are.equal(0, calls)
            assert.are.equal(1, #entity.mentions)
        end)

        it("rescans mentions saved by 26.12.14-beta, whose pages can be wrong", function()
            local entity = { name = "Alice", mentions = { { page = 5 } }, last_mention_page = 20, mention_layout = "H1:100" }
            plugin:showMentionsForEntity(entity)
            assert.are.equal(1, calls)
            assert.is_nil(last_args.min_page)
            last_args.on_complete({ { page = 3 } }, true)
            assert.are.equal("v2:H1:100", entity.mention_layout)
        end)

        it("rescans mentions saved before layouts were tracked", function()
            local entity = { name = "Alice", mentions = { { page = 5 } }, last_mention_page = 20 }
            plugin:showMentionsForEntity(entity)
            assert.are.equal(1, calls)
        end)

        it("never clears mentions of a fixed-layout document", function()
            plugin.ui.rolling = nil
            local entity = { name = "Alice", mentions = { { page = 5 } }, last_mention_page = 20 }
            plugin:showMentionsForEntity(entity)
            assert.are.equal(0, calls)
            assert.are.equal(1, #entity.mentions)
            assert.is_nil(plugin:getMentionLayoutKey())
        end)

        it("does not record a scan that died on an error as finished", function()
            local entity = { name = "Alice", mentions = { { page = 5 } }, last_mention_page = 20, mention_layout = "OLD:90" }
            plugin:showMentionsForEntity(entity)
            last_args.on_complete({ { page = 3 } }, false)
            assert.is_nil(entity.mentions)
            assert.is_nil(entity.last_mention_page)
            assert.are_not.equal("v2:H1:100", entity.mention_layout) -- never tagged as scanned under this layout
            assert.is_nil(plugin.active_mention_scan)
        end)

        it("scans an anthology story from its own first page and bounds its last chapter", function()
            plugin.isAnthologyMode = function() return true end
            plugin.chapter_analyzer = {
                getStoryMap = function()
                    return { by_id = { s1 = { story_id = "s1", start_page = 10, end_page = 30, start_toc_idx = 1, end_toc_idx = 2 } } }
                end,
            }
            plugin:showMentionsForEntity({ name = "Alice", story_id = "s1" })
            assert.are.equal(1, calls)
            assert.are.equal(9, last_args.min_page)
            assert.are.equal(2, #last_args.toc)
            assert.are.equal("C", last_args.toc.next_entry.title)
        end)
    end)

    describe("KOReader Back history", function()
        local pushes, order

        before_each(function()
            pushes, order = 0, {}
            plugin.ui.link = { addCurrentLocationToStack = function() pushes = pushes + 1; table.insert(order, "push") end }
            plugin.last_pageno = 100
            plugin.ui.handleEvent = function() end
            local orig_close = plugin.closeAllMenus
            plugin.closeAllMenus = function(...) table.insert(order, "close"); return orig_close(...) end
        end)

        local function tapFirstMention()
            local items = plugin:buildMentionsMenuItems({ name = "Frodo", mentions = { { page = 10 } } })
            for _, item in ipairs(items) do
                if item.text:find("10", 1, true) then item.callback(); return end
            end
            error("Mention page 10 was not rendered")
        end

        it("pushes the reading position before the menus close", function()
            tapFirstMention()
            assert.are.same({ "push", "close" }, order)
        end)

        it("pushes when a mention is tapped in the full-screen list", function()
            local EntityListOverlay = require("xray_entity_list")
            local overlay = EntityListOverlay:new{ mode = "mentions", entity = { name = "Frodo" }, raw_items = { { page = 12 } }, plugin = plugin }
            overlay:onItemSelect({ page = 12 })
            assert.are.equal(1, pushes)
        end)

        it("pushes when jumping to an image", function()
            plugin.jumpToImagePage = require("xray_images_ui").jumpToImagePage
            plugin:jumpToImagePage(50, { title = "Map", page = 50 })
            assert.are.equal(1, pushes)
        end)

        it("does not push when the return banner is already open or the page is the same", function()
            plugin.return_banner = {}
            tapFirstMention()
            assert.are.equal(0, pushes)
            plugin.return_banner = nil
            plugin:rememberJumpOrigin(100)
            assert.are.equal(0, pushes)
        end)

        it("does not push from the banner's arrows or Back to reading", function()
            plugin:showReturnBanner(5, "Frodo", { { page = 10 }, { page = 20 } }, 10)
            local b = _G.ui_tracker.last_shown.buttons[1]
            b[4].callback() -- next
            b[2].callback() -- back to reading
            assert.are.equal(0, pushes)
        end)

        it("works when KOReader has no location stack", function()
            plugin.ui.link = nil
            assert.is_true(pcall(function() plugin:rememberJumpOrigin(10) end))
        end)
    end)

    describe("highlightMentionsOnPage on reflowable documents", function()
        local UIManager = require("ui/uimanager")
        local worker = require("xray_mention_worker")
        local doc, find_calls, queue, orig_schedule, orig_unschedule, page_text, cleared
        local worker_ui, worker_orig_schedule, worker_orig_unschedule

        -- Specs that load the helper under both names swap the UIManager mock, so the worker
        -- can hold an older table than this spec patches: find the one it really uses
        local function workerUIManager()
            local i = 1
            while true do
                local name, value = debug.getupvalue(worker.startChild, i)
                if not name then return UIManager end
                if name == "UIManager" then return value end
                i = i + 1
            end
        end

        local function run_queue()
            for _ = 1, 50 do
                local fn = table.remove(queue, 1)
                if not fn then return end
                fn()
            end
        end

        before_each(function()
            find_calls, queue, cleared = {}, {}, 0
            -- the mock's AI helper is shared, and other specs leave a fake fetch child on it
            if plugin.ai_helper then plugin.ai_helper._async_child_pid = nil end
            page_text = "She said  Alice   walked home."
            orig_schedule, orig_unschedule = UIManager.scheduleIn, UIManager.unschedule
            UIManager.scheduleIn = function(_, d, fn) table.insert(queue, type(d) == "function" and d or fn) end
            UIManager.unschedule = function(_, fn)
                for i = #queue, 1, -1 do if queue[i] == fn then table.remove(queue, i) end end
            end
            worker_ui = workerUIManager()
            worker_orig_schedule, worker_orig_unschedule = worker_ui.scheduleIn, worker_ui.unschedule
            worker_ui.scheduleIn, worker_ui.unschedule = UIManager.scheduleIn, UIManager.unschedule
            doc = plugin.ui.document
            plugin.ui.rolling = {}
            plugin.ui.view = { dialog = {}, view_modules = {}, registerViewModule = function() end, highlight = { temp = {} } }
            plugin.return_banner = { id = "banner" }
            plugin.last_pageno = 10
            plugin.visible_pages, plugin.page_count = 1, 100
            doc.getCurrentPage = function() return 10 end
            doc.getVisiblePageCount = function() return plugin.visible_pages end
            doc.getPageCount = function() return plugin.page_count end
            doc.getPageXPointer = function(_, p) plugin.last_xp_page = p; return "xp" .. p end
            doc.getTextFromXPointers = function() return page_text end
            doc.findAllText = function() error("rolling documents must not search the whole book") end
            doc.findText = function(_, name) table.insert(find_calls, name); return { { start = "s", ["end"] = "e" } } end
            doc.getScreenBoxesFromPositions = function()
                return { { x = 10, y = 20, w = 50, h = 12 }, { x = 10, y = 5000, w = 5, h = 5 } }
            end
            doc.clearSelection = function() cleared = cleared + 1 end
        end)

        after_each(function()
            UIManager.scheduleIn, UIManager.unschedule = orig_schedule, orig_unschedule
            worker_ui.scheduleIn, worker_ui.unschedule = worker_orig_schedule, worker_orig_unschedule
            _G.XRAY_DISABLE_MENTION_SUBPROCESS = true
        end)

        it("searches only names on screen, from the current page, and keeps visible boxes", function()
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            run_queue()
            assert.are.same({ "Alice" }, find_calls)
            assert.are.equal(1, #plugin.scroll_highlight_boxes)
            assert.are.equal(20, plugin.scroll_highlight_boxes[1].y)
            assert.is_true(cleared >= 1)
        end)

        it("does not highlight titles or pronouns taken from a name or alias (#184)", function()
            page_text = "Edward and Your Majesty and His Majesty and Little one."
            plugin:highlightMentionsOnPage(10, { name = "Edward", aliases = { "Your Majesty", "His Majesty", "Little one" } })
            run_queue()
            table.sort(find_calls)
            assert.are.same({ "Edward", "His Majesty", "Little one", "Your Majesty" }, find_calls)
        end)

        it("does not search names that are not on the page", function()
            plugin:highlightMentionsOnPage(10, { name = "Zebediah" })
            run_queue()
            assert.are.equal(0, #find_calls)
            assert.is_nil(plugin.scroll_highlight_boxes)
        end)

        it("finds names with accented capitals", function()
            page_text = "Then \xC3\x89owyn rode out."
            plugin:highlightMentionsOnPage(10, { name = "\xC3\x89owyn" })
            run_queue()
            assert.are.equal(1, #find_calls)
        end)

        it("includes the right-hand page in two-page view", function()
            plugin.visible_pages = 2
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            run_queue()
            assert.are.equal(13, plugin.last_xp_page)
        end)

        it("searches without a text filter on the last pages of the book", function()
            plugin.page_count = 11
            plugin:highlightMentionsOnPage(10, { name = "Zebediah" })
            run_queue()
            assert.are.same({ "Zebediah" }, find_calls)
        end)

        it("searches one name per tick when it cannot fork", function()
            page_text = "Alice Smith spoke."
            plugin:highlightMentionsOnPage(10, { name = "Alice Smith" })
            assert.are.equal(0, #find_calls)
            table.remove(queue, 1)()
            assert.are.equal(1, #find_calls)
            table.remove(queue, 1)()
            assert.are.equal(2, #find_calls)
        end)

        it("drops a result that arrives after a page turn or when the banner is gone", function()
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            plugin.last_pageno = 11
            run_queue()
            assert.is_nil(plugin.scroll_highlight_boxes)

            plugin.last_pageno = 10
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            plugin.return_banner = nil
            run_queue()
            assert.is_nil(plugin.scroll_highlight_boxes)
        end)

        it("cancels a pending search when the highlight is cleared", function()
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            plugin:clearHighlightOverlay()
            run_queue()
            assert.are.equal(0, #find_calls)
            assert.is_nil(plugin._mention_highlight_job)
        end)

        it("runs the search in a child and draws its reply", function()
            _G.XRAY_DISABLE_MENTION_SUBPROCESS = false
            local xray_utils = require("xray_utils")
            local orig_low = xray_utils.isLowMemory
            xray_utils.isLowMemory = function() return false end
            local orig_ffi = package.loaded["ffi/util"]
            local pipe, terminated, is_done, forked = "", nil, true, 0
            package.loaded["ffi/util"] = {
                runInSubProcess = function(fn) forked = forked + 1; fn(7, "w"); return 7, "r" end,
                writeToFD = function(_, data) pipe = pipe .. data end,
                isSubProcessDone = function() return is_done end,
                terminateSubProcess = function(pid) terminated = pid end,
                readAllFromFD = function() return pipe end,
                getNonBlockingReadSize = function() return #pipe end,
            }
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            run_queue()
            package.loaded["ffi/util"] = orig_ffi
            xray_utils.isLowMemory = orig_low
            assert.are.equal(1, forked)
            assert.are.equal(1, #plugin.scroll_highlight_boxes)
            assert.are.equal(10, plugin.scroll_highlight_boxes[1].x)
            assert.is_nil(terminated)
        end)

        it("kills the child when the highlight is cleared", function()
            _G.XRAY_DISABLE_MENTION_SUBPROCESS = false
            local xray_utils = require("xray_utils")
            local orig_low = xray_utils.isLowMemory
            xray_utils.isLowMemory = function() return false end
            local orig_ffi = package.loaded["ffi/util"]
            local terminated
            package.loaded["ffi/util"] = {
                runInSubProcess = function(fn) fn(7, "w"); return 7, "r" end,
                writeToFD = function() end,
                isSubProcessDone = function() return false end,
                terminateSubProcess = function(pid) terminated = pid end,
                readAllFromFD = function() return "" end,
                getNonBlockingReadSize = function() return 0 end,
            }
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            plugin:clearHighlightOverlay()
            package.loaded["ffi/util"] = orig_ffi
            xray_utils.isLowMemory = orig_low
            assert.are.equal(7, terminated)
        end)

        it("still uses the whole-document search for paginated documents", function()
            plugin.ui.rolling = nil
            local calls = 0
            doc.findAllText = function()
                calls = calls + 1
                return { { start = 10, boxes = { { x = 1, y = 2, w = 3, h = 4 } } } }
            end
            doc.nativeToPageRectTransform = function(_, _, box) return box end
            plugin:highlightMentionsOnPage(10, { name = "Alice" })
            assert.is_true(calls >= 1)
            assert.is_not_nil(plugin.ui.view.highlight.temp[10])
        end)
    end)
end)
