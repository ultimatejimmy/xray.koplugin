require("spec/spec_helper")

describe("Dead or alive at the reader's place", function()
    local Status = require("xray_person_status")
    local SeriesGraph = require("xray_series_graph")
    local Gedcom = require("xray_gedcom")
    local store, graph

    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("saga", "Saga")
    end)

    local function states(...)
        local list = {}
        for _, pair in ipairs({ ... }) do table.insert(list, { chapter_index = pair[1], status = pair[2] }) end
        return list
    end

    -- "alive", "dead", and whether the exported tree says so
    local function at(person, book, chapter)
        local ctx = { book_index = book, chapter_index = chapter, page = 1 }
        local text = Gedcom.write(store:snapshotAt(graph, ctx), {})
        local view = store:resolvePersonAt(person, ctx)
        assert.are.equal(view.status == "dead", text:find("1 DEAT", 1, true) ~= nil)
        return view.status, view
    end

    it("tells no death because of a date only", function()
        local ann = store:upsertCharacter(graph, { name = "Ann Hale", status = "alive", states = states({ 1, "alive" }) }, { book_index = 1 })
        ann.death_date, ann.death_place = "1322", "Harbour"
        local status, view = at(ann, 1, 5)
        assert.are.equal("alive", status)
        assert.is_nil(view.death_date)
        assert.is_nil(view.death_place)
    end)

    it("follows a later volume, from the chapter that tells it", function()
        local tom = store:upsertCharacter(graph, { name = "Tom Hale", status = "alive", visible_from = { chapter_index = 1 }, states = states({ 1, "alive" }) }, { book_index = 1 })
        store:upsertCharacter(graph, { name = "Tom Hale", status = "mort", states = states({ 2, "alive" }, { 11, "mort" }) }, { book_index = 2 })
        store:upsertCharacter(graph, { name = "Tom Hale", status = "alive", states = states({ 1, "alive" }, { 2, "alive" }) }, { book_index = 3 })
        tom.death_date, tom.death_place = "1316-06-05", "Harbour"
        assert.are.equal("alive", (at(tom, 1, 5)))
        local status, view = at(tom, 2, 10)
        assert.are.equal("alive", status)
        assert.is_nil(view.death_date)
        assert.is_nil(view.death_place)
        status, view = at(tom, 2, 12)
        assert.are.equal("dead", status)
        assert.are.equal("1316-06-05", view.death_date)
        assert.are.equal("dead", (at(tom, 3, 1)))
        -- the volume is analysed again and nobody dies in it
        store:upsertCharacter(graph, { name = "Tom Hale", status = "alive", states = states({ 2, "alive" }) }, { book_index = 2 })
        assert.is_nil(tom.died_from)
    end)

    it("does not believe a death the person comes back from", function()
        assert.are.equal(20, Status.deathIn({ status = "dead", states = states({ 7, "deceased" }, { 9, "alive" }, { 15, "alive" }, { 20, "deceased" }) }, 1).chapter_index)
        assert.is_nil(Status.deathIn({ status = "alive", states = states({ 7, "dead" }, { 9, "alive" }, { 15, "alive" }) }, 1))
        assert.are.equal(30, Status.deathIn({ status = "dead", states = states({ 28, "alive" }, { 30, "dead" }, { 31, "alive" }) }, 1).chapter_index)
    end)

    it("waits for the end of the volume when the chapter is not known", function()
        local anna = store:upsertCharacter(graph, { name = "Anna Reed", status = "dead", visible_from = { chapter_index = 1 }, states = states({ 1, "alive" }) }, { book_index = 1 })
        assert.are.equal("alive", (at(anna, 1, 30)))
        assert.are.equal("dead", (at(anna, 2, 1)))
        local king = store:upsertCharacter(graph, { name = "Old King", status = "deceased", visible_from = { chapter_index = 3 } }, { book_index = 1 })
        graph.people[anna.id] = nil
        assert.are.equal("dead", (at(king, 1, 3)))
    end)

    it("lets the reader's own word win", function()
        local tom = store:upsertCharacter(graph, { name = "Tom Hale", status = "dead", states = states({ 1, "dead" }) }, { book_index = 1 })
        require("xray_companion_edits")
        tom.pins = { status = { value = "alive" } }
        local ok, Pins = pcall(require, "xray_person_pins")
        if ok and Pins.set then tom.pins = nil; Pins.set(tom, "status", "alive", { book_index = 1, chapter_index = 1 }) end
        assert.are.equal("alive", (at(tom, 1, 2)))
    end)

    it("does not bury somebody with a namesake of another generation", function()
        local girl = store:upsertCharacter(graph, { name = "Joan Reed", birth_date = "1311" }, { book_index = 2 })
        store:upsertCharacter(graph, { name = "Joan Reed", birth_date = "ABT 1273", status = "dead", states = states({ 4, "dead" }) }, { book_index = 1 })
        assert.is_nil(girl.died_from)
    end)

    it("survives a merge", function()
        local tom = store:upsertCharacter(graph, { name = "Tom Hale" }, { book_index = 1 })
        local twin = store:upsertCharacter(graph, { name = "The Sailor", status = "dead", states = states({ 4, "dead" }) }, { book_index = 1 })
        store:mergePersonInto(graph, tom.id, twin.id)
        assert.are.equal("alive", (at(tom, 1, 3)) or "alive")
        assert.are.equal("dead", (at(tom, 1, 5)))
    end)
end)
