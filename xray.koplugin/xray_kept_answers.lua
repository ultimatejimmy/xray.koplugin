-- Requests to the AI that were sent and whose answer nobody has read yet. An answer is paid for
-- when the request is sent, so closing the book, sleeping, or asking something else must not
-- throw it away: the same question asked later gets the answer that is already there.
-- One list per settings folder, written when a request starts, so it survives a crash too.
local M = {}

local json_ok, json = pcall(require, "json")
if not json_ok then json = select(2, pcall(require, "rapidjson")) end

local LIST = "kept_answers.json"
local KEEP = 3 * 24 * 3600 -- an answer older than this was about another state of the book
local LONGEST_RUN = 3600 -- after this a process number of an earlier session means nothing
local MOST_USES = 2 -- an answer that was read twice and never saved is a bad one

function M.exists(path)
    local file = io.open(path, "r")
    if file then file:close() end
    return file ~= nil
end

function M.load(dir)
    local file = io.open(dir .. LIST, "r")
    if not file then return {} end
    local text = file:read("*a")
    file:close()
    local ok, list = pcall(json.decode, text)
    return ok and type(list) == "table" and list or {}
end

local function save(dir, list)
    if #list == 0 then
        os.remove(dir .. LIST)
        return
    end
    local ok, text = pcall(json.encode, list)
    local file = ok and io.open(dir .. LIST .. ".tmp", "w")
    if not file then return end
    file:write(text)
    file:close()
    if not os.rename(dir .. LIST .. ".tmp", dir .. LIST) then -- Windows does not overwrite
        os.remove(dir .. LIST)
        os.rename(dir .. LIST .. ".tmp", dir .. LIST)
    end
end

-- entry: { file, key, asked, pid, meta }
function M.add(dir, entry)
    local list = M.load(dir)
    table.insert(list, entry)
    save(dir, list)
end

function M.remove(dir, name)
    local list = M.load(dir)
    for i = #list, 1, -1 do if list[i].file == name then table.remove(list, i) end end
    save(dir, list)
    os.remove(dir .. name)
    os.remove(dir .. name .. ".tmp")
end

function M.used(dir, name)
    local list = M.load(dir)
    for _, entry in ipairs(list) do if entry.file == name then entry.uses = (entry.uses or 0) + 1 end end
    save(dir, list)
end

-- "ready", "running", or nil when no answer will come. `alive(pid)`: true, false, or nil when
-- the process belongs to an earlier session and only its number is known to be in use.
function M.state(dir, entry, alive)
    if (entry.uses or 0) >= MOST_USES then return nil end
    local age = os.time() - (tonumber(entry.asked) or 0)
    if age > KEEP then return nil end
    local function read()
        local file = io.open(dir .. entry.file, "r")
        if not file then return nil end
        local code = file:read("*l")
        file:close()
        return code
    end
    local code = read()
    if not code then
        local running = alive(entry.pid)
        if running or (running == nil and age < LONGEST_RUN) then return "running" end
        code = read() -- it may have ended between the two looks
    end
    return code == "200" and "ready" or nil
end

-- Those that are worth waiting for; the others are forgotten.
function M.list(dir, alive)
    local out = {}
    for _, entry in ipairs(M.load(dir)) do
        local state = M.state(dir, entry, alive)
        if state then
            entry.state = state
            table.insert(out, entry)
        else
            M.remove(dir, entry.file)
        end
    end
    return out
end

function M.find(dir, key, alive)
    local found
    for _, entry in ipairs(M.list(dir, alive)) do
        if entry.key == key and (not found or entry.state == "ready") then found = entry end
    end
    return found
end

-- The same text for the same request, whatever the order of its fields
local function canonical(value)
    if type(value) ~= "table" then return tostring(value) end
    local keys = {}
    for key in pairs(value) do table.insert(keys, key) end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, key in ipairs(keys) do table.insert(parts, tostring(key) .. "=" .. canonical(value[key])) end
    return "{" .. table.concat(parts, ";") .. "}"
end

function M.requestKey(requests)
    local first = type(requests) == "table" and (requests.body and requests or requests[1])
    local body = type(first) == "table" and (first.full_body or first.body)
    if type(body) ~= "string" then return nil end
    local ok_hash, hash = pcall(function() return require("ffi/sha2").md5 end)
    if not ok_hash or type(hash) ~= "function" then return nil end
    local ok, decoded = pcall(json.decode, body)
    return "request|" .. hash(tostring(first.model) .. (ok and type(decoded) == "table" and canonical(decoded) or body))
end

return M
