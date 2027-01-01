--[[
    xray_zip.lua
    Minimal ZIP writer (store method) for character-map companion bundles.
    Avoids Android os.execute/unzip subprocesses.
]]

local M = {}

local bit = require("bit")

local function crc32(data)
    local crc = 0xFFFFFFFF
    for i = 1, #data do
        crc = bit.bxor(crc, data:byte(i))
        for _ = 1, 8 do
            if bit.band(crc, 1) ~= 0 then
                crc = bit.bxor(bit.rshift(crc, 1), 0xEDB88320)
            else
                crc = bit.rshift(crc, 1)
            end
        end
    end
    return bit.bxor(crc, 0xFFFFFFFF)
end

local function u16(n)
    n = n % 65536
    return string.char(n % 256, math.floor(n / 256))
end

local function u32(n)
    n = n % 4294967296
    local b1 = n % 256
    n = math.floor(n / 256)
    local b2 = n % 256
    n = math.floor(n / 256)
    local b3 = n % 256
    n = math.floor(n / 256)
    local b4 = n % 256
    return string.char(b1, b2, b3, b4)
end

function M.writeStoreZip(path, files)
    if type(path) ~= "string" or type(files) ~= "table" or #files == 0 then
        return nil, "missing zip path or files"
    end
    local chunks = {}
    local centrals = {}
    local offset = 0
    for _, file in ipairs(files) do
        local name = tostring(file.name or "")
        local data = tostring(file.data or "")
        if name == "" then
            return nil, "zip entry missing name"
        end
        local crc = crc32(data)
        local local_header = "PK\3\4"
            .. u16(20)
            .. u16(0)
            .. u16(0)
            .. u16(0)
            .. u16(0)
            .. u32(crc)
            .. u32(#data)
            .. u32(#data)
            .. u16(#name)
            .. u16(0)
            .. name
        table.insert(chunks, local_header)
        table.insert(chunks, data)
        local central = "PK\1\2"
            .. u16(20)
            .. u16(20)
            .. u16(0)
            .. u16(0)
            .. u16(0)
            .. u16(0)
            .. u32(crc)
            .. u32(#data)
            .. u32(#data)
            .. u16(#name)
            .. u16(0)
            .. u16(0)
            .. u16(0)
            .. u16(0)
            .. u32(0)
            .. u32(offset)
            .. name
        table.insert(centrals, central)
        offset = offset + #local_header + #data
    end
    local central_blob = table.concat(centrals)
    local end_record = "PK\5\6"
        .. u16(0)
        .. u16(0)
        .. u16(#files)
        .. u16(#files)
        .. u32(#central_blob)
        .. u32(offset)
        .. u16(0)
    local tmp = path .. ".tmp"
    local fh, err = io.open(tmp, "wb")
    if not fh then return nil, err or "cannot write zip" end
    fh:write(table.concat(chunks))
    fh:write(central_blob)
    fh:write(end_record)
    fh:close()
    os.remove(path)
    local ok = os.rename(tmp, path)
    if not ok then return nil, "cannot rename zip" end
    return path
end

return M
