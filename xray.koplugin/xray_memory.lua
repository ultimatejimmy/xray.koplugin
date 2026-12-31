--[[
    xray_memory.lua
    Big files read by the plugin: one volume of a series weighs a megabyte or two once loaded, and
    reading it leaves twice as much behind.

    shelf():     keeps what was read for a while, so that work going through all the volumes does not
                 read them again and again. What nobody uses is let go afterwards. Something still in
                 use elsewhere, such as the open book, is found again without reading.
    swept(size): cleans up at once after a big file, before the next one asks for fresh memory. Memory
                 taken from the system is seldom given back, so the highest point is what counts.
]]

local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""

local M = {}

local KEEP = 45 -- seconds
local BIG = 200 * 1024
local STEP, PAUSE, MOST_STEPS = 500, 0.05, 400

local function note(text)
    local ok, logger = pcall(require, plugin_path .. "xray_logger")
    if ok and type(logger) == "table" and logger.log then pcall(logger.log, logger, "XRayMemory: " .. text) end
end

-- What the whole of KOReader holds, in MB: the number beside its memory icon
local function process_size()
    local file = io.open("/proc/self/statm", "r")
    if not file then return nil end
    local _, pages = file:read("*number", "*number")
    file:close()
    return pages and pages * 4096 / 1048576
end

local function sizes()
    local process = process_size()
    return ("Lua %.0f MB%s"):format(collectgarbage("count") / 1024, process and (", KOReader %.0f MB"):format(process) or "")
end
M.sizes = sizes

-- Lua cleans up once its memory has grown by so much since the last time: twice as much by default, and what was
-- taken from the system is seldom given back. Measured on four volumes: the highest point goes from 47 to 33 MB, in
-- the same time. A lower setting made by somebody else is left alone.
M.PAUSE = 130
function M.keepLow()
    local before = collectgarbage("setpause", M.PAUSE)
    if before < M.PAUSE then collectgarbage("setpause", before) end
    return before
end

function M.swept(size)
    if (tonumber(size) or 0) >= BIG then collectgarbage() end
end

-- A full clean-up in small steps: nobody waits for it
function M.sweepSlowly()
    if M._sweeping then return end
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not ok or not UIManager.scheduleIn then return end
    M._sweeping = true
    local before, rounds, count, spent = sizes(), 0, 0, 0
    local function step()
        local started = os.clock()
        local finished = collectgarbage("step", STEP)
        spent, count = spent + os.clock() - started, count + 1
        if finished then rounds = rounds + 1 end
        -- The second round frees what the first one only marked as finished
        if rounds < 2 and count < MOST_STEPS then
            UIManager:scheduleIn(PAUSE, step)
            return
        end
        M._sweeping = nil
        note(("cleaned up in %d steps, %.0f ms: %s before, %s now"):format(count, spent * 1000, before, sizes()))
    end
    UIManager:scheduleIn(PAUSE, step)
end

function M.shelf()
    local shelf, known, held, turn = {}, {}, {}, 0

    local function let_go(at)
        if at ~= turn or next(held) == nil then return end
        held = {}
        M.sweepSlowly()
    end

    -- Counted again from the last use
    local function keep(name, data)
        held[name] = data
        turn = turn + 1
        local at = turn
        local ok, UIManager = pcall(require, "ui/uimanager")
        if ok and UIManager.scheduleIn then UIManager:scheduleIn(KEEP, function() let_go(at) end) end
    end

    function shelf:get(name, stamp)
        local one = known[name]
        if not one or one.stamp ~= stamp then return nil end
        local data = one.ref.data
        if data ~= nil and held[name] == nil and next(held) ~= nil then held[name] = data end
        return data
    end

    function shelf:put(name, stamp, data)
        known[name] = { stamp = stamp, ref = setmetatable({ data = data }, { __mode = "v" }) }
        keep(name, data)
    end

    function shelf:forget(name)
        known[name], held[name] = nil, nil
    end

    return shelf
end

return M
