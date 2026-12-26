--[[
    xray_gemini_cache.lua
    Explicit Gemini context cache for the stable chapter-extraction prefix.
    The child process creates or reuses the cache, then sends only the chapter text.
]]

local M = {}

M.MIN_PREFIX_CHARS = 10000
M.TTL_SECONDS = 3600

function M.hash(text)
    text = tostring(text or "")
    local a, b = 1, 0
    for i = 1, #text do
        a = (a + text:byte(i)) % 65521
        b = (b + a) % 65521
    end
    return string.format("%d:%d:%d", a, b, #text)
end

function M.load(path)
    if not path or path == "" then return nil end
    local file = io.open(path, "r")
    if not file then return nil end
    local raw = file:read("*a")
    file:close()
    local ok, json = pcall(require, "json")
    if not ok or not json then return nil end
    local decoded_ok, data = pcall(json.decode, raw or "")
    if decoded_ok and type(data) == "table" then return data end
    return nil
end

function M.save(path, data)
    if not path or path == "" or type(data) ~= "table" then return false end
    local ok, json = pcall(require, "json")
    if not ok or not json then return false end
    local file = io.open(path, "w")
    if not file then return false end
    file:write(json.encode(data))
    file:close()
    return true
end

function M.cachedBody(cache_name, variable_text, generation_config, safety_settings)
    local ok, json = pcall(require, "json")
    if not ok or not json then return nil end
    return json.encode({
        cachedContent = cache_name,
        contents = {{ role = "user", parts = {{ text = variable_text or "" }} }},
        safetySettings = safety_settings,
        generationConfig = generation_config,
    })
end

function M.createBody(model, system_text, prefix)
    local ok, json = pcall(require, "json")
    if not ok or not json then return nil end
    return json.encode({
        model = "models/" .. tostring(model or ""),
        systemInstruction = { parts = {{ text = system_text or "" }} },
        contents = {{ role = "user", parts = {{ text = prefix or "" }} }},
        ttl = tostring(M.TTL_SECONDS) .. "s",
    })
end

-- http_post(url, headers, body) -> code, response_text
function M.prepare(req, http_post, log)
    log = log or function() end
    if type(req) ~= "table" or req.provider ~= "gemini" then return req end
    local prefix = req.cache_prefix
    local variable = req.cache_variable
    if type(prefix) ~= "string" or type(variable) ~= "string" or prefix == "" or variable == "" then
        return req
    end
    if #prefix < M.MIN_PREFIX_CHARS then
        log("AIHelper Child: Gemini cache skipped; stable prefix is below the cache floor.")
        return req
    end
    local model = req.model
    local key = M.hash(tostring(model) .. "\n" .. tostring(req.cache_system or "") .. "\n" .. prefix)
    local stored = M.load(req.cache_file)
    local name = nil
    if stored and stored.key == key and stored.name and tonumber(stored.expires_at or 0) > os.time() + 60 then
        name = stored.name
        log("AIHelper Child: Reusing Gemini context cache.")
    else
        local create_body = M.createBody(model, req.cache_system, prefix)
        local code, response = http_post(
            "https://generativelanguage.googleapis.com/v1beta/cachedContents",
            req.headers,
            create_body
        )
        if tonumber(code) == 200 and response then
            local ok, json = pcall(require, "json")
            local parsed_ok, parsed = false, nil
            if ok and json then parsed_ok, parsed = pcall(json.decode, response) end
            if parsed_ok and type(parsed) == "table" and type(parsed.name) == "string" then
                name = parsed.name
                M.save(req.cache_file, {
                    key = key,
                    name = name,
                    model = model,
                    expires_at = os.time() + M.TTL_SECONDS - 60,
                })
                log("AIHelper Child: Created Gemini context cache.")
            end
        else
            log("AIHelper Child: Gemini cache create failed (" .. tostring(code) .. "); sending the full prompt.")
        end
    end
    if not name then return req end
    local ok, json = pcall(require, "json")
    local decoded = nil
    if ok and json then
        local decoded_ok
        decoded_ok, decoded = pcall(json.decode, req.body or "")
        if not decoded_ok then decoded = nil end
    end
    local cached = M.cachedBody(
        name,
        variable,
        decoded and decoded.generationConfig or nil,
        decoded and decoded.safetySettings or nil
    )
    if not cached then return req end
    req.full_body = req.full_body or req.body
    req.body = cached
    req.cache_name = name
    return req
end

function M.forget(path)
    if path and path ~= "" then pcall(os.remove, path) end
end

return M
