require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store = require("xray_store")
local View = require("xray_view")
local Import = require("xray_store_import")

if not SQ3.available then
    describe("xray_store_import", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

local function gate(chapter, share, title)
    return { chapter_index = chapter, chapter_pct = share or 0, chapter_title = title or ("Part " .. chapter),
        ch_start_page = chapter * 10, ch_end_page = chapter * 10 + 10, page_hint = chapter * 10 }
end
local function state(chapter, share, text, role, more)
    local out = gate(chapter, share)
    out.description, out.role, out.status, out.evidence = text, role, "alive", "proof of " .. text
    for k, v in pairs(more or {}) do out[k] = v end
    return out
end

-- Two invented volumes
local function volumes()
    return {
        { data = { title = "Two", author = "Nobody", series_index = 2, reading_furthest_page = 40, page_layout = { pages = 200 },
            characters = {
                { name = "Clara", graph_id = "I1", from_series = true, visible_from = gate(1, 0.5),
                    description = "Clara keeps the inn; since the flood, alone.\n\n[From Book 1] Clara keeps the inn.", aliases = {},
                    states = { state(1, 0.5, "Clara keeps the inn; since the flood, alone.", "innkeeper") },
                    user_edits = { { chapter_index = 3, chapter_pct = 0, fields = { role = "smuggler", birth_date = "1290" } } } },
                { name = "Hugo", graph_id = "I2", from_series = true, description = "[From Book 1] Hugo, a sailor.", aliases = { "the Bear" } },
                { name = "Karl", graph_id = "I3", visible_from = gate(2, 0), aliases = { "the Old One", "the Fox" }, gender = "homme",
                    alias_visible_from = { ["the fox"] = gate(4, 0.25) }, states = { state(4, 0.8, "Karl is unmasked.", "spy"), state(2, 0, "Karl, a guest.", "guest") },
                    birth_place = "Port", rich_from = { birth_place = gate(4, 0.5) }, quotes = { "Never again." },
                    pending_rich = { { gate = { chapter_index = 5, page_hint = 50, chapter_end_page = 50 }, src = { death_date = "1320", mental_traits = { "sly", "calm" } } } } },
            },
            locations = { { name = "Port", lat = 1.5, lon = -2, description = "A harbour.", visible_from = gate(1, 0), aliases = {}, geo_status = "ok" } },
            terms = {}, historical_figures = {},
            timeline = { { chapter = "Part 2", chapter_index = 2, chapter_pct = 0.1, event = "A guest comes.", page = 20, end_page = 30, place = "Port" } },
            chapter_narratives = { ["Part 2_20"] = { chapter_index = 2, chapter_title = "Part 2", event = "A guest comes.", note = "at night",
                moments = { { at = "1310", label = "Arrival", summary = "Karl knocks.", place = "Port", characters = { "the Fox", "A stranger" } } } } },
            entity_merges = { { category = "characters", keep = "Clara", name = "Clara", removed = "The innkeeper", aliases = {},
                entity = { name = "The innkeeper", aliases = {}, description = "Runs an inn.", visible_from = gate(1, 0) } } },
            deleted_entities = { { name = "Ghost", category = "characters", aliases = {}, entity = { name = "Ghost", description = "Not real.", visible_from = gate(1, 0) } } },
        } },
        { data = { title = "One", author = "Nobody", series_index = 1,
            characters = {
                { name = "Clara", graph_id = "I1", visible_from = gate(1, 0), description = "Clara keeps the inn.", aliases = {}, states = { state(1, 0, "Clara keeps the inn.", "innkeeper") } },
                { name = "Hugo", graph_id = "I2", description = "Hugo, a sailor.", aliases = {}, history = { { chapter = "Part 1", page = 15, description = "Hugo, a sailor." } } },
            },
            locations = {}, terms = { { name = "League", definition = "A measure of road.", category = "Measure", aliases = {} } }, timeline = {},
        } },
    }
end

describe("xray_store_import", function()
    local store, report, books
    before_each(function()
        store = Store.open(":memory:", { SQ3 = SQ3 })
        report = Import.run(store, volumes(), { series = "saga", graph = { people = { I1 = { sex = "F" }, I2 = {}, I3 = { sex = "M" } } } })
        books = report.stories
    end)
    after_each(function() store:close() end)
    local function at(volume, chapter, share) return View.new(store, { story = books[volume], chapter = chapter, at = share or 1 }) end
    local function who(view, name)
        for _, id in ipairs(view:entities()) do for _, one in ipairs(view:names(id)) do if one == name then return id end end end
    end

    it("places every field and says so", function()
        assert.is_nil(next(report.unplaced))
        local data = volumes()
        data[1].data.characters[1].favourite_colour = "blue"
        data[1].data.timeline[1].weather = "rain"
        local other = Store.open(":memory:", { SQ3 = SQ3 })
        local unplaced = Import.run(other, data, { series = "saga" }).unplaced
        other:close()
        assert.are.equal(1, unplaced["characters.favourite_colour"])
        assert.are.equal(1, unplaced["timeline.weather"])
    end)

    it("makes one entity of a person met in two volumes, with one text for each", function()
        local view = at(2, 5)
        local clara = who(view, "Clara")
        local texts = view:factByStory(clara, "description")
        assert.are.equal("Clara keeps the inn; since the flood, alone.", texts[1].value)
        assert.are.equal("Clara keeps the inn.", texts[2].value)
        assert.are.equal("proof of Clara keeps the inn.", texts[2].row.passage)
        assert.are.equal("F", view:fact(clara, "sex"))
        assert.are.equal("Clara keeps the inn.", at(1, 1):fact(clara, "description"))
    end)

    it("reads the earlier volume in place of its copy, and keeps what the copy learnt", function()
        assert.are.equal(1, report.left_out.copy_of_an_earlier_volume)
        local view = at(2, 1, 0)
        assert.are.equal("Hugo, a sailor.", view:fact(who(view, "Hugo"), "description"))
        assert.are.equal(1, report.notes.name_learnt_by_a_copy)
        assert.is_not_nil(who(at(2, 5), "the Bear"))
        assert.is_nil(who(at(1, 5), "the Bear"))
    end)

    it("keeps every place: sheet, name, state, detail, and what still waits", function()
        assert.is_nil(who(at(2, 1), "Karl"))
        local karl = who(at(2, 2), "Karl")
        assert.are.equal("Karl, a guest.", at(2, 2):fact(karl, "description"))
        assert.are.equal("guest", at(2, 4, 0.7):fact(karl, "role"))
        assert.are.equal("spy", at(2, 4, 0.8):fact(karl, "role"))
        assert.are.equal(2, #at(2, 4, 0.2):names(karl))
        assert.are.equal(3, #at(2, 4, 0.3):names(karl))
        assert.is_nil((at(2, 4, 0.4):fact(karl, "birth_place")))
        assert.are.equal("Port", at(2, 4, 0.5):fact(karl, "birth_place"))
        assert.is_nil((at(2, 5, 0.9):fact(karl, "death_date")))
        assert.are.equal("1320", at(2, 5, 1):fact(karl, "death_date"))
        assert.are.equal("sly; calm", at(2, 5, 1):fact(karl, "mental_traits"))
        assert.are.equal("Never again.", at(2, 5):facts(karl, "quote")[1].value)
        assert.are.equal("homme", at(2, 5):fact(karl, "gender"))
        assert.are.equal("M", at(2, 5):fact(karl, "sex"))
    end)

    it("lets the reader's corrections win, from their page", function()
        local clara = who(at(2, 5), "Clara")
        assert.are.equal("innkeeper", at(2, 2):fact(clara, "role"))
        assert.are.equal("smuggler", at(2, 3):fact(clara, "role"))
        assert.are.equal("1290", at(2, 1):fact(clara, "birth_date"))
    end)

    it("takes for the last chapter what has no place, late rather than early", function()
        assert.are.equal(1, report.notes.without_position)
        assert.is_nil(who(at(1, 1, 0.9), "League"))
        assert.is_not_nil(who(at(1, 1, 1), "League"))
    end)

    it("brings a merge as a link that can be undone", function()
        local view = at(2, 5)
        assert.are.equal(who(view, "Clara"), who(view, "The innkeeper"))
        local link
        for _, row in ipairs(store:find("link")) do if row.kind == "same" then link = row end end
        local undone = {}
        for _, column in ipairs({ "kind", "from_id", "to_id", "source", "known_story", "known_chapter", "known_at" }) do undone[column] = link[column] end
        undone.nature = "not"
        store:add("link", undone, { link.id })
        view = at(2, 5)
        assert.are_not.equal(who(view, "Clara"), who(view, "The innkeeper"))
        assert.are.equal("Runs an inn.", view:fact(who(view, "The innkeeper"), "description"))
    end)

    it("leaves deleted entries deleted, but there", function()
        assert.is_nil(who(at(2, 5), "Ghost"))
        assert.are.equal("deleted", store:find("decision")[1].kind)
    end)

    it("joins an event and its frieze, and recognises who is named", function()
        local view = at(2, 5)
        assert.are.equal(0, #at(2, 1):events())
        local event = view:events()[1]
        assert.are.equal("at night", event.note)
        local moment = view:partsOf(event.id)[1]
        assert.are.equal("Karl knocks.", moment.summary)
        assert.are.equal("Karl", view:nameOf(view:tookPart(moment.id, "who")[1]))
        assert.are.equal("the Fox, A stranger", table.concat(view:saidIn(moment.id, "who"), ", "))
        assert.are.equal("Port", view:nameOf(view:tookPart(moment.id, "where")[1]))
    end)

    it("never takes a default for a place", function()
        local data = volumes()
        local people, told = data[1].data.characters, data[1].data.timeline
        -- 0 without the limits of the chapter: the page says "half-way"
        people[#people + 1] = { name = "Nora", aliases = {}, states = { { chapter_index = 2, chapter_pct = 0, page_hint = 25, description = "Nora arrives." } } }
        -- no page either: the end of the chapter
        people[#people + 1] = { name = "Otto", aliases = {}, states = { { chapter_index = 2, chapter_pct = 0, page_hint = 700, description = "Otto too." } } }
        -- seen first, described later: it waits, as there is nothing to show
        people[#people + 1] = { name = "Paula", aliases = {}, visible_from = gate(1, 0), states = { state(3, 0.5, "Paula speaks.", "nurse") } }
        -- a summary tells the whole chapter
        told[#told + 1] = { chapter = "Part 3", chapter_index = 3, page = 30, event = "All is told." }
        -- put aside by a rebuild, with no correction by the reader
        people[3].ai_hidden = { states = { state(3, 0, "Karl, a wrong text.", "guest") } }
        local other = Store.open(":memory:", { SQ3 = SQ3 })
        local two = Import.run(other, data, { series = "saga" }).stories[2]
        local function seen(chapter, share) return View.new(other, { story = two, chapter = chapter, at = share }) end
        assert.is_nil(who(seen(2, 0.4), "Nora"))
        assert.is_not_nil(who(seen(2, 0.5), "Nora"))
        assert.is_nil(who(seen(2, 0.9), "Otto"))
        assert.is_not_nil(who(seen(2, 1), "Otto"))
        assert.is_nil(who(seen(3, 0.4), "Paula"))
        assert.is_not_nil(who(seen(3, 0.5), "Paula"))
        assert.are.equal(1, #seen(3, 0.9):events())
        assert.are.equal(2, #seen(3, 1):events())
        assert.are.equal("Karl, a guest.", seen(3, 1):fact(who(seen(3, 1), "Karl"), "description"))
        other:close()
    end)

    it("changes nothing in what it was given", function()
        local given, json = volumes(), require("json")
        local before = json.encode(given[1].data.characters[3])
        local other = Store.open(":memory:", { SQ3 = SQ3 })
        Import.run(other, given, { series = "saga" })
        other:close()
        assert.are.equal(before, json.encode(given[1].data.characters[3]))
    end)

    it("brings a book once, and nothing at all when something fails", function()
        local rows = #store:find("fact")
        assert.is_false(pcall(Import.run, store, volumes(), { series = "saga" }))
        assert.are.equal(rows, #store:find("fact"))
        local other, broken = Store.open(":memory:", { SQ3 = SQ3 }), volumes()
        broken[1].data.timeline[1].chapter = {}
        assert.is_false(pcall(Import.run, other, broken, { series = "saga" }))
        assert.are.equal(0, #other:find("fact"))
        assert.are.equal(0, #other:find("book"))
        other:close()
    end)
end)
