require("spec/spec_helper")

local Companion = require("xray_companion")
local json = require("json")
local createMockPlugin = _G.createMockPlugin
local original_json_encode, original_json_decode = json.encode, json.decode

local function quote_json_string(value)
    value = value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
    return '"' .. value .. '"'
end

local function encode_json(value)
    if value == nil then return "null" end
    local value_type = type(value)
    if value_type == "string" then return quote_json_string(value) end
    if value_type == "number" then return tostring(value) end
    if value_type == "boolean" then return value and "true" or "false" end
    if value_type == "table" then
        local count = 0
        for _ in pairs(value) do count = count + 1 end
        if count > 0 and #value == count then
            local parts = {}
            for index = 1, #value do parts[index] = encode_json(value[index]) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local parts = {}
        for key, item in pairs(value) do
            parts[#parts + 1] = quote_json_string(tostring(key)) .. ":" .. encode_json(item)
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "null"
end

local function decode_json(text)
    local index = 1
    local function fail() error("invalid json") end
    local function skip_ws()
        while text:sub(index, index):match("%s") do index = index + 1 end
    end
    local parse_value
    local function parse_string()
        if text:sub(index, index) ~= '"' then fail() end
        index = index + 1
        local out = {}
        while true do
            local char = text:sub(index, index)
            if char == "" then fail() end
            if char == '"' then
                index = index + 1
                break
            elseif char == "\\" then
                local escaped = text:sub(index + 1, index + 1)
                if escaped == "n" then table.insert(out, "\n")
                elseif escaped == "t" then table.insert(out, "\t")
                elseif escaped == "r" then table.insert(out, "\r")
                elseif escaped == "b" then table.insert(out, "\b")
                elseif escaped == "f" then table.insert(out, "\f")
                elseif escaped == "u" then
                    local code = tonumber(text:sub(index + 2, index + 5), 16)
                    if not code then fail() end
                    table.insert(out, string.char(code))
                    index = index + 6
                else table.insert(out, escaped) end
                index = index + 2
            else
                table.insert(out, char)
                index = index + 1
            end
        end
        return table.concat(out)
    end
    local function parse_number()
        local number = text:match("^%-?%d+%.?%d*[eE]?[+-]?%d*", index)
        if not number then fail() end
        index = index + #number
        return tonumber(number)
    end
    parse_value = function()
        skip_ws()
        local char = text:sub(index, index)
        if char == "{" then
            index = index + 1
            local result = {}
            skip_ws()
            if text:sub(index, index) == "}" then index = index + 1; return result end
            while true do
                local key = parse_string()
                skip_ws()
                if text:sub(index, index) ~= ":" then fail() end
                index = index + 1
                result[key] = parse_value()
                skip_ws()
                local separator = text:sub(index, index)
                if separator == "," then index = index + 1
                elseif separator == "}" then index = index + 1; break
                else fail() end
            end
            return result
        elseif char == "[" then
            index = index + 1
            local result = {}
            skip_ws()
            if text:sub(index, index) == "]" then index = index + 1; return result end
            while true do
                table.insert(result, parse_value())
                skip_ws()
                local separator = text:sub(index, index)
                if separator == "," then index = index + 1
                elseif separator == "]" then index = index + 1; break
                else fail() end
            end
            return result
        elseif char == '"' then
            return parse_string()
        elseif text:sub(index, index + 3) == "true" then index = index + 4; return true
        elseif text:sub(index, index + 4) == "false" then index = index + 5; return false
        elseif text:sub(index, index + 3) == "null" then index = index + 4; return nil
        else
            return parse_number()
        end
    end
    local value = parse_value()
    skip_ws()
    if index <= #text then fail() end
    return value
end

json.encode = encode_json
json.decode = decode_json

describe("xray live companion pull", function()
    local plugin, store, tmpdir, slug, ged_path, sidecar_path, imported, refreshed, applied

    local function write_file(path, content)
        local fh = io.open(path, "w")
        if not fh then error("cannot write " .. path) end
        fh:write(content)
        fh:close()
    end

    local function read_file(path)
        local fh = io.open(path, "r")
        if not fh then return nil end
        local content = fh:read("*a")
        fh:close()
        return content
    end

    local function write_state(state)
        write_file(plugin:liveSyncStatePath(), json.encode(state))
    end

    local function setup()
        tmpdir = os.getenv("TMPDIR") or "/tmp"
        slug = "live-spec-" .. tostring(os.time()) .. "-" .. tostring(math.random(1000, 9999))
        ged_path = tmpdir .. "/" .. slug .. ".ged"
        sidecar_path = tmpdir .. "/" .. slug .. ".xray.json"
        os.remove(ged_path)
        os.remove(sidecar_path)

        plugin = createMockPlugin()
        for k, v in pairs(Companion) do plugin[k] = v end
        plugin._live_sync_state_path = tmpdir .. "/live-spec-state.json"
        os.remove(plugin:liveSyncStatePath())
        plugin._live_sync_warned = false
        plugin.ai_helper.settings = {
            companion_url = "http://companion.test",
            companion_token = "secret-token",
            companion_pull_auto = false,
            companion_pull_interval = 60,
        }

        local graph = { people = {}, families = {}, associations = {}, series_slug = slug }
        store = {
            getExportPath = function(_, s)
                assert.are.equal(slug, s)
                return ged_path
            end,
            ensureDirectory = function() return true end,
            firstSeenFromSnapshots = function() return {} end,
            importParsedGedcom = function(_, current, parsed, ctx)
                imported = { parsed = parsed, ctx = ctx }
                current.people = parsed.people or {}
                current.families = parsed.families or {}
                current.associations = parsed.associations or {}
                return current, { people = 1, family_count = 0, association_count = 0 }
            end,
            save = function() end,
        }
        imported = nil
        refreshed = nil
        applied = nil
        plugin.getSeriesGraphStore = function() return store end
        plugin.getSeriesGraphContext = function()
            return { slug = slug, series_name = "Spec Series", book_index = 1, chapter_index = 1 }
        end
        plugin.syncSeriesGraphFromBook = function()
            return graph, { slug = slug, series_name = "Spec Series", book_index = 1, chapter_index = 1 }, store
        end
        plugin.applyImportedGraphToBookCache = function() applied = true end
        plugin.onSeriesGraphRefreshed = function() refreshed = true end

        plugin.last_response = nil
        plugin.httpGetJsonAsync = function(_, url, token, callback)
            plugin.last_url = url
            plugin.last_token = token
            local response = plugin.response or { ok = true, ged = "", sidecar = nil, content_hash = "none" }
            callback(200, json.encode(response))
        end
    end

    before_each(setup)

    after_each(function()
        os.remove(ged_path)
        os.remove(sidecar_path)
        os.remove(plugin:liveSyncStatePath())
        os.remove(tmpdir .. "/live-spec-state.json")
    end)

    it("defaults auto-pull off and polls every 60 seconds", function()
        assert.is_false(plugin:companionAutoPullEnabled())
        assert.are.equal(60, plugin:companionPullIntervalSeconds())
    end)

    it("starts and stops background polling", function()
        local ui = package.loaded["ui/uimanager"]
        local original_schedule_in = ui.scheduleIn
        local scheduled = {}
        ui.scheduleIn = function(_, _, callback) scheduled[#scheduled + 1] = callback end
        plugin.ai_helper.settings.companion_pull_auto = true
        plugin.response = { ok = true, ged = "0 PULL\n", sidecar = {}, content_hash = "sha256:poll" }
assert.is_true(plugin:startCompanionPolling())
        assert.is_true(plugin._companion_pull_polling)
        assert.are.equal(1, #scheduled)
        scheduled[1]()
        assert.are.equal(2, #scheduled)
        assert.truthy(plugin.last_url and plugin.last_url:find("/api/live/sync/updated", 1, true))
        plugin:stopCompanionPolling()
        assert.is_false(plugin._companion_pull_polling)
        ui.scheduleIn = original_schedule_in
    end)

    it("requests the documented endpoint with slug and token", function()
        plugin.response = { ok = true, ged = "0 HEAD\n", sidecar = {}, content_hash = "sha256:remote" }
        local done
        plugin:pullCompanionUpdates({ on_done = function(ok, reason) done = { ok, reason } end })
        assert.truthy(plugin.last_url:find("/api/live/sync/updated", 1, true))
        assert.truthy(plugin.last_url:find("series_slug=" .. slug, 1, true))
        assert.truthy(plugin.last_url:find("token=secret-token", 1, true))
        assert.are.equal("secret-token", plugin.last_token)
        assert.are.equal(true, done[1])
    end)

    it("does nothing when the content hash matches", function()
        write_file(ged_path, "OLD GED")
        write_file(sidecar_path, "{\"old\":true}")
        write_state({
            content_hash = "sha256:remote",
            series_slug = slug,
            series = { [slug] = { content_hash = "sha256:remote", revision = 5 } },
        })
        plugin.response = {
            ok = true,
            ged = "NEW GED",
            sidecar = { new = true },
            content_hash = "sha256:remote",
            revision = 6,
        }
        local done
        plugin:pullCompanionUpdates({ on_done = function(ok, reason) done = { ok, reason } end })
        assert.are.equal("OLD GED", read_file(ged_path))
        assert.are.equal('{"old":true}', read_file(sidecar_path))
        assert.is_nil(imported)
        assert.is_false(refreshed)
        assert.is_false(applied)
        assert.are.equal("unchanged", done[2])
    end)

    it("downloads, replaces files, refreshes the graph and stores the new hash", function()
        write_file(ged_path, "OLD GED")
        write_file(sidecar_path, "{\"old\":true}")
        write_state({
            content_hash = "sha256:old",
            series_slug = slug,
            series = { [slug] = { content_hash = "sha256:old", revision = 4 } },
        })
        plugin.response = {
            ok = true,
            ged = "0 NEW\n1 INDI @I1@\n2 NAME New Person\n",
            sidecar = { new = true, version = 2 },
            content_hash = "sha256:new",
            revision = 9,
            version_at = "2026-12-29T12:00:00Z",
        }
        local done
        plugin:pullCompanionUpdates({ on_done = function(ok, reason) done = { ok, reason } end })
        assert.are.equal("0 NEW\n1 INDI @I1@\n2 NAME New Person\n", read_file(ged_path))
        assert.are.same({ new = true, version = 2 }, json.decode(read_file(sidecar_path)))
        assert.truthy(imported)
        assert.are.equal(slug, imported.ctx.slug)
        assert.is_true(refreshed)
        assert.is_true(applied)
        local state = json.decode(read_file(plugin:liveSyncStatePath()))
        assert.are.equal("sha256:new", state.series[slug].content_hash)
        assert.are.equal(9, state.series[slug].revision)
        assert.are.equal("sha256:new", state.content_hash)
        assert.are.equal("updated", done[2])
    end)

    it("treats an unchanged local hash as in sync when no state exists", function()
        local Crypto = require("xray_crypto")
        local ged = "0 LOCAL\n1 INDI @I1@\n2 NAME Local Person\n"
        local sidecar = '{"local":true}'
        write_file(ged_path, ged)
        write_file(sidecar_path, sidecar)
        local combined = Crypto:bytesToHex(Crypto:sha256(ged .. sidecar))
        plugin.response = {
            ok = true,
            ged = "SAME GED",
            sidecar = {},
            content_hash = "sha256:" .. combined,
        }
        local done
        plugin:pullCompanionUpdates({ on_done = function(ok, reason) done = { ok, reason } end })
        assert.are.equal("0 LOCAL\n1 INDI @I1@\n2 NAME Local Person\n", read_file(ged_path))
        assert.are.equal("unchanged", done[2])
        assert.is_nil(imported)
    end)

    it("silently skips network failures and does not rewrite files", function()
        write_file(ged_path, "OLD GED")
        write_file(sidecar_path, "{\"old\":true}")
        write_state({ content_hash = "sha256:old", series_slug = slug, series = { [slug] = { content_hash = "sha256:old" } } })
        local shown_before = #_G.ui_tracker.shown
        local done
        plugin.httpGetJsonAsync = function(_, _, _, callback) callback(nil, "timeout") end
        plugin:pullCompanionUpdates({ on_done = function(ok, reason) done = { ok, reason } end })
        assert.are.equal("OLD GED", read_file(ged_path))
        assert.are.equal('{"old":true}', read_file(sidecar_path))
        assert.are.equal("http_nil", done[2])
        assert.are.equal(shown_before, #_G.ui_tracker.shown)
    end)

    it("warns once when replacing a sidecar fails and keeps the previous GED", function()
        os.remove(sidecar_path)
        local ok_dir = io.open(sidecar_path, "w")
        assert.is_truthy(ok_dir)
        ok_dir:write("x")
        ok_dir:close()
        os.remove(sidecar_path)
        assert.is_truthy(os.execute("mkdir '" .. sidecar_path .. "'"))
        write_file(ged_path, "OLD GED")
        write_state({ content_hash = "sha256:old", series_slug = slug, series = { [slug] = { content_hash = "sha256:old" } } })
        plugin.response = {
            ok = true,
            ged = "NEW GED",
            sidecar = { new = true },
            content_hash = "sha256:new",
        }
        local shown_before = #_G.ui_tracker.shown
        local done
        plugin:pullCompanionUpdates({ on_done = function(ok, reason) done = { ok, reason } end })
        assert.are.equal("OLD GED", read_file(ged_path))
        assert.is_false(done[1])
        assert.are.equal(shown_before + 1, #_G.ui_tracker.shown)
        plugin:pullCompanionUpdates({})
        assert.are.equal(shown_before + 1, #_G.ui_tracker.shown)
        os.remove(sidecar_path)
    end)
end)

json.encode = original_json_encode
json.decode = original_json_decode