-- The few calls of KOReader's lua-ljsqlite3 that the plugin uses, for tests on a computer.
-- M.available is false when no SQLite library is found. XRAY_SQLITE may name one.
local ffi = require("ffi")
local M = { available = false }

ffi.cdef[[
typedef struct xr_db xr_db; typedef struct xr_st xr_st;
int sqlite3_open_v2(const char*, xr_db**, int, const char*);
int sqlite3_close(xr_db*);
int sqlite3_initialize(void);
const char *sqlite3_errmsg(xr_db*);
int sqlite3_prepare_v2(xr_db*, const char*, int, xr_st**, const char**);
int sqlite3_step(xr_st*); int sqlite3_reset(xr_st*); int sqlite3_finalize(xr_st*);
int sqlite3_clear_bindings(xr_st*);
int sqlite3_bind_double(xr_st*, int, double); int sqlite3_bind_null(xr_st*, int);
int sqlite3_bind_text(xr_st*, int, const char*, int, void*);
int sqlite3_column_count(xr_st*); int sqlite3_column_type(xr_st*, int);
int64_t sqlite3_column_int64(xr_st*, int); double sqlite3_column_double(xr_st*, int);
int sqlite3_column_bytes(xr_st*, int); const char *sqlite3_column_text(xr_st*, int);
]]

local function find()
    local names = { os.getenv("XRAY_SQLITE") or false, "winsqlite3", "sqlite3", "libsqlite3.so.0" }
    for _, name in ipairs(names) do
        if name and name ~= "" then
            local ok, lib = pcall(ffi.load, name)
            -- Without this call first, opening a file crashes on Windows
            if ok and pcall(function() return lib.sqlite3_initialize() end) then return lib end
        end
    end
end

local C = find()
if not C then return M end
M.available = true
local ROW, DONE = 100, 101
local COPY = ffi.cast("void*", -1)

local Statement, Connection = {}, {}
Statement.__index, Connection.__index = Statement, Connection

local function check(conn, code)
    if code ~= 0 and code ~= ROW and code ~= DONE then
        error("ljsqlite3: " .. ffi.string(C.sqlite3_errmsg(conn.db)), 0)
    end
    return code
end

function Statement:bind(...)
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "number" then check(self.conn, C.sqlite3_bind_double(self.st, i, v))
        elseif type(v) == "string" then check(self.conn, C.sqlite3_bind_text(self.st, i, v, #v, COPY))
        elseif v == nil then check(self.conn, C.sqlite3_bind_null(self.st, i))
        else error("ljsqlite3: unexpected Lua type", 0) end
    end
    return self
end
function Statement:reset() C.sqlite3_reset(self.st) return self end
function Statement:clearbind() C.sqlite3_clear_bindings(self.st) return self end
function Statement:step(row)
    if check(self.conn, C.sqlite3_step(self.st)) ~= ROW then return nil end
    row = row or {}
    for i = 0, C.sqlite3_column_count(self.st) - 1 do
        local t = C.sqlite3_column_type(self.st, i)
        if t == 1 then row[i + 1] = C.sqlite3_column_int64(self.st, i)
        elseif t == 2 then row[i + 1] = C.sqlite3_column_double(self.st, i)
        elseif t == 5 then row[i + 1] = nil
        else row[i + 1] = ffi.string(C.sqlite3_column_text(self.st, i), C.sqlite3_column_bytes(self.st, i)) end
    end
    return row
end
function Statement:close() if self.st then C.sqlite3_finalize(self.st); self.st = nil; self.conn.open[self] = nil end end

function Connection:prepare(text)
    local out = ffi.new("xr_st*[1]")
    check(self, C.sqlite3_prepare_v2(self.db, text, #text, out, nil))
    local st = setmetatable({ st = out[0], conn = self }, Statement)
    self.open[st] = true
    return st
end
-- Cuts at every ";" as the real one does, so that a text holding one fails here too.
function Connection:exec(text)
    for part in text:gmatch("[^;]+") do
        if part:find("%S") then
            local st = self:prepare(part)
            while st:step() do end
            st:close()
        end
    end
end
function Connection:rowexec(text)
    local st = self:prepare(text)
    local row = st:step()
    st:close()
    if row then return unpack(row) end
end
function Connection:close()
    for st in pairs(self.open) do st:close() end
    check(self, C.sqlite3_close(self.db))
end

function M.open(path)
    local out = ffi.new("xr_db*[1]")
    local code = C.sqlite3_open_v2(path, out, 6, nil)
    local conn = setmetatable({ db = out[0], open = {} }, Connection)
    check(conn, code)
    return conn
end

return M
