-- The tests are written for Linux: files in /tmp, and commands such as rm and mkdir. On Windows
-- this sends /tmp to a folder of its own for each run, and the commands to Git Bash. Elsewhere it
-- does nothing. The tests and the plugin keep seeing /tmp.
if package.config:sub(1, 1) ~= "\\" then return end

local ffi = require("ffi")
ffi.cdef [[
    unsigned long GetFileAttributesA(const char *path);
    int CreateDirectoryA(const char *path, void *security);
    int MoveFileExA(const char *from, const char *to, unsigned long flags);
    unsigned long GetCurrentProcessId(void);
]]
local kernel = ffi.load("kernel32")

local open, remove, rename, execute, popen = io.open, os.remove, os.rename, os.execute, io.popen
local load_file, do_file, lines = loadfile, dofile, io.lines

local base = (os.getenv("TEMP") or "."):gsub("\\", "/")
local root = string.format("%s/xray-tests-%d", base, tonumber(kernel.GetCurrentProcessId()))

local function real(path)
    if type(path) ~= "string" then return path end
    if path == "/tmp" then return root end
    return path:sub(1, 5) == "/tmp/" and root .. path:sub(5) or path
end

local function is_dir(path)
    local flags = tonumber(kernel.GetFileAttributesA(path))
    return flags ~= 0xFFFFFFFF and math.floor(flags / 16) % 2 == 1
end

local function make_dirs(path)
    local so_far = path:match("^%a:/") or (path:sub(1, 1) == "/" and "/") or ""
    for part in path:sub(#so_far + 1):gmatch("[^/]+") do
        so_far = so_far .. part
        kernel.CreateDirectoryA(so_far, nil)
        so_far = so_far .. "/"
    end
    return is_dir(path)
end

make_dirs(root)

local shell = os.getenv("XRAY_TEST_SHELL")
for _, path in ipairs({ "C:/Program Files/Git/bin/bash.exe", "C:/Program Files (x86)/Git/bin/bash.exe" }) do
    local file = not shell and open(path, "rb")
    if file then file:close(); shell = path end
end

-- cmd.exe removes the outer quotes, so the command travels in a file.
local count = 0
local function script(command)
    if not shell then error("The tests need Git Bash (or XRAY_TEST_SHELL) to run: " .. command, 0) end
    count = count + 1
    local path = root .. "/.command-" .. count .. ".sh"
    local file = open(path, "wb") or error("cannot write " .. path, 0) -- the tests replace assert
    command = (" " .. command):gsub("([%s'\"=])/tmp%f[/%s'\"%z]", function(before) return before .. root end)
    file:write(command, "\n")
    file:close()
    return '""' .. shell .. '" "' .. path .. '""'
end

-- What the tests ask most often is answered without starting a program.
local function plain(argument)
    argument = argument:match("^%s*(.-)%s*$")
    local inside = argument:match("^'([^']*)'$") or argument:match('^"([^"$`\\]*)"$')
    return inside or (argument:find("[%s'\"*?$`\\;&|<>~]") == nil and argument ~= "" and argument) or nil
end

os.execute = function(command)
    if command == nil then return 1 end
    local bare = command:gsub("%s*2>/dev/null%s*$", "")
    local tested = bare:match("^test %-d (.+)$")
    tested = tested and plain(tested)
    if tested then return is_dir(real(tested)) and 0 or 256 end
    local made = bare:match("^mkdir %-p (.+)$")
    made = made and plain(made)
    if made then return make_dirs(real(made)) and 0 or 256 end
    -- A test that stops midway leaves its files open, and Windows does not delete an open file
    if command:find("^rm ") then collectgarbage() collectgarbage() end
    return execute(script(command))
end

io.popen = function(command, mode) return popen(script(command), mode) end

-- Linux does not rewrite line ends; the project's own files keep the usual reading.
io.open = function(path, mode)
    local target = real(path)
    mode = mode or "r"
    if target ~= path and not mode:find("b") then mode = mode .. "b" end
    return open(target, mode)
end
io.lines = function(path, ...)
    if path == nil then return lines() end
    return lines(real(path), ...)
end
os.remove = function(path) return remove(real(path)) end
os.rename = function(from, to)
    local source, target = real(from), real(to)
    if source == from and target == to then return rename(from, to) end
    if kernel.MoveFileExA(source, target, 1) ~= 0 then return true end -- 1: replace, as Linux does
    return nil, from .. ": cannot be renamed", 2
end
loadfile = function(path, ...) return load_file(real(path), ...) end
dofile = function(path) return do_file(real(path)) end

return {
    root = root,
    finish = function() -- only this run's own folder
        if shell and root:match("/xray%-tests%-%d+$") then execute('""' .. shell .. '" -c "rm -rf \'' .. root .. '\'""') end
    end,
}
