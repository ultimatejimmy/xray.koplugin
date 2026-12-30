-- Keeps the exact error when something fails, and keeps KOReader open when X-Ray is at fault.
--
-- On Android, KOReader reports a fatal error by copying the system log, and starts clearing that
-- log at the same moment: the error is often gone before it is read, and the calls that led to it
-- were never written. Here the error is caught in the main loop, where the calls are still known,
-- and written to a file of its own.
--
-- Not seen from here: a crash inside a native library, and Android closing the application.
local M = {}

local MAX_REPORTS = 10
-- An error that comes back at once would block the reader: let KOReader stop instead.
local MAX_SURVIVED, SURVIVED_WINDOW = 3, 60

local state = { survived = {}, on_survived = nil, context = nil, version = nil, log_lines = {} }
M._state = state

local SEPARATOR = "=== KOReader error "

function M.path()
    local ok, DataStorage = pcall(require, "datastorage")
    local dir = ok and DataStorage.getDataDir and DataStorage:getDataDir() or "."
    return dir .. "/xray_crash.log"
end

local function read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

local function write_file(path, text)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(text)
    f:close()
    return true
end

-- The last lines of the X-Ray log, kept in memory to be written with an error
function M.noteLog(line)
    local lines = state.log_lines
    lines[#lines + 1] = line
    if #lines > 15 then table.remove(lines, 1) end
end

-- A report can be sent to somebody: it must not hold a key
local function without_secrets(text)
    text = text:gsub("[Bb]earer%s+%S+", "Bearer ***")
    text = text:gsub("(sk%-)[%w_%-]+", "%1***"):gsub("AIza[%w_%-]+", "AIza***")
    text = text:gsub("([%?&][%w_]*[kK][eE][yY]=)[^&%s\"']+", "%1***")
    text = text:gsub("([%?&][%w_]*[tT][oO][kK][eE][nN]=)[^&%s\"']+", "%1***")
    return text
end

-- "xray_fetch.lua", 123, "xray" for the first plugin file found in the calls. Without a plugin,
-- the first file of KOReader.
function M.locate(message, trace)
    local all = tostring(message) .. "\n" .. tostring(trace)
    local first_file, first_line
    for line in all:gmatch("[^\n]+") do
        -- Long paths are shortened at their start by Lua: "...plugins//xray.koplugin/xray_ui.lua:12:"
        local plugin, file, number = line:match("([%w_%-]+)%.koplugin/([%w_%-%./]+%.lua):(%d+)")
        if not plugin then
            file, number = line:match("(xray_[%w_]+%.lua):(%d+)")
            plugin = file and "xray"
        end
        if plugin and file ~= "xray_crash_recorder.lua" then return file, tonumber(number), plugin end
        if not first_file then
            local f, n = line:match("([%w_%-]+%.lua):(%d+)")
            if f and f ~= "xray_crash_recorder.lua" then first_file, first_line = f, tonumber(n) end
        end
    end
    return first_file, first_line, nil
end

local function activity(trace)
    if trace:find("_checkTasks", 1, true) then return "a scheduled task" end
    if trace:find("_repaint", 1, true) then return "drawing the screen" end
    if trace:find("handleInputEvent", 1, true) then return "a touch or a key" end
    return "the main loop"
end

function M.compose(message, trace, survived)
    local file, line, plugin = M.locate(message, trace)
    local parts = {
        SEPARATOR .. os.date("%Y-%m-%d %H:%M:%S") .. " ===",
        "Where: " .. tostring(file or "unknown") .. (line and (" line " .. line) or "")
            .. (plugin and (" (plugin " .. plugin .. ")") or " (KOReader)"),
        "Error: " .. tostring(message),
        "During: " .. activity(tostring(trace)),
        "Result: " .. (survived and "KOReader stayed open" or "KOReader closed"),
        "X-Ray: " .. tostring(state.version or "?"),
        string.format("Lua memory: %d MB", math.floor(collectgarbage("count") / 1024)),
    }
    if state.context then
        local ok, extra = pcall(state.context)
        if ok and extra then parts[#parts + 1] = tostring(extra) end
    end
    parts[#parts + 1] = "Calls:\n" .. tostring(trace)
    parts[#parts + 1] = "Last X-Ray log lines:\n" .. table.concat(state.log_lines, "\n")
    return without_secrets(table.concat(parts, "\n")) .. "\n\n"
end

function M.reports()
    local text, list = read_file(M.path()) or "", {}
    local at = text:find(SEPARATOR, 1, true)
    while at do
        local after = text:find(SEPARATOR, at + 1, true)
        list[#list + 1] = text:sub(at, (after or #text + 1) - 1)
        at = after
    end
    return list
end

local function save(report, survived)
    local list = M.reports()
    list[#list + 1] = report
    while #list > MAX_REPORTS do table.remove(list, 1) end
    write_file(M.path(), table.concat(list))
    if not survived then write_file(M.path() .. ".new", report) end
end

-- The report of the last stop, once
function M.takeUnseen()
    local path = M.path() .. ".new"
    local report = read_file(path)
    if report then os.remove(path) end
    return report ~= "" and report or nil
end

function M.summary(report)
    return report:match("Where: ([^\n]*)"), report:match("Error: ([^\n]*)")
end

local function may_survive(plugin)
    if plugin ~= "xray" then return false end
    local now, recent = os.time(), {}
    for _, at in ipairs(state.survived) do
        if now - at < SURVIVED_WINDOW then recent[#recent + 1] = at end
    end
    state.survived = recent
    if #recent >= MAX_SURVIVED then return false end
    recent[#recent + 1] = now
    return true
end

-- opts: version, context (a function that returns text), on_survived (called with the report)
function M.install(UIManager, opts)
    opts = opts or {}
    state.version, state.context, state.on_survived = opts.version, opts.context, opts.on_survived
    if type(UIManager) ~= "table" or type(UIManager.handleInput) ~= "function" then return false end
    if UIManager._xray_crash_recorder then return true end
    UIManager._xray_crash_recorder = true

    local handle_input = UIManager.handleInput
    local stopping
    UIManager.handleInput = function(self, ...)
        local survived, report
        local function on_error(err)
            -- A loop inside a loop: already written
            if stopping then return err end
            pcall(function()
                local trace = debug.traceback("", 2)
                local _, _, plugin = M.locate(err, trace)
                survived = may_survive(plugin)
                report = M.compose(err, trace, survived)
                save(report, survived)
            end)
            return err
        end
        local ok, result = xpcall(handle_input, on_error, self, ...)
        if ok then return result end
        if not survived then
            stopping = true
            error(result, 0)
        end
        if state.on_survived then pcall(state.on_survived, report) end
    end
    return true
end

return M
