require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local json = require("json")
local Rows = require("xray_companion_rows")
local Library = require("xray_library")
local Schema = require("xray_store_schema")

if not SQ3.available then
    describe("rows for the website", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

-- A server that does what docs/sync-rows.md asks
local function website()
    local site = { rows = {}, current = nil, requests = 0, most = 0 }
    function site:held()
        local best = {}
        for _, rows in pairs(self.rows) do
            for _, row in pairs(rows) do
                if not best[row.made_on] or best[row.made_on].number < row.number then best[row.made_on] = { device = row.made_on, number = row.number, made_at = row.made_at } end
            end
        end
        local out = {}
        for _, one in pairs(best) do out[#out + 1] = one end
        return out
    end
    function site:answer(method, body)
        self.requests = self.requests + 1
        if self.broken and self.requests == self.broken then return nil, "no network" end
        if self.old then return 404, "" end
        if method == "GET" then return 200, json.encode({ format = 1, schema = self.schema or Schema.VERSION, held = self:held() }) end
        local part = json.decode(body)
        if part.part == 1 then self.waiting = { id = part.transfer, parts = {} } end
        if not self.waiting or self.waiting.id ~= part.transfer or #self.waiting.parts ~= part.part - 1 then return 409, "{}" end
        table.insert(self.waiting.parts, part)
        if not part.last then return 200, '{"ok":true}' end
        for _, device in ipairs(part.restart) do
            for _, rows in pairs(self.rows) do for id, row in pairs(rows) do if row.made_on == device then rows[id] = nil end end end
        end
        local got = {}
        for _, one in ipairs(self.waiting.parts) do
            for _, tbl in pairs(one.rows) do for _, values in ipairs(tbl.rows) do got[values[2]] = (got[values[2]] or 0) + 1 end end
        end
        for device, count in pairs(part.count) do if (got[device] or 0) ~= count then return 409, "{}" end end
        self.from = part.from
        for _, one in ipairs(self.waiting.parts) do
            self.current = one.current or self.current
            for name, tbl in pairs(one.rows) do
                self.rows[name] = self.rows[name] or {}
                self.most = math.max(self.most, #tbl.rows)
                for _, values in ipairs(tbl.rows) do
                    local row = {}
                    for i, column in ipairs(tbl.columns) do if values[i] ~= json.null then row[column] = values[i] end end
                    self.rows[name][row.id] = row
                end
            end
        end
        self.waiting = nil
        return 200, '{"ok":true}'
    end
    return site
end

describe("rows for the website", function()
    local file, plugin, site, UIManager, schedule, person
    before_each(function()
        file = os.tmpname():gsub("\\", "/") .. ".sqlite3"
        Library.options = { SQ3 = SQ3, path = file, wal = false }
        site = website()
        UIManager = require("ui/uimanager")
        schedule = UIManager.scheduleIn
        local waiting = {}
        UIManager.scheduleIn = function(_, _, work) waiting[#waiting + 1] = work end
        plugin = setmetatable({ log = function() end, companionConfigured = function() return true end,
            companionSettings = function() return { url = "http://site/", token = "t" } end }, { __index = Rows })
        plugin.httpRequestAsync = function(_, method, url, body, _, callback)
            assert.equals("http://site/api/live/rows", url)
            callback(site:answer(method, body))
        end
        plugin.send = function(self)
            local ok, what
            self:sendCompanionRows(function(a, b) ok, what = a, b end)
            while #waiting > 0 do table.remove(waiting, 1)() end
            return ok, what
        end
        Rows.ROWS_IN_A_PART = 7
        Library.with(function(store)
            store:put("book", { id = "b", title = 'A "title"\n\\ é' })
            store:put("story", { id = "b#1", book_id = "b", number = 1 })
            person = store:add("entity", { scope_kind = "story", scope_id = "b#1" })
            store:put("housekeeping", { owner = person, key = "person", value = "I1" })
            store:put("housekeeping", { owner = "b", key = "path", value = "/private/book.epub" })
            for i = 1, 20 do
                store:add("fact", { entity_id = person, field = "role", value = "r" .. i .. ' "é\n\\\1', source = "ai", known_story = "b#1", known_chapter = i, known_at = 0.1 })
            end
            store:add("name", { entity_id = person, text = "Hugo", key = "hugo", kind = "main", source = "ai", known_story = "b#1", known_chapter = 1, known_at = 0 })
        end)
    end)
    after_each(function()
        UIManager.scheduleIn = schedule
        Rows.ROWS_IN_A_PART = 1000
        Library.options = {}
        for _, suffix in ipairs({ "", "-journal", "-wal", "-shm" }) do os.remove(file .. suffix) end
    end)

    local function add(text)
        return Library.with(function(store)
            return store:add("fact", { entity_id = person, field = "role", value = text, source = "ai", known_story = "b#1", known_chapter = 30, known_at = 0 })
        end)
    end
    -- Every row of the tablet is on the server, column by column, and no other
    local function same()
        return Library.with(function(store)
            for _, tbl in ipairs(Schema.tables) do
                if tbl.rows == "added" then
                    local there = 0
                    for _ in pairs(site.rows[tbl.name] or {}) do there = there + 1 end
                    local here = store:find(tbl.name)
                    if #here ~= there then return tbl.name .. ": " .. #here .. " here, " .. there .. " there" end
                    for _, row in ipairs(here) do
                        for _, column in ipairs(tbl.names) do
                            local value = site.rows[tbl.name][row.id][column]
                            if column == "key" then if value ~= nil then return "the key was sent" end
                            elseif value ~= row[column] then return tbl.name .. "." .. column .. " differs" end
                        end
                    end
                end
            end
            return "same"
        end)
    end

    it("sends everything once, in parts, then only what is new", function()
        local ok, count = plugin:send()
        assert.is_true(ok)
        assert.equals(22, count)
        assert.equals("same", same())
        assert.equals(7, site.most)
        assert.equals(1 + 4, site.requests)
        add("new")
        ok, count = plugin:send()
        assert.is_true(ok)
        assert.equals(1, count)
        assert.equals("same", same())
        ok, count = plugin:send()
        assert.equals(0, count)
    end)

    it("sends the present state whole, without what is private", function()
        plugin:send()
        assert.equals('A "title"\n\\ é', site.current.book.rows[1][2])
        assert.equals(1, #site.current.housekeeping.rows)
        assert.equals("I1", site.current.housekeeping.rows[1][3])
        assert.is_nil(json.encode(site.current):find("private", 1, true))
    end)

    it("writes nothing on the server when it breaks in the middle, and starts again", function()
        site.broken = 4
        assert.is_false((plugin:send()))
        assert.equals(0, #site:held())
        assert.is_true((plugin:send()))
        assert.equals("same", same())
    end)

    it("starts from nothing when an old copy was put back here", function()
        add("lost later")
        plugin:send()
        local id
        Library.with(function(store)
            -- As if the library had been put back, and had gone on: the same number, another row
            id = store.device .. ":" .. store:find("device", { id = store.device })[1].received
            store:write(function() store:_run('UPDATE "fact" SET "made_at"=5, "value"=? WHERE "id"=?', { "another", id }, 2) end)
        end)
        assert.is_true((plugin:send()))
        assert.equals("same", same())
        assert.equals("another", site.rows.fact[id].value)
    end)

    it("starts from nothing when the copy put back is older than what the server holds", function()
        local copy = Library.with(function(store) store:dailyCopy(true) return true end)
        assert.is_true(copy)
        for i = 1, 9 do add("later " .. i) end
        assert.is_true((plugin:send()))
        os.remove(file)
        assert(os.rename(file .. ".day", file))
        assert.is_true((plugin:send()))
        assert.equals("same", same())
    end)

    it("tells the present state in one part when there is no new row", function()
        plugin:send()
        Library.with(function(store) store:put("book", { id = "b", title = "Renamed" }) end)
        site.requests = 0
        assert.is_true((plugin:send()))
        assert.equals(2, site.requests)
        assert.equals("Renamed", site.current.book.rows[1][2])
        assert.equals(Library.with(function(store) return store.device end), site.from)
    end)

    it("looks once at the first contact, and again later when it failed", function()
        site.broken = 1
        plugin:companionRowsOnContact()
        plugin:companionRowsOnContact()
        assert.equals(1, site.requests)
        plugin._companion_rows_tried = os.time() - Rows.ROWS_RETRY
        plugin.sendCompanionRows, plugin.count = function(self) self.count = self.count + 1; self._companion_rows_told = true end, 0
        plugin:companionRowsOnContact()
        plugin._companion_rows_tried = 0
        plugin:companionRowsOnContact()
        assert.equals(1, plugin.count)
        plugin:companionRowsOnContact('{"ok":true,"rows_waiting":false}')
        assert.equals(1, plugin.count)
        plugin:companionRowsOnContact('{"ok":true,"rows_waiting":true}')
        assert.equals(2, plugin.count)
    end)

    it("takes the place of a library made again under another name", function()
        plugin:send()
        for _, rows in pairs(site.rows) do for _, row in pairs(rows) do row.made_on = "older" end end
        assert.is_true((plugin:send()))
        assert.equals("same", same())
        assert.equals(1, #site:held())
    end)

    it("leaves a server alone that does not know rows, or knows others", function()
        site.old = true
        plugin:send()
        plugin:send()
        assert.equals(1, site.requests)
        plugin._companion_rows_unknown, site.old, site.schema = nil, nil, 99
        assert.is_false((plugin:send()))
        assert.equals(2, site.requests)
    end)
end)
