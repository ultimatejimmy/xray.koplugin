--[[
    xray_store.lua
    The only file that knows SQL. One SQLite file for all books: settings/xray/library.sqlite3.

    Rows of the story are added, never changed: replace() says which row takes the place of which.
    Everything written goes through write(), all of it or nothing.
    Only the main process may use a store: an open SQLite file must not be shared with a child process.
    Values are always bound. conn:exec() cuts its text at every ";", so no value may ever be in it.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local Schema = require(plugin_path .. "xray_store_schema")

local Store = {}
Store.__index = Store

local DAY = 24 * 60 * 60

local function quoted(name) return '"' .. name .. '"' end

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local function processId()
    local ok, id = pcall(function()
        local ffi = require("ffi")
        if ffi.os == "Windows" then return 0 end
        pcall(ffi.cdef, "int getpid(void);")
        return ffi.C.getpid()
    end)
    return ok and id or 0
end

local function newDeviceName()
    local bytes
    local f = io.open("/dev/urandom", "rb")
    if f then
        bytes = f:read(6)
        f:close()
    end
    if bytes and #bytes == 6 then
        return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
    end
    -- Without touching the random numbers of the rest of the program
    local a, b = os.time() % 0x1000000, math.floor(os.clock() * 1000000) % 0x1000000
    for c in tostring({}):gmatch("%x") do
        a = (a * 33 + tonumber(c, 16)) % 0x1000000
        b = (b * 31 + a) % 0x1000000
    end
    return string.format("%06x%06x", a, b)
end

-- SQLite whole numbers arrive as 64 bit values, which Lua tables and comparisons handle badly
local function plain(value)
    if type(value) == "cdata" then return tonumber(value) end
    return value
end

local function connect(SQ3, path, wal)
    local conn = SQ3.open(path)
    local ok, err = pcall(function()
        if conn.set_busy_timeout then conn:set_busy_timeout(3000) end
        conn:exec("PRAGMA journal_mode=" .. (wal and "WAL" or "TRUNCATE"))
        conn:exec("PRAGMA synchronous=" .. (wal and "NORMAL" or "FULL"))
        -- Reads the first page: a file that is not a database is found out here
        conn:rowexec("SELECT count(*) FROM sqlite_master")
    end)
    if not ok then
        pcall(conn.close, conn)
        error(err, 0)
    end
    return conn
end

local function isDamage(err)
    err = tostring(err):lower()
    return err:find("malformed", 1, true) ~= nil or err:find("not a database", 1, true) ~= nil
        or err:find("corrupt", 1, true) ~= nil or err:find("notadb", 1, true) ~= nil
end

local function moveAside(path)
    local aside = path .. ".damaged-" .. os.date("%Y%m%d-%H%M%S")
    local moved = os.rename(path, aside)
    os.remove(path .. "-wal")
    os.remove(path .. "-shm")
    os.remove(path .. "-journal")
    return moved and aside or nil
end

local function copyFile(from, to)
    local input = io.open(from, "rb")
    if not input then return false end
    local output = io.open(to .. ".tmp", "wb")
    if not output then input:close() return false end
    local ok = true
    while ok do
        local part = input:read(65536)
        if not part then break end
        ok = output:write(part) and true or false
    end
    input:close()
    ok = output:close() and ok
    if ok then
        os.remove(to)
        ok = os.rename(to .. ".tmp", to)
    end
    if not ok then os.remove(to .. ".tmp") end
    return ok and true or false
end

function Store:_prepareFile(renamed)
    local version = plain(self.conn:rowexec("PRAGMA user_version")) or 0
    if version > Schema.VERSION then
        error("store: made by a newer version of the plugin", 0)
    end
    if version < Schema.VERSION then
        self:write(function()
            if version == 0 then
                for _, statement in ipairs(Schema.statements()) do self.conn:exec(statement) end
            else
                for v = version, Schema.VERSION - 1 do
                    for _, statement in ipairs(Schema.upgrades[v]) do self.conn:exec(statement) end
                end
            end
            self.conn:exec("PRAGMA user_version=" .. Schema.VERSION)
        end)
    end
    local mine = self:find("device", { mine = 1 })[1]
    if not mine or renamed then
        self:write(function()
            if mine then self:put("device", { id = mine.id, received = mine.received, version = mine.version, mine = 0 }) end
            self.device = newDeviceName()
            self:put("device", { id = self.device, received = 0, version = Schema.VERSION, mine = 1 })
        end)
    else
        self.device = mine.id
    end
end

--[[
    options: SQ3 (the library), wal (true when the device allows it), now (clock, for tests),
             pid (function, for tests), renamed (a copy takes the place of the file: see below)
    Returns the store and, when the file was damaged, "restored" or "emptied" and where the
    damaged file was put. Nil and a message when it cannot be opened: the old file is then untouched.
]]
function Store.open(path, options)
    options = options or {}
    local SQ3 = options.SQ3 or require("lua-ljsqlite3/init")
    local self = setmetatable({
        path = path, SQ3 = SQ3, wal = options.wal and true or false,
        now = options.now or os.time, pid = options.pid or processId, depth = 0,
    }, Store)
    self.owner = self.pid()

    local happened, aside
    local function start(renamed)
        self.conn = connect(SQ3, path, self.wal)
        local ok, err = pcall(self._prepareFile, self, renamed)
        if not ok then
            pcall(self.conn.close, self.conn)
            self.conn = nil
            error(err, 0)
        end
    end
    local ok, err = pcall(start, options.renamed)
    if not ok and isDamage(err) then
        aside = moveAside(path)
        if not aside then return nil, tostring(err) end
        for _, copy in ipairs({ path .. ".day", path .. ".day2" }) do
            if exists(copy) and copyFile(copy, path) then
                -- Under its old name this device would give numbers already used to new rows
                ok, err = pcall(start, true)
                if ok then happened = "restored" break end
                os.remove(path)
            end
        end
        if not ok then
            ok, err = pcall(start)
            happened = "emptied"
        end
    end
    if not ok then return nil, tostring(err) end
    return self, happened, aside
end

function Store:close()
    if self.conn and self.pid() == self.owner then pcall(self.conn.close, self.conn) end
    self.conn = nil
end

function Store:_use()
    if not self.conn then error("store: closed", 0) end
    if self.pid() ~= self.owner then error("store: only the main process may use it", 0) end
    return self.conn
end

-- All that work() writes, or nothing. May be called inside another write().
function Store:write(work)
    local conn = self:_use()
    if self.depth > 0 then return work() end
    conn:exec("BEGIN IMMEDIATE")
    self.depth = 1
    self.statements = {}
    local result = { pcall(work) }
    self.depth = 0
    for _, statement in pairs(self.statements) do pcall(statement.close, statement) end
    self.statements = nil
    self.next_number = nil
    local ok, err = result[1], result[2]
    if ok then ok, err = pcall(conn.exec, conn, "COMMIT") end
    if not ok then
        pcall(conn.exec, conn, "ROLLBACK")
        error(err, 0)
    end
    return unpack(result, 2)
end

local function run(conn, sql, values, count)
    local statement = conn:prepare(sql)
    local ok, err = pcall(function()
        statement:reset():bind(unpack(values, 1, count))
        statement:step()
    end)
    pcall(statement.close, statement)
    if not ok then error(err, 0) end
end

-- Thousands of rows are written with the same few statements: each is prepared once per write()
function Store:_run(sql, values, count)
    local conn = self:_use()
    local statement = self.statements and self.statements[sql]
    if not statement then
        statement = conn:prepare(sql)
        if self.statements then self.statements[sql] = statement end
    end
    local ok, err = pcall(function()
        statement:reset()
        statement:clearbind()
        statement:bind(unpack(values, 1, count))
        statement:step()
        statement:reset()
    end)
    if not ok or not self.statements then
        pcall(statement.close, statement)
        if self.statements then self.statements[sql] = nil end
    end
    if not ok then error(err, 0) end
end

function Store:_insert(verb, tbl, row)
    for column in pairs(row) do
        if not tbl.has[column] then error("store: " .. tbl.name .. " has no column " .. tostring(column), 0) end
    end
    local names, marks, values, count = {}, {}, {}, 0
    for _, column in ipairs(tbl.names) do
        local value = row[column]
        if value ~= nil then
            count = count + 1
            if type(value) == "boolean" then value = value and 1 or 0 end
            names[count], marks[count], values[count] = quoted(column), "?", value
        end
    end
    self:_run(verb .. " INTO " .. quoted(tbl.name) .. " (" .. table.concat(names, ",") .. ") VALUES ("
        .. table.concat(marks, ",") .. ")", values, count)
end

-- Adds a row of the story and returns its id, "device:number". replaced: ids whose place it takes.
function Store:add(name, row, replaced)
    local tbl = assert(Schema.by_name[name], "store: no table " .. tostring(name))
    if tbl.rows ~= "added" then error("store: " .. name .. " is written with put", 0) end
    return self:write(function()
        if not self.next_number then
            self.next_number = (plain(self:find("device", { id = self.device })[1].received) or 0) + 1
        end
        local number = self.next_number
        local full = {}
        for column, value in pairs(row) do full[column] = value end
        full.id = self.device .. ":" .. number
        full.made_on, full.number, full.made_at = self.device, number, self.now()
        self:_insert("INSERT", tbl, full)
        self.next_number = number + 1
        self:_run('UPDATE device SET received=? WHERE id=?', { number, self.device }, 2)
        for _, old in ipairs(replaced or {}) do self:add("replaces", { new_id = full.id, old_id = old }) end
        return full.id
    end)
end

-- A row made on another device, with the id it has there. False when it is held already.
function Store:take(name, row)
    local tbl = Schema.by_name[name]
    if not tbl or tbl.rows ~= "added" then error("store: rows of " .. tostring(name) .. " do not travel", 0) end
    local number = tonumber(row.number)
    if type(row.made_on) ~= "string" or not number or row.id ~= ("%s:%d"):format(row.made_on, number) then error("store: a row without its identity", 0) end
    if row.made_on == self.device then error("store: a row of this very device came from outside", 0) end
    return self:write(function()
        if #self:find(name, { id = row.id }) > 0 then return false end
        self:_insert("INSERT", tbl, row)
        local known = self:find("device", { id = row.made_on })[1]
        if not known or known.received < number then
            self:put("device", { id = row.made_on, received = number, version = Schema.VERSION, mine = 0 })
        end
        return true
    end)
end

-- Writes a row that has only a present state: a book, the place reached, housekeeping.
function Store:put(name, row)
    local tbl = assert(Schema.by_name[name], "store: no table " .. tostring(name))
    if tbl.rows ~= "current" then error("store: rows of " .. name .. " are added, never changed", 0) end
    self:write(function() self:_insert("INSERT OR REPLACE", tbl, row) end)
end

function Store:remove(name, where)
    local tbl = assert(Schema.by_name[name], "store: no table " .. tostring(name))
    if tbl.rows ~= "current" then error("store: rows of " .. name .. " are never removed", 0) end
    local conditions, values = {}, {}
    for _, column in ipairs(tbl.key) do
        if where[column] == nil then error("store: the whole key is needed", 0) end
        conditions[#conditions + 1] = quoted(column) .. "=?"
        values[#values + 1] = where[column]
    end
    self:write(function()
        run(self:_use(), "DELETE FROM " .. quoted(name) .. " WHERE " .. table.concat(conditions, " AND "), values, #values)
    end)
end

-- Rows of any question, as tables with the names given in columns.
function Store:query(columns, sql, ...)
    local statement = self:_use():prepare(sql)
    local args, count = { ... }, select("#", ...)
    local out = {}
    local ok, err = pcall(function()
        statement:reset():bind(unpack(args, 1, count))
        while true do
            local values = statement:step({})
            if not values then break end
            local row = {}
            for i, column in ipairs(columns) do row[column] = plain(values[i]) end
            out[#out + 1] = row
        end
    end)
    pcall(statement.close, statement)
    if not ok then error(err, 0) end
    return out
end

-- Rows of one table whose columns have these values, in the order they were made.
function Store:find(name, where)
    local tbl = assert(Schema.by_name[name], "store: no table " .. tostring(name))
    local columns, conditions, values = {}, {}, {}
    for i, column in ipairs(tbl.names) do
        columns[i] = quoted(column)
        if where and where[column] ~= nil then
            conditions[#conditions + 1] = quoted(column) .. "=?"
            values[#values + 1] = where[column]
        end
    end
    for column in pairs(where or {}) do
        if not tbl.has[column] then error("store: " .. name .. " has no column " .. tostring(column), 0) end
    end
    return self:query(tbl.names, "SELECT " .. table.concat(columns, ",") .. " FROM " .. quoted(name)
        .. (#conditions > 0 and " WHERE " .. table.concat(conditions, " AND ") or "")
        .. " ORDER BY rowid", unpack(values))
end

local function isSound(SQ3, file)
    return (pcall(function()
        local copy = SQ3.open(file)
        local fine, answer = pcall(copy.rowexec, copy, "PRAGMA quick_check(1)")
        copy:close()
        assert(fine and answer == "ok")
    end))
end

-- A copy of the whole library, read back before it counts as one
function Store:copyTo(file)
    os.remove(file)
    local ok = pcall(run, self:_use(), "VACUUM INTO ?", { file }, 1) and isSound(self.SQ3, file)
    if not ok then os.remove(file) end
    return ok
end

--[[
    Puts the copy in `file` in the place of this library, which is copied to `before` first. Closes
    the store. The file is opened under a new name of this device: under the old one, new rows would
    take numbers that the website knows for others.
]]
function Store:replaceWith(file, before)
    local new = self.path .. ".new"
    if not copyFile(file, new) then return false, "the copy cannot be read" end
    if not isSound(self.SQ3, new) then os.remove(new) return false, "the copy is damaged" end
    if not self:copyTo(before .. ".tmp") then os.remove(new) return false, "the present library cannot be copied" end
    self:close()
    os.remove(before)
    os.rename(before .. ".tmp", before)
    for _, suffix in ipairs({ "-wal", "-shm", "-journal" }) do os.remove(self.path .. suffix) end
    os.remove(self.path)
    if not os.rename(new, self.path) then return false, "the copy cannot be put in place" end
    local store, why = Store.open(self.path, { SQ3 = self.SQ3, wal = self.wal, now = self.now, pid = self.pid, renamed = true })
    if not store then return false, why end
    store:close()
    return true
end

-- One copy a day, and the one before. A copy that cannot be read back never takes the place of a good one.
-- Returns true when a copy was made.
function Store:dailyCopy(force)
    if self.depth > 0 then return false end
    local last = tonumber((self:find("housekeeping", { owner = "", key = "copied_at" })[1] or {}).value)
    local now = self.now()
    -- A clock set back must not stop the copies
    if not force and last and now >= last and now - last < DAY and exists(self.path .. ".day") then return false end
    local new = self.path .. ".day.tmp"
    if not self:copyTo(new) then return false end
    if exists(self.path .. ".day") then
        os.remove(self.path .. ".day2")
        os.rename(self.path .. ".day", self.path .. ".day2")
    end
    if not os.rename(new, self.path .. ".day") then return false end
    self:put("housekeeping", { owner = "", key = "copied_at", value = tostring(now) })
    return true
end

return Store
