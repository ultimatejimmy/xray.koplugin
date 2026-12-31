require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store = require("xray_store")
local Schema = require("xray_store_schema")

local folder = (os.getenv("TEMP") or "/tmp"):gsub("\\", "/")
local path = folder .. "/xray_store_spec.sqlite3"
local clock = 1000000

local function clean()
    for _, suffix in ipairs({ "", "-wal", "-shm", "-journal", ".day", ".day2", ".day.tmp" }) do os.remove(path .. suffix) end
end
local function open(more)
    local options = { SQ3 = SQ3, now = function() return clock end }
    for k, v in pairs(more or {}) do options[k] = v end
    return Store.open(path, options)
end
local function fact(value, more)
    local row = { entity_id = "e1", field = "role", value = value, source = "ai",
        known_story = "s1", known_chapter = 3, known_at = 0.5 }
    for k, v in pairs(more or {}) do row[k] = v end
    return row
end
local function spoil(what)
    local f = assert(io.open(what, "wb"))
    f:write(string.rep("this is no database ", 400))
    f:close()
end

if not SQ3.available then
    describe("xray_store", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

for _, wal in ipairs({ false, true }) do
describe("xray_store" .. (wal and " (WAL)" or ""), function()
    local store
    before_each(function() clean(); clock = 1000000; store = assert(open({ wal = wal })) end)
    after_each(function() if store then store:close() end; clean() end)
    local function again(more)
        store:close()
        more = more or {}
        more.wal = wal
        local what, aside
        store, what, aside = open(more)
        return what, aside
    end

    it("gives back what was written, whatever the text holds", function()
        local text = "un; deux 'trois' \"quatre\" ?\n-- é ü 漢 ; DROP TABLE fact;"
        local id = store:add("fact", fact(text, { passage = "a;b" }))
        again()
        local row = store:find("fact", { entity_id = "e1" })[1]
        assert.are.equal(text, row.value)
        assert.are.equal("a;b", row.passage)
        assert.are.equal(id, row.id)
        assert.are.equal(3, row.known_chapter)
        assert.are.equal("number", type(row.known_chapter))
        assert.are.equal(0.5, row.known_at)
        assert.is_nil(row.named_as)
    end)

    it("numbers rows without a gap or a repeat, across tables, breaks and restarts", function()
        store:add("fact", fact("a"))
        store:add("entity", { scope_kind = "book", scope_id = "b" })
        pcall(store.write, store, function() store:add("fact", fact("lost")); error("stop") end)
        again()
        local id = store:add("fact", fact("b"))
        assert.are.equal(store.device .. ":3", id)
        assert.are.equal(2, #store:find("fact"))
        assert.are.equal(store.device, store:find("fact")[2].made_on)
    end)

    it("writes all or nothing", function()
        local ok, err = pcall(store.write, store, function()
            store:put("book", { id = "b", title = "T" })
            for i = 1, 50 do store:add("fact", fact("v" .. i)) end
            error("power cut")
        end)
        assert.is_false(ok)
        assert.is_true(tostring(err):find("power cut", 1, true) ~= nil)
        assert.are.equal(0, #store:find("fact"))
        assert.are.equal(0, #store:find("book"))
        store:add("fact", fact("after"))
        assert.are.equal(1, #store:find("fact"))
    end)

    it("loses only the unfinished write when the program is killed", function()
        store:add("fact", fact("kept"))
        store:close()
        store = nil
        local script = folder .. "/xray_store_killed.lua"
        local f = assert(io.open(script, "w"))
        f:write(string.format([[
            package.path = "xray.koplugin/?.lua;" .. package.path
            local store = require("xray_store").open(%q, { SQ3 = dofile("spec/support/sqlite.lua"), wal = %s })
            store:write(function()
                for i = 1, 3000 do
                    store:add("fact", { entity_id = "e1", field = "role", value = string.rep("x", 900), source = "ai",
                        known_story = "s1", known_chapter = 1, known_at = 0 })
                end
                os.exit(9)
            end)
        ]], path, tostring(wal)))
        f:close()
        local code = os.execute('luajit "' .. script .. '"')
        assert.is_true(code == 9 or code == 9 * 256)
        os.remove(script)
        store = assert(open({ wal = wal }))
        assert.are.equal(1, #store:find("fact"))
        assert.are.equal("ok", store.conn:rowexec("PRAGMA quick_check(1)"))
        assert.are.equal(store.device .. ":2", store:add("fact", fact("next")))
    end)

    it("refuses a row without a position, an unknown source or a column that does not exist", function()
        for _, missing in ipairs({ "known_story", "known_chapter", "known_at" }) do
            local row = fact("x")
            row[missing] = nil
            assert.is_false(pcall(store.add, store, "fact", row))
        end
        assert.is_false(pcall(store.add, store, "fact", fact("x", { known_at = 40 })))
        assert.is_false(pcall(store.add, store, "fact", fact("x", { source = "somebody" })))
        assert.is_false(pcall(store.add, store, "fact", fact("x", { colour = "blue" })))
        assert.are.equal(0, #store:find("fact"))
    end)

    it("asks for a position in every table that tells the story", function()
        for _, name in ipairs({ "name", "fact", "link", "event", "event_entity", "decision" }) do
            assert.is_true(Schema.by_name[name].has.known_story)
        end
    end)

    it("adds rows of the story and never changes them", function()
        local old = store:add("fact", fact("valet"))
        local new = store:add("fact", fact("butler", { known_chapter = 9 }), { old })
        assert.are.equal(2, #store:find("fact"))
        local link = store:find("replaces")[1]
        assert.are.equal(new, link.new_id)
        assert.are.equal(old, link.old_id)
        assert.is_false(pcall(store.put, store, "fact", fact("x")))
        assert.is_false(pcall(store.remove, store, "fact", { id = old }))
        assert.is_false(pcall(store.add, store, "book", { id = "b", title = "T" }))
    end)

    it("keeps one row for what only has a present state", function()
        store:put("reading", { story_id = "s1", chapter = 3, at = 0.2 })
        store:put("reading", { story_id = "s1", chapter = 4, at = 0 })
        assert.are.equal(1, #store:find("reading"))
        assert.are.equal(4, store:find("reading", { story_id = "s1" })[1].chapter)
        store:put("housekeeping", { owner = "b", key = "k", value = "v" })
        assert.is_false(pcall(store.remove, store, "housekeeping", { owner = "b" }))
        store:remove("housekeeping", { owner = "b", key = "k" })
        assert.are.equal(0, #store:find("housekeeping", { owner = "b" }))
    end)

    it("copies itself once a day and keeps the copy before", function()
        store:add("fact", fact("one"))
        assert.is_true(store:dailyCopy())
        assert.is_false(store:dailyCopy())
        clock = clock + 90000
        store:add("fact", fact("two"))
        assert.is_true(store:dailyCopy())
        clock = clock - 500000
        assert.is_true(store:dailyCopy())
        for _, suffix in ipairs({ ".day", ".day2" }) do
            local f = io.open(path .. suffix)
            assert.is_not_nil(f)
            f:close()
        end
    end)

    it("comes back from the last copy when the file is damaged, under a new device name", function()
        store:add("fact", fact("saved"))
        store:dailyCopy()
        local before = store.device
        store:add("fact", fact("written after the copy"))
        store:close()
        spoil(path)
        local what, aside = again()
        assert.are.equal("restored", what)
        assert.are.equal(1, #store:find("fact"))
        assert.are_not.equal(before, store.device)
        assert.are.equal(store.device .. ":1", store:add("fact", fact("new")))
        local kept = io.open(aside, "rb")
        assert.is_not_nil(kept)
        kept:close()
        os.remove(aside)
    end)

    it("takes the older copy when the last one is damaged too, and starts empty without any", function()
        store:add("fact", fact("old"))
        store:dailyCopy()
        store:dailyCopy(true)
        store:close()
        spoil(path)
        spoil(path .. ".day")
        local what, aside = again()
        assert.are.equal("restored", what)
        assert.are.equal(1, #store:find("fact"))
        os.remove(aside)
        store:close()
        spoil(path)
        os.remove(path .. ".day")
        os.remove(path .. ".day2")
        what, aside = again()
        assert.are.equal("emptied", what)
        assert.are.equal(0, #store:find("fact"))
        os.remove(aside)
    end)

    it("leaves alone a file made by a newer version", function()
        store:add("fact", fact("future"))
        store.conn:exec("PRAGMA user_version=999")
        store:close()
        local refused, why = open({ wal = wal })
        assert.is_nil(refused)
        assert.is_true(why:find("newer", 1, true) ~= nil)
        local conn = SQ3.open(path)
        assert.are.equal(1, tonumber(conn:rowexec("SELECT count(*) FROM fact")))
        conn:close()
        store = nil
    end)

    it("refuses to be used by a child process", function()
        local id = 1
        again({ pid = function() return id end })
        id = 2
        assert.is_false(pcall(store.find, store, "fact"))
        assert.is_false(pcall(store.add, store, "fact", fact("x")))
        id = 1
        store:add("fact", fact("x"))
    end)
end)
end
