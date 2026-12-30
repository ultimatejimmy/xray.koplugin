require("spec/spec_helper")

describe("text selected on a sheet", function()
    local Selection = require("xray_sheet_selection")
    local UI = require("xray_ui")
    local UIManager = require("ui/uimanager")
    local host, popup, shown, closed, original_show, original_close
    local anna = { name = "Anna Reed", aliases = {} }
    local tom = { name = "Tom Hale", aliases = { "Old Tom" } }
    local other = { name = "Tom Cole", aliases = {} }
    local text = "Anna knows Tom well.\nTom Hale left her."

    -- Behaves like the text widgets of KOReader: the words come with the release
    local function widget(words, extra)
        local w = { dimen = { x = 10, y = 100, w = 200, h = 50 }, text = text, events = {} }
        function w:onHoldStartText(_, ges) table.insert(self.events, "start " .. ges.pos.y) end
        function w:onHoldPanText(_, ges) table.insert(self.events, "pan " .. ges.pos.y) end
        function w:onHoldReleaseText(callback, ges) table.insert(self.events, "release " .. ges.pos.y) callback(words) end
        function w:clearHighlight() self.cleared = true return true end
        function w:redrawHighlight() self.redrawn = true end
        for k, v in pairs(extra or {}) do w[k] = v end
        return w
    end
    local function select_in(w, x, y)
        host:makeSheetSelectable(popup, { { w } }, anna)
        local ges = { pos = { x = x or 20, y = y or 110 } }
        popup:onSheetHold(nil, ges)
        popup:onSheetHoldPan(nil, ges)
        popup:onSheetHoldRelease(nil, ges)
        return shown[#shown]
    end
    local function labels(dialog)
        local out = {}
        for _, row in ipairs(dialog.buttons) do for _, button in ipairs(row) do table.insert(out, button.text) end end
        return table.concat(out, ", ")
    end
    local function press(dialog, label)
        for _, row in ipairs(dialog.buttons) do
            for _, button in ipairs(row) do if button.text:find(label, 1, true) then return button.callback() end end
        end
        error("no button " .. label)
    end

    before_each(function()
        shown, closed = {}, {}
        original_show, original_close = UIManager.show, UIManager.close
        UIManager.show = function(_, w) table.insert(shown, w) end
        UIManager.close = function(_, w) table.insert(closed, w) end
        popup = { dimen = {}, modal = true, _rebuild = function(self) self.rebuilt = true end }
        host = setmetatable({ characters = { anna, tom, other }, locations = {}, historical_figures = {}, book_data = {},
            fetched = {}, events = {},
            fetchSingleWord = function(self, words, _, _, opts) self.fetched = { words, opts.passage, opts.sheet } end,
            newMenu = function(_, _, args) return args end,
            mergeEntriesList = function(_, list)
                local out = {}
                for _, item in ipairs(list) do table.insert(out, { item = item, name = item.name, order = item.name, search = item.name:lower() }) end
                return out
            end,
            filterMergeEntries = require("xray_merge_picker").filterMergeEntries,
            openLinkedSheetTarget = function(self, target) self.opened = target.name end,
        }, { __index = Selection })
        host.ui = { dictionary = {}, wikipedia = {}, handleEvent = function(_, event) table.insert(host.events, event) end }
    end)
    after_each(function() UIManager.show, UIManager.close = original_show, original_close end)

    it("loses the punctuation around it", function()
        assert.are.equal("Tom Hale", Selection.cleanSheetSelection(" «\194\160Tom  Hale\194\160», "))
        assert.are.equal("Élodie", Selection.cleanSheetSelection("Élodie…"))
        assert.are.equal("d’Orly", Selection.cleanSheetSelection("(d’Orly)."))
        assert.are.equal("", Selection.cleanSheetSelection(" … "))
        assert.are.equal("", Selection.cleanSheetSelection(nil))
    end)

    it("can be looked up, above the sheet", function()
        local w = widget("knows,")
        local dialog = select_in(w)
        assert.are.equal("« knows »", dialog.title)
        assert.are.equal("Add to X-Ray (AI), Dictionary, Wikipedia, Close", labels(dialog))
        assert.are.equal(popup, w.dialog)
        assert.is_true(w.highlight_text_selection)
        press(dialog, "Dictionary")
        assert.are.equal(1, #host.events)
        assert.is_false(popup.modal)
        assert.is_true(w.cleared and w.redrawn)
    end)

    it("can be somebody missing, looked up in the text of the sheet", function()
        press(select_in(widget("Mark Orly")), "Add to X-Ray")
        assert.are.same({ "Mark Orly", text, "Anna Reed" }, host.fetched)
    end)

    it("opens the sheet of somebody known instead of asking again", function()
        local dialog = select_in(widget("old tom"))
        assert.are.equal("Open: Tom Hale, Dictionary, Wikipedia, Close", labels(dialog))
        press(dialog, "Open")
        assert.are.equal("Tom Hale", host.opened)
        host.isEntityVisibleAtCurrentPosition = function(_, item) return item ~= tom end -- not met yet
        assert.is_nil(labels(select_in(widget("old tom"))):find("Tom Hale", 1, true))
    end)

    it("ignores what is outside the text or scrolled away", function()
        assert.is_nil(select_in(widget("Tom"), 20, 300))
        local w = widget("Tom")
        popup.cropping_widget = { { w }, dimen = { x = 0, y = 120, w = 300, h = 100 } }
        host:makeSheetSelectable(popup, { popup.cropping_widget }, anna)
        popup:onSheetHold(nil, { pos = { x = 20, y = 110 } })
        assert.are.equal(0, #w.events)
        popup:onSheetHold(nil, { pos = { x = 20, y = 130 } })
        assert.are.equal(1, #w.events)
    end)

    it("follows a page of links drawn from below its blank top", function()
        local w = widget("Tom", { _xray_top = 7 })
        select_in(w)
        assert.are.equal("start 110 pan 117 release 117", table.concat(w.events, " "))
    end)

    it("changes a wrong link on this sheet only", function()
        local w = widget("Tom", { _xray_linkable = true, _xray_text = text, _xray_targets = { { name = "Tom Hale", kind = "character", text = "Tom" } },
            getPosFromAbsPos = function(_, pos) return pos end, getLinkByPosition = function() return { uri = "xray://character/1" } end })
        local dialog = select_in(w)
        assert.are.equal("« Tom »\n→ Tom Hale", dialog.title)
        press(dialog, "Wrong link")
        local menu, rows = shown[#shown], {}
        for _, row in ipairs(menu.item_table) do table.insert(rows, row.text) end
        assert.are.equal("⌕  Search: Tom, No link here, Tom Cole, ✓  Tom Hale", table.concat(rows, ", "))
        menu.item_table[3].callback()
        assert.is_true(popup.rebuilt)
        assert.are.same({ { text = "Tom", name = "Tom Cole", kind = "character" } }, host:sheetLinkFixesFor(anna))
        assert.are.same({}, host:sheetLinkFixesFor(tom))
        -- A second choice replaces the first
        host:saveSheetLinkFix(anna, "tom", nil)
        assert.are.equal(1, #host.book_data.sheet_link_fixes)
        assert.is_nil(host:sheetLinkFixesFor(anna)[1].name)
    end)

    it("stays right after a rename, and hides somebody not met yet", function()
        host:saveSheetLinkFix(anna, "Tom", { name = "Tom Cole", kind = "character" })
        host.characters = { { name = "Anna Hale", name_history = { { name = "Anna Reed" }, { name = "Anna Hale" } } },
            { name = "Thomas Cole", match_names = { "Tom Cole" } } }
        assert.are.equal("Thomas Cole", host:sheetLinkFixesFor(host.characters[1])[1].name)
        host.isEntityVisibleAtCurrentPosition = function() return false end
        assert.is_nil(host:sheetLinkFixesFor(host.characters[1])[1].name)
    end)

    it("decides the links of the description", function()
        local mentions = { { name = "Tom Hale", kind = "character", keys = { "Tom Hale", "Tom" } } }
        local function targets(fixes)
            local html, list = UI.buildLinkedDescriptionHtml(host, text, mentions, fixes)
            local out = {}
            for _, target in ipairs(list) do table.insert(out, target.text .. "=" .. target.name) end
            return table.concat(out, ", "), html
        end
        assert.are.equal("Tom=Tom Hale, Tom Hale=Tom Hale", (targets()))
        assert.are.equal("Tom=Tom Cole, Tom Hale=Tom Hale", (targets({ { text = "Tom", name = "Tom Cole", kind = "character" } })))
        assert.are.equal("Tom Hale=Tom Hale", (targets({ { text = "Tom" } })))
        -- Words over two lines
        assert.are.equal("Tom=Tom Hale, Tom Hale left=X", (targets({ { text = "Tom Hale left", name = "X", kind = "character" } })))
        assert.are.equal("Tom=Tom Hale, well.\nTom=X", (targets({ { text = "well. Tom", name = "X", kind = "character" }, { text = "Tom Hale" } })))
        local none, html = targets({ { text = "Tom" }, { text = "Tom Hale" } })
        assert.are.equal("", none)
        assert.is_nil(html)
    end)
end)
