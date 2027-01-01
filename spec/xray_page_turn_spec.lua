require("spec/spec_helper")

-- What a page turn costs. The page waits for this work, on devices much slower than a computer.
describe("the underlines of a page", function()
    local Scanner = require("xray_entityscanner")
    local UIManager = require("ui/uimanager")
    local plugin, examined, page, dirty, later, original

    local function match(text, name, from, to)
        return { matched_text = text, entity_name = name, category = "character", page = math.floor(from), start_xp = from, end_xp = to or from + 0.01 }
    end

    before_each(function()
        page, examined, dirty, later = 5, 0, {}, {}
        original = { UIManager.setDirty, UIManager.scheduleIn, os.clock }
        UIManager.setDirty = function(_, widget, how) table.insert(dirty, { widget, how }) end
        UIManager.scheduleIn = function(_, _, fn) table.insert(later, fn) end
        plugin = setmetatable({
            characters = { { name = "Anna Reed", aliases = { "Annie" } }, { name = "Tom Hale" }, { name = "Tom Cole" } },
            ai_helper = { settings = { entity_footnotes_enabled = true } },
            getCurrentPage = function() return page end, getCurrentDocPage = function() return page end,
            _refreshVisibleChapterEntityPages = function() return false end,
        }, { __index = Scanner })
        plugin.ui = { getCurrentPage = function() return page end, view = { view_mode = "page", dialog = {} }, document = {
            getPageCount = function() return 9 end,
            getPageFromXPointer = function(_, xp) return math.floor(xp) end,
            getScreenBoxesFromPositions = function(_, from)
                examined = examined + 1
                return { { x = 10, y = (from % 1) * 100, w = 30, h = 10 } }
            end,
        } }
        plugin.entity_xp_matches = {}
        for number = 1, 9 do
            for i = 1, 6 do table.insert(plugin.entity_xp_matches, match("Anna Reed", "Anna Reed", number + i / 10)) end
        end
        plugin:_rebuildEntityPageBuckets(true)
        plugin._entity_bucket_page_count, plugin._entity_bucket_render_hash = 9, nil
        dirty = {}
    end)
    after_each(function() UIManager.setDirty, UIManager.scheduleIn, os.clock = original[1], original[2], original[3] end)

    local function paint()
        plugin._entity_painting = true
        plugin:_resolveEntityHighlightBoxes(page)
        plugin._entity_painting = nil
    end

    it("look only at the names of that page", function()
        paint()
        assert.are.equal(6, examined)
        assert.are.equal(6, #plugin.entity_boxes)
        assert.are.equal(0, #dirty) -- drawn with the page: no second refresh of the screen
        paint()
        assert.are.equal(6, examined) -- nor again while the page stays
    end)

    it("cover both pages of a wide screen, and a name cut by the page break", function()
        table.insert(plugin.entity_xp_matches, match("Tom Hale", "Tom Hale", 4.9, 5.01))
        plugin:_rebuildEntityPageBuckets(true)
        paint()
        assert.are.equal(7, #plugin.entity_boxes)
        plugin.ui.document.getVisiblePageCount = function() return 2 end
        plugin._entity_box_cache_sig = nil
        paint()
        assert.are.equal(13, #plugin.entity_boxes)
    end)

    it("still look around the page when it is scrolled", function()
        plugin.ui.view.view_mode = "scroll"
        paint()
        assert.are.equal(18, examined)
    end)

    it("do not keep a slow device waiting, and come just after the page", function()
        local now = 0
        os.clock = function() now = now + 0.03 return now end
        paint()
        assert.is_true(plugin._entity_resolving)
        assert.are.equal(1, #later)
        while #later > 0 do table.remove(later, 1)() end
        assert.are.equal(6, #plugin.entity_boxes)
        assert.are.equal(1, #dirty)
        local kind, area = dirty[1][2]()
        assert.are.equal("ui", kind)
        assert.is_true(area.h < 100 and area.w < 100) -- only where they go
    end)

    it("are dropped when the reader turns the page first", function()
        local now = 0
        os.clock = function() now = now + 0.03 return now end
        paint()
        local old = later
        later, page = {}, 6
        os.clock = original[3]
        paint()
        for _, fn in ipairs(old) do fn() end
        assert.are.equal(6, plugin._entity_boxes_page)
        assert.are.equal(0, #dirty)
    end)

    it("keep little: one page of boxes, few words, and nothing once the book is closed", function()
        for number = 2, 8 do page = number paint() end
        local pages = 0
        for _ in pairs(plugin._entity_underline_page_stash) do pages = pages + 1 end
        assert.are.equal(1, pages)
        plugin:resolveBarePersonMatch("Tom", 5, 5.5)
        plugin.ui.view = nil
        plugin:clearEntityUnderlines()
        for _, key in ipairs({ "_bare_name_index", "_bare_claims", "_full_names", "_visibility_cache", "_entity_underline_page_stash", "entity_xp_matches" }) do
            assert.is_nil(rawget(plugin, key))
        end
    end)

    it("know at once who got another name", function()
        assert.are.equal("Anna Reed", plugin:resolveBarePersonMatch("Annie", 5).name)
        assert.is_nil((plugin:resolveBarePersonMatch("Nan", 5)))
        table.insert(plugin.characters[1].aliases, "Nan")
        plugin._bare_claims = nil
        assert.are.equal("Anna Reed", plugin:resolveBarePersonMatch("Nan", 5).name)
    end)
end)
