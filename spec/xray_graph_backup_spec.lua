require("spec/spec_helper")

describe("Safety copy of the series graph", function()
    local SeriesGraph, Pins, store, dir, path, original
    local people = { { name = "Anna Reed", aliases = {}, occupation = "Sailor" }, { name = "Tom Reed", aliases = {} }, { name = "Marta Cole", aliases = {} } }

    local function id_of(graph, name) return (store:findPersonByName(graph, name) or {}).id end
    local function links(graph, a, b)
        local out = {}
        for _, link in ipairs(store:linksBetween(graph, id_of(graph, a), id_of(graph, b))) do table.insert(out, link.link) end
        return table.concat(out, ",")
    end
    local function write(file, text)
        local f = io.open(file, "w")
        f:write(text)
        f:close()
    end
    local function feed(graph)
        store:feedFromBook(graph, { characters = people }, { book_index = 1 })
        store:mergeAnalyzedRelations(graph, { relations = {
            { kind = "FAM", type = "parent", from = "Anna Reed", to = "Tom Reed", quote = "x" },
            { kind = "FAM", type = "spouse", from = "Anna Reed", to = "Marta Cole", quote = "x" },
        } }, { book_index = 1, chapter_index = 1, full_book = true })
    end

    before_each(function()
        SeriesGraph, Pins = require("xray_series_graph"), require("xray_person_pins")
        dir = (os.getenv("TEMP") or "/tmp"):gsub("\\", "/") .. "/"
        path = dir .. "xray_backup_test.graph.lua"
        store = SeriesGraph:new()
        store.getGraphPath = function() return path end
        store.ensureDirectory = function() return true end
        for _, suffix in ipairs({ "", ".prev", ".mine", ".mine.old", ".stamp" }) do os.remove(path .. suffix) end
        SeriesGraph._load_mem = nil
        local graph = store:emptyGraph("saga", "Saga")
        feed(graph)
        store:save("saga", graph)
        -- The reader: Tom is Anna's brother, she is a baker, and not married to Marta.
        store:removeRelation(graph, id_of(graph, "Anna Reed"), { role = "spouse", other_id = id_of(graph, "Marta Cole") })
        store:stateRelation(graph, id_of(graph, "Anna Reed"), id_of(graph, "Tom Reed"), { role = "child", other_id = id_of(graph, "Tom Reed") }, function()
            return store:addSibling(graph, id_of(graph, "Anna Reed"), id_of(graph, "Tom Reed"), {})
        end)
        Pins.set(graph.people[id_of(graph, "Anna Reed")], "occupation", "Baker", {})
        store:save("saga", graph)
    end)
    after_each(function()
        for _, suffix in ipairs({ "", ".prev", ".mine", ".mine.old", ".stamp" }) do os.remove(path .. suffix) end
        SeriesGraph._load_mem = nil
    end)

    local function check(graph)
        assert.are.equal("Baker", graph.people[id_of(graph, "Anna Reed")].occupation)
        assert.are.equal("sibling", links(graph, "Anna Reed", "Tom Reed"))
        assert.are.equal("", links(graph, "Anna Reed", "Marta Cole"))
        assert.is_nil(graph.restore_mine)
    end

    it("puts today's corrections on yesterday's copy when the file is damaged", function()
        write(path, "return { people = {")
        local graph = store:load("saga")
        check(graph)
        store:save("saga", graph)
        SeriesGraph._load_mem = nil
        check(store:load("saga"))
    end)

    it("gives a new graph its corrections back while the volumes are fed in", function()
        os.remove(path)
        os.remove(path .. ".prev")
        local graph = store:load("saga")
        assert.is_true(graph.restore_mine)
        assert.is_nil(next(graph.people))
        store:save("saga", graph) -- nobody is there yet: nothing may be lost
        people[1], people[3] = people[3], people[1] -- other ids this time
        feed(graph)
        people[1], people[3] = people[3], people[1]
        graph.restore_final = true
        store:save("saga", graph)
        check(graph)
        feed(graph)
        store:save("saga", graph)
        check(graph)
    end)

    it("says nothing about a series that never had a graph", function()
        for _, suffix in ipairs({ "", ".prev", ".mine" }) do os.remove(path .. suffix) end
        assert.is_nil(store:load("saga"))
    end)

    it("keeps the old file when most people vanish", function()
        local graph = store:load("saga")
        local list = {}
        for i = 1, 30 do table.insert(list, { name = "Person " .. string.char(64 + i) .. " Test" .. i }) end
        store:feedFromBook(graph, { characters = list }, { book_index = 1 })
        store:save("saga", graph)
        local copied
        local utils = require("xray_utils")
        local write_file = utils.atomicWriteFile
        utils.atomicWriteFile = function(self, file, text)
            if file:find("%.%d+%-%d+$") then copied = text return true end
            return write_file(self, file, text)
        end
        graph.people = { I0001 = { id = "I0001", name = "Alone", aliases = {} } }
        store:save("saga", graph)
        utils.atomicWriteFile = write_file
        assert.truthy(copied and copied:find("Test30", 1, true))
    end)
end)
