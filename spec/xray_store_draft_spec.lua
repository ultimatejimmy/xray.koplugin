require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store, Draft = require("xray_store"), require("xray_store_draft")
local Import, View = require("xray_store_import"), require("xray_view")

if not SQ3.available then
    describe("xray_store_draft", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

local function state(chapter, share, text, role)
    return { chapter_index = chapter, chapter_pct = share, chapter_title = "Part " .. chapter, description = text, role = role }
end
local function book()
    return { title = "Two", author = "Nobody", series_index = 2,
        characters = {
            { name = "Karl", aliases = { "the Fox" }, states = { state(1, 0, "Karl, a guest.", "guest"), state(3, 0.5, "Karl leaves.", "guest") }, quotes = { "Yes.", "No." } },
            { name = "Nora", aliases = {}, states = { state(2, 0, "Nora arrives.", "nurse") } },
        },
        timeline = { { chapter = "Part 1", chapter_index = 1, chapter_pct = 0.2, event = "It begins.", moments = { { label = "Dawn", summary = "A knock.", characters = { "Karl", "Someone" } } } } },
    }
end

describe("xray_store_draft", function()
    local store, story
    before_each(function() store = Store.open(":memory:", { SQ3 = SQ3 }) end)
    after_each(function() store:close() end)
    local function bring(data)
        local draft = Draft.new()
        local report = Import.run(draft, { { data = data } }, { series = "saga" })
        story = report.stories[1]
        return draft:finish():apply(store, report.stories)
    end
    local function rows()
        local n = 0
        for _, name in ipairs({ "entity", "name", "fact", "event", "event_entity", "decision", "replaces" }) do n = n + #store:find(name) end
        return n
    end
    local function at(chapter) return View.new(store, { story = story, chapter = chapter, at = 1 }) end
    local function who(view, name) for _, id in ipairs(view:entities()) do if view:nameOf(id) == name then return id end end end

    it("writes the same thing as a direct import, and nothing the second time", function()
        bring(book())
        local direct = Store.open(":memory:", { SQ3 = SQ3 })
        Import.run(direct, { { data = book() } }, { series = "saga" })
        for _, name in ipairs({ "entity", "name", "fact", "event", "event_entity", "decision" }) do assert.are.equal(#direct:find(name), #store:find(name)) end
        direct:close()
        local before = rows()
        local report = bring(book())
        assert.are.equal(0, report.added + report.replaced + report.withdrawn)
        assert.are.equal(before, rows())
    end)

    it("adds one row for one change, in the place of the old one, and can go back", function()
        bring(book())
        local data = book()
        data.characters[1].states[2].description = "Karl is gone."
        local report = bring(data)
        assert.are.equal(1, report.added)
        assert.are.equal(1, report.replaced)
        assert.are.equal("Karl is gone.", at(3):fact(who(at(3), "Karl"), "description"))
        assert.are.equal("Karl, a guest.", at(2):fact(who(at(2), "Karl"), "description"))
        bring(book())
        assert.are.equal("Karl leaves.", at(3):fact(who(at(3), "Karl"), "description"))
        assert.are.equal(0, bring(book()).added)
    end)

    it("withdraws what is gone and brings it back when it returns", function()
        bring(book())
        local id = who(at(3), "Nora")
        local data = book()
        table.remove(data.characters, 2)
        data.characters[1].quotes = { "No." }
        assert.is_true(bring(data).withdrawn > 1)
        assert.is_nil(who(at(3), "Nora"))
        assert.are.equal(1, #at(3):facts(who(at(3), "Karl"), "quote"))
        assert.are.equal(0, bring(data).withdrawn)
        bring(book())
        assert.are.equal(id, who(at(3), "Nora"))
        assert.are.equal(2, #at(3):facts(who(at(3), "Karl"), "quote"))
    end)

    it("leaves the store as it was when something fails", function()
        bring(book())
        local before, draft, data = rows(), Draft.new(), book()
        data.characters[1].states[2].description = "Karl is gone."
        local report = Import.run(draft, { { data = data } }, { series = "saga" })
        draft:finish()
        table.insert(draft.rows.fact, { id = "@bad", row = { entity_id = "@1", field = "role" } })
        assert.is_false(pcall(draft.apply, draft, store, report.stories))
        assert.are.equal(before, rows())
    end)
end)
