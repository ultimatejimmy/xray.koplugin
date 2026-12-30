require("spec/spec_helper")

local SeriesGraph = require("xray_series_graph")
local Companion = require("xray_companion")
local Edits = require("xray_companion_edits")

describe("the same detail changed here and on the website", function()
    local store, graph, plugin, state, tom
    local ctx = { slug = "s", series_name = "S", book_index = 2, chapter_index = 5 }
    local NOW = os.time()

    before_each(function()
        store = SeriesGraph:new()
        store.save = function() return true end
        graph = store:emptyGraph("s", "S")
        graph.people.I1 = { id = "I1", name = "Tom Hale", aliases = { "Tommy" }, occupation = "Sailor", opinions = "None.", books = { 1 } }
        tom = graph.people.I1
        state = { series = {} }
        plugin = { characters = {} }
        for _, mod in ipairs({ Companion, Edits }) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        plugin.ensureCompanionGraph = function() return graph, ctx, store end
        plugin.loadLiveSyncState = function() return state end
        plugin.saveLiveSyncState = function(_, s) state = s; return true end
        plugin.scheduleCompanionSnapshot = function() end
    end)

    local id = 0
    local function website(fields, base, extra)
        id = id + 1
        local edit = { id = id, kind = "person", person = "@I1@", fields = fields, base = base, base_exported_at = NOW - 60 }
        for k, v in pairs(extra or {}) do edit[k] = v end
        local count, failed, clashes = plugin:applyCompanionEdits({ edit }, "s")
        assert.are.equal(1, count)
        assert.are.equal(0, failed)
        local list = plugin:failedCompanionEdits("s")
        plugin:forgetFailedCompanionEdits("s", id)
        assert.are.equal(id, plugin:appliedCompanionEdits("s"))
        return clashes, list and list[1]
    end
    local function here(field, value) assert.is_true(plugin:pinReaderEdit({ name = tom.name, graph_id = "I1" }, field, value)) end

    it("keeps the newer change made here, and applies the rest", function()
        here("occupation", "Captain")
        local clashes, item = website({ occupation = "Admiral", traits = { opinions = "Many." } }, { occupation = "Sailor", traits = { opinions = "None." } })
        assert.are.equal(1, clashes)
        assert.are.same({ id = id, reason = "changed_on_tablet", fields = { "occupation" }, values = { occupation = "Captain" } }, item)
        assert.are.equal("Captain", tom.occupation)
        assert.are.equal("Many.", tom.opinions)
        assert.are.equal("Many.", tom.political_opinions)
    end)

    it("lets the website win when the reader chose it, or saw the change made here", function()
        here("occupation", "Captain")
        assert.are.equal(0, (website({ occupation = "Admiral" }, { occupation = "Sailor" }, { force = true })))
        assert.are.equal("Admiral", tom.occupation)
        here("occupation", "Captain")
        assert.are.equal(0, (website({ occupation = "Admiral" }, { occupation = "Captain" })))
        assert.are.equal("Admiral", tom.occupation)
        here("occupation", "Captain")
        tom.pins.occupation.on_device = NOW - 3600 -- the page was made after it
        assert.are.equal(0, (website({ occupation = "Admiral" }, { occupation = "Sailor" })))
        assert.are.equal("Admiral", tom.occupation)
    end)

    it("is no clash with the AI, with the website's own change, or with an older website", function()
        tom.occupation = "Cook"
        assert.are.equal(0, (website({ occupation = "Admiral" }, { occupation = "Sailor" })))
        assert.are.equal(0, (website({ occupation = "Duke" }, { occupation = "Sailor" })))
        assert.are.equal("Duke", tom.occupation)
        here("occupation", "Captain")
        assert.are.equal(0, (website({ occupation = "Admiral" }, nil, { base_exported_at = false })))
        assert.are.equal("Admiral", tom.occupation)
        here("occupation", "Captain")
        assert.are.equal(0, (website({ occupation = " Captain " }, { occupation = "Sailor" })))
        assert.are.equal(0, (website({ aliases = { "Tommy", "Salt" } }, { aliases = { "Tommy" } })))
    end)

    it("compares the values when it does not know the time", function()
        here("occupation", "Captain")
        tom.pins.occupation.on_device = nil -- made by an earlier version
        assert.are.equal(1, (website({ occupation = "Admiral" }, { occupation = "Sailor" })))
        assert.are.equal("Captain", tom.occupation)
        assert.are.equal(0, (website({ occupation = "Admiral" }, { occupation = "Captain" })))
    end)

    it("treats a birth and a death as one detail each", function()
        here("birth_date", "1290")
        -- Only the place was changed there: both changes are kept
        assert.are.equal(0, (website({ birth = { date = "", place = "Kent" } }, { birth = false })))
        assert.are.equal("1290", tom.birth_date)
        assert.are.equal("Kent", tom.birth_place)
        here("birth_date", "1291")
        local clashes, item = website({ birth = { date = "1300", place = "Kent" } }, { birth = { date = "1290", place = "Kent" } })
        assert.are.equal(1, clashes)
        assert.are.same({ birth = "1291, Kent" }, item.values)
        assert.are.equal("1291", tom.birth_date)

        here("status", "dead")
        clashes, item = website({ death = false }, { death = { date = "", place = "" } }, { base_exported_at = NOW - 60 })
        assert.are.equal(0, clashes) -- the page already showed the death
        assert.are.equal("alive", tom.status)

        -- Alive here, and the website adds a date to the death its page still showed
        here("status", "alive")
        clashes, item = website({ death = { date = "1316", place = "" } }, { death = { date = "", place = "" } })
        assert.are.equal(1, clashes)
        assert.are.same({ fields = { "death" }, values = { death = "" }, id = id, reason = "changed_on_tablet" }, item)
        assert.are.equal("alive", tom.status)
        assert.is_nil(tom.death_date)

        here("status", "dead")
        clashes, item = website({ death = false }, { death = false }, {})
        assert.are.equal("dead", tom.status)
    end)

    it("keeps a name and a list of quotes too", function()
        here("name", "Thomas Hale")
        here("quotes", { "Ahoy." })
        local clashes, item = website({ name = "Tim Hale", quotes = { "Land!" } }, { name = "Tom Hale", quotes = {} })
        assert.are.equal(1, clashes)
        assert.are.same({ "name", "quotes" }, item.fields)
        assert.are.same({ name = "Thomas Hale", quotes = "Ahoy." }, item.values)
        assert.are.equal("Thomas Hale", tom.name)
        assert.are.same({ "Ahoy." }, tom.quotes)
    end)
end)
