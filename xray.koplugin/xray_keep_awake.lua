--[[
    xray_keep_awake.lua
    Some Android e-readers put the processor to sleep a few seconds after the last touch, with the
    screen on. An answer of the AI that arrives then waits for the next touch. While something the
    reader waits for is running, the device is asked to stay awake, then gets its setting back.
]]

local UIManager = require("ui/uimanager")

local M = {}

local CHECK = 1 -- seconds
local LONGEST = 240 -- whatever happens, never longer than this
local GRACE = 2 -- what comes after an answer (reading it, showing it) needs a moment too

local holders, before = {}, nil

local function android()
    local ok, device = pcall(require, "device")
    if not ok or type(device) ~= "table" or not device.isAndroid or not device:isAndroid() then return nil end
    local ok_android, module = pcall(require, "android")
    local timeout = ok_android and type(module) == "table" and module.timeout
    return type(timeout) == "table" and timeout.get and timeout.set and timeout or nil
end

local ALWAYS_ON = -1 -- AKEEP_SCREEN_ON_ENABLED

local function update()
    local timeout = android()
    if not timeout then return end
    if next(holders) and before == nil then
        local ok, value = pcall(timeout.get)
        if ok and value ~= ALWAYS_ON and pcall(timeout.set, ALWAYS_ON) then before = value or 0 end
    elseif not next(holders) and before ~= nil then
        local value = before
        before = nil
        pcall(timeout.set, value)
    end
end

function M.release(name)
    holders[name] = nil
    update()
end

-- Stay awake while busy() says so. Called again under the same name, it goes on with the new one.
function M.whileBusy(name, busy, longest)
    local holder = { calm = 0, started = os.time() }
    holders[name] = holder
    update()
    local function check()
        if holders[name] ~= holder then return end
        local ok, still = pcall(busy)
        holder.calm = ok and still and 0 or holder.calm + CHECK
        if holder.calm > GRACE or os.time() - holder.started > (longest or LONGEST) then
            M.release(name)
        else
            UIManager:scheduleIn(CHECK, check)
        end
    end
    UIManager:scheduleIn(CHECK, check)
end

function M.isHeld() return before ~= nil end

return M
