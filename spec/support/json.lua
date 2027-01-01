-- JSON for the tests, when dkjson is not installed. Same answers as dkjson: null becomes nil,
-- an empty table is written [], and bad text gives nil, position, message.
local M = {}

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(text)
    return '"' .. text:gsub('[%c"\\]', function(c) return ESCAPES[c] or string.format("\\u%04x", c:byte()) end) .. '"'
end

local function is_array(value)
    local count, highest = 0, 0
    for key in pairs(value) do
        if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return false end
        count = count + 1
        if key > highest then highest = key end
    end
    return highest <= count * 2, highest
end

local function encode(value, out, open)
    local kind = type(value)
    if kind == "string" then out[#out + 1] = quote(value)
    elseif kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then out[#out + 1] = "null"
        elseif value % 1 == 0 and math.abs(value) < 1e15 then out[#out + 1] = string.format("%d", value)
        else out[#out + 1] = string.format("%.14g", value) end
    elseif kind == "boolean" or kind == "nil" then out[#out + 1] = kind == "nil" and "null" or tostring(value)
    elseif kind == "table" then
        if open[value] then error("reference cycle", 0) end
        open[value] = true
        local array, length = is_array(value)
        if array then
            out[#out + 1] = "["
            for i = 1, length do
                if i > 1 then out[#out + 1] = "," end
                encode(value[i], out, open)
            end
            out[#out + 1] = "]"
        else
            local keys = {}
            for key in pairs(value) do keys[#keys + 1] = key end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            out[#out + 1] = "{"
            for i, key in ipairs(keys) do
                if i > 1 then out[#out + 1] = "," end
                out[#out + 1] = quote(tostring(key)) .. ":"
                encode(value[key], out, open)
            end
            out[#out + 1] = "}"
        end
        open[value] = nil
    else error("type '" .. kind .. "' is not supported by JSON.", 0) end
end

function M.encode(value)
    local out = {}
    encode(value, out, {})
    return table.concat(out)
end

local function utf8(code)
    if code < 0x80 then return string.char(code) end
    if code < 0x800 then return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40) end
    if code < 0x10000 then
        return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

local UNESCAPES = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

local function fail(at, message) error({ at = at, message = message }, 0) end
local function skip(text, at) return text:find("[^ \t\r\n]", at) or #text + 1 end

local function read_string(text, at)
    local parts, from = {}, at + 1
    while true do
        local stop = text:find('["\\]', from)
        if not stop then fail(at, "unterminated string at line 1, column " .. at) end
        parts[#parts + 1] = text:sub(from, stop - 1)
        if text:sub(stop, stop) == '"' then return table.concat(parts), stop + 1 end
        local escape = text:sub(stop + 1, stop + 1)
        if escape == "u" then
            local code = tonumber(text:match("^%x%x%x%x", stop + 2) or fail(stop, "bad unicode escape"), 16)
            from = stop + 6
            if code >= 0xD800 and code < 0xDC00 then
                local low = tonumber(text:match("^\\u(%x%x%x%x)", from) or "", 16)
                if low and low >= 0xDC00 and low < 0xE000 then
                    code, from = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00), from + 6
                end
            end
            parts[#parts + 1] = utf8(code)
        else
            parts[#parts + 1] = UNESCAPES[escape] or escape
            from = stop + 2
        end
    end
end

local read_value

local function read_list(text, at, close, read_item)
    at = skip(text, at + 1)
    if text:sub(at, at) == close then return at + 1 end
    while true do
        at = skip(text, read_item(at))
        local next_char = text:sub(at, at)
        if next_char == close then return at + 1 end
        if next_char ~= "," then fail(at, "expected ',' or '" .. close .. "' at column " .. at) end
        at = skip(text, at + 1)
    end
end

local LITERALS = { { "true", true }, { "false", false }, { "null", nil } }

function read_value(text, at)
    at = skip(text, at)
    local first = text:sub(at, at)
    local out = {}
    if first == "{" then
        return out, read_list(text, at, "}", function(from)
            if text:sub(from, from) ~= '"' then fail(from, "expected a key at column " .. from) end
            local key, after = read_string(text, from)
            after = skip(text, after)
            if text:sub(after, after) ~= ":" then fail(after, "expected ':' at column " .. after) end
            out[key], after = read_value(text, after + 1)
            return after
        end)
    elseif first == "[" then
        local count = 0
        return out, read_list(text, at, "]", function(from)
            count = count + 1
            local value, after = read_value(text, from)
            out[count] = value
            return after
        end)
    elseif first == '"' then
        return read_string(text, at)
    end
    local number = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", at)
    if number and tonumber(number) then return tonumber(number), at + #number end
    for _, literal in ipairs(LITERALS) do
        if text:sub(at, at + #literal[1] - 1) == literal[1] then return literal[2], at + #literal[1] end
    end
    fail(at, "no valid JSON value at column " .. at)
end

function M.decode(text)
    local ok, value, after = pcall(read_value, text, 1)
    if ok then return value, after end
    if type(value) ~= "table" then error(value, 2) end
    return nil, value.at, value.message
end

return M
