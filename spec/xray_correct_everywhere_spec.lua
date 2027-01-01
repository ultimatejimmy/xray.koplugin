require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Library = require("xray_library")

-- A mistake is corrected from where it began. What is new in the story stays where the reader typed it.
describe("a correction and the chapters before it", function()
    if not SQ3.available then skip("all of it", "no SQLite library on this computer") return end
    local BOOK = "/books/one.epub"
    local plugin, file, placed, before, chapter, shown, UIManager, show
    local function gate(n) return { chapter_index = n, chapter_pct = 0, page_hint = 100 * n, ch_start_page = 100 * n, ch_end_page = 100 * n + 99 } end
    local function state(n, role, text, status)
        local out = gate(n)
        out.role, out.description, out.status = role, text, status or "alive"
        return out
    end
    local function data()
        return { title = "One", author = "N", chapters_fetched = { a = true }, locations = {}, terms = {}, historical_figures = {}, timeline = {}, characters = {
            { name = "Hugo", aliases = {}, visible_from = gate(2), occupation = "weever", states = { state(2, "squire", "A boy."), state(6, "kinght", "A kinght rides."), state(9, "kinght", "He rests.") } },
        } }
    end
    local function use(book_data)
        plugin.book_data = book_data
        for _, list in ipairs({ "characters", "locations", "terms", "historical_figures" }) do plugin[list] = book_data[list] end
    end
    local function again()
        assert.is_true((Library.save(BOOK, plugin.book_data)))
        Library.sessions[BOOK] = nil
        use(Library.load(BOOK))
    end
    local function hugo() return plugin.characters[1] end
    local function at(n) chapter = n end
    local function seen(field)
        local out = {}
        for i, n in ipairs({ 2, 5, 6, 9, 12, 16 }) do
            at(n)
            out[i] = plugin:getFieldValue(hugo(), field)
        end
        at(16)
        return table.concat(out, "|")
    end
    local function press(label)
        assert.is_not_nil(shown)
        for _, row in ipairs(shown.buttons) do for _, button in ipairs(row) do if button.text == label then shown = nil button.callback() return end end end
        error("no button " .. label)
    end
    before_each(function()
        plugin = createMockPlugin()
        for _, mod in ipairs({ require("xray_data"), require("xray_fetch"), require("xray_temporal_gates"), require("xray_horizon"), require("xray_entity_edit") }) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        plugin.cache_manager = { saveCache = function() return true end, asyncSaveCache = function() return true end, loadCache = function() return {} end, isReadOnly = function() return false end }
        plugin.loc = { t = function() return nil end, getLanguage = function() return "en" end }
        plugin.getCurrentChapterIndex = function(_, page) return math.floor((page or 0) / 100) end
        plugin.getSpoilerPage = function() return chapter * 100 + 50 end
        plugin.getReadingProgressPage, plugin.getCurrentDocPage = plugin.getSpoilerPage, plugin.getSpoilerPage
        plugin.getChapterPageBounds = function(_, n) return 100 * n, 100 * n + 99 end
        plugin.afterEntriesChanged = function() end
        plugin.onEntryContentEdited, plugin.pinReaderEdit = nil, nil
        file = os.tmpname():gsub("\\", "/") .. ".sqlite3"
        Library.options = { SQ3 = SQ3, path = file, wal = false }
        for path in pairs(Library.sessions) do Library.sessions[path] = nil end
        placed = Library.place_of
        Library.place_of = function() return { page_of = function(n, share) return math.floor(100 * n + 99 * share + 0.5) end } end
        local Volumes, Cache = require("xray_volume_store"), require("xray_cachemanager")
        before = { Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile, package.loaded["ui/widget/buttondialog"] }
        Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile = function() end, function() return {} end, function() end
        package.loaded["ui/widget/buttondialog"] = { new = function(_, args) return args end }
        UIManager = require("ui/uimanager")
        show, shown = UIManager.show, nil
        UIManager.show = function(_, widget) if widget.buttons then shown = widget end end
        use(data())
        again()
        at(16)
    end)
    after_each(function()
        UIManager.show = show
        local Volumes, Cache = require("xray_volume_store"), require("xray_cachemanager")
        Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile, package.loaded["ui/widget/buttondialog"] = before[1], before[2], before[3], before[4]
        Library.options, Library.place_of = {}, placed
        for _, suffix in ipairs({ "", "-journal", ".day", ".day2" }) do os.remove(file .. suffix) end
    end)

    it("asks, and corrects from where the mistake was first said", function()
        assert.equals("squire|squire|kinght|kinght|kinght|kinght", seen("role"))
        plugin:saveFieldEdit(hugo(), "role", "knight")
        press("Correct everywhere")
        assert.equals("squire|squire|knight|knight|knight|knight", seen("role"))
        again()
        assert.equals("squire|squire|knight|knight|knight|knight", seen("role"))
        assert.equals("A boy.|A boy.|A kinght rides.|He rests.|He rests.|He rests.", seen("description"))
        again() -- and it stays so
        assert.equals("squire|squire|knight|knight|knight|knight", seen("role"))
    end)

    it("keeps what is new in the story where it was typed, also when nobody answers", function()
        plugin:saveFieldEdit(hugo(), "role", "traitor")
        for _ = 1, 2 do
            assert.equals("squire|squire|kinght|kinght|kinght|traitor", seen("role"))
            again()
        end
        assert.is_not_nil(shown)
        shown = nil
        plugin:saveFieldEdit(hugo(), "role", "spy")
        assert.is_nil(shown) -- typed in this very chapter: nothing to ask
        assert.equals("squire|squire|kinght|kinght|kinght|spy", seen("role"))
    end)

    it("does the same for a job and a description", function()
        plugin:saveFieldEdit(hugo(), "occupation", "weaver")
        press("Correct everywhere")
        plugin:saveFieldEdit(hugo(), "description", "He sleeps.")
        press("Correct everywhere")
        for _ = 1, 2 do
            assert.equals("weaver|weaver|weaver|weaver|weaver|weaver", seen("occupation"))
            assert.equals("A boy.|A boy.|A kinght rides.|He sleeps.|He sleeps.|He sleeps.", seen("description"))
            again()
        end
    end)

    it("never asks about a death, which is news, nor about being alive after all, which is a correction", function()
        plugin:saveFieldEdit(hugo(), "status", "dead")
        assert.is_nil(shown)
        again()
        assert.equals("alive|alive|alive|alive|alive|dead", seen("status"))
        plugin:saveFieldEdit(hugo(), "status", "alive")
        assert.is_nil(shown)
        again()
        assert.equals("alive|alive|alive|alive|alive|alive", seen("status"))
    end)

    it("gives way to what a later chapter says", function()
        plugin:saveFieldEdit(hugo(), "role", "knight")
        press("Correct everywhere")
        again()
        table.insert(hugo().states, state(20, "bishop", "A bishop."))
        again()
        at(21)
        assert.equals("bishop", plugin:getFieldValue(hugo(), "role"))
        assert.equals("squire|squire|knight|knight|knight|knight", seen("role"))
    end)

    it("keeps a field empty that the reader emptied, until the changes are undone", function()
        plugin:applyFieldEdit(hugo(), "occupation", "")
        plugin:applyFieldEdit(hugo(), "role", "")
        for _ = 1, 3 do
            assert.equals("", plugin:getFieldValue(hugo(), "occupation"))
            assert.equals("", plugin:getFieldValue(hugo(), "role"))
            again()
        end
        plugin:resetEntityEdits(hugo())
        again()
        assert.equals("weever", plugin:getFieldValue(hugo(), "occupation"))
        assert.equals("squire|squire|kinght|kinght|kinght|kinght", seen("role"))
    end)

    it("brings the old words back when the reader undoes the changes", function()
        local texts, roles = seen("description"), seen("role")
        plugin:saveFieldEdit(hugo(), "role", "knight")
        press("Correct everywhere")
        plugin:saveFieldEdit(hugo(), "description", "He sleeps.")
        press("Correct everywhere")
        again()
        plugin:resetEntityEdits(hugo())
        for _ = 1, 2 do
            assert.equals(roles, seen("role"))
            assert.equals(texts, seen("description"))
            again()
        end
    end)
end)
