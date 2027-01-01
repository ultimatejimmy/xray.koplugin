require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local json = require("json")
local Rows = require("xray_companion_rows")
local Library = require("xray_library")
local Schema = require("xray_store_schema")
local Store = require("xray_store")
local View = require("xray_view")

if not SQ3.available then
    describe("rows in both directions", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

local BOOK = "/books/one.epub"
local function person(name, text)
    local place = { chapter_index = 1, chapter_pct = 0, page_hint = 200, ch_start_page = 200, ch_end_page = 299 }
    local state = { chapter_index = 1, chapter_pct = 0, page_hint = 200, ch_start_page = 200, ch_end_page = 299, description = text, role = "guest" }
    return { name = name, aliases = {}, visible_from = place, states = { state } }
end

-- The website: a library of its own, that does what docs/sync-both-ways.md asks
local function website(file)
    local site = { store = Store.open(file, { SQ3 = SQ3 }), requests = 0 }
    local store = site.store
    local function tables_after(after, only)
        local plan = Rows.rowsPlan(store, {})
        for device, last in pairs(plan.upto) do
            plan.after[device] = after[device] or 0
            if only and device ~= only then plan.upto[device] = nil end
        end
        local text = Rows.rowsPart(store, plan, nil, 1e6)
        return json.decode(text), plan.upto
    end
    function site:answer(method, url, body)
        self.requests = self.requests + 1
        if self.lost == self.requests then self:reply(method, url, body) return nil, "lost" end
        return self:reply(method, url, body)
    end
    function site:reply(method, url, body)
        if method == "GET" then
            local held = {}
            for device, last in pairs(Rows.rowsPlan(store, {}).upto) do
                local at
                for _, tbl in ipairs(Schema.tables) do
                    local row = tbl.rows == "added" and store:find(tbl.name, { id = device .. ":" .. last })[1]
                    at = row and row.made_at or at
                end
                if device ~= store.device then held[#held + 1] = { device = device, number = last, made_at = at } end
            end
            return 200, json.encode({ format = 1, schema = Schema.VERSION, held = held, own = store.device })
        end
        local sent = json.decode(body)
        if url:find("/news$") then
            local after = {}
            for _, one in ipairs(sent.held) do after[one.device] = one.number end
            local rows, upto = tables_after(after, store.device)
            local count = {}
            for _, tbl in pairs(rows) do for _, values in ipairs(tbl.rows) do count[values[2]] = (count[values[2]] or 0) + 1 end end
            if self.short then count[store.device] = (count[store.device] or 0) + 1 end
            return 200, json.encode({ format = 1, schema = Schema.VERSION, rows = rows, upto = upto, count = count, own = store.device })
        end
        self.restart, self.has = #sent.restart, sent.has and sent.has[store.device]
        for _, field in ipairs({ "after", "upto", "count" }) do assert(not sent[field][store.device], "own rows sent back") end
        local rows = Rows.rowsOf(sent.rows)
        store:write(function()
            for _, tbl in ipairs(Schema.tables) do
                for _, row in ipairs(rows[tbl.name] or {}) do
                    if tbl.name == "name" then row.key = row.text:lower() end
                    if row.made_on ~= store.device then store:take(tbl.name, row) end
                end
            end
            for name, tbl in pairs(sent.current or {}) do
                for _, values in ipairs(tbl.rows) do
                    local row = {}
                    for i, column in ipairs(tbl.columns) do if values[i] ~= json.null then row[column] = values[i] end end
                    store:put(name, row)
                end
            end
        end)
        return 200, '{"ok":true}'
    end
    return site
end

describe("rows in both directions", function()
    local file, plugin, site, UIManager, schedule, hugo, story
    before_each(function()
        file = os.tmpname():gsub("\\", "/")
        Library.options = { SQ3 = SQ3, path = file .. ".sqlite3", wal = false }
        for path in pairs(Library.sessions) do Library.sessions[path] = nil end
        local Volumes, Cache = require("xray_volume_store"), require("xray_cachemanager")
        plugin = { before = { Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile } }
        Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile = function() end, function() return {} end, function() end
        site = website(file .. ".site.sqlite3")
        UIManager = require("ui/uimanager")
        schedule = UIManager.scheduleIn
        local waiting = {}
        UIManager.scheduleIn = function(_, _, work) waiting[#waiting + 1] = work end
        setmetatable(plugin, { __index = Rows })
        plugin.log = function() end
        plugin.companionConfigured = function() return true end
        plugin.companionSettings = function() return { url = "http://site", token = "t" } end
        plugin.showTakenRows = function(self) self.shown = (self.shown or 0) + 1 end
        plugin.httpRequestAsync = function(_, method, url, body, _, callback) callback(site:answer(method, url, body)) end
        plugin.sync = function(self)
            local ok, what
            self:sendCompanionRows(function(a, b) ok, what = a, b end)
            while #waiting > 0 do table.remove(waiting, 1)() end
            return ok, what
        end
        assert.is_true((Library.save(BOOK, { title = "One", author = "N", chapters_fetched = { a = true }, characters = { person("Hugo", "A guest."), person("Nora", "A nurse.") },
            locations = {}, terms = {}, historical_figures = {}, timeline = {} })))
        assert.is_true((plugin:sync()))
        local name = site.store:find("name", { text = "Hugo" })[1]
        hugo, story = name.entity_id, name.known_story
    end)
    after_each(function()
        UIManager.scheduleIn = schedule
        local Volumes, Cache = require("xray_volume_store"), require("xray_cachemanager")
        Volumes.loadFile, Volumes.filesOfSeries, Cache.oldFile = plugin.before[1], plugin.before[2], plugin.before[3]
        site.store:close()
        Library.options = {}
        for _, middle in ipairs({ ".sqlite3", ".site.sqlite3" }) do
            for _, suffix in ipairs({ "", "-journal", "-wal", "-shm", ".day", ".day2" }) do os.remove(file .. middle .. suffix) end
        end
    end)

    local function said(store, field, value, replaced)
        return store:add("fact", { entity_id = hugo, field = field, value = value, source = "reader", known_story = story, known_chapter = 1, known_at = 0 }, replaced)
    end
    local function rows_of(store)
        local out = {}
        for _, tbl in ipairs(Schema.tables) do
            if tbl.rows == "added" then
                for _, row in ipairs(store:find(tbl.name)) do
                    local values = {}
                    for i, column in ipairs(tbl.names) do values[i] = column == "key" and "" or tostring(row[column]) end
                    out[#out + 1] = tbl.name .. "|" .. table.concat(values, "|")
                end
            end
        end
        table.sort(out)
        return table.concat(out, "\n")
    end
    local function here() return Library.with(rows_of) end
    local function hugos() for _, item in ipairs(Library.load(BOOK).characters) do if item.entity_id == hugo then return item end end end

    it("brings a change made on the website to the sheets of the tablet, once", function()
        local old = site.store:find("fact", { entity_id = hugo, field = "role" })[1]
        said(site.store, "occupation", "Notary")
        said(site.store, "role", "host", { old.id })
        site.store:add("name", { entity_id = hugo, text = "ŒIL", kind = "alias", key = "", source = "reader", known_story = story, known_chapter = 1, known_at = 0 })
        assert.is_true((plugin:sync()))
        assert.equals(1, plugin.shown)
        assert.equals("Notary", hugos().user_edits[1].fields.occupation)
        assert.equals("ŒIL", hugos().aliases[1])
        assert.equals("œil", Library.with(function(store) return store:find("name", { text = "ŒIL" })[1].key end))
        assert.equals(rows_of(site.store), here())
        assert.equals(4, site.has) -- three rows, and what the second one replaces
        assert.is_true((plugin:sync()))
        assert.equals(1, plugin.shown) -- nothing new, nothing read again
        -- and saving the sheets as they are writes nothing of it a second time
        Library.save(BOOK, Library.load(BOOK))
        assert.equals(rows_of(site.store), here())
    end)

    it("takes nothing at all when the answer is not whole", function()
        said(site.store, "occupation", "Notary")
        local before = here()
        site.short = true
        assert.is_false((plugin:sync()))
        assert.equals(before, here())
        site.short = nil
        assert.is_true((plugin:sync()))
        assert.equals(rows_of(site.store), here())
    end)

    it("refuses rows that claim to be its own, or have no identity", function()
        local own = Library.with(function(store) return store.device end)
        for _, row in ipairs({ { id = own .. ":9999", made_on = own, number = 9999 }, { id = "x:2", made_on = "x", number = 3 } }) do
            row.made_at, row.new_id, row.old_id = 1, "a", "b"
            local before = here()
            assert.is_nil((Library.take({ replaces = { row } })))
            assert.equals(before, here())
        end
    end)

    it("goes on after the reader put a copy of the library back", function()
        Library.with(function(store) store:dailyCopy(true) end)
        local old_name = Library.with(function(store) return store.device end)
        Library.with(function(store) said(store, "quote", "Said after the copy") end)
        assert.is_true((plugin:sync()))
        said(site.store, "occupation", "Notary")
        local copies = Library.copies()
        assert.equals(1, #copies)
        assert.equals(2, copies[1].people)
        assert.is_true((Library.putBack(copies[1])))

        -- What the screens still hold belongs to the other library: it is not written in this one
        local before = here()
        assert.is_nil(before:find("Said after the copy", 1, true))
        assert.is_true((Library.save(BOOK, { title = "Other", characters = { person("Zed", "Nobody.") } })))
        assert.equals(before, here())
        Library.sealed = nil

        -- New rows never take a number that the website knows for another
        assert.is_false(old_name == Library.with(function(store) return store.device end))
        Library.with(function(store) said(store, "quote", "Said since") end)
        assert.is_true((plugin:sync()))
        assert.equals(1, site.restart) -- the website forgets the rows of the old name, and takes those of the copy
        assert.is_not_nil(rows_of(site.store):find("Said since", 1, true))
        assert.equals("Notary", hugos().user_edits[1].fields.occupation)

        -- And back again to what was there before
        for _, copy in ipairs(Library.copies()) do if copy.before then assert.is_true((Library.putBack(copy))) break end end
        Library.sealed = nil
        assert.is_not_nil(here():find("Said after the copy", 1, true))
        os.remove(file .. ".sqlite3.before")
    end)

    it("changes nothing when the copy cannot be read", function()
        local before = here()
        local bad = io.open(file .. ".sqlite3.day", "wb")
        bad:write("not a library")
        bad:close()
        assert.equals(0, #Library.copies())
        local done = Library.putBack({ file = file .. ".sqlite3.day" })
        assert.is_falsy(done)
        assert.is_nil(Library.sealed)
        assert.equals(before, here())
    end)

    it("goes on after an old copy was put back on the tablet", function()
        Library.with(function(store) store:dailyCopy(true) end)
        said(site.store, "occupation", "Notary")
        Library.with(function(store) said(store, "quote", "Lost with the file") end)
        plugin:sync()
        os.remove(file .. ".sqlite3")
        assert(os.rename(file .. ".sqlite3.day", file .. ".sqlite3"))
        for path in pairs(Library.sessions) do Library.sessions[path] = nil end
        assert.is_true((plugin:sync()))
        assert.equals(1, site.restart) -- the rows of the tablet, never those of the website
        assert.equals("Notary", hugos().user_edits[1].fields.occupation)
    end)

    it("ends with the same rows and the same view after changes at random, lost answers included", function()
        local seed = tonumber(os.getenv("XRAY_SEED") or 11)
        local function random(n) seed = (seed * 16807) % 2147483647 return seed % n + 1 end
        local fields, count = { "role", "birth_place", "occupation", "quote" }, 0
        for step = 1, 300 do
            local field = fields[random(#fields)]
            local function change(store)
                local live = View.new(store, { story = story, chapter = 1, at = 1 }):facts(hugo, field)
                local kind = random(4)
                if kind == 1 and live[1] then
                    store:add("decision", { kind = "withdrawn", subject = live[1].id, known_story = story, known_chapter = 1, known_at = 0 })
                else said(store, field, "v" .. step, kind > 2 and live[1] and { live[1].id } or nil) end
            end
            if random(2) == 1 then change(site.store) else Library.with(change) end
            if random(12) == 1 then
                if random(3) == 1 then site.lost = site.requests + random(3) end
                plugin:sync()
                count = count + 1
            end
        end
        site.lost = nil
        assert.is_true((plugin:sync()))
        assert.is_true(count > 10)
        assert.equals(rows_of(site.store), here())
        local function shows(store)
            local view, out = View.new(store, { story = story, chapter = 1, at = 1 }), {}
            for i, field in ipairs(fields) do out[i] = tostring(view:fact(hugo, field)) end
            return table.concat(out, "|")
        end
        assert.equals(shows(site.store), Library.with(shows))
    end)
end)
