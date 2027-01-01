-- AIHelper - Google Gemini & ChatGPT for X-Ray
local ok_http, http = pcall(require, "socket.http")
local ok_https, https = pcall(require, "ssl.https")
local ok_ltn12, ltn12 = pcall(require, "ltn12")
local ok_socket, socket = pcall(require, "socket")
local ok_socketutil, socketutil = pcall(require, "socketutil")

local process_ffi
do
    local ok_ffi, ffi = pcall(require, "ffi")
    if ok_ffi then
        pcall(function()
            ffi.cdef[[
                int close(int fd);
                int fork(void);
                int kill(int pid, int sig);
                int waitpid(int pid, int *status, int options);
                void _exit(int status);
            ]]
        end)
        process_ffi = ffi
    end
end

local SIGKILL = 9
local WNOHANG = 1
local REAP_INITIAL_DELAY = 0.1
local REAP_MAX_DELAY = 1
local REAP_MAX_ATTEMPTS = 10

local logger = require("logger")
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
local XRayLogger = require(plugin_path .. "xray_logger")
local Trapper = require("ui/trapper")
local utils = require(plugin_path .. "xray_utils")
local Kept = require(plugin_path .. "xray_kept_answers")

-- Series index for prompts: 3 -> "3", 2.5 -> "2.5"
local function formatSeriesIndex(index)
    local n = tonumber(index) or 1
    if n == math.floor(n) then return string.format("%d", n) end
    return tostring(n)
end

-- Optimization: Use rapidjson if available
local json_ok, json = pcall(require, "json")
if not json_ok then
    local _
    _, json = pcall(require, "rapidjson")
end

-- Single source of truth for default AI models
local DEFAULT_AI = {
    primary   = { provider = "gemini", model = "gemini-4-hydrogen" },
    secondary = { provider = "gemini", model = "gemini-3.5-flash-lite" },
}

local AIHelper = {
    path = ".",
    providers = {
        gemini = {
            name = "Google Gemini",
            enabled = true,
            api_key = nil,
        },
        chatgpt = {
            name = "ChatGPT",
            enabled = true,
            api_key = nil,
            endpoint = "https://api.openai.com/v1/chat/completions",
        },
        deepseek = {
            name = "DeepSeek",
            enabled = true,
            api_key = nil,
            endpoint = "https://api.deepseek.com/chat/completions",
        },
        claude = {
            name = "Anthropic Claude",
            enabled = true,
            api_key = nil,
            endpoint = "https://api.anthropic.com/v1/messages",
        },
        custom1 = {
            name = "Custom API 1",
            enabled = true,
            api_key = nil,
            endpoint = "",
            model = nil,
        },
        custom2 = {
            name = "Custom API 2",
            enabled = true,
            api_key = nil,
            endpoint = "",
            model = nil,
        }
    },
    default_provider = nil,
    current_language = "en",
    prompts = nil,
    trap_widget = nil,
}

-- Custom logger for X-Ray
function AIHelper:log(message)
    XRayLogger:log(message)
end

function AIHelper:isAnthropic(provider, endpoint)
    if provider == "claude" then return true end
    if (provider == "custom1" or provider == "custom2") then
        local prov = self.providers[provider]
        if prov and prov.format == "anthropic" then
            return true
        elseif prov and prov.format == "openai" then
            return false
        end
        if endpoint then
            return endpoint:find("/v1/messages") ~= nil or endpoint:find("/messages") ~= nil
        end
    end
    return false
end

--- Parse newline-separated "Header-Name: value" entries from provider_config.extra_headers
--- and apply them to the headers table (replacing any case-variant duplicate keys).
function AIHelper:applyExtraHeaders(headers, provider_config)
    if type(headers) ~= "table" or type(provider_config) ~= "table" then
        return headers
    end
    local raw = provider_config.extra_headers
    if type(raw) ~= "string" or raw == "" then
        return headers
    end

    for line in raw:gmatch("[^\r\n]+") do
        local name, value = line:match("^([^:]+):(.*)$")
        if name and value then
            name = name:match("^%s*(.-)%s*$")
            value = value:match("^%s*(.-)%s*$")
            if name ~= "" and value ~= "" and not name:find("[%s%c]") then
                local lower_name = name:lower()
                for existing_k in pairs(headers) do
                    if type(existing_k) == "string" and existing_k:lower() == lower_name and existing_k ~= name then
                        headers[existing_k] = nil
                    end
                end
                headers[name] = value
            end
        end
    end
    return headers
end


-- Strip invalid UTF-8 sequences and disallowed control bytes from a string.
-- Byte-based string.sub() throughout the plugin can slice multi-byte UTF-8
-- characters mid-sequence, leaving an invalid prefix/suffix that makes the
-- JSON request body non-parseable to strict APIs like OpenAI's.
function AIHelper:sanitize_utf8(s)
    if not s or s == "" then return s or "" end
    local out, i, len = {}, 1, #s
    while i <= len do
        local b = s:byte(i)
        if b < 0x80 then
            -- ASCII: keep printable + tab/LF/CR, replace other C0 controls with space
            if b >= 0x20 or b == 0x09 or b == 0x0A or b == 0x0D then
                out[#out+1] = string.char(b)
            else
                out[#out+1] = " "
            end
            i = i + 1
        elseif b < 0xC2 then
            -- Stray continuation byte (0x80-0xBF) or overlong start (0xC0-0xC1): drop
            i = i + 1
        elseif b < 0xE0 then
            -- 2-byte sequence
            local b2 = s:byte(i + 1)
            if b2 and b2 >= 0x80 and b2 < 0xC0 then
                out[#out+1] = s:sub(i, i + 1)
                i = i + 2
            else
                i = i + 1
            end
        elseif b < 0xF0 then
            -- 3-byte sequence
            local b2, b3 = s:byte(i + 1), s:byte(i + 2)
            if b2 and b3 and b2 >= 0x80 and b2 < 0xC0 and b3 >= 0x80 and b3 < 0xC0 then
                out[#out+1] = s:sub(i, i + 2)
                i = i + 3
            else
                i = i + 1
            end
        elseif b < 0xF5 then
            -- 4-byte sequence
            local b2, b3, b4 = s:byte(i + 1), s:byte(i + 2), s:byte(i + 3)
            if b2 and b3 and b4
                and b2 >= 0x80 and b2 < 0xC0
                and b3 >= 0x80 and b3 < 0xC0
                and b4 >= 0x80 and b4 < 0xC0 then
                out[#out+1] = s:sub(i, i + 3)
                i = i + 4
            else
                i = i + 1
            end
        else
            -- Invalid leading byte (0xF5-0xFF)
            i = i + 1
        end
    end
    return table.concat(out)
end

-- Backward compatibility for internal calls
local sanitize_utf8 = function(s) return AIHelper:sanitize_utf8(s) end

local function is_openai_reasoning_model(model)
    local major = tonumber(model:match("^gpt%-(%d+)"))
    return (major and major >= 5) or model:match("^o%d") ~= nil
end

local function is_claude_adaptive_model(model)
    if not model then return false end
    local m = model:lower()
    -- Legacy 3.x models
    if m:find("claude%-3") or m:find("/claude%-3") or m:find("^3[%.%-]") then
        return false
    end
    -- 4.5 models (e.g. claude-haiku-4-5, claude-sonnet-4-5)
    if m:find("4[%.-]5") then
        return false
    end
    -- 4.6+ models (e.g. claude-sonnet-4-6, claude-opus-4-6)
    if m:find("4[%.-][6-9]") then
        return true
    end
    -- 5.x+ models (e.g. claude-sonnet-5, claude-sonnet-5-5, claude-haiku-5-5, claude-6, etc.)
    local v_major = m:match("%-(%d+)[%.-]%d+") or m:match("%-(%d+)")
    if v_major and tonumber(v_major) and tonumber(v_major) >= 5 then
        return true
    end
    return false
end
AIHelper.isClaudeAdaptiveModel = is_claude_adaptive_model

local function configure_claude_payload(req_body, model, current_effort, is_reasoning, logger)
    local is_adaptive = is_claude_adaptive_model(model)
    if is_adaptive then
        req_body.max_tokens = math.max(req_body.max_tokens or 8192, 16000)
        if current_effort then
            req_body.thinking = { type = "adaptive" }
            req_body.output_config = { effort = current_effort }
        end
    else
        -- Extended thinking for older Claude models (e.g., 3.7, 4.5)
        if current_effort and (model:find("sonnet") or model:find("opus") or model:find("haiku") or model:find("claude")) then
            local effort_map = { low = 2048, medium = 4096, high = 8192 }
            local budget = effort_map[current_effort] or 4096
            if model:find("haiku") and budget > 2000 then
                if logger then
                    logger(string.format("AIHelper: Legacy Haiku detected — capping thinking budget from %d to 2000 (haiku max_tokens=8192)", budget))
                end
                budget = 2000
                req_body.max_tokens = 8192
            else
                req_body.max_tokens = budget + 8000
            end
            req_body.thinking = { type = "enabled", budget_tokens = budget }
        end
    end

    if is_reasoning then
        req_body.max_tokens = 32000
    end
end

function AIHelper:getChatGPTTokenConfig(model)
    -- OpenAI reasoning models (o1, o3) and newer generations (gpt-5+) REQUIRE max_completion_tokens.
    -- Modern flagship models (gpt-4o, gpt-4o-mini) also support it.
    if is_openai_reasoning_model(model) or model:find("^gpt%-4o") then
        return "max_completion_tokens", 32000
    end
    
    -- DeepSeek (all v4 models) and older GPT-4 models do NOT support max_completion_tokens 
    -- in their official APIs and will return a 400 error. They require the standard max_tokens.
    if model:find("deepseek") or model:find("%-r1") or model:find("/r1") then
        return "max_tokens", 32000
    end
    
    -- Raise the default from 8192 to 16384 for other models.
    return "max_tokens", 16384
end

-- Adjust an OpenAI-format payload for a custom slot marked "Is Reasoning Model".
function AIHelper:configureCustomReasoningPayload(req_body, provider_id, endpoint, token_param)
    if provider_id ~= "custom1" and provider_id ~= "custom2" then return end
    if not (self.settings and self.settings[provider_id .. "_is_reasoning"]) then return end

    -- Raise the existing limit rather than adding a second, conflicting one.
    -- Keep this at 32000: OpenRouter only routes to providers that allow the requested
    -- length, and many reasoning models (e.g. DeepSeek R1) stop at 32768.
    req_body[token_param] = math.max(req_body[token_param] or 0, 32000)

    if (endpoint or ""):find("openrouter.ai", 1, true) then
        -- Some models default to "max" effort and spend the whole limit thinking, so always
        -- send one. OpenRouter maps unsupported levels to the nearest supported level.
        local effort = self.settings.reasoning_effort or "medium"
        req_body.reasoning_effort = nil
        req_body.reasoning = { effort = effort }
        if (req_body.model or ""):find("^openai/") then
            req_body.response_format = nil  -- incompatible with reasoning effort
        end
        self:log(string.format("AIHelper: Custom slot %s reasoning model: effort %s, %s %d", provider_id, effort, token_param, req_body[token_param]))
    end
end

-- Resolve the effective model name for a request.
-- The model picker historically stored the slot name ("custom1"/"custom2") as a
-- placeholder model when the slot's model was configured in xray_config.lua
-- rather than through the API Keys UI. Never send that placeholder to the API:
-- fall back to the slot's configured model instead (issue #86).
function AIHelper:resolveModel(provider_id, model)
    if model == "" then model = nil end
    if provider_id == "custom1" or provider_id == "custom2" then
        if not model or model == provider_id then
            local slot = self.providers[provider_id]
            local slot_model = slot and slot.model
            if slot_model and slot_model ~= "" then
                return slot_model
            end
            if model then
                self:log("AIHelper: WARNING: no model configured for " .. provider_id
                    .. " (set " .. provider_id .. "_model in xray_config.lua or the API Keys menu)")
                return nil
            end
        end
    end
    return model
end

function AIHelper:setTrapWidget(trap_widget) self.trap_widget = trap_widget end
function AIHelper:resetTrapWidget() self.trap_widget = nil end

function AIHelper:makeRequest(url, headers, request_body, timeout, maxtime)
    -- Increased default timeout to 600s (10m) to accommodate reasoning models at xhigh effort
    timeout = timeout or 600; maxtime = maxtime or 1200
    local function performRequest()
        local http_req = require("socket.http"); local https_req = require("ssl.https")
        local ltn12_req = require("ltn12"); local socketutil_req = require("socketutil")
        https_req.cert_verify = false; socketutil_req:set_timeout(timeout, maxtime)
        local response_body = {}
        local request = { url = url, method = "POST", headers = headers or {}, source = ltn12_req.source.string(request_body or ""), sink = socketutil_req.table_sink(response_body) }
        local ok, code, response_headers, status
        local pcall_ok, pcall_err = pcall(function() ok, code, response_headers, status = http_req.request(request) end)
        if not pcall_ok then return nil, "error_crash", tostring(pcall_err) end
        socketutil_req:reset_timeout()
        local response_text = table.concat(response_body)
        if response_headers and response_headers["content-length"] then
            local clen = tonumber(response_headers["content-length"])
            if clen and #response_text < clen then return nil, "error_incomplete", "Incomplete response" end
        end
        if ok == nil and (code == "timeout" or tostring(code):find("timeout")) then return nil, "error_timeout", "Connection timed out" end
        return ok, code, response_text, status
    end
    
    if self.trap_widget and Trapper and Trapper.dismissableRunInSubprocess then
        local completed, ok, code, response_text, status = Trapper:dismissableRunInSubprocess(performRequest, self.trap_widget)
        if not completed then return nil, "USER_CANCELLED", "Request cancelled" end
        return ok, code, response_text, status
    else
        return performRequest()
    end
end

-- Build all possible HTTP request parameters (primary and fallback) for a comprehensive fetch.
-- Returns: { {url, headers, body, provider, model}, ... } or nil, error_code, error_msg
local OUTPUT_LANGUAGE_NAMES = {
    en = "English",
    de = "German (Deutsch)",
    fr = "French (Français)",
    ru = "Russian (Русский)",
    zh_CN = "Simplified Chinese (简体中文)",
    zh = "Chinese",
    ja = "Japanese (日本語)",
    tr = "Turkish (Türkçe)",
    pt_br = "Portuguese (Português)",
    pt = "Portuguese",
    es = "Spanish (Español)",
    uk = "Ukrainian (Українська)",
    hu = "Hungarian (Magyar)",
    nl = "Dutch (Nederlands)",
    pl = "Polish (Polski)",
    id = "Indonesian (Bahasa Indonesia)",
    ms = "Malay (Bahasa Melayu)",
    ar = "Arabic (العربية)",
    it = "Italian (Italiano)",
    sr = "Serbian (Српски)",
    sk = "Slovak (Slovenčina)",
    cs = "Czech (Čeština)",
    ko = "Korean",
    no = "Norwegian",
    nb = "Norwegian",
    sv = "Swedish",
    da = "Danish",
    fi = "Finnish",
    vi = "Vietnamese",
    th = "Thai",
    el = "Greek",
    he = "Hebrew",
    hi = "Hindi",
    ro = "Romanian",
}

function AIHelper:getEffectiveOutputLanguage()
    local lang = self.target_book_language
    if type(lang) == "string" and lang ~= "" and lang ~= "auto" and lang ~= "book" then
        return lang
    end
    lang = self.resolved_language
    if type(lang) == "string" and lang ~= "" and lang ~= "auto" and lang ~= "book" then
        return lang
    end
    lang = self.current_language
    if type(lang) == "string" and lang ~= "" and lang ~= "auto" and lang ~= "book" then
        return lang
    end
    return "en"
end

function AIHelper:getTargetLanguageLabel(code)
    code = code or self:getEffectiveOutputLanguage()
    local label = OUTPUT_LANGUAGE_NAMES[code] or OUTPUT_LANGUAGE_NAMES[code:lower()]
    if not label and code:find("[_-]") then
        local short_code = code:match("^([^_-]+)")
        label = short_code and OUTPUT_LANGUAGE_NAMES[short_code:lower()]
    end
    return label or tostring(code)
end

function AIHelper:getTargetLanguageMandate()
    local code = self:getEffectiveOutputLanguage()
    local label = self:getTargetLanguageLabel(code)
    return string.format(
        "CRITICAL OUTPUT LANGUAGE REQUIREMENT:\n- Write ALL human-readable JSON string values (including descriptions, roles, occupations, genders, biographies, definitions, expansions, categories, timeline events, state-change notes, reasons, error messages, and relationship labels) STRICTLY in %s (%s).\n- Relationship fields `rela`, `reciprocal`, and `label` are human-readable and must use %s. Do not write them in English unless %s is English.\n- Keep JSON object keys, boolean values, and machine enum codes (such as `book_type`, `status`, and FAM `type` values) exact as specified.",
        label, code, label, label
    )
end

function AIHelper:relationLanguageInstruction()
    local code = self:getEffectiveOutputLanguage()
    local label = self:getTargetLanguageLabel(code)
    return table.concat({
        "RELATION LABEL LANGUAGE:",
        "- Write every human-readable relation string strictly in " .. label .. " (" .. code .. ").",
        "- This includes `rela`, `reciprocal`, `label`, and any pair phrase.",
        "- Do not write relation labels in English unless the output language is English.",
        "- Do not copy English example words such as Ally, Rival, Mentor, Servant, Uncle, Aunt, or Grandparent into the JSON.",
        "- FAM `type` stays a machine code: spouse, parent, child, sibling, grandparent, grandchild, uncle, aunt, niece, nephew, cousin.",
        self:kinshipRulesInstruction(),
    }, "\n")
end

-- Sent with every request that can return relations.
function AIHelper:kinshipRulesInstruction()
    return table.concat({
        "BLOOD RELATIVES AND RELATIVES BY MARRIAGE (CRITICAL):",
        "- parent, child, and sibling mean blood only. Use them only when the text shows that the person was born of that parent, or that both people were born of the same parent.",
        "- Mother-in-law, father-in-law, son-in-law, daughter-in-law, brother-in-law, and sister-in-law are NOT blood. Always return them as kind=ASSO, type=asso, with `from_role` and `to_role` naming the exact in-law role of each person in the output language. Do the same for step-parents and stepchildren.",
        "- The application works out in-laws, step-parents, uncles, nephews, cousins and grandparents from marriages, parents and siblings. So when the text proves the steps behind such a word (whose wife she is, whose brother he is), also return those FAM spouse, parent, or sibling links. Do not guess a step the text leaves out: then the word alone is enough.",
        "- Example: {\"kind\":\"ASSO\",\"type\":\"asso\",\"from\":\"Wife's mother\",\"to\":\"Husband\",\"from_role\":\"mother-in-law\",\"to_role\":\"son-in-law\"} (roles written in the output language).",
        "- People, especially in medieval and historical settings, often call a mother-in-law 'mother', a father-in-law 'father', a brother-in-law 'brother', or a sister-in-law 'sister'. Allies, clergy, and sovereigns also say 'brother', 'father', 'son', or 'cousin' as a courtesy. A form of address is never proof of blood.",
        "- Before returning parent, child, or sibling, check both people's known spouses. If the link exists only through a marriage, it is an in-law link.",
        "- A marriage links only the two spouses (FAM spouse). Never make a wife's parents, brothers, or sisters the blood relatives of her husband, or a husband's those of his wife. Spouses are never siblings.",
        "- Return only the parent the text states. Do not add that parent's spouse as the other parent unless the text says so: a child may come from another marriage or from outside marriage.",
        "- If you cannot tell whether a link is by blood or by marriage, do not return a FAM link.",
        "- Engaged, betrothed, promised, or lovers is NOT spouse. Return kind=ASSO with that exact role until the text says they are married.",
        "- A companion, friend, brother-in-arms, vassal, godfather, or predecessor of someone's father is not a relative of that person. Read whose father, son, or uncle the sentence speaks about before naming the two people.",
        "- Use the kinship word the text uses. Never turn a cousin into an uncle, a nephew into a son, or a grandson into a son. 'Descendant' and 'ancestor' are not parent or child.",
        "- When no FAM type names the exact degree the text gives (great-uncle, great-niece, half-brother, second cousin, foster child, godmother), do not round it to the nearest one. Return kind=ASSO with the exact word in `from_role` and `to_role`. A known link with a rounded degree is a mistake to correct.",
        self:nameIdentityInstruction(),
    }, "\n")
end

-- Kept in English for every language, next to the kinship rules: the two mistakes come together.
function AIHelper:nameIdentityInstruction()
    return table.concat({
        "WHO IS WHO (CRITICAL, CHECK BEFORE EVERY ALIAS AND EVERY RELATION):",
        "- The number after a ruler's name is part of the identity. Edric III, Edric IV, and Edric V are three people. Never list one of them as an alias of another.",
        "- An epithet can name a different person from the ruler of the moment: the reigning Edric V is not 'Saint Edric', his ancestor. A dead ancestor who is only remembered or invoked is not the living person of the same name.",
        "- Titles and bare given names pass from one person to the next: 'the king', 'King Edric', 'my lord', 'the Count of Northmarch', 'Lady Mira'. Decide from the date, the generation, and the sentence who holds it here. Do not store such a title as an alias when several known people could bear it.",
        "- Parents, children, and spouses belong to one person only. Before writing a FAM link, compare it with that person's known birth date, parents, and spouse. If it does not fit, the name means somebody else: find the right person or skip the link.",
        "- A parent is at least 12 years older than the child, and a grandparent at least 25 years older. If the known birth dates say otherwise, the link or the person is wrong. Skip it.",
        "- In `from` and `to`, write the full name exactly as the known list spells it. Never write a bare given name or a title there.",
        "- If you still hesitate between two people, leave the link and the alias out. A missing link can be added later. A wrong one spreads to the whole family.",
    }, "\n")
end

function AIHelper:getSystemInstructionText()
    local base = self.prompts and self.prompts.system_instruction or "Return valid JSON ONLY."
    local code = self:getEffectiveOutputLanguage()
    local has_book_or_resolved = (type(self.target_book_language) == "string" and self.target_book_language ~= "")
        or (type(self.resolved_language) == "string" and self.resolved_language ~= "")
    if code ~= "en" or has_book_or_resolved then
        local label = self:getTargetLanguageLabel(code)
        base = base .. string.format(" Write all human-readable JSON string values strictly in %s (%s).", label, code)
    end
    return base
end

function AIHelper:extractionThinkingConfig(model)
    model = tostring(model or "")
    if model:find("gemini%-3") or model:find("gemini%-4") then
        return { includeThoughts = false, thinkingLevel = "low" }
    end
    if model:find("2%.5") or model:find("flash") then
        return { includeThoughts = false, thinkingBudget = 1024 }
    end
    return nil
end

function AIHelper:buildComprehensiveRequest(title, author, context, prompt_override, opts)
    opts = opts or {}
    local prompt = prompt_override or self:createPrompt(title, author, context, "comprehensive_xray")
    local primary = self.settings.primary_ai or DEFAULT_AI.primary
    local secondary = self.settings.secondary_ai or DEFAULT_AI.secondary

    local requests = {}
    for _, ai in ipairs({ primary, secondary }) do
        local config = self.providers[ai.provider]
        if config and config.api_key and config.api_key ~= "" then
            local url, headers, body, stream_format
            local resolved_model = self:resolveModel(ai.provider, ai.model)
            if ai.provider == "gemini" then
                local model = resolved_model or DEFAULT_AI.primary.model
                local system_instruction_text = self:getSystemInstructionText()
                url = "https://generativelanguage.googleapis.com/v1beta/models/" .. model .. ":generateContent"
                headers = { ["Content-Type"] = "application/json", ["x-goog-api-key"] = config.api_key }
                
                local gen_config = { temperature = 0.2, maxOutputTokens = 16384 } -- default
                local current_effort = self.settings and self.settings.reasoning_effort
                
                -- Check for thinking support (Gemini 2.5, 3, and 4 series)
                if current_effort and (model:find("thinking") or model:find("2%.5") or model:find("3%.0") or model:find("3%.1") or model:find("gemini%-4") or model:find("pro") or model:find("flash")) then
                    if model:find("gemini%-3") or model:find("gemini%-4") then
                        -- Gemini 3 and 4 series use thinkingLevel
                        local level_map = { low = "low", medium = "medium", high = "high" }
                        gen_config.thinkingConfig = { 
                            includeThoughts = true,
                            thinkingLevel = level_map[current_effort] or "medium" 
                        }
                        -- Ensure maxOutputTokens leaves room for the response
                        gen_config.maxOutputTokens = 16384
                    else
                        -- Gemini 2.5 series uses thinkingBudget (integer)
                        local budget_map = { low = 1024, medium = 4096, high = 16384 }
                        local budget = budget_map[current_effort] or 4096
                        
                        -- Capping for constrained models if necessary (1.5 models were pre-thinking, 2.0-flash is 8k limit)
                        if (model:find("1%.5") or model:find("2%.0%-flash")) and budget > 2000 then
                            self:log(string.format("AIHelper: Constrained Gemini %s detected — capping thinking budget from %d to 2000 (limit=8192)", model, budget))
                            budget = 2000
                            gen_config.maxOutputTokens = 8192
                        else
                            gen_config.maxOutputTokens = budget + 8000
                        end
                        
                        gen_config.thinkingConfig = { 
                            includeThoughts = true,
                            thinkingBudget = budget 
                        }
                    end
                elseif opts.extraction then
                    -- Structured extraction does not need the model's default medium thinking.
                    -- An explicit reasoning_effort setting still wins above.
                    gen_config.thinkingConfig = self:extractionThinkingConfig(model)
                end
                
                body = json.encode({
                    contents = {{ role = "user", parts = {{ text = prompt }} }},
                    system_instruction = { parts = {{ text = system_instruction_text }} },
                    safetySettings = {
                        { category = "HARM_CATEGORY_SEXUALLY_EXPLICIT", threshold = "BLOCK_NONE" },
                        { category = "HARM_CATEGORY_HATE_SPEECH", threshold = "BLOCK_NONE" },
                        { category = "HARM_CATEGORY_HARASSMENT", threshold = "BLOCK_NONE" },
                        { category = "HARM_CATEGORY_DANGEROUS_CONTENT", threshold = "BLOCK_NONE" }
                    },
                    generationConfig = gen_config
                })
            elseif self:isAnthropic(ai.provider, config.endpoint) then
                local model = resolved_model or "claude-sonnet-5"
                url = config.endpoint or "https://api.anthropic.com/v1/messages"
                headers = {
                    ["Content-Type"] = "application/json",
                    ["anthropic-version"] = "2023-06-01"
                }
                local is_native_anthropic = (ai.provider == "claude") or (config.endpoint or ""):find("api.anthropic.com")
                if is_native_anthropic then
                    headers["x-api-key"] = config.api_key
                else
                    headers["Authorization"] = "Bearer " .. config.api_key
                end
                
                local is_openrouter = (ai.provider == "custom1" or ai.provider == "custom2")
                    and (config.endpoint or ""):find("openrouter.ai", 1, true)
                if is_openrouter then
                    headers["HTTP-Referer"] = "https://github.com/koreader/koreader-xray-plugin"
                    headers["X-Title"] = "KOReader X-Ray"
                end
                
                local system_instruction_text = self:getSystemInstructionText() .. " You MUST output strictly valid JSON, starting with '{'."
                
                local claude_messages = {
                    { role = "user", content = prompt }
                }

                local req_body = {
                    model = model,
                    max_tokens = 8192,
                    system = system_instruction_text,
                    messages = claude_messages
                }

                local current_effort = self.settings and self.settings.reasoning_effort
                local is_reasoning = self.settings and self.settings[ai.provider .. "_is_reasoning"]
                configure_claude_payload(req_body, model, current_effort, is_reasoning, function(msg) self:log(msg) end)
                if is_openrouter then
                    req_body.stream = true
                    headers["Accept"] = "text/event-stream"
                    stream_format = "anthropic"
                end
                
                body = json.encode(req_body)
            else
                local model = resolved_model or "gpt-6-luna"
                url = config.endpoint or "https://api.openai.com/v1/chat/completions"
                headers = { ["Content-Type"] = "application/json", ["Authorization"] = "Bearer " .. config.api_key }
                local system_instruction_text = self:getSystemInstructionText()
                local is_openai_reasoning = is_openai_reasoning_model(model)
                if is_openai_reasoning then
                    system_instruction_text = system_instruction_text .. " You MUST output strictly valid JSON, starting with '{'."
                else
                    -- OpenAI requires the word 'json' to appear somewhere in messages when using json_object mode.
                    -- Append a guaranteed-ASCII sentinel so localized prompts never trigger a 400 error.
                    if not system_instruction_text:lower():find("json") then
                        system_instruction_text = system_instruction_text .. " Respond in JSON format."
                    end
                end

                local instruction_role = "system"
                if is_openai_reasoning then
                    instruction_role = "developer"
                end

                local token_param, token_val = self:getChatGPTTokenConfig(model)
                local req_body = { 
                    model = model, 
                    messages = {
                        { role = instruction_role, content = system_instruction_text },
                        { role = "user", content = prompt }
                    }, 
                    response_format = { type = "json_object" },
                    [token_param] = token_val
                }
                
                -- DeepSeek V4 models reason inherently; official API does not support reasoning_effort and will return a 400 error.
                -- We only apply token ceiling adjustments here. Also catches legacy deepseek-reasoner stored values.
                if ai.provider == "deepseek" and (model:find("reasoner") or model:find("v4") or model:find("deepseek")) then
                    -- No effort mapping for official DeepSeek API to avoid 400 errors.
                    -- The 32k token ceiling is already handled by getChatGPTTokenConfig.
                end

                -- OpenAI gpt-5 and o-series: inject reasoning_effort (xhigh is a valid OpenAI value).
                -- IMPORTANT: response_format={json_object} is incompatible with reasoning_effort and causes a 400 error.
                -- When reasoning is active, drop response_format and rely on the system prompt JSON instruction.
                -- Also raise max_completion_tokens: GPT-5 models support 128k output; at xhigh effort
                -- OpenAI recommends reserving ~25k for reasoning, so 65k is a safe ceiling.
                if (ai.provider == "chatgpt" or ai.provider == "custom1" or ai.provider == "custom2")
                    and is_openai_reasoning then
                    local current_effort = self.settings and self.settings.reasoning_effort
                    if current_effort then
                        req_body.reasoning_effort = current_effort
                        req_body.response_format = nil  -- incompatible with reasoning_effort
                        if current_effort == "high" then
                            req_body[token_param] = 65000
                            self:log(string.format("AIHelper: OpenAI %s at %s effort — dropping json_object mode, raising max_completion_tokens to 65000", model, current_effort))
                        end
                    end
                end
                
                if ai.provider == "custom1" or ai.provider == "custom2" then
                    if (config.endpoint or ""):find("openrouter.ai", 1, true) then
                        headers["HTTP-Referer"]      = "https://github.com/koreader/koreader-xray-plugin"
                        headers["X-Title"] = "KOReader X-Ray"
                        headers["Accept"] = "text/event-stream"
                        req_body.stream = true
                        stream_format = "openai"
                    end
                    self:configureCustomReasoningPayload(req_body, ai.provider, config.endpoint, token_param)
                end
                
                body = json.encode(req_body)
            end
            self:applyExtraHeaders(headers, config)
            local request = {
                url = url,
                headers = headers,
                body = body,
                provider = ai.provider,
                model = resolved_model or ai.model,
                stream_format = stream_format,
            }
            if ai.provider == "gemini" and opts.extraction and opts.cache_prefix and opts.cache_variable then
                local ok_ds, DataStorage = pcall(require, "datastorage")
                if ok_ds and DataStorage and DataStorage.getSettingsDir then
                    request.cache_file = DataStorage:getSettingsDir() .. "/xray/gemini_prompt_cache.json"
                end
                request.cache_prefix = opts.cache_prefix
                request.cache_variable = opts.cache_variable
                request.cache_system = self:getSystemInstructionText()
                request.full_body = body
            end
            table.insert(requests, request)
        end
    end
    
    if #requests > 0 then
        return requests
    end
    return nil, "error_api", "No API key configured"
end

-- Check if at least one API key is configured
function AIHelper:hasApiKey()
    if self.providers.gemini and self.providers.gemini.api_key and self.providers.gemini.api_key ~= "" then return true end
    if self.providers.chatgpt and self.providers.chatgpt.api_key and self.providers.chatgpt.api_key ~= "" then return true end
    if self.providers.deepseek and self.providers.deepseek.api_key and self.providers.deepseek.api_key ~= "" then return true end
    if self.providers.claude and self.providers.claude.api_key and self.providers.claude.api_key ~= "" then return true end
    if self.providers.custom1 and self.providers.custom1.api_key and self.providers.custom1.api_key ~= "" then return true end
    if self.providers.custom2 and self.providers.custom2.api_key and self.providers.custom2.api_key ~= "" then return true end
    return false
end

local function getFFIUtil()
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok then
        ok, ffiutil = pcall(require, "ffiutil")
    end
    return ok and ffiutil or nil
end

function AIHelper:_clearAsyncChildState(pid)
    if self._async_child_pid == pid then
        self._async_child_pid = nil
        self._async_child_uses_process_group = nil
        self._async_result_file = nil
    end
end

function AIHelper:_isAsyncChildDone(pid)
    local ffiutil = getFFIUtil()
    if ffiutil and ffiutil.isSubProcessDone then
        local ok, done = pcall(ffiutil.isSubProcessDone, pid)
        if ok then return done == true end
    end

    if not process_ffi then return false end
    local ok, done = pcall(function()
        local result = process_ffi.C.waitpid(pid, nil, WNOHANG)
        return result == pid or result == -1
    end)
    return ok and done == true
end

-- Reap a completed child without touching a newer request that may have
-- replaced it.
function AIHelper:_reapAsyncChild(pid)
    if not pid or self._async_child_pid ~= pid then return false end

    if self:_isAsyncChildDone(pid) then
        self:_clearAsyncChildState(pid)
        return true
    end
    return false
end

function AIHelper:_terminateAsyncProcess(pid, use_process_group)
    if not process_ffi then return false end
    local ok, termination_requested = pcall(function()
        local group_killed = false
        if use_process_group then
            group_killed = process_ffi.C.kill(-pid, SIGKILL) == 0
        end
        local child_killed = process_ffi.C.kill(pid, SIGKILL) == 0
        return group_killed or child_killed
    end)
    return ok and termination_requested == true
end

function AIHelper:_scheduleAsyncChildReap(pid)
    self._async_children_to_reap = self._async_children_to_reap or {}
    if self._async_children_to_reap[pid] then return true end
    self._async_children_to_reap[pid] = true

    local ok, UIManager = pcall(require, "ui/uimanager")
    if not ok or not UIManager or not UIManager.scheduleIn then
        self._async_children_to_reap[pid] = nil
        return false
    end

    local attempts = 0
    local delay = REAP_INITIAL_DELAY
    local function stopTracking()
        local pending = self._async_children_to_reap
        if not pending then return end
        pending[pid] = nil
        if not next(pending) then
            self._async_children_to_reap = nil
        end
    end

    local collect
    collect = function()
        attempts = attempts + 1
        if self:_isAsyncChildDone(pid) then
            stopTracking()
            self:log("AIHelper: Collected async child process PID " .. tostring(pid))
        elseif attempts >= REAP_MAX_ATTEMPTS then
            stopTracking()
            self:log("AIHelper: Timed out waiting to collect async child PID " .. tostring(pid))
        else
            delay = math.min(delay * 2, REAP_MAX_DELAY)
            UIManager:scheduleIn(delay, collect)
        end
    end
    UIManager:scheduleIn(delay, collect)
    return true
end

function AIHelper:normalizeOpenRouterStream(response_text, stream_format)
    if stream_format ~= "openai" and stream_format ~= "anthropic" then
        return nil, "Unsupported OpenRouter stream format"
    end

    local content = {}
    local stream_complete = false
    local finish_reason = "stop"

    local normalized_stream = (response_text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    for event_block in (normalized_stream .. "\n\n"):gmatch("(.-)\n\n") do
        local data_lines = {}
        for line in (event_block .. "\n"):gmatch("(.-)\n") do
            local data = line:match("^data:(.*)$")
            if data then
                local value = data:gsub("^ ", "")
                table.insert(data_lines, value)
            end
        end

        local payload = table.concat(data_lines, "\n")
        if payload == "[DONE]" then
            stream_complete = true
        elseif payload ~= "" then
            local ok, event = pcall(json.decode, payload)
            if not ok or type(event) ~= "table" then
                return nil, "OpenRouter returned malformed stream data"
            end
            if event.error then
                local message = type(event.error) == "table" and event.error.message or event.error
                return nil, tostring(message or "OpenRouter stream failed")
            end

            if stream_format == "openai" then
                local choice = event.choices and event.choices[1]
                local delta = choice and choice.delta
                if delta and type(delta.content) == "string" then
                    table.insert(content, delta.content)
                end
                if choice then
                    if choice.finish_reason == "error" then
                        return nil, "OpenRouter stream failed"
                    elseif choice.finish_reason == "stop" or choice.finish_reason == "length" then
                        finish_reason = choice.finish_reason
                        stream_complete = true
                    end
                end
            else
                if event.type == "content_block_start"
                    and event.content_block
                    and type(event.content_block.text) == "string" then
                    table.insert(content, event.content_block.text)
                elseif event.type == "content_block_delta"
                    and event.delta
                    and event.delta.type == "text_delta"
                    and type(event.delta.text) == "string" then
                    table.insert(content, event.delta.text)
                elseif event.type == "message_stop" then
                    stream_complete = true
                elseif event.type == "error" then
                    return nil, "OpenRouter stream failed"
                end
            end
        end
    end

    if not stream_complete then
        return nil, "OpenRouter stream ended before completion"
    end

    local text = table.concat(content)
    if text == "" then
        return nil, "OpenRouter stream returned no text"
    end

    if stream_format == "anthropic" then
        return json.encode({
            content = {{ type = "text", text = text }},
        })
    end
    return json.encode({
        choices = {{
            finish_reason = finish_reason,
            message = { role = "assistant", content = text },
        }},
    })
end

-- One request runs at a time. Its answer waits in a file until whoever asked reads it, also
-- when the next request has started in the meantime: it was paid for.
function AIHelper:_ownsAsyncResult(result_file, pid)
    if self._async_child_pid == pid and self._async_result_file == result_file then return true end
    return self._async_unread ~= nil and self._async_unread[result_file] == pid
end

local WAITER_LEFT = 30 -- seconds without a question from its owner

-- The place of a waiting request in the line, or nil. Forgets those nobody asks about.
function AIHelper:_waitingPlace(ticket)
    local line, now = self._async_line or {}, os.time()
    for i = #line, 1, -1 do
        if line[i].ticket ~= ticket and now - line[i].asked > WAITER_LEFT then table.remove(line, i) end
    end
    for i, waiting in ipairs(line) do if waiting.ticket == ticket then return i, waiting end end
end

-- Whether the request behind `pid` is still waiting for its turn.
function AIHelper:isRequestWaiting(pid)
    return type(pid) == "string" and not (self._async_tickets and self._async_tickets[pid]) and self:_waitingPlace(pid) ~= nil
end

-- ── answers that outlive whoever asked ───────────────────────────────────────

local function answer_dir()
    return require("datastorage"):getSettingsDir() .. "/xray/"
end

local function answer_process_alive(helper)
    return function(pid)
        pid = tonumber(pid)
        if not pid then return false end
        local own = helper._own_children and helper._own_children[pid]
        if own == "ended" then return false end
        if own then return not helper:_isAsyncChildDone(pid) end
        if not process_ffi then return false end
        local ok, there = pcall(function() return process_ffi.C.kill(pid, 0) == 0 end)
        if ok and there then return nil end
        return false
    end
end

function AIHelper:keptAnswers()
    local ok, list = pcall(function() return Kept.list(answer_dir(), answer_process_alive(self)) end)
    return ok and list or {}
end

-- What the answer was about is saved now, so it is not needed again.
function AIHelper:answerUsed(key)
    for _, entry in ipairs(key and self:keptAnswers() or {}) do
        if entry.key == key then Kept.remove(answer_dir(), entry.file) end
    end
end

-- Whatever `fn` cancels goes on in the background, and its answer is kept.
function AIHelper:keepAnswers(fn)
    self._keeping = (self._keeping or 0) + 1
    local ok, err = pcall(fn)
    self._keeping = self._keeping - 1
    if not ok then self:log("AIHelper: keepAnswers: " .. tostring(err)) end
    return ok
end

-- Nobody reads `result_file` any more, but its answer stays. False when it was not a kept one.
function AIHelper:_letGo(result_file)
    local real = result_file and self._async_real and self._async_real[result_file]
    if not real then return false end
    if self._async_parse and self._async_parse.result_file == result_file then
        if self._async_parse.pid then self:_terminateAsyncProcess(self._async_parse.pid, true) end
        self._async_parse = nil
    end
    if Kept.exists(result_file) then os.rename(result_file, real.dir .. real.file) end
    os.remove(result_file .. ".parsed")
    self._async_real[result_file] = nil
    return true
end

-- A child nobody waits for must still be collected when it ends.
function AIHelper:_collectLater(pid)
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not ok or not UIManager.scheduleIn then return end
    local tries = 0
    local function look()
        tries = tries + 1
        if self._own_children and self._own_children[pid] == "ended" then return end
        if self:_isAsyncChildDone(pid) then
            self._own_children[pid] = "ended"
            self:log("AIHelper: The kept request of PID " .. tostring(pid) .. " has ended")
        elseif tries < 120 then
            UIManager:scheduleIn(15, look)
        end
    end
    UIManager:scheduleIn(15, look)
end

-- Returns true when the answer is in `result_file`, nil while it is not there.
function AIHelper:_checkKept(token, kept)
    if kept.ready then return true end
    local dir = answer_dir()
    local state = Kept.state(dir, kept.entry, answer_process_alive(self))
    if state == "running" then return nil end
    if state == "ready" then
        os.remove(kept.result_file)
        if os.rename(dir .. kept.entry.file, kept.result_file) then
            kept.ready = true
            self._async_unread = self._async_unread or {}
            self._async_unread[kept.result_file] = token
            self._async_real = self._async_real or {}
            self._async_real[kept.result_file] = { dir = dir, file = kept.entry.file, hold = kept.opts.hold }
            self:log("AIHelper: Using the answer that was already received (" .. tostring(kept.entry.file) .. ")")
            return true
        end
    end
    -- It never came: ask for real
    Kept.remove(dir, kept.entry.file)
    self:log("AIHelper: The earlier request ended without an answer; asking again")
    local pid = self:makeRequestAsync(kept.request, kept.result_file,
        { wait = true, key = kept.opts.key, meta = kept.opts.meta, hold = kept.opts.hold, fresh = true })
    self._kept_tickets[token] = nil
    if not pid then return false end
    self._async_tickets = self._async_tickets or {}
    self._async_tickets[token] = pid
    return nil
end

-- Fork a child process to perform the HTTP request. Returns its process id if started.
-- opts.key: what the question is about. The same key finds an answer nobody has read, even when
-- the prompt changed a little since; without it, the same prompt does.
-- opts.meta: kept with the answer. opts.hold: keep it until answerUsed(key) is called.
-- opts.wait: when another request is running, wait in line instead of failing. The ticket
-- returned stands for the process id, and the request starts while its result is asked for.
function AIHelper:makeRequestAsync(request_params, result_file, opts)
    opts = opts or {}
    local key = opts.key or Kept.requestKey(request_params)
    if key and result_file and not opts.fresh then
        local ok_kept, entry = pcall(function() return Kept.find(answer_dir(), key, answer_process_alive(self)) end)
        if ok_kept and entry then
            self._kept_count = (self._kept_count or 0) + 1
            local token = "kept:" .. self._kept_count
            self._kept_tickets = self._kept_tickets or {}
            self._kept_tickets[token] = { entry = entry, request = request_params, result_file = result_file,
                opts = { key = key, meta = opts.meta, hold = opts.hold } }
            self:log("AIHelper: This was already asked; its answer is " .. tostring(entry.state))
            return token
        end
    end
    self:_waitingPlace(nil) -- those that gave up leave the line
    local line = self._async_line or {}
    local busy = self._async_child_pid and not self:_isAsyncChildDone(self._async_child_pid)
    if opts and opts.wait and (busy or #line > 0) then
        self._async_ticket_count = (self._async_ticket_count or 0) + 1
        local ticket = "waiting:" .. self._async_ticket_count
        self._async_line = line
        table.insert(line, { ticket = ticket, request = request_params, result_file = result_file, asked = os.time(),
            opts = { key = key, meta = opts.meta, hold = opts.hold, fresh = true } })
        self:log("AIHelper: Another request is running; this one is number " .. #line .. " in line")
        return ticket
    end
    if self._async_child_pid and not busy and self._async_result_file then
        self._async_unread = self._async_unread or {}
        self._async_unread[self._async_result_file] = self._async_child_pid
        self:_clearAsyncChildState(self._async_child_pid)
    end
    if self._async_child_pid and not self:_reapAsyncChild(self._async_child_pid) then
        self:log("AIHelper: Cannot start async request while PID " .. tostring(self._async_child_pid) .. " is still active")
        return nil, "error_busy", "Another AI request is already in progress. Please wait for it to finish."
    end

    if result_file then
        pcall(function() os.remove(result_file) end)
    end

    -- The child writes to a file of its own: whoever asked can go away and clean up behind them.
    local real
    if key and result_file then
        local ok_dir, dir = pcall(answer_dir)
        if ok_dir then
            self._kept_count = (self._kept_count or 0) + 1
            real = { dir = dir, file = "answer_" .. os.time() .. "_" .. self._kept_count .. ".json", hold = opts.hold }
        end
    end
    local function started(pid)
        -- Until the answer is read. A request goes on for minutes at most.
        pcall(function()
            require(plugin_path .. "xray_keep_awake").whileBusy("ai", function()
                return self._async_child_pid ~= nil or self._async_parse ~= nil
            end)
        end)
        self._own_children = self._own_children or {}
        self._own_children[pid] = true
        self._async_real = self._async_real or {}
        self._async_real[result_file or ""] = real
        if real then
            local ok_add, err_add = pcall(Kept.add, real.dir, { file = real.file, key = key, asked = os.time(), pid = pid, meta = opts.meta })
            if not ok_add then self:log("AIHelper: request not noted: " .. tostring(err_add)) end
        end
    end

    local ffiutil = getFFIUtil()
    local ok_ffi = ffiutil ~= nil
    
    local function child_logic(pid, write_fd)
        local final_file = real and (real.dir .. real.file) or result_file
        local result_file = final_file and (final_file .. ".tmp") -- luacheck: ignore
        local child_ok, child_err = pcall(function()
            collectgarbage("collect")
            self:log("AIHelper Child: Started background process")
            local http_req = require("socket.http")
            local https_req = require("ssl.https")
            local ltn12_req = require("ltn12")
            local socketutil_req = require("socketutil")
            https_req.cert_verify = false
            -- Increased timeout to 600s (10m) to accommodate reasoning models computing in the background
            socketutil_req:set_timeout(600, 1200)

            local requests = request_params
            if request_params.url then requests = { request_params } end -- Handle single request fallback

            local success_found = false
            for i, req in ipairs(requests) do
                self:log(string.format("AIHelper Child: Sending request %d/%d to %s (%s)", i, #requests, req.provider, req.model or "default"))

                if req.cache_prefix and req.cache_variable then
                    local ok_cache, GeminiCache = pcall(require, plugin_path .. "xray_gemini_cache")
                    if ok_cache and GeminiCache then
                        local function cache_post(url, headers, body)
                            local response_body = {}
                            local request = {
                                url = url,
                                method = "POST",
                                headers = headers or {},
                                source = ltn12_req.source.string(body or ""),
                                sink = socketutil_req.table_sink(response_body),
                            }
                            local _, code = http_req.request(request)
                            return code, table.concat(response_body)
                        end
                        pcall(GeminiCache.prepare, req, cache_post, function(msg) self:log(msg) end)
                    end
                end
                
                local ok, code, response_headers, status, response_text, code_num
                local attempts = 0
                local max_attempts = 2

                while attempts < max_attempts do
                    attempts = attempts + 1
                    local response_body = {}
                    local request = {
                        url = req.url,
                        method = "POST",
                        headers = req.headers or {},
                        source = ltn12_req.source.string(req.body or ""),
                        sink = socketutil_req.table_sink(response_body)
                    }
                    ok, code, response_headers, status = http_req.request(request)
                    response_text = table.concat(response_body)
                    response_body = nil
                    code_num = tonumber(code)

                    if code_num == 503 and attempts < max_attempts then
                        self:log("AIHelper Child: 503 Service Overloaded — retrying in 2s...")
                        socket.sleep(2)
                    else
                        break
                    end
                end

                if req.full_body and req.body ~= req.full_body and code_num ~= 200 then
                    self:log("AIHelper Child: Cached Gemini request failed (" .. tostring(code) .. "); retrying with the full prompt.")
                    local ok_cache, GeminiCache = pcall(require, plugin_path .. "xray_gemini_cache")
                    if ok_cache and GeminiCache then GeminiCache.forget(req.cache_file) end
                    req.body = req.full_body
                    local response_body = {}
                    local retry = {
                        url = req.url,
                        method = "POST",
                        headers = req.headers or {},
                        source = ltn12_req.source.string(req.body or ""),
                        sink = socketutil_req.table_sink(response_body),
                    }
                    ok, code, response_headers, status = http_req.request(retry)
                    response_text = table.concat(response_body)
                    code_num = tonumber(code)
                end

                -- Mirror the content-length completeness check from makeRequest (lines 167-170)
                if response_headers and response_headers["content-length"] then
                    local clen = tonumber(response_headers["content-length"])
                    if clen and #response_text < clen then
                        self:log(string.format(
                            "AIHelper Child: Incomplete response from %s — got %d bytes, expected %d. Treating as failure.",
                            req.provider, #response_text, clen))
                        code_num = nil -- prevents falling into the code_num==200 block below
                    end
                end

                if code_num == 200 and req.stream_format then
                    local normalized, stream_error = self:normalizeOpenRouterStream(response_text, req.stream_format)
                    if normalized then
                        response_text = normalized
                    else
                        code = 502
                        code_num = 502
                        response_text = json.encode({
                            error = { message = stream_error },
                        })
                    end
                end

                self:log("AIHelper Child: Request finished with code " .. tostring(code))

                -- Add pacing after transient failures to avoid "cascading" quota/load issues on fallback
                if code_num == 429 or code_num == 503 then
                    self:log("AIHelper Child: Transient error " .. tostring(code_num) .. " — pacing fallback (2s)")
                    socket.sleep(2)
                end

                if code_num == 400 and response_text and response_text:find("thinking%.type%.enabled") then
                    self:log("AIHelper Child: Anthropic rejected thinking.type.enabled — retrying with adaptive thinking format")
                    local json_req = require("json")
                    local s, body_tbl = pcall(json_req.decode, req.body or "")
                    if s and type(body_tbl) == "table" then
                        local effort = self.settings and self.settings.reasoning_effort or "medium"
                        body_tbl.thinking = { type = "adaptive" }
                        body_tbl.output_config = { effort = effort }
                        body_tbl.max_tokens = math.max(body_tbl.max_tokens or 8192, 16000)
                        local new_body = json_req.encode(body_tbl)
                        local retry_body = {}
                        local retry_request = {
                            url = req.url,
                            method = "POST",
                            headers = req.headers or {},
                            source = ltn12_req.source.string(new_body),
                            sink = socketutil_req.table_sink(retry_body)
                        }
                        ok, code, response_headers, status = http_req.request(retry_request)
                        response_text = table.concat(retry_body)
                        retry_body = nil
                        code_num = tonumber(code)
                        self:log("AIHelper Child: Anthropic retry finished with code " .. tostring(code))
                    end
                end

                if code_num == 200 then
                    -- Quick JSON validation before accepting the response
                    local json_req = require("json")
                    local valid_json = false
                    local parse_ok, parsed = pcall(json_req.decode, response_text)
                    if parse_ok and parsed then
                        -- Gemini wraps content in candidates[].content.parts[].text
                        if parsed.candidates and parsed.candidates[1] then
                            local ai_text = ""
                            local parts = parsed.candidates[1].content and parsed.candidates[1].content.parts or {}
                            for _, p in ipairs(parts) do
                                if p.text and not p.thought then
                                    ai_text = ai_text .. p.text
                                end
                            end
                            local finish_reason = (parsed.candidates[1] and parsed.candidates[1].finishReason) or "STOP"
                            if #ai_text == 0 then
                                self:log("AIHelper Child: Gemini ai_text empty. finishReason=" .. finish_reason)
                            end
                            if #ai_text > 0 then
                                local inner_ok, inner = pcall(json_req.decode, ai_text)
                                valid_json = inner_ok and inner ~= nil
                                if not valid_json then
                                    -- Try to find JSON boundaries for truncated responses
                                    local first_brace = ai_text:find("{", 1, true)
                                    if first_brace then
                                        -- Part B: Try to repair before giving up
                                        local repaired = self:fixTruncatedJSON(ai_text:sub(first_brace))
                                        local repair_ok, repair_data = pcall(json_req.decode, repaired)
                                        if repair_ok and repair_data then
                                            self:log("AIHelper Child: fixTruncatedJSON succeeded for " .. req.provider)
                                            local synthetic = json_req.encode({
                                                candidates = {{
                                                    content = { parts = {{ text = repaired }} },
                                                    finishReason = "STOP"
                                                }}
                                            })
                                            response_text = synthetic
                                            valid_json = true
                                        else
                                            self:log("AIHelper Child: Quick repair unsuccessful; handing off to main thread for advanced parsing")
                                            valid_json = true -- Fall back to main thread's repair if child fails but it has a brace
                                        end
                                    end
                                end
                            end
                        -- ChatGPT wraps content in choices[].message.content (or delta/text)
                        elseif parsed.choices and parsed.choices[1] then
                            local choice = parsed.choices[1]
                            local content
                            if type(choice) == "table" then
                                if type(choice.message) == "table" and type(choice.message.content) == "string" then
                                    content = choice.message.content
                                elseif type(choice.delta) == "table" and type(choice.delta.content) == "string" then
                                    content = choice.delta.content
                                elseif type(choice.text) == "string" then
                                    content = choice.text
                                end
                            end
                            if content then
                                local inner_ok, inner = pcall(json_req.decode, content)
                                valid_json = inner_ok and inner ~= nil
                                if not valid_json then
                                    local first_brace = content:find("{", 1, true)
                                    if first_brace then
                                        local repaired = self:fixTruncatedJSON(content:sub(first_brace))
                                        local repair_ok, repair_data = pcall(json_req.decode, repaired)
                                        if repair_ok and repair_data then
                                            self:log("AIHelper Child: fixTruncatedJSON succeeded for ChatGPT/" .. req.provider)
                                            local synthetic = json_req.encode({
                                                choices = {{
                                                    message = { content = repaired, role = "assistant" }
                                                }}
                                            })
                                            response_text = synthetic
                                            valid_json = true
                                        else
                                            self:log("AIHelper Child: Quick repair unsuccessful; handing off to main thread for advanced parsing")
                                            valid_json = true
                                        end
                                    end
                                end
                            end
                        -- Anthropic wraps content in content[].text
                        elseif type(parsed.content) == "table" then
                            local content = nil
                            for _, block in ipairs(parsed.content) do
                                if type(block) == "table" and (block.type == "text" or (not block.type and block.text)) and type(block.text) == "string" then
                                    content = block.text
                                    break
                                end
                            end
                            if content then
                                content = content:gsub("^%s*```%w*%s*", ""):gsub("%s*```%s*$", "")
                                local text_to_decode = content
                                if not content:find("^%s*{") then
                                    text_to_decode = "{" .. content
                                end
                                local inner_ok, inner = pcall(json_req.decode, text_to_decode)
                                valid_json = inner_ok and inner ~= nil
                                if not valid_json then
                                    local first_brace = text_to_decode:find("{", 1, true)
                                    if first_brace then
                                        local repaired = self:fixTruncatedJSON(text_to_decode:sub(first_brace))
                                        local repair_ok, repair_data = pcall(json_req.decode, repaired)
                                        if repair_ok and repair_data then
                                            self:log("AIHelper Child: fixTruncatedJSON succeeded for Anthropic / " .. req.provider)
                                            local text_for_synthetic = repaired
                                            if not content:find("^%s*{") then
                                                text_for_synthetic = repaired:sub(2)
                                            end
                                            local synthetic = json_req.encode({
                                                content = {{ text = text_for_synthetic, type = "text" }}
                                            })
                                            response_text = synthetic
                                            valid_json = true
                                        else
                                            self:log("AIHelper Child: Quick repair unsuccessful; handing off to main thread for advanced parsing")
                                            valid_json = true
                                        end
                                    end
                                end
                            end
                        end
                    end
                    
                    if valid_json then
                        -- Success! Write result to file and exit loop
                        local f = io.open(result_file, "w")
                        if f then
                            f:write(tostring(code) .. "\n")
                            f:write(req.provider .. "\n")
                            f:write(response_text)
                            f:close()
                            self:log("AIHelper Child: Result written to " .. result_file)
                            success_found = true
                            response_text = nil
                            collectgarbage("collect")
                            break
                        else
                            self:log("AIHelper Child: Failed to open result file " .. result_file)
                        end
                    else
                        self:log(string.format("AIHelper Child: Provider %s returned 200 but JSON is invalid/truncated. Trying fallback.", req.provider))
                        -- Fall through to try the next provider
                        if i == #requests then
                            -- Last provider also failed validation — write it anyway so main thread can attempt repair
                            local f = io.open(result_file, "w")
                            if f then
                                f:write(tostring(code) .. "\n")
                                f:write(req.provider .. "\n")
                                f:write(response_text)
                                f:close()
                            end
                            response_text = nil
                            collectgarbage("collect")
                        end
                    end
                else
                    self:log(string.format("AIHelper Child: Provider %s failed with code %s", req.provider, tostring(code)))
                    if response_text and #response_text > 0 then
                        self:log("AIHelper Child: Error response: " .. response_text:sub(1, 500))
                    end
                    -- If it's the last one, write the error
                    if i == #requests then
                        local f = io.open(result_file, "w")
                        if f then
                            f:write(tostring(code) .. "\n")
                            f:write(req.provider .. "\n")
                            f:write(response_text)
                            f:close()
                        end
                        response_text = nil
                        collectgarbage("collect")
                    end
                end
            end
            socketutil_req:reset_timeout()
        end)
        
        collectgarbage("collect")

        if not child_ok then
            self:log("AIHelper Child: CRITICAL ERROR: " .. tostring(child_err))
            local f = io.open(result_file, "w")
            if f then
                f:write("ERROR\n")
                f:write("unknown\n")
                f:write(tostring(child_err))
                f:close()
            end
        end

        -- Under its name only once complete
        if final_file then os.rename(result_file, final_file) end

        -- Close write_fd if provided by runInSubProcess
        if process_ffi and write_fd and write_fd > 0 then
            pcall(function()
                process_ffi.C.close(write_fd)
            end)
        end

        -- Exit child cleanly
        if process_ffi then
            pcall(function()
                process_ffi.C._exit(0)
            end)
        end
        local posix_ok, posix = pcall(require, "posix.unistd")
        if posix_ok and posix and posix._exit then
            posix._exit(0)
        else
            os.exit(0)
        end
    end

    -- Method 1: ffiutil.runInSubProcess (Preferred KOReader pattern)
    if ok_ffi and ffiutil and ffiutil.runInSubProcess then
        self:log("AIHelper: Trying ffiutil.runInSubProcess")
        local pid, read_fd = ffiutil.runInSubProcess(child_logic, true)
        if pid and pid > 0 then
            self:log("AIHelper: runInSubProcess started PID " .. tostring(pid))
            -- We don't need the pipe for now as we use the result_file
            if process_ffi and read_fd and read_fd > 0 then
                pcall(function()
                    process_ffi.C.close(read_fd)
                end)
            end
            self._async_child_pid = pid
            self._async_child_uses_process_group = true
            self._async_result_file = result_file
            started(pid)
            return pid
        end
    end

    -- Method 2: Manual fork fallbacks
    local fork = nil
    if ok_ffi and ffiutil and ffiutil.fork then
        fork = ffiutil.fork
    else
        local ok_posix, posix = pcall(require, "posix.unistd")
        if not ok_posix then ok_posix, posix = pcall(require, "posix") end
        if ok_posix and posix and posix.fork then
            fork = posix.fork
        elseif process_ffi then
            pcall(function()
                fork = process_ffi.C.fork
            end)
        end
    end
    
    if fork then
        local pid = fork()
        if pid == 0 then
            child_logic(0, nil)
            return true -- unreachable
        elseif pid and pid > 0 then
            self:log("AIHelper: Manual fork started PID " .. tostring(pid))
            self._async_child_pid = pid
            self._async_child_uses_process_group = false
            self._async_result_file = result_file
            started(pid)
            return pid
        end
    end

    self:log("AIHelper: All background fetch methods failed")
    return false
end

local function async_result_file_exists(path)
    if not path then return false end
    local f = io.open(path, "r")
    if not f then return false end
    f:close()
    return true
end

local function parsed_async_result_path(result_file)
    return tostring(result_file) .. ".parsed"
end

-- `ok`: the answer could be read
function AIHelper:_finishAsyncResultCleanup(result_file, expected_pid, ok)
    local real = self._async_real and self._async_real[result_file]
    if real then
        self._async_real[result_file] = nil
        if ok and real.hold and Kept.exists(result_file) then
            os.rename(result_file, real.dir .. real.file)
            Kept.used(real.dir, real.file)
        else
            Kept.remove(real.dir, real.file)
        end
    end
    pcall(function() os.remove(result_file) end)
    pcall(function() os.remove(parsed_async_result_path(result_file)) end)
    if self._async_unread then self._async_unread[result_file] = nil end
    local tracked_pid = self._async_child_pid
    local owns_result = not self._async_result_file or self._async_result_file == result_file
    if tracked_pid and owns_result and (not expected_pid or expected_pid == tracked_pid) then
        if not self:_reapAsyncChild(tracked_pid) then
            self:_clearAsyncChildState(tracked_pid)
            if not self:_scheduleAsyncChildReap(tracked_pid) then
                self:log("AIHelper: Could not schedule collection of completed child PID " .. tostring(tracked_pid))
            end
        end
    end
    if self._async_parse and self._async_parse.result_file == result_file then
        self._async_parse = nil
    end
end

function AIHelper:_readParsedAsyncResult(result_file, expected_pid)
    local parsed_file = parsed_async_result_path(result_file)
    local f = io.open(parsed_file, "r")
    if not f then return nil end
    local status = f:read("*l")
    local payload = f:read("*a") or ""
    f:close()
    self:_finishAsyncResultCleanup(result_file, expected_pid, status == "OK")
    if status == "OK" then
        local ok, data = pcall(json.decode, payload)
        if ok and type(data) == "table" then
            return data
        end
        return false, "error_parse", "Parsed AI result was not valid JSON"
    end
    local err_code, err_msg = payload:match("^([^\n]*)\n?(.*)$")
    return false, err_code ~= "" and err_code or "error_parse", err_msg or "AI parse failed"
end

function AIHelper:_writeParsedAsyncResult(result_file, data, err_code, err_msg)
    local parsed_file = parsed_async_result_path(result_file)
    local tmp = parsed_file .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return false end
    if type(data) == "table" then
        local ok, encoded = pcall(json.encode, data)
        if not ok or not encoded then
            f:write("ERR\nerror_parse\nCould not encode parsed AI result")
        else
            f:write("OK\n")
            f:write(encoded)
        end
    else
        f:write("ERR\n")
        f:write(tostring(err_code or "error_parse"))
        f:write("\n")
        f:write(tostring(err_msg or "AI parse failed"))
    end
    f:close()
    pcall(os.remove, parsed_file)
    local renamed = os.rename(tmp, parsed_file)
    if not renamed then
        pcall(os.remove, tmp)
        return false
    end
    return true
end

function AIHelper:_canParseAsyncOffThread()
    if _G.XRAY_DISABLE_AI_PARSE_SUBPROCESS then return false end
    local ffiutil = getFFIUtil()
    return ffiutil and ffiutil.runInSubProcess ~= nil
end

function AIHelper:_startAsyncResultParse(result_file, expected_pid)
    if self._async_parse and self._async_parse.result_file == result_file then
        return true
    end
    local ffiutil = getFFIUtil()
    if not ffiutil or not ffiutil.runInSubProcess then return false end
    local helper = self
    local child_logic = function()
        local data, err_code, err_msg = helper:_parseAsyncResultNow(result_file, nil, true)
        helper:_writeParsedAsyncResult(result_file, data, err_code, err_msg)
        if process_ffi then
            pcall(function() process_ffi.C._exit(0) end)
        end
        os.exit(0)
    end
    local pid = ffiutil.runInSubProcess(child_logic, true)
    if not pid or pid <= 0 then return false end
    self._async_parse = {
        result_file = result_file,
        expected_pid = expected_pid,
        pid = pid,
        started = os.time(),
        failures = (self._async_parse and self._async_parse.failures) or 0,
    }
    self:log("AIHelper: Parsing AI response off the UI thread (PID " .. tostring(pid) .. ")")
    return true
end

-- Check if the async result file exists and parse it. Returns:
--   nil (still pending)
--   book_data table (success)
--   false, error_code, error_msg (failed)
-- Large responses are parsed in a subprocess so page turns stay responsive.
function AIHelper:checkAsyncResult(result_file, expected_pid)
    local kept = self._kept_tickets and self._kept_tickets[expected_pid]
    if kept then
        local there = self:_checkKept(expected_pid, kept)
        if there == false then return false, "error_start", "Failed to start background process" end
        if not there then return nil end
    elseif type(expected_pid) == "string" then
        local started = self._async_tickets and self._async_tickets[expected_pid]
        if not started then
            local place, waiting = self:_waitingPlace(expected_pid)
            if not place then return false, "error_stale", "The request is no longer in line" end
            waiting.asked = os.time()
            if place > 1 or (self._async_child_pid and not self:_isAsyncChildDone(self._async_child_pid)) then return nil end
            table.remove(self._async_line, 1)
            local pid, code, message = self:makeRequestAsync(waiting.request, waiting.result_file, waiting.opts)
            if not pid then return false, code or "error_start", message or "Failed to start background process" end
            self._async_tickets = self._async_tickets or {}
            self._async_tickets[expected_pid] = pid
            return nil
        end
        if type(started) == "string" then return self:checkAsyncResult(result_file, started) end
        expected_pid = started
    end
    if expected_pid then
        if not self:_ownsAsyncResult(result_file, expected_pid) then
            self:log("AIHelper: Ignoring stale async result poll for PID " .. tostring(expected_pid))
            return false, "error_stale", "Async result belongs to a different request"
        end
    end

    if async_result_file_exists(parsed_async_result_path(result_file)) then
        return self:_readParsedAsyncResult(result_file, expected_pid)
    end

    local parse_job = self._async_parse
    if parse_job and parse_job.result_file == result_file then
        if self:_isAsyncChildDone(parse_job.pid) and not async_result_file_exists(parsed_async_result_path(result_file)) then
            self._async_parse_failures = (self._async_parse_failures or 0) + 1
            self._async_parse = nil
            if self._async_parse_failures >= 2 then
                self:log("AIHelper: Off-thread AI parse failed twice; parsing on the caller thread")
                self._async_parse_failures = 0
                return self:_parseAsyncResultNow(result_file, expected_pid, false)
            end
        else
            return nil
        end
    end

    local real = self._async_real and self._async_real[result_file]
    if real and not async_result_file_exists(result_file) and Kept.exists(real.dir .. real.file) then
        os.rename(real.dir .. real.file, result_file)
    end
    if not async_result_file_exists(result_file) then return nil end

    -- One answer is read at a time as well.
    if parse_job and parse_job.result_file ~= result_file and not self:_isAsyncChildDone(parse_job.pid) then return nil end

    if self:_canParseAsyncOffThread() and self:_startAsyncResultParse(result_file, expected_pid) then
        return nil
    end
    return self:_parseAsyncResultNow(result_file, expected_pid, false)
end

function AIHelper:_parseAsyncResultNow(result_file, expected_pid, keep_files)
    if expected_pid then
        if not self:_ownsAsyncResult(result_file, expected_pid) then
            self:log("AIHelper: Ignoring stale async result poll for PID " .. tostring(expected_pid))
            return false, "error_stale", "Async result belongs to a different request"
        end
    end

    local f = io.open(result_file, "r")
    if not f then return nil end  -- still pending

    local content = f:read("*a")
    f:close()
    if not keep_files then
        os.remove(result_file)
    end

    -- Reap only the child that owns this result. A stale poll from an older
    -- request must never clear the PID of a newer request. The parse child
    -- leaves the original request files for the parent to collect.
    if not keep_files then
        self:_finishAsyncResultCleanup(result_file, expected_pid)
    end

    -- Parse: first line = code, second line = provider, rest = response body
    local first_newline = content:find("\n")
    if not first_newline then return false, "error_parse", "Malformed async result (empty or no newline)" end
    local code_str = content:sub(1, first_newline - 1)
    local rest = content:sub(first_newline + 1)
    content = nil
    local second_newline = rest:find("\n")
    if not second_newline then return false, "error_parse", "Malformed async result (no provider line)" end
    local provider = rest:sub(1, second_newline - 1)
    local response_text = rest:sub(second_newline + 1)
    rest = nil

    if code_str == "ERROR" then
        return false, "error_api", response_text
    end

    local code_num = tonumber(code_str)
    if code_num ~= 200 or not response_text or #response_text == 0 then
        -- Surface the provider's own error message (Gemini/OpenAI/OpenRouter/
        -- Anthropic all use {"error": {"message": ...}}), so failures like an
        -- invalid model name are not misreported as API key problems.
        local error_detail = "HTTP " .. tostring(code_num)
        if response_text and #response_text > 0 then
            local s, err_data = pcall(json.decode, response_text)
            if s and type(err_data) == "table" and type(err_data.error) == "table" and err_data.error.message then
                error_detail = error_detail .. ": " .. tostring(err_data.error.message)
            end
        end
        return false, "error_api", error_detail
    end

    -- Parse the response based on provider
    local success, data = pcall(json.decode, response_text)
    response_text = nil
    if not success or type(data) ~= "table" then return false, "error_parse", "JSON decode failed" end

    local ai_text = ""
    if provider == "gemini" then
        if type(data.candidates) == "table" and type(data.candidates[1]) == "table" and
           type(data.candidates[1].content) == "table" and type(data.candidates[1].content.parts) == "table" then
            local parts = data.candidates[1].content.parts
            for _, p in ipairs(parts) do
                if type(p) == "table" and p.text and not p.thought then
                    ai_text = ai_text .. tostring(p.text)
                end
            end
        end
    elseif provider == "claude" or self:isAnthropic(provider, self.providers[provider] and self.providers[provider].endpoint) then
        if type(data.content) == "table" then
            local content_text = nil
            for _, block in ipairs(data.content) do
                if type(block) == "table" and (block.type == "text" or (not block.type and block.text)) and type(block.text) == "string" then
                    content_text = block.text
                    break
                end
            end
            if content_text then
                content_text = content_text:gsub("^%s*```%w*%s*", ""):gsub("%s*```%s*$", "")
                if content_text:find("^%s*{") then
                    ai_text = content_text
                else
                    ai_text = "{" .. content_text
                end
            end
        end
    else
        local choice = type(data.choices) == "table" and data.choices[1]
        if type(choice) == "table" then
            if type(choice.message) == "table" then
                if type(choice.message.content) == "string" then
                    ai_text = choice.message.content
                elseif type(choice.message.content) == "table" then
                    local parts = {}
                    for _, part in ipairs(choice.message.content) do
                        if type(part) == "table" and type(part.text) == "string" then
                            table.insert(parts, part.text)
                        elseif type(part) == "string" then
                            table.insert(parts, part)
                        end
                    end
                    ai_text = table.concat(parts, "")
                end
            elseif type(choice.delta) == "table" and type(choice.delta.content) == "string" then
                ai_text = choice.delta.content
            elseif type(choice.text) == "string" then
                ai_text = choice.text
            end
        end
    end

    if not ai_text or #ai_text == 0 then
        local finish_reason = "unknown"
        if type(data.candidates) == "table" and type(data.candidates[1]) == "table" and data.candidates[1].finishReason then
            finish_reason = data.candidates[1].finishReason
        elseif type(data.choices) == "table" and type(data.choices[1]) == "table" and data.choices[1].finish_reason then
            finish_reason = data.choices[1].finish_reason
        elseif data.stop_reason then
            finish_reason = data.stop_reason
        end
        self:log(string.format("AIHelper: %s ai_text empty. finishReason=%s", tostring(provider or "AI"), tostring(finish_reason)))
        return false, "error_parse", "No text in AI response (finishReason=" .. tostring(finish_reason) .. ")"
    end

    data = nil
    local parsed_data, parse_err = self:parseAIResponse(ai_text)
    ai_text = nil
    if parsed_data then
        collectgarbage("step", 100)
        return parsed_data
    else
        return false, "error_parse", tostring(parse_err)
    end
end

-- Kills the request and forgets its answer. Inside keepAnswers it only stops waiting for it.
function AIHelper:cancelAsyncChild(expected_pid)
    local keeping = (self._keeping or 0) > 0
    local kept = self._kept_tickets and self._kept_tickets[expected_pid]
    if kept then
        self._kept_tickets[expected_pid] = nil
        if self._async_unread then self._async_unread[kept.result_file] = nil end
        if keeping then
            self:_letGo(kept.result_file)
        else
            if self._own_children and self._own_children[kept.entry.pid] == true then
                self:_terminateAsyncProcess(kept.entry.pid, true)
            end
            if self._async_real then self._async_real[kept.result_file] = nil end
            Kept.remove(answer_dir(), kept.entry.file)
        end
        return true
    end
    if type(expected_pid) == "string" then
        local started = self._async_tickets and self._async_tickets[expected_pid]
        if not started then
            local place = self:_waitingPlace(expected_pid)
            if place then table.remove(self._async_line, place) end
            return place ~= nil
        end
        self._async_tickets[expected_pid] = nil
        if type(started) == "string" then return self:cancelAsyncChild(started) end
        expected_pid = started
    end
    for file, pid in pairs(expected_pid and self._async_unread or {}) do
        if pid == expected_pid then
            self._async_unread[file] = nil
            local real = self._async_real and self._async_real[file]
            if keeping and self:_letGo(file) then return true end
            if real then
                self._async_real[file] = nil
                Kept.remove(real.dir, real.file)
            end
            pcall(os.remove, file)
            pcall(os.remove, file .. ".parsed")
            return true
        end
    end
    local pid = self._async_child_pid
    if not pid then return false end
    if expected_pid and expected_pid ~= pid then
        self:log("AIHelper: Refusing to cancel stale PID " .. tostring(expected_pid) .. "; active PID is " .. tostring(pid))
        return false
    end

    local result_file = self._async_result_file
    if keeping and self:_letGo(result_file) then
        self:log("AIHelper: PID " .. tostring(pid) .. " goes on without us; its answer will be kept")
        self:_clearAsyncChildState(pid)
        self:_collectLater(pid)
        return true
    end
    self:log("AIHelper: Cancelling async child process PID " .. tostring(pid))
    -- Signal the process group without first calling a helper that may reap
    -- the child. Also signal the PID in case cancellation happens before the
    -- child creates its process group.
    local termination_requested = self:_terminateAsyncProcess(
        pid,
        self._async_child_uses_process_group
    )

    if not termination_requested and not self:_reapAsyncChild(pid) then
        self:log("AIHelper: Failed to terminate async child PID " .. tostring(pid))
        return false
    end

    self:_clearAsyncChildState(pid)
    local real = result_file and self._async_real and self._async_real[result_file]
    if real then
        self._async_real[result_file] = nil
        Kept.remove(real.dir, real.file)
    end
    if result_file then
        pcall(function() os.remove(result_file) end)
        pcall(function() os.remove(result_file .. ".parsed") end)
        pcall(function() os.remove(result_file .. ".parsed.tmp") end)
    end
    if self._async_parse and (not result_file or self._async_parse.result_file == result_file) and self._async_parse.pid then
        self:_terminateAsyncProcess(self._async_parse.pid, true)
        self._async_parse = nil
    end
    if not self:_isAsyncChildDone(pid) and not self:_scheduleAsyncChildReap(pid) then
        self:log("AIHelper: Could not schedule collection of cancelled child PID " .. tostring(pid))
    end
    return true
end

function AIHelper:init(path)
    self.path = path or "plugins/xray.koplugin"
    
    -- Cleanup orphaned temporary files from previous sessions
    pcall(function()
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok or type(lfs) ~= "table" then
            ok, lfs = pcall(require, "lfs")
        end
        if ok and lfs and lfs.dir then
            for file in lfs.dir(self.path) do
                if file:find("^tmp_ai_res_.-%.json$") then
                    os.remove(self.path .. "/" .. file)
                end
            end
        end
    end)
    
    self:loadConfig()
    self:loadSettings()
    self:loadLanguage()
    self:log("AIHelper initialized")
end


function AIHelper:getStoredConfigPath()
    local ok_ds, DataStorage = pcall(require, "datastorage")
    if ok_ds and DataStorage and DataStorage.getSettingsDir then
        local xray_dir = DataStorage:getSettingsDir() .. "/xray"
        return xray_dir .. "/config_backup.json"
    end
    return nil
end

function AIHelper:loadStoredConfig()
    local path = self:getStoredConfigPath()
    if not path then return {} end
    local f = io.open(path, "r")
    if not f then return {} end
    local content = f:read("*a")
    f:close()
    if not content or #content == 0 then return {} end
    local ok, decoded = pcall(json.decode, content)
    if ok and type(decoded) == "table" then
        return decoded
    end
    return {}
end

function AIHelper:saveStoredConfig(stored_cfg)
    local path = self:getStoredConfigPath()
    if not path then return end
    
    local ok_ds, DataStorage = pcall(require, "datastorage")
    if ok_ds and DataStorage and DataStorage.getSettingsDir then
        local xray_dir = DataStorage:getSettingsDir() .. "/xray"
        local ok, lfs = pcall(require, "libs/libkoreader-lfs")
        if not ok or type(lfs) ~= "table" then ok, lfs = pcall(require, "lfs") end
        if ok and lfs and lfs.mkdir then
            if lfs.attributes(xray_dir, "mode") ~= "directory" then
                pcall(function() lfs.mkdir(xray_dir) end)
            end
        end
    end

    local f = io.open(path, "w")
    local encoded = json.encode(stored_cfg or {})
    if utils and type(utils.atomicWriteFile) == "function" then
        return utils:atomicWriteFile(path, encoded)
    else
        local f = io.open(path, "w")
        if f then
            f:write(encoded)
            f:close()
            return true
        end
    end
    return false
end

function AIHelper:writeConfigToFile(merged_config)
    local config_file = self.path .. "/xray_config.lua"
    local f = io.open(config_file, "r")
    local text = ""
    if f then
        text = f:read("*a")
        f:close()
    end

    if not text or #text == 0 then
        text = [[-- X-Ray API Configuration
-- Note: Config settings are automatically backed up in KOReader's persistent settings area
-- (<settings_dir>/xray/config_backup.json) and will be restored if this file is overwritten by updates.

return {
    gemini_api_key = "",
    chatgpt_api_key = "",
    deepseek_api_key = "",
    claude_api_key = "",
    custom1_api_key  = "",
    custom1_endpoint = "",
    custom1_model    = "",
    custom1_format   = "",
    custom1_headers  = "",
    custom2_api_key  = "",
    custom2_endpoint = "",
    custom2_model    = "",
    custom2_format   = "",
    custom2_headers  = "",
}
]]
    end

    for k, v in pairs(merged_config or {}) do
        local val = tostring(v or "")
        local safe_val = val:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\r", "\\r"):gsub("\n", "\\n")
        local pat = k .. '%s*=%s*"[^"]*"'
        if text:find(pat) then
            text = text:gsub(pat, k .. ' = "' .. safe_val:gsub("%%", "%%%%") .. '"')
        else
            local replacement = string.format("    %s = \"%s\",\n}", k, safe_val:gsub("%%", "%%%%"))
            text = text:gsub("%s*}%s*$", "\n" .. replacement)
        end
    end

    if utils and type(utils.atomicWriteFile) == "function" then
        return utils:atomicWriteFile(config_file, text)
    else
        local out_f = io.open(config_file, "w")
        if out_f then
            out_f:write(text)
            out_f:close()
            return true
        end
    end
    return false
end

function AIHelper:updateConfigKey(key, value)
    local config_file = self.path .. "/xray_config.lua"
    local ok, config = pcall(dofile, config_file)
    if not ok or type(config) ~= "table" then config = {} end
    config[key] = value or ""
    self:writeConfigToFile(config)
    
    local stored = self:loadStoredConfig()
    stored[key] = value or ""
    self:saveStoredConfig(stored)
end

function AIHelper:loadConfig()
    local new_config_file = self.path .. "/xray_config.lua"
    local old_config_file = self.path .. "/config.lua"
    
    -- Graceful migration for existing config.lua users
    local old_f = io.open(old_config_file, "r")
    if old_f then
        old_f:close()
        local old_success, old_config = pcall(dofile, old_config_file)
        if old_success and type(old_config) == "table" then
            local has_keys = false
            if old_config.gemini_api_key and #old_config.gemini_api_key > 0 then has_keys = true end
            if old_config.chatgpt_api_key and #old_config.chatgpt_api_key > 0 then has_keys = true end
            if has_keys then
                self:log("AIHelper: Migrating user keys from old config.lua to xray_config.lua")
                local new_f = io.open(new_config_file, "r")
                if new_f then
                    local new_text = new_f:read("*a")
                    new_f:close()
                    if old_config.gemini_api_key and #old_config.gemini_api_key > 0 then
                        local safe_key = old_config.gemini_api_key:gsub("%%", "%%%%")
                        new_text = new_text:gsub('gemini_api_key%s*=%s*""', 'gemini_api_key = "' .. safe_key .. '"')
                    end
                    if old_config.chatgpt_api_key and #old_config.chatgpt_api_key > 0 then
                        local safe_key = old_config.chatgpt_api_key:gsub("%%", "%%%%")
                        new_text = new_text:gsub('chatgpt_api_key%s*=%s*""', 'chatgpt_api_key = "' .. safe_key .. '"')
                    end

                    local out_f = io.open(new_config_file, "w")
                    if out_f then
                        out_f:write(new_text)
                        out_f:close()
                    end
                end
                os.remove(old_config_file)
            else
                os.remove(old_config_file)
            end
        else
            os.rename(old_config_file, old_config_file .. ".bak")
        end
    end

    local success, config = pcall(dofile, new_config_file)
    if not success or type(config) ~= "table" then
        config = {}
    end

    -- Bidirectional sync with stored config backup in persistent settings area
    local stored_config = self:loadStoredConfig()
    local restoration_needed = false
    local backup_update_needed = false

    local tracked_keys = {
        "gemini_api_key", "chatgpt_api_key", "deepseek_api_key", "claude_api_key",
        "custom1_api_key", "custom1_endpoint", "custom1_model", "custom1_format", "custom1_headers",
        "custom2_api_key", "custom2_endpoint", "custom2_model", "custom2_format", "custom2_headers",
        "gemini_primary_model", "gemini_secondary_model", "chatgpt_model", "default_provider"
    }

    -- 1. Restore missing / empty keys in config file if present in persistent stored config (e.g. after plugin update)
    for _, k in ipairs(tracked_keys) do
        local stored_val = stored_config[k]
        local current_val = config[k]
        if stored_val and #stored_val > 0 and (current_val == nil or current_val == "") then
            config[k] = stored_val
            restoration_needed = true
        end
    end

    -- 2. Update persistent stored config if config file has non-empty values that differ
    for _, k in ipairs(tracked_keys) do
        local current_val = config[k]
        if current_val and #current_val > 0 and current_val ~= stored_config[k] then
            stored_config[k] = current_val
            backup_update_needed = true
        end
    end

    if restoration_needed then
        self:log("AIHelper: Restoring missing config settings from persistent settings area to xray_config.lua")
        self:writeConfigToFile(config)
    end

    if backup_update_needed then
        self:log("AIHelper: Updating stored config backup in persistent settings area")
        self:saveStoredConfig(stored_config)
    end

    self.config_keys = { gemini = nil, chatgpt = nil, deepseek = nil, claude = nil, custom1 = nil, custom2 = nil }
    if config then
        if config.gemini_api_key then self.providers.gemini.api_key = config.gemini_api_key; self.config_keys.gemini = config.gemini_api_key end
        if config.gemini_primary_model then self.providers.gemini.primary_model = config.gemini_primary_model end
        if config.gemini_secondary_model then self.providers.gemini.secondary_model = config.gemini_secondary_model end
        if config.chatgpt_api_key then self.providers.chatgpt.api_key = config.chatgpt_api_key; self.config_keys.chatgpt = config.chatgpt_api_key end
        if config.chatgpt_model then self.providers.chatgpt.model = config.chatgpt_model end
        if config.deepseek_api_key then self.providers.deepseek.api_key = config.deepseek_api_key; self.config_keys.deepseek = config.deepseek_api_key end
        if config.claude_api_key then self.providers.claude.api_key = config.claude_api_key; self.config_keys.claude = config.claude_api_key end
        if config.default_provider then self.default_provider = config.default_provider end
        
        for _, slot in ipairs({"custom1", "custom2"}) do
            if config[slot .. "_api_key"]  then self.providers[slot].api_key  = config[slot .. "_api_key"];  self.config_keys[slot] = config[slot .. "_api_key"] end
            if config[slot .. "_endpoint"] then self.providers[slot].endpoint = config[slot .. "_endpoint"] end
            if config[slot .. "_model"]    then self.providers[slot].model    = config[slot .. "_model"]    end
            if config[slot .. "_format"]   then self.providers[slot].format   = config[slot .. "_format"]   end
            self.providers[slot].extra_headers = config[slot .. "_headers"]
        end
    end
end

function AIHelper:loadSettings()
    self.settings = self.settings or {}
    local DataStorage = require("datastorage")
    local xray_dir = DataStorage:getSettingsDir() .. "/xray"
    
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok or type(lfs) ~= "table" then
        ok, lfs = pcall(require, "lfs")
    end
    
    local settings = {}
    
    if not ok or type(lfs) ~= "table" then
        self:log("AIHelper: Settings will be in-memory only (lfs module missing)")
        lfs = nil
    else
        if lfs.attributes(xray_dir, "mode") ~= "directory" then
            lfs.mkdir(xray_dir)
        end
    end

    
    local settings_file = xray_dir .. "/settings.json"
    
    -- Migration from old .txt files
    local migrated = false
    local function migrate_file(filename, key)
        local f = io.open(xray_dir .. "/" .. filename, "r")
        if f then
            local val = f:read("*a"):match("^%s*(.-)%s*$")
            f:close()
            if val and #val > 0 then
                settings[key] = val
                migrated = true
            end
            os.remove(xray_dir .. "/" .. filename)
        end
    end
    
    migrate_file("default_provider.txt", "default_provider")
    migrate_file("gemini_api_key.txt", "gemini_api_key")
    migrate_file("chatgpt_api_key.txt", "chatgpt_api_key")
    migrate_file("language.txt", "language")
    
    -- Load existing settings.json if it exists
    local f = io.open(settings_file, "r")
    if f then
        local content = f:read("*a")
        f:close()
        local success, decoded = pcall(json.decode, content)
        if success and type(decoded) == "table" then
            for k, v in pairs(decoded) do
                settings[k] = v
            end
        elseif content and #content > 0 then
            self:log("AIHelper: Warning - settings.json is corrupted or invalid JSON, ignoring")
            pcall(function()
                local bak_path = settings_file .. ".corrupted"
                local bak_f = io.open(bak_path, "w")
                if bak_f then
                    bak_f:write(content)
                    bak_f:close()
                    self:log("AIHelper: Backed up corrupted settings to " .. bak_path)
                end
            end)
        end
    end
    
    -- Ensure config values are used as initial defaults if not in settings.json
    if not settings.gemini_primary_model then settings.gemini_primary_model = self.providers.gemini.primary_model end
    if not settings.gemini_secondary_model then settings.gemini_secondary_model = self.providers.gemini.secondary_model end
    if not settings.chatgpt_model then settings.chatgpt_model = self.providers.chatgpt.model end

    -- Description length defaults (chars per entity type)
    if not settings.char_desc_len     then settings.char_desc_len     = 200 end
    if not settings.loc_desc_len      then settings.loc_desc_len      = 100 end
    if not settings.timeline_event_len then settings.timeline_event_len = 80  end
    if not settings.hist_fig_bio_len  then settings.hist_fig_bio_len  = 100 end
    if not settings.term_def_len       then settings.term_def_len       = 100      end
    if not settings.default_book_mode  then settings.default_book_mode  = "auto"   end
    if not settings.terms_visibility   then settings.terms_visibility   = "always" end
    if settings.series_context_enabled == nil then settings.series_context_enabled = true end
    -- One chapter ahead, analyzed in the background and hidden until the reader arrives.
    if settings.prefetch_horizon_default_v1 == nil then
        if settings.prefetch_horizon_chapters == nil or tonumber(settings.prefetch_horizon_chapters) == 0 then
            settings.prefetch_horizon_chapters = 1
        end
        settings.prefetch_horizon_default_v1 = true
        migrated = true
    elseif settings.prefetch_horizon_chapters == nil then
        settings.prefetch_horizon_chapters = 1
    end
    
    -- Migration to unified Primary and Secondary AI logic
    if type(settings.primary_ai) ~= "table" then
        local def_prov = settings.default_provider or "gemini"
        if def_prov == "gemini" then
            settings.primary_ai = { provider = "gemini", model = settings.gemini_primary_model or DEFAULT_AI.primary.model }
        else
            settings.primary_ai = { provider = "chatgpt", model = settings.chatgpt_model or "gpt-6-luna" }
        end
        migrated = true
    end
    
    if type(settings.secondary_ai) ~= "table" then
        settings.secondary_ai = { provider = "gemini", model = settings.gemini_secondary_model or DEFAULT_AI.secondary.model }
        migrated = true
    end
    
    -- Migrate legacy DeepSeek model names to active API names
    local deepseek_model_map = {
        ["deepseek-chat"]     = "deepseek-flash",
        ["deepseek-v4-flash"] = "deepseek-flash",
        ["deepseek-reasoner"] = "deepseek-v4-pro",
        ["deepseek-v4-flash-vision-exp"] = "deepseek-flash",
    }
    local function migrate_deepseek_model(ai_slot)
        if type(settings[ai_slot]) == "table" and settings[ai_slot].provider == "deepseek" then
            local old = settings[ai_slot].model
            if old and deepseek_model_map[old] then
                self:log(string.format("AIHelper: Migrating DeepSeek model '%s' -> '%s' in %s", old, deepseek_model_map[old], ai_slot))
                settings[ai_slot].model = deepseek_model_map[old]
                migrated = true
            end
        end
    end
    migrate_deepseek_model("primary_ai")
    migrate_deepseek_model("secondary_ai")

    -- Migrate legacy / shut down Gemini model names to modern active equivalents
    local gemini_model_map = {
        -- 2.0 shut down models (shut down June 1, 2026 / Dec 2025)
        ["gemini-2.0-flash"]                    = "gemini-3.8-flash",
        ["gemini-2.0-flash-001"]                = "gemini-3.8-flash",
        ["gemini-2.0-flash-lite"]               = "gemini-3.5-flash-lite",
        ["gemini-2.0-flash-lite-001"]           = "gemini-3.5-flash-lite",
        ["gemini-2.0-flash-lite-preview"]       = "gemini-3.5-flash-lite",
        ["gemini-2.0-flash-lite-preview-02-05"] = "gemini-3.5-flash-lite",
        -- 3.x preview / deprecated models
        ["gemini-3.7-flash"]                    = "gemini-3.8-flash",
        ["gemini-3.5-flash"]                    = "gemini-3.8-flash",
        ["gemini-3.1-flash-lite"]               = "gemini-3.5-flash-lite",
        ["gemini-3.1-flash-lite-preview"]       = "gemini-3.5-flash-lite",
        ["gemini-3-flash-preview"]              = "gemini-3.8-flash",
        ["gemini-3-pro-preview"]                = "gemini-3.1-pro-preview",
        -- 2.5 models / previews
        ["gemini-2.5-flash"]                    = "gemini-3.8-flash",
        ["gemini-2.5-flash-lite"]               = "gemini-3.5-flash-lite",
        ["gemini-2.5-flash-preview-05-20"]      = "gemini-3.8-flash",
        ["gemini-2.5-flash-preview-09-25"]      = "gemini-3.8-flash",
        ["gemini-2.5-flash-lite-preview-09-2025"] = "gemini-3.5-flash-lite",
        ["gemini-2.5-pro"]                      = "gemini-3.1-pro-preview",
        ["gemini-2.5-pro-preview-03-25"]        = "gemini-3.1-pro-preview",
        ["gemini-2.5-pro-preview-05-06"]        = "gemini-3.1-pro-preview",
        ["gemini-2.5-pro-preview-06-05"]        = "gemini-3.1-pro-preview",
        -- Gemini 4 Argon is deprecated (shutdown Dec 15, 2026); Google routes it to Carbon
        ["gemini-4-argon"]                      = "gemini-4-carbon",
        -- Legacy 1.5/1.0 models
        ["gemini-1.5-flash"]                    = "gemini-3.8-flash",
        ["gemini-1.5-flash-latest"]             = "gemini-3.8-flash",
        ["gemini-1.5-pro"]                      = "gemini-3.1-pro-preview",
        ["gemini-1.5-pro-latest"]               = "gemini-3.1-pro-preview",
        ["gemini-1.0-pro"]                      = "gemini-3.8-flash",
    }
    local function migrate_gemini_model(ai_slot)
        if type(settings[ai_slot]) == "table" and settings[ai_slot].provider == "gemini" then
            local old = settings[ai_slot].model
            if old and gemini_model_map[old] then
                self:log(string.format("AIHelper: Migrating Gemini model '%s' -> '%s' in %s", old, gemini_model_map[old], ai_slot))
                settings[ai_slot].model = gemini_model_map[old]
                migrated = true
            end
        end
    end
    migrate_gemini_model("primary_ai")
    migrate_gemini_model("secondary_ai")
    if settings.gemini_primary_model and gemini_model_map[settings.gemini_primary_model] then
        settings.gemini_primary_model = gemini_model_map[settings.gemini_primary_model]
        migrated = true
    end
    if settings.gemini_secondary_model and gemini_model_map[settings.gemini_secondary_model] then
        settings.gemini_secondary_model = gemini_model_map[settings.gemini_secondary_model]
        migrated = true
    end

    -- Migrate retired Claude model names to modern active equivalents
    local claude_model_map = {
        ["claude-sonnet-5.5"]        = "claude-sonnet-5-5",
        ["claude-3-7-sonnet-latest"] = "claude-sonnet-5",
        ["claude-3-7-sonnet"]        = "claude-sonnet-5",
        ["claude-3.7-sonnet"]        = "claude-sonnet-5",
        ["claude-3-5-haiku-20241022"]= "claude-haiku-4-5",
        ["claude-3-5-haiku-latest"]  = "claude-haiku-4-5",
        ["claude-3-5-haiku"]         = "claude-haiku-4-5",
        ["claude-3-haiku-20240307"]  = "claude-haiku-4-5",
    }
    -- Deprecated OpenAI models (gpt-5.4-nano shuts down Apr 2027, gpt-4o-mini Jan 2027)
    -- route to gpt-6-luna, their replacement. gpt-5.4-mini is not deprecated and is left alone.
    local openai_model_map = {
        ["gpt-5.4-nano"]  = "gpt-6-luna",
        ["gpt-4o-mini"]   = "gpt-6-luna",
    }
    local function migrate_openai_model(ai_slot)
        if type(settings[ai_slot]) == "table" and settings[ai_slot].provider == "chatgpt" then
            local old = settings[ai_slot].model
            if old and openai_model_map[old] then
                self:log(string.format("AIHelper: Migrating OpenAI model '%s' -> '%s' in %s", old, openai_model_map[old], ai_slot))
                settings[ai_slot].model = openai_model_map[old]
                migrated = true
            end
        end
    end
    migrate_openai_model("primary_ai")
    migrate_openai_model("secondary_ai")
    local function migrate_claude_model(ai_slot)
        if type(settings[ai_slot]) == "table" and settings[ai_slot].provider == "claude" then
            local old = settings[ai_slot].model
            if old and claude_model_map[old] then
                self:log(string.format("AIHelper: Migrating Claude model '%s' -> '%s' in %s", old, claude_model_map[old], ai_slot))
                settings[ai_slot].model = claude_model_map[old]
                migrated = true
            end
        end
    end
    migrate_claude_model("primary_ai")
    migrate_claude_model("secondary_ai")
    if settings.claude_model and claude_model_map[settings.claude_model] then
        settings.claude_model = claude_model_map[settings.claude_model]
        migrated = true
    end

    -- One-time migration to set the new UI defaults: footnote style for in-text, classic style for menu
    if settings.ui_defaults_migrated_v2 == nil then
        settings.ui_popup_intext = true
        settings.ui_popup_menu = false
        settings.ui_defaults_migrated_v2 = true
        migrated = true
    end

    if migrated then
        self.settings = settings
        self:saveSettings()
    end
    
    -- Migrate Extra High reasoning effort to High (Extra High is being removed)
    if settings.reasoning_effort == "xhigh" then
        settings.reasoning_effort = "high"
    end
    
    self.settings = settings
    
    -- If no language is set, default to KOReader's system language
    if not settings.language then
        local gettext = require("gettext")
        local ko_lang = gettext.getLanguage and gettext.getLanguage()
        if not ko_lang and G_reader_settings then
            ko_lang = G_reader_settings:readSetting("language")
        end
        
        if ko_lang then
            -- Normalize language code
            local lang = ko_lang:sub(1, 2):lower()
            if ko_lang:lower():find("zh_cn") or ko_lang:lower():find("zh-cn") then
                lang = "zh_CN"
            elseif ko_lang:lower():find("pt_br") or ko_lang:lower():find("pt-br") then
                lang = "pt_br"
            end
            
            -- Only auto-set if it's one of our supported languages
            local supported = { en=1, de=1, fr=1, ru=1, zh_CN=1, ja=1, tr=1, pt_br=1, es=1, uk=1, hu=1, nl=1, pl=1, id=1, ms=1, ar=1, it=1, sr=1, sk=1, cs=1 }
            if supported[lang] then
                settings.language = lang
                migrated = true
            end
        end
    end

    self.target_book_language = nil
    self.resolved_language = nil
    if settings.language and settings.language ~= "auto" and settings.language ~= "book" then
        self.current_language = settings.language
    elseif not self.current_language or self.current_language == "auto" or self.current_language == "book" then
        self.current_language = "en"
    end
    
    if settings.gemini_api_key then 
        if settings.gemini_use_ui_key ~= false then
            self.providers.gemini.api_key = settings.gemini_api_key
            self.providers.gemini.ui_key_active = true
        else
            self.providers.gemini.ui_key_active = false
        end
    end
    
    if settings.chatgpt_api_key then 
        if settings.chatgpt_use_ui_key ~= false then
            self.providers.chatgpt.api_key = settings.chatgpt_api_key
            self.providers.chatgpt.ui_key_active = true
        else
            self.providers.chatgpt.ui_key_active = false
        end
    end
    
    if settings.deepseek_api_key then 
        if settings.deepseek_use_ui_key ~= false then
            self.providers.deepseek.api_key = settings.deepseek_api_key
            self.providers.deepseek.ui_key_active = true
        else
            self.providers.deepseek.ui_key_active = false
        end
    end
    
    if settings.claude_api_key then 
        if settings.claude_use_ui_key ~= false then
            self.providers.claude.api_key = settings.claude_api_key
            self.providers.claude.ui_key_active = true
        else
            self.providers.claude.ui_key_active = false
        end
    end
    
    for _, slot in ipairs({"custom1", "custom2"}) do
        if settings[slot .. "_api_key"] then
            if settings[slot .. "_use_ui_key"] ~= false then
                self.providers[slot].api_key = settings[slot .. "_api_key"]
                self.providers[slot].ui_key_active = true
            else
                self.providers[slot].ui_key_active = false
            end
        end
        if settings[slot .. "_endpoint"] then self.providers[slot].endpoint = settings[slot .. "_endpoint"] end
        if settings[slot .. "_model"] then self.providers[slot].model = settings[slot .. "_model"] end
        if settings[slot .. "_format"] then self.providers[slot].format = settings[slot .. "_format"] end
    end

    -- Repair placeholder model names stored by older versions of the model picker:
    -- selecting "Custom API 1/2" with the model configured only in xray_config.lua
    -- saved the slot name itself as the model (issue #86). Must run after the
    -- custom slot loop above so providers[slot].model holds the merged value.
    local placeholder_repaired = false
    for _, ai_slot in ipairs({"primary_ai", "secondary_ai"}) do
        local ai = settings[ai_slot]
        if type(ai) == "table" and (ai.provider == "custom1" or ai.provider == "custom2")
            and (ai.model == nil or ai.model == "" or ai.model == ai.provider) then
            local slot_model = self.providers[ai.provider] and self.providers[ai.provider].model
            if slot_model and slot_model ~= "" and ai.model ~= slot_model then
                self:log(string.format("AIHelper: Replacing %s placeholder model '%s' with configured '%s'",
                    ai_slot, tostring(ai.model), slot_model))
                ai.model = slot_model
                placeholder_repaired = true
            end
        end
    end
    if placeholder_repaired then
        self:saveSettings()
    end

    self:loadLanguage()
end

function AIHelper:saveSettings(new_settings, keys_to_delete)
    local DataStorage = require("datastorage")
    local xray_dir = DataStorage:getSettingsDir() .. "/xray"
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not ok or type(lfs) ~= "table" then
        ok, lfs = pcall(require, "lfs")
    end
    if not ok or type(lfs) ~= "table" then
        self:log("AIHelper: saveSettings skipped (lfs missing)")
        return
    end
    if lfs.attributes(xray_dir, "mode") ~= "directory" then
        lfs.mkdir(xray_dir)
    end

    
    self.settings = self.settings or {}
    if new_settings then
        for k, v in pairs(new_settings) do
            self.settings[k] = v
        end
    end
    if keys_to_delete then
        for _, k in ipairs(keys_to_delete) do
            self.settings[k] = nil
        end
    end
    
    local settings_file = xray_dir .. "/settings.json"
    local encoded = json.encode(self.settings)
    if utils and type(utils.atomicWriteFile) == "function" then
        local ok_write, err = utils:atomicWriteFile(settings_file, encoded)
        if not ok_write then
            self:log("AIHelper: Failed to save settings atomically: " .. tostring(err))
        end
    else
        local f = io.open(settings_file, "w")
        if f then
            f:write(encoded)
            f:close()
        end
    end
end

function AIHelper:loadLanguage()
    local en_file = self.path .. "/prompts/en.lua"
    local ok_en, en_prompts = pcall(dofile, en_file)
    self.prompts = ok_en and en_prompts or {}
    if self.current_language ~= "en" then
        local loc_file = self.path .. "/prompts/" .. self.current_language .. ".lua"
        local ok_loc, loc_prompts = pcall(dofile, loc_file)
        if ok_loc and type(loc_prompts) == "table" then for k, v in pairs(loc_prompts) do self.prompts[k] = v end end
    end
end


function AIHelper:createPrompt(title, author, context, section_name, targeted_word)
    if not self.prompts then self:loadLanguage() end
    section_name = section_name or "character_section"
    local template = self.prompts[section_name] or self.prompts.character_section
    local enhanced_title, enhanced_author, extra_context = title or "Unknown", author or "Unknown", ""
    if context then
        if context.series then enhanced_title = enhanced_title .. " | Series: " .. context.series end
        if context.book_text then extra_context = extra_context .. "\n\nBOOK TEXT CONTEXT:\n" .. context.book_text end
        -- Chapter data is relevant for comprehensive fetches and targeted single-word lookups
        if section_name == "comprehensive_xray" or section_name == "single_word_lookup" then
            if context.chapter_titles and #context.chapter_titles > 0 then
                local numbered_chapters = {}
                for i, t in ipairs(context.chapter_titles) do
                    table.insert(numbered_chapters, string.format("%d. %s", i, t))
                end
                extra_context = extra_context .. "\n\nLIST OF CHAPTERS (Provide EXACTLY 1 event for EACH, in order):\n[TOTAL CHAPTER COUNT: " .. #context.chapter_titles .. "]\n" .. table.concat(numbered_chapters, "\n")
            end
            if context.chapter_samples then extra_context = extra_context .. "\n\nCHAPTER SAMPLES:\n" .. context.chapter_samples end
        end
        if context.annotations then extra_context = extra_context .. "\n\nUSER HIGHLIGHTS:\n" .. context.annotations end
        if context.book_type then
            extra_context = extra_context .. "\n\nCRITICAL: The book type is already known to be: " .. context.book_type .. ". You MUST declare \"book_type\" as \"" .. context.book_type .. "\" at the JSON root and follow the extraction rules for " .. context.book_type .. " books."
        end
        if context.story_title and context.story_title ~= "" then
            extra_context = extra_context .. "\n\nCRITICAL ANTHOLOGY / SHORT STORY INSTRUCTION:\nThis book is a collection of short stories / anthology. The current extraction is strictly for the story titled \"" .. context.story_title .. "\". Extract entities, terms, and timeline events EXCLUSIVELY from this story. Do not merge with or reference other stories in the collection."
        end
        -- Merge mode: tell AI what we already know
        local has_merge_data = false
        local _merge_char_len = (self.settings and self.settings.char_desc_len) or 200
        local merge_instructions = "\n\nMERGE MODE INSTRUCTIONS:\nYou are UPDATING an existing X-Ray.\n- For entities (Characters, Locations, Historical Figures) that already exist, synthesize a completely rewritten, cohesive summary combining the EXISTING KNOWLEDGE with any new information found in the text.\n- Write a solid summary that is not repetitive.\n- Descriptions MUST NOT exceed " .. tostring(_merge_char_len) .. " characters.\n- If there is no new information, return the existing description (or a refined version of it under " .. tostring(_merge_char_len) .. " characters)."
        
        if context.existing_characters and #context.existing_characters > 0 then
            local existing_lines = {}
            local sample_text = context.book_text or ""
            for _, c in ipairs(context.existing_characters) do
                if c.name and c.description then
                    -- Optimized context trimming checks (Name, aliases, first-name fallback)
                    local found_in_sample = false
                    local name_lower = c.name:lower()
                    local sample_lower = sample_text:lower()
                    if sample_lower:find(name_lower, 1, true) then
                        found_in_sample = true
                    else
                        if c.aliases then
                            for _, alias in ipairs(c.aliases) do
                                if type(alias) == "string" and #alias > 1 and sample_lower:find(alias:lower(), 1, true) then
                                    found_in_sample = true; break
                                end
                            end
                        end
                        if not found_in_sample then
                            local first_name = c.name:match("^(%S+)")
                            if first_name and #first_name > 3 and sample_lower:find(first_name:lower(), 1, true) then
                                found_in_sample = true
                            end
                        end
                    end

                    if found_in_sample then
                        -- Prompt Anchoring: Send initial + latest description if history is available
                        local desc_str = c.description
                        if c.history and #c.history > 1 then
                            local initial_desc = c.history[1].description
                            local latest_desc = c.history[#c.history].description
                            if initial_desc and latest_desc and initial_desc ~= latest_desc then
                                desc_str = "Initial Introduction: " .. initial_desc .. " | Latest Status: " .. latest_desc
                            end
                        end
                        table.insert(existing_lines, "- " .. c.name .. ": " .. desc_str)
                    else
                        table.insert(existing_lines, "- " .. c.name)
                    end
                end
            end
            if #existing_lines > 0 then
                if not has_merge_data then extra_context = extra_context .. merge_instructions; has_merge_data = true end
                extra_context = extra_context .. "\n\nEXISTING CHARACTER KNOWLEDGE (Context Optimized):\n" .. table.concat(existing_lines, "\n")
            end
        end
        
        if context.existing_historical_figures and #context.existing_historical_figures > 0 then
            local existing_lines = {}
            local sample_text = context.book_text or ""
            for _, h in ipairs(context.existing_historical_figures) do
                if h.name and h.biography then
                    local found_in_sample = false
                    local name_lower = h.name:lower()
                    local sample_lower = sample_text:lower()
                    if sample_lower:find(name_lower, 1, true) then
                        found_in_sample = true
                    else
                        if h.aliases then
                            for _, alias in ipairs(h.aliases) do
                                if type(alias) == "string" and #alias > 1 and sample_lower:find(alias:lower(), 1, true) then
                                    found_in_sample = true; break
                                end
                            end
                        end
                        if not found_in_sample then
                            local first_name = h.name:match("^(%S+)")
                            if first_name and #first_name > 3 and sample_lower:find(first_name:lower(), 1, true) then
                                found_in_sample = true
                            end
                        end
                    end

                    if found_in_sample then
                        local bio_str = h.biography
                        if h.history and #h.history > 1 then
                            local initial_bio = h.history[1].biography
                            local latest_bio = h.history[#h.history].biography
                            if initial_bio and latest_bio and initial_bio ~= latest_bio then
                                bio_str = "Initial Introduction: " .. initial_bio .. " | Latest Status: " .. latest_bio
                            end
                        end
                        table.insert(existing_lines, "- " .. h.name .. ": " .. bio_str)
                    else
                        table.insert(existing_lines, "- " .. h.name)
                    end
                end
            end
            if #existing_lines > 0 then
                if not has_merge_data then extra_context = extra_context .. merge_instructions; has_merge_data = true end
                extra_context = extra_context .. "\n\nEXISTING HISTORICAL FIGURE KNOWLEDGE (Context Optimized):\n" .. table.concat(existing_lines, "\n")
            end
        end
        
        if context.existing_locations and #context.existing_locations > 0 then
            local existing_lines = {}
            local sample_text = context.book_text or ""
            for _, l in ipairs(context.existing_locations) do
                if l.name and l.description then
                    local found_in_sample = false
                    local name_lower = l.name:lower()
                    local sample_lower = sample_text:lower()
                    if sample_lower:find(name_lower, 1, true) then
                        found_in_sample = true
                    else
                        if l.aliases then
                            for _, alias in ipairs(l.aliases) do
                                if type(alias) == "string" and #alias > 1 and sample_lower:find(alias:lower(), 1, true) then
                                    found_in_sample = true; break
                                end
                            end
                        end
                        if not found_in_sample then
                            local first_name = l.name:match("^(%S+)")
                            if first_name and #first_name > 3 and sample_lower:find(first_name:lower(), 1, true) then
                                found_in_sample = true
                            end
                        end
                    end

                    if found_in_sample then
                        local desc_str = l.description
                        if l.history and #l.history > 1 then
                            local initial_desc = l.history[1].description
                            local latest_desc = l.history[#l.history].description
                            if initial_desc and latest_desc and initial_desc ~= latest_desc then
                                desc_str = "Initial Introduction: " .. initial_desc .. " | Latest Status: " .. latest_desc
                            end
                        end
                        table.insert(existing_lines, "- " .. l.name .. ": " .. desc_str)
                    else
                        table.insert(existing_lines, "- " .. l.name)
                    end
                end
            end
            if #existing_lines > 0 then
                if not has_merge_data then extra_context = extra_context .. merge_instructions; has_merge_data = true end
                extra_context = extra_context .. "\n\nEXISTING LOCATION KNOWLEDGE (Context Optimized):\n" .. table.concat(existing_lines, "\n")
            end
        end
    end
    -- Dynamically inject "aliases" into the "terms" JSON schema template.
    -- This inserts `"aliases": ["Alias 1", "Alias 2"],` before `"expanded":` translation-safely.
    if template then
        template = template:gsub('"expanded":', '"aliases": ["Alias 1", "Alias 2"],\n      "expanded":')
    end

    local p = (context and context.reading_percent) or 100
    local success, final_prompt
    if section_name == "single_word_lookup" then
        success, final_prompt = pcall(string.format, template, targeted_word or "???")
    elseif section_name == "more_characters" then
        local exclude = context.exclude_characters or ""
        success, final_prompt = pcall(string.format, template, enhanced_title, enhanced_author, p, exclude, p)
    elseif section_name == "more_terms" then
        local exclude = context.exclude_terms or "None"
        success, final_prompt = pcall(string.format, template, enhanced_title, enhanced_author, p, exclude, p)
    elseif section_name == "series_detect" then
        success, final_prompt = pcall(string.format, template, enhanced_title, enhanced_author)
    elseif section_name == "prior_book_list" then
        -- Series indices may be fractional (e.g. 2.5), which %d would truncate,
        -- so the index placeholders are filled as strings.
        local idx = context and context.index or 1
        local is_fractional = (idx ~= math.floor(idx)) or (context and context.has_fractional == true)
        local last_whole = math.ceil(idx) - 1
        success, final_prompt = pcall(string.format, template:gsub("%%d", "%%s"), context.series_name or "Unknown", formatSeriesIndex(idx), enhanced_title, enhanced_author, formatSeriesIndex(last_whole))
        if is_fractional then
            extra_context = extra_context .. "\n\nNOTE: This series numbers some entries with decimals (e.g. 1.5 or 2.5 for a novella or split volume). The current book is index " .. formatSeriesIndex(idx) .. ". List EVERY entry whose index is lower than " .. formatSeriesIndex(idx) .. ", including decimal-numbered ones, and give each entry's exact index as the series numbers it."
        end
    elseif section_name == "series_book_summary" then
        local idx = context and context.index or 1
        success, final_prompt = pcall(string.format, template:gsub("%%d", "%%s"), enhanced_title, enhanced_author, formatSeriesIndex(idx), context.series_name or "Unknown", formatSeriesIndex(idx))
    elseif section_name == "local_timeline_summary" then
        local idx = context and context.index or 1
        local events_text = context and context.events_text or ""
        success, final_prompt = pcall(string.format, template:gsub("%%d", "%%s"), enhanced_title, enhanced_author, formatSeriesIndex(idx), context.series_name or "Unknown", events_text)
    else
        success, final_prompt = pcall(string.format, template, enhanced_title, enhanced_author, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p, p)
    end

    if section_name == "comprehensive_xray" or section_name == "character_section" or section_name == "more_characters"
       or section_name == "chapter_delta" or section_name == "batch_chapter_delta" then
        extra_context = extra_context .. "\n\nPROTAGONIST & RELATIONAL NAME RULES (CRITICAL):\n- Always identify and extract the main character / protagonist by name—even in first-person POV narratives (\"I\"/\"me\"/\"my\") where their name appears infrequently (e.g., only in dialogue or relational references).\n- NEVER omit, merge, or alias a character with a possessive or relational reference to them (e.g., if the text mentions \"Nicks Dad\" or \"Nick's Dad\", extract BOTH \"Nick\" and \"Nicks Dad\" as separate character entries, and do NOT list \"Nick\" merely as an alias of \"Nicks Dad\")."
    end
    if section_name == "comprehensive_xray" or section_name == "more_terms" then
        extra_context = extra_context .. "\n- For each term, provide up to 3 alternative names, acronyms, or synonyms in an 'aliases' array. CRITICAL: These aliases MUST be variations or names that actually appear in the provided book text; do not hallucinate external synonyms."
    elseif section_name == "series_book_summary" then
        local idx = context and context.index or 1
        extra_context = extra_context .. "\n\nCRITICAL ANTI-SPOILER SAFEGUARD:\n- Your knowledge cutoff is strictly the FINAL PAGE of Book Index " .. tostring(idx) .. ".\n- NEVER reveal, hint at, foreshadow, or reference events, deaths, survival, true identities, alter egos, secret parentage, reborn forms, or transformations from subsequent books in this series."
    end
    if not success then final_prompt = string.format("Extract %s data.", section_name) end
    if #extra_context > 0 then final_prompt = final_prompt .. extra_context end
    if context and context.person_rules then final_prompt = final_prompt .. "\n\n" .. context.person_rules end

    -- Inject dynamic description-length placeholders.
    -- These replace {MAX_CHAR_DESC}, {NUM_CHARS}, etc. in all prompt templates so
    -- the user's Description Length setting is honoured without needing separate
    -- per-language prompt edits for numeric values.
    do
        local s = self.settings or {}
        local char_len  = math.max(100, math.min(500, s.char_desc_len     or 200))
        local loc_len   = math.max(50,  math.min(300, s.loc_desc_len      or 100))
        local tl_len    = math.max(50,  math.min(200, s.timeline_event_len or 80))
        local hist_len  = math.max(50,  math.min(400, s.hist_fig_bio_len  or 100))
        -- Count scaling: inversely proportional to description length, with floor/cap.
        local num_chars = math.min(40, math.max(10, math.floor(25 * 200 / char_len)))
        local num_locs  = math.min(20, math.max(3,  math.floor(8  * 100 / loc_len)))
        local num_hist  = math.min(15, math.max(3,  math.floor(8  * 100 / hist_len)))
        local term_len  = math.max(50, math.min(300, s.term_def_len or 100))
        local num_terms = 15

        -- Guidance for timeline detail based on target length setting
        local tl_guidance = "Write a concise single-sentence summary."
        local tl_example = "The hero escapes the burning city and reunites with his companions at the river crossing."
        if tl_len <= 50 then
            tl_guidance = "Write a brief one-phrase summary."
            tl_example = "The hero escapes the burning city."
        elseif tl_len <= 80 then
            tl_guidance = "Write a concise single-sentence summary."
            tl_example = "The hero escapes the burning city and reunites with his companions at the river crossing."
        elseif tl_len <= 150 then
            tl_guidance = "Write a detailed summary including context and key consequences."
            tl_example = "The hero escapes the burning city, pursued by guards, and reunites with companions at the river crossing, where they plan their next move against the antagonist."
        else
            tl_guidance = "Write a rich, full narrative description including character actions, key events, and their consequences."
            tl_example = "The hero escapes the burning city under cover of darkness, pursued by the king's guards. After a harrowing chase, he reunites with companions at the river crossing, where they learn the antagonist has seized the eastern fortress and begin planning a counterattack."
        end

        local min_tl_len = math.floor(tl_len * 0.75)

        final_prompt = final_prompt
            :gsub("{MAX_CHAR_DESC}",    tostring(char_len))
            :gsub("{NUM_CHARS}",        tostring(num_chars))
            :gsub("{MAX_LOC_DESC}",     tostring(loc_len))
            :gsub("{NUM_LOCS}",         tostring(num_locs))
            :gsub("{MAX_TIMELINE_EVENT}",tostring(tl_len))
            :gsub("{MIN_TIMELINE_EVENT}",tostring(min_tl_len))
            :gsub("{TIMELINE_DETAIL_GUIDANCE}", tl_guidance)
            :gsub("{TIMELINE_EXAMPLE}", tl_example)
            :gsub("{MAX_HIST_BIO}",     tostring(hist_len))
            :gsub("{NUM_HIST}",         tostring(num_hist))
            :gsub("{MAX_TERM_DEF}",     tostring(term_len))
            :gsub("{NUM_TERMS}",        tostring(num_terms))
    end

    local mandate_sections = {
        comprehensive_xray = true,
        character_section = true,
        more_characters = true,
        more_terms = true,
        single_word_lookup = true,
        author_only = true,
        merge_descriptions = true,
        series_book_summary = true,
        local_timeline_summary = true,
        chapter_delta = true,
        batch_chapter_delta = true,
    }
    if context and context.reader_corrections and context.reader_corrections ~= "" then
        final_prompt = final_prompt .. "\n\n" .. context.reader_corrections
    end

    if mandate_sections[section_name] then
        final_prompt = final_prompt .. "\n\n" .. self:getTargetLanguageMandate()
    end

    -- Strip invalid UTF-8 introduced by byte-based truncation of multi-byte
    -- text (Cyrillic, CJK, curly quotes, etc.) before the prompt is JSON-encoded.
    local before_len = #final_prompt
    final_prompt = sanitize_utf8(final_prompt)
    if #final_prompt ~= before_len then
        self:log(string.format("AIHelper: sanitize_utf8 stripped %d invalid byte(s) from prompt", before_len - #final_prompt))
    end
    return final_prompt
end

function AIHelper:executeUnifiedRequest(prompt)
    local primary = self.settings.primary_ai or DEFAULT_AI.primary
    local secondary = self.settings.secondary_ai or DEFAULT_AI.secondary
    
    local models_to_try = { primary, secondary }
    local last_err = "No models configured."
    
    for _, ai in ipairs(models_to_try) do
        local config = self.providers[ai.provider]
        if not config or not config.api_key or config.api_key == "" then
            self:log("AIHelper: Skipping " .. ai.provider .. " (" .. tostring(ai.model) .. ") - API Key missing")
            last_err = "API Key not set for " .. (ai.provider == "gemini" and "Google Gemini" or "ChatGPT")
        else
            local model = self:resolveModel(ai.provider, ai.model)
            self:log("AIHelper: Trying unified fallback model: " .. ai.provider .. " / " .. tostring(model))
            local result, err_code, err_msg
            if ai.provider == "gemini" then
                result, err_code, err_msg = self:callGemini(prompt, config, model)
            elseif self:isAnthropic(ai.provider, config.endpoint) then
                result, err_code, err_msg = self:callClaude(prompt, config, model)
            elseif ai.provider == "custom1" or ai.provider == "custom2" then
                result, err_code, err_msg = self:callChatGPT(prompt, config, model)
            else
                result, err_code, err_msg = self:callChatGPT(prompt, config, model)
            end
            
            if result then return result end
            self:log("AIHelper: Model failed: " .. tostring(err_msg))
            last_err = err_msg or "Unknown API Error"
        end
    end
    return nil, "error_api", last_err
end

function AIHelper:getBookDataSection(title, author, provider_name, context, section_name)
    local prompt = self:createPrompt(title, author, context, section_name)
    return self:executeUnifiedRequest(prompt)
end

function AIHelper:getMoreCharacters(title, author, provider_name, context)
    return self:getBookDataSection(title, author, provider_name, context, "more_characters")
end

function AIHelper:fetchMoreCharacters(title, author, provider_name, context)
    return self:getMoreCharacters(title, author, provider_name, context)
end

function AIHelper:getMoreTerms(title, author, provider_name, context)
    return self:getBookDataSection(title, author, provider_name, context, "more_terms")
end

function AIHelper:fetchMoreTerms(title, author, provider_name, context)
    return self:getMoreTerms(title, author, provider_name, context)
end

function AIHelper:startAIRequest(title, author, context, section_name, targeted_word)
    local prompt = self:createPrompt(title, author, context, section_name, targeted_word)
    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not requests then return nil, error_code, error_msg end
    
    local unique_id = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local result_file = self.path .. "/tmp_ai_res_" .. unique_id .. ".json"
    local pid, err_code, err_msg = self:makeRequestAsync(requests, result_file)
    if not pid then
        return nil, err_code or "error_start", err_msg or "Failed to start background process"
    end
    return pid, result_file
end

-- The same as executeUnifiedRequest, without stopping the reader: `pause` is called until the answer
-- is there. Returns the answer, or nil with an error. `gone()`: nobody waits any more.
function AIHelper:askInBackground(prompt, result_file, pause, gone)
    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt, { extraction = true })
    if not requests then return nil, error_code, error_msg end
    local pid, start_code, start_msg = self:makeRequestAsync(requests, result_file, { wait = true })
    if not pid then return nil, start_code or "error_start", start_msg end
    local asked = os.time()
    while true do
        pause()
        if gone() or os.time() - asked > 300 then
            self:cancelAsyncChild(pid)
            return nil, "error_timeout", "No answer"
        end
        local data, code, message = self:checkAsyncResult(result_file, pid)
        if data then return data end
        if data == false then return nil, code, message end
    end
end

function AIHelper:lookupSingleWordAsync(text, context, result_file)
    local prompt = self:createPrompt(nil, nil, context, "single_word_lookup", text)
    -- The reader is waiting, and the answer is in the passage: no long thinking
    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt, { extraction = true })
    if not requests then return nil, error_code, error_msg end
    
    local pid = self:makeRequestAsync(requests, result_file)
    return pid
end

function AIHelper:mentionCorrectionPrompt(selected, rejected_name, context_text, known_names, user_hint, person_rules)
    local known = known_names or "None"
    local hint_line = ""
    if type(user_hint) == "string" and user_hint:match("%S") then
        hint_line = "Reader hint (trust this for identity): \"" .. user_hint .. "\""
    end
    local prompt = table.concat({
        "The reader says the selected wording does NOT refer to the entry X-Ray opened.",
        "Selected wording: \"" .. tostring(selected or "") .. "\"",
        "Rejected entry: \"" .. tostring(rejected_name or "") .. "\"",
        hint_line,
        "Use ONLY the passage below. Do not use later chapters or outside knowledge.",
        "Identify what this passage actually names: a person, a place, or something else.",
        "If that person is already in the known list under a different full name, return that full name.",
        "If this is a different person from the rejected one, return a distinguishing full name taken from the passage: parent, title, place, or role.",
        "Do not return the rejected person's name unless the passage can only mean that person. In that case set same_person to true.",
        "Do not attach the selected wording to another unrelated known person. If the passage names a different individual, return their distinguishing full name or create one from the passage.",
        "Fill the sheet from this passage: role, description, gender, occupation, age, birth if stated, and relations this passage establishes.",
        "If the passage or reader hint gives an age at the story date, birth_date must match that age at the story date (use ABT YYYY only when the year is estimated).",
        "Relations use the same shape as chapter analysis: kind FAM or ASSO, from, to, rela, reciprocal, label, note, quote.",
        self:kinshipRulesInstruction(),
        "Known people:",
        known,
        "PASSAGE:",
        tostring(context_text or ""),
        "Return ONLY JSON:",
        '{"same_person":false,"item":{"name":"","aliases":[],"role":"","description":"","gender":"","occupation":"","age":""},"relations":[]}',
        person_rules or "",
        self:getTargetLanguageMandate(),
    }, "\n")
    return self:sanitize_utf8(prompt)
end

function AIHelper:mentionCorrectionAsync(selected, rejected_name, context_text, known_names, result_file, user_hint, person_rules)
    local prompt = self:mentionCorrectionPrompt(selected, rejected_name, context_text, known_names, user_hint, person_rules)
    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not requests then return nil, error_code, error_msg end
    return self:makeRequestAsync(requests, result_file)
end

function AIHelper:mergeDescriptionsWithAI(primary_desc, secondary_desc)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts.merge_descriptions
    if not template then
        self:log("AIHelper: merge_descriptions prompt not found, falling back.")
        return nil
    end
    
    local prompt = string.format(template, primary_desc or "", secondary_desc or "")
    local result, err_code, err_msg = self:executeUnifiedRequest(prompt)
    if result and result.merged_description then
        return result.merged_description
    end
    self:log("AIHelper: mergeDescriptionsWithAI failed: " .. tostring(err_msg))
    return nil
end

-- The same without making the reader wait, see askInBackground
function AIHelper:mergeDescriptionsInBackground(primary_desc, secondary_desc, result_file, pause, gone)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts and self.prompts.merge_descriptions
    if not template then return nil end
    local result, err_code, err_msg = self:askInBackground(string.format(template, primary_desc or "", secondary_desc or ""), result_file, pause, gone)
    if result and type(result.merged_description) == "string" and result.merged_description ~= "" then return result.merged_description end
    self:log("AIHelper: descriptions not joined: " .. tostring(err_msg or err_code))
    return nil
end

function AIHelper:callClaude(prompt, config, current_model)
    local model = current_model or "claude-sonnet-5"
    self:log("AIHelper: Starting Anthropic Claude request for model: " .. model)
    
    local system_instruction_text = self:getSystemInstructionText() .. " You MUST output strictly valid JSON, starting with '{'."
    
    local claude_messages = {
        { role = "user", content = prompt }
    }

    local req_body = {
        model = model,
        max_tokens = 8192,
        system = system_instruction_text,
        messages = claude_messages
    }

    local provider_id = nil
    for p_id, p_config in pairs(self.providers) do
        if p_config == config then
            provider_id = p_id
            break
        end
    end

    local current_effort = self.settings and self.settings.reasoning_effort
    local is_reasoning = provider_id and self.settings and self.settings[provider_id .. "_is_reasoning"]
    configure_claude_payload(req_body, model, current_effort, is_reasoning, function(msg) self:log(msg) end)
    
    local request_body = json.encode(req_body)
    self:log("AIHelper: Sending Anthropic request (" .. #request_body .. " bytes)")
    
    local headers = { 
        ["Content-Type"] = "application/json", 
        ["anthropic-version"] = "2023-06-01" 
    }
    
    local is_native_anthropic = (provider_id == "claude") or (config.endpoint or ""):find("api.anthropic.com")
    if is_native_anthropic then
        headers["x-api-key"] = config.api_key
    else
        headers["Authorization"] = "Bearer " .. config.api_key
    end
    
    if provider_id and (provider_id == "custom1" or provider_id == "custom2") then
        if (config.endpoint or ""):find("openrouter.ai") then
            headers["HTTP-Referer"]       = "https://github.com/koreader/koreader-xray-plugin"
            headers["X-Title"] = "KOReader X-Ray"
        end
    end
    self:applyExtraHeaders(headers, config)
    
    local url = config.endpoint or "https://api.anthropic.com/v1/messages"
    local ok, code, response_text = self:makeRequest(url, headers, request_body)
    
    local code_num = tonumber(code)
    self:log("AIHelper: Anthropic Response Code: " .. tostring(code_num))
    self:log("AIHelper: Anthropic Response received (" .. (response_text and #response_text or 0) .. " bytes)")
    
    if code_num == 400 and response_text and response_text:find("thinking%.type%.enabled") then
        self:log("AIHelper: Anthropic rejected thinking.type.enabled — retrying with adaptive thinking format")
        local effort = self.settings and self.settings.reasoning_effort or "medium"
        req_body.thinking = { type = "adaptive" }
        req_body.output_config = { effort = effort }
        req_body.max_tokens = math.max(req_body.max_tokens or 8192, 16000)
        request_body = json.encode(req_body)
        ok, code, response_text = self:makeRequest(url, headers, request_body)
        code_num = tonumber(code)
        self:log("AIHelper: Anthropic Retry Response Code: " .. tostring(code_num))
    end
    
    if code_num == 200 and response_text then
        local success, data = pcall(json.decode, response_text)
        if success and type(data.content) == "table" then
            local content_text = nil
            for _, block in ipairs(data.content) do
                if type(block) == "table" and (block.type == "text" or (not block.type and block.text)) and type(block.text) == "string" then
                    content_text = block.text
                    break
                end
            end
            if content_text then
                content_text = content_text:gsub("^%s*```%w*%s*", ""):gsub("%s*```%s*$", "")
                local text_content = content_text
                if not content_text:find("^%s*{") then
                    text_content = "{" .. content_text
                end
                local parsed_data, err = self:parseAIResponse(text_content)
                if parsed_data then
                    return parsed_data
                end
                self:log("AIHelper: Anthropic parse failed: " .. tostring(err))
            end
        end
    else
        local error_detail = "HTTP " .. tostring(code_num or code or "Unknown")
        if response_text then
            local s, err_data = pcall(json.decode, response_text)
            if s and err_data and err_data.error then
                error_detail = err_data.error.message or error_detail
            end
            self:log("AIHelper: Anthropic API Error: " .. response_text)
        end
        return nil, "error_api", error_detail
    end
    
    return nil, "error_api", "Anthropic failed or returned invalid JSON"
end

function AIHelper:callGemini(prompt, config, current_model)
    current_model = current_model or DEFAULT_AI.primary.model
    local system_instruction_text = self:getSystemInstructionText()
    self:log("AIHelper: Gemini Prompt prepared")
    
    local url = "https://generativelanguage.googleapis.com/v1beta/models/" .. current_model .. ":generateContent"
    local request_body = json.encode({
        contents = {{ role = "user", parts = {{ text = prompt }} }},
        system_instruction = { parts = {{ text = system_instruction_text }} },
        safetySettings = {
            { category = "HARM_CATEGORY_SEXUALLY_EXPLICIT", threshold = "BLOCK_NONE" },
            { category = "HARM_CATEGORY_HATE_SPEECH",       threshold = "BLOCK_NONE" },
            { category = "HARM_CATEGORY_HARASSMENT",        threshold = "BLOCK_NONE" },
            { category = "HARM_CATEGORY_DANGEROUS_CONTENT", threshold = "BLOCK_NONE" }
        },
        generationConfig = { temperature = 0.2, maxOutputTokens = 16384 }
    })
    self:log("AIHelper: Sending Gemini request (" .. #request_body .. " bytes)")
    local ok, code, response_text, status = self:makeRequest(url, { ["Content-Type"] = "application/json", ["x-goog-api-key"] = config.api_key }, request_body)
    local code_num = tonumber(code)
    self:log("AIHelper: [" .. current_model .. "] Response Code: " .. tostring(code_num))
    self:log("AIHelper: [" .. current_model .. "] Response received (" .. (response_text and #response_text or 0) .. " bytes)")
    
    if code_num == 200 and response_text then
        local success, data = pcall(json.decode, response_text)
        if success and data.candidates and data.candidates[1] then
            local ai_text = ""
            local parts = data.candidates[1].content and data.candidates[1].content.parts or {}
            for _, p in ipairs(parts) do
                if p.text and not p.thought then
                    ai_text = ai_text .. p.text
                end
            end
            
            if #ai_text > 0 then
                local parsed_data, err = self:parseAIResponse(ai_text)
                if parsed_data then
                    return parsed_data
                else
                    self:log("AIHelper: [" .. current_model .. "] Parse failed: " .. tostring(err))
                    return nil, "error_parse", "Parse failed: " .. tostring(err)
                end
            end
        end
    elseif code_num == 429 then return nil, "error_quota", "Quota Exceeded (429)"
    elseif code_num == 503 then self:log("AIHelper: 503 Overload"); socket.sleep(2)
    else
        local error_detail = "HTTP " .. tostring(code_num or code or "Unknown")
        if response_text then
            local s, err_data = pcall(json.decode, response_text)
            if s and err_data and err_data.error then error_detail = err_data.error.message or error_detail end
        end
        return nil, "error_api", error_detail
    end
    return nil, "error_parse", "Failed to return valid JSON."
end

function AIHelper:callChatGPT(prompt, config, current_model)
    local model = current_model or "gpt-6-luna"
    self:log("AIHelper: Starting ChatGPT request for model: " .. model)
    
    local legacy_models = { ["gpt-4"] = true, ["gpt-3.5-turbo"] = true, ["gpt-4-32k"] = true }
    if legacy_models[model] then
        local err = "Model '" .. model .. "' does not support JSON mode. Please use gpt-4o, gpt-4-turbo, or gpt-4o-mini."
        self:log("AIHelper: " .. err)
        return nil, "error_api", err
    end

    self:log("AIHelper: ChatGPT Prompt prepared")
    local system_instruction_text = self:getSystemInstructionText()
    local is_openai_reasoning = is_openai_reasoning_model(model)
    if is_openai_reasoning then
        system_instruction_text = system_instruction_text .. " You MUST output strictly valid JSON, starting with '{'."
    else
        -- OpenAI requires the word 'json' to appear somewhere in messages when using json_object mode.
        -- Append a guaranteed-ASCII sentinel so localized prompts never trigger a 400 error.
        if not system_instruction_text:lower():find("json") then
            system_instruction_text = system_instruction_text .. " Respond in JSON format."
        end
    end
    
    -- Modern models (gpt-5, o1, o3) use 'developer' role instead of 'system'
    local instruction_role = "system"
    if is_openai_reasoning then
        instruction_role = "developer"
    end

    local token_param, token_val = self:getChatGPTTokenConfig(model)
    local request_payload = { 
        model = model, 
        messages = {
            { role = instruction_role, content = system_instruction_text },
            { role = "user", content = prompt }
        }, 
        response_format = { type = "json_object" }, 
        [token_param] = token_val 
    }

    -- Add reasoning_effort if configured and supported.
    -- xhigh is a valid OpenAI API value; pass through directly.
    -- IMPORTANT: response_format={json_object} is incompatible with reasoning_effort and causes a 400.
    -- When reasoning is active, drop response_format and rely on the system prompt's JSON instruction.
    -- Also raise max_completion_tokens: GPT-5 supports 128k output; at xhigh OpenAI recommends ~25k buffer,
    -- so 65k is a safe ceiling that leaves ample room for both reasoning and the X-Ray JSON.
    if self.settings.reasoning_effort and is_openai_reasoning then
        local effort = self.settings.reasoning_effort
        request_payload.reasoning_effort = effort
        request_payload.response_format = nil  -- incompatible with reasoning_effort
        if effort == "high" or effort == "xhigh" then
            request_payload[token_param] = 65000
            self:log(string.format("AIHelper: OpenAI %s at %s effort — dropping json_object mode, raising max_completion_tokens to 65000", model, effort))
        end
    end

    for _, slot in ipairs({ "custom1", "custom2" }) do
        if self.providers[slot] == config then
            self:configureCustomReasoningPayload(request_payload, slot, config.endpoint, token_param)
        end
    end

    local request_body = json.encode(request_payload)
    self:log("AIHelper: Sending ChatGPT request (" .. #request_body .. " bytes)")
    
    local headers = { ["Content-Type"] = "application/json", ["Authorization"] = "Bearer " .. config.api_key }
    if (config.endpoint or ""):find("openrouter.ai") then
        headers["HTTP-Referer"]       = "https://github.com/koreader/koreader-xray-plugin"
        headers["X-Title"] = "KOReader X-Ray"
    end
    self:applyExtraHeaders(headers, config)
    
    local ok, code, response_text = self:makeRequest(config.endpoint or "https://api.openai.com/v1/chat/completions", headers, request_body)
    
    local code_num = tonumber(code)
    self:log("AIHelper: ChatGPT Response Code: " .. tostring(code_num))
    self:log("AIHelper: ChatGPT Response received (" .. (response_text and #response_text or 0) .. " bytes)")
    
    if code_num == 200 and response_text then 
        local success, data = pcall(json.decode, response_text)
        if success and type(data) == "table" and type(data.choices) == "table" and data.choices[1] then
            local choice = data.choices[1]
            local message = type(choice) == "table" and choice.message
            local content
            local reasoning
            if type(message) == "table" then
                content = type(message.content) == "string" and message.content
                reasoning = message.reasoning_content
            elseif type(choice) == "table" then
                if type(choice.delta) == "table" and type(choice.delta.content) == "string" then
                    content = choice.delta.content
                elseif type(choice.text) == "string" then
                    content = choice.text
                end
            end
            
            if content then
                local parsed_data, err = self:parseAIResponse(content)
                if parsed_data then 
                    if reasoning then
                        parsed_data.ai_reasoning = reasoning
                    end
                    return parsed_data 
                end
                self:log("AIHelper: ChatGPT parse failed: " .. tostring(err))
            else
                self:log("AIHelper: ChatGPT response has no content")
            end
        end
    else
        local error_detail = "HTTP " .. tostring(code_num or code or "Unknown")
        if response_text then
            local s, err_data = pcall(json.decode, response_text)
            if s and err_data and err_data.error then 
                error_detail = err_data.error.message or error_detail 
            end
            self:log("AIHelper: ChatGPT API Error: " .. response_text)
        end
        return nil, "error_api", error_detail
    end
    
    return nil, "error_api", "ChatGPT failed or returned invalid JSON"
end

local function normalizeKeys(t)
    if type(t) ~= "table" then return t end
    local res = {}
    for k, v in pairs(t) do
        local new_k = type(k) == "string" and k:lower():gsub("%s+", "_") or k
        if type(v) == "table" then res[new_k] = normalizeKeys(v) else res[new_k] = v end
    end
    return res
end

function AIHelper:fixTruncatedJSON(s)
    local stack, in_string, escaped = {}, false, false
    for i = 1, #s do
        local c = s:sub(i,i)
        if escaped then escaped = false
        elseif c == "\\" then escaped = true
        elseif c == '"' then in_string = not in_string
        elseif not in_string then
            if c == "{" or c == "[" then table.insert(stack, c)
            elseif c == "}" then if #stack > 0 and stack[#stack] == "{" then table.remove(stack) end
            elseif c == "]" then if #stack > 0 and stack[#stack] == "[" then table.remove(stack) end end
        end
    end
    local res = s
    if in_string then res = res .. '"' end
    
    -- Ensure we remove any trailing commas before closing
    res = res:gsub(",%s*$", "")
    
    for i = #stack, 1, -1 do 
        if stack[i] == "{" then 
            res = res .. "}" 
        else 
            res = res .. "]" 
        end 
    end
    return res
end

-- Backward compatibility for internal calls
local fixTruncatedJSON = function(s) return AIHelper:fixTruncatedJSON(s) end

function AIHelper:parseAIResponse(text)
    if not text or #text == 0 then return nil, "Empty response" end
    
    -- Aggressively clean up markdown and find JSON boundaries
    local json_text = text:gsub("^%s+", ""):gsub("%s+$", "")
    
    -- Method 1: Clean standard markdown blocks
    if json_text:find("^```") then
        json_text = json_text:gsub("^```json%s*", ""):gsub("^```%w*%s*", ""):gsub("```%s*$", "")
    end
    
    -- Method 2: Locate first { and last } if decode fails
    local success, data = pcall(json.decode, json_text)
    if not success then
        self:log("AIHelper: JSON repair needed")
        local first = json_text:find("{", 1, true) or json_text:find("[", 1, true)
        local last_brace = json_text:reverse():find("}", 1, true)
        local last_bracket = json_text:reverse():find("]", 1, true)
        local last_rel = math.max(last_brace or 0, last_bracket or 0)
        
        if first then
             local last = (last_rel > 0) and (#json_text - last_rel + 1) or #json_text
             local extracted = json_text:sub(first, last)
             local fixed = fixTruncatedJSON(extracted)
             
             success, data = pcall(json.decode, fixed)
             if not success then
                 local ok_std, standard_json = pcall(require, "json")
                 if ok_std and standard_json and standard_json ~= json then
                     success, data = pcall(standard_json.decode, fixed)
                 end
             end
        end
    end
    
    if success and data then return self:validateAndCleanData(normalizeKeys(data)) end
    self:log("AIHelper: Parse failed. Snippet: " .. tostring(text):sub(1, 150))
    return nil, "Failed to parse JSON"
end

function AIHelper:validateAndCleanData(data)
    if not data then return nil end
    -- Pass-through for single-word lookup results or duplicate review results
    if data.is_valid ~= nil or data.duplicate_pairs ~= nil or data.DuplicatePairs ~= nil or data.term_categories ~= nil then return data end
    
    local strings = self:getFallbackStrings()
    local function _truncateSafe(text, limit)
        return (utils:getTruncatedText(text, limit))
    end
    local function ensureString(v, d) return (type(v) == "string" and #v > 0) and v or d or "" end
    
    local chars = data.characters or data.Characters or {}
    local valid_chars = {}
    for _, c in ipairs(chars) do
        if type(c) == "table" then
            table.insert(valid_chars, {
                name = ensureString(c.name or c.full_formal_name or c.full_name or c.formal_name or c.Name, strings.unnamed_character),
                role = _truncateSafe(ensureString(c.role or c.Role, strings.not_specified), 40),
                description = ensureString(c.description or c.bio or c.history or c.desc, strings.no_description),
                gender = ensureString(c.gender or c.Gender, ""),
                occupation = ensureString(c.occupation or c.job or c.Occupation, ""),
                aliases = (type(c.aliases) == "table") and c.aliases or {}
            })
        end
    end
    data.characters = valid_chars
    
    local hists = data.historical_figures or data.historicalfigures or {}
    local valid_hists = {}
    for _, h in ipairs(hists) do
        if type(h) == "table" then
            table.insert(valid_hists, {
                name = ensureString(h.name or h.Name, strings.unnamed_person),
                biography = ensureString(h.biography or h.bio or h.description, strings.no_biography),
                role = _truncateSafe(ensureString(h.role or h.historical_role, ""), 40),
                importance_in_book = ensureString(h.importance_in_book or h.significance, "Mentioned"),
                context_in_book = ensureString(h.context_in_book or h.context, "Historical")
            })
        end
    end
    data.historical_figures = valid_hists
    
    local locs = data.locations or data.Locations or {}
    local valid_locs = {}
    for _, l in ipairs(locs) do
        if type(l) == "table" then
            table.insert(valid_locs, {
                name = ensureString(l.name or l.place or l.Lugar, "Unknown Place"),
                description = ensureString(l.description or l.desc or l.short_desc, ""),
                importance = ensureString(l.importance or l.significance, "")
            })
        end
    end
    data.locations = valid_locs
    
    data.timeline = data.timeline or data.Timeline or {}
    
    -- Sanitize author info if present
    if data.author or data.author_bio or data.author_birth or data.author_death then
        local strings = self:getFallbackStrings()
        local function ensureString(v, d) return (type(v) == "string" and #v > 0) and v or d or "" end
        data.author = ensureString(data.author, strings.unknown_author)
        data.author_bio = ensureString(data.author_bio, strings.no_biography)
        data.author_birth = ensureString(data.author_birth, "---")
        data.author_death = ensureString(data.author_death, "---")
    end
    
    return data
end

function AIHelper:getFallbackStrings()
    return self.prompts and self.prompts.fallback or {}
end

function AIHelper:setAPIKey(p, k) 
    self.providers[p].api_key = k
    self.providers[p].ui_key_active = true
    self:saveSettings({ [p .. "_api_key"] = k, [p .. "_use_ui_key"] = true })
    return true 
end

function AIHelper:setCustomAPIConfig(slot, key, endpoint, model, format)
    -- slot is "custom1" or "custom2"
    self.providers[slot].api_key        = key
    self.providers[slot].endpoint       = endpoint
    self.providers[slot].model          = model
    if format then self.providers[slot].format = format end
    self.providers[slot].ui_key_active  = true
    local s_updates = {
        [slot .. "_api_key"]    = key,
        [slot .. "_use_ui_key"] = true,
        [slot .. "_endpoint"]   = endpoint,
        [slot .. "_model"]      = model,
    }
    if format then s_updates[slot .. "_format"] = format end
    self:saveSettings(s_updates)
    return true
end

function AIHelper:setUnifiedModel(type, provider, model)
    if type == "primary" then
        self.settings.primary_ai = { provider = provider, model = model }
    elseif type == "secondary" then
        self.settings.secondary_ai = { provider = provider, model = model }
    end
    self:saveSettings()
    return true
end

local function cut_text(text, size)
    text = tostring(text or ""):gsub("%s+", " ")
    if #text <= size then return text end
    while size > 0 and (text:byte(size + 1) or 0) >= 0x80 and (text:byte(size + 1) or 0) < 0xC0 do size = size - 1 end
    return text:sub(1, size)
end

function AIHelper:buildDuplicateListText(entities, scope_story_id)
    local lines = {}
    local has_out_of_scope = false
    for _, e in ipairs(entities or {}) do
        local line = "- " .. (e.name or "?")
        if scope_story_id and e.story_id and e.story_id ~= scope_story_id then
            has_out_of_scope = true
            line = line .. " [from: " .. (e.story_title or "another story") .. "]"
        end
        if e.aliases and type(e.aliases) == "table" and #e.aliases > 0 then
            line = line .. " (aka: " .. table.concat(e.aliases, ", ") .. ")"
        end
        local facts = {}
        for _, field in ipairs({ "gender", "role", "birth_date" }) do
            if type(e[field]) == "string" and e[field] ~= "" and e[field] ~= "---" then
                table.insert(facts, (field == "birth_date" and "born " or "") .. cut_text(e[field], 60))
            end
        end
        if #facts > 0 then line = line .. " [" .. table.concat(facts, "; ") .. "]" end
        local desc = e.definition or e.description or e.biography or ""
        if type(desc) == "string" and #desc > 0 then line = line .. ": " .. cut_text(desc, 110) end
        table.insert(lines, line)
    end
    return table.concat(lines, "\n"), has_out_of_scope
end

-- `different`: pairs the reader said are not the same, as "A / B".
-- `fresh`: names that no check has seen. The others were compared with each other already.
function AIHelper:duplicatesPrompt(title, author, entities, entity_type_label, reading_percent, scope_story_id, different, fresh)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts.find_duplicates
    if not template then return nil end
    local list_text, has_out_of_scope = self:buildDuplicateListText(entities, scope_story_id)
    local p = reading_percent or 100
    local prompt = string.format(template,
        title or "Unknown", author or "Unknown",
        p, entity_type_label or "entities",
        list_text, p
    )
    if has_out_of_scope then
        prompt = prompt .. "\n\nNOTE: Entries marked [from: ...] are recurring entities from earlier stories in this collection. Pair one with a current-story entry only if the text clearly refers to the same entity."
    end
    prompt = prompt .. table.concat({
        "",
        "HOW TO DECIDE:",
        "- Compare what the entries say: gender, birth, role, family, place, and what they do. The same name is not enough, and different names can be one entity (a title, a married name, a nickname, another spelling, singular and plural of one term).",
        "- Relatives, successors to a title, and rulers with different numbers are DISTINCT. So are a person and somebody described through them, such as \"Nick\" and \"Nick's Dad\".",
        "- A place and a part of it (a castle and its chapel, a city and one of its streets) are DISTINCT. So are a thing and an event or a group named after it.",
        "- Members of one system (the hours of a day, ranks, coins, measures) are DISTINCT, even when their definitions look alike. So are such a member and the entry about the whole system.",
        "- In `reason`, name the facts in the two entries that show they are one. If you can only say that the names look alike, do not return the pair.",
        "- Copy both names exactly as they are written in the list.",
    }, "\n")
    if type(fresh) == "table" and #fresh > 0 and #fresh < #(entities or {}) then
        prompt = prompt .. "\n\nNEW ENTRIES. All the others were already compared with each other: return only pairs in which at least one of these is.\n- "
            .. table.concat(fresh, "\n- ")
    end
    if type(different) == "table" and #different > 0 then
        prompt = prompt .. "\n\nTHE READER ALREADY SAID THESE ARE DISTINCT (never return them):\n- " .. table.concat(different, "\n- ")
    end
    return self:sanitize_utf8(prompt .. "\n\n" .. self:getTargetLanguageMandate())
end

function AIHelper:findDuplicates(title, author, entities, entity_type_label, reading_percent, scope_story_id, different)
    local prompt = self:duplicatesPrompt(title, author, entities, entity_type_label, reading_percent, scope_story_id, different)
    if not prompt then return nil, "no_prompt", "find_duplicates prompt missing" end
    local result, err_code, err_msg = self:executeUnifiedRequest(prompt)
    if result and type(result.duplicate_pairs) == "table" then
        return result.duplicate_pairs
    end
    return nil, err_code or "error_parse", err_msg or "No duplicate_pairs in response"
end

function AIHelper:findDuplicatesAsync(title, author, entities, entity_type_label, reading_percent, result_file, scope_story_id, different, fresh)
    local prompt = self:duplicatesPrompt(title, author, entities, entity_type_label, reading_percent, scope_story_id, different, fresh)
    if not prompt then return nil, "no_prompt", "find_duplicates prompt missing" end
    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt, { extraction = true })
    if not requests then return nil, error_code or "error_build", error_msg or "Failed to build request" end

    local pid = self:makeRequestAsync(requests, result_file, { wait = true })
    return pid
end

function AIHelper:detectBookTypeAsync(title, author, series, description, result_file)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts.book_type_detect
    if not template then return nil, "no_prompt", "book_type_detect prompt missing" end

    local prompt = string.format(template,
        title or "Unknown",
        author or "Unknown",
        series or "None",
        description or "None"
    )
    prompt = self:sanitize_utf8(prompt)

    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not requests then return nil, error_code or "error_build", error_msg or "Failed to build request" end

    local pid = self:makeRequestAsync(requests, result_file)
    return pid
end

function AIHelper:detectAnthologyAsync(title, author, subjects, description, toc_summary, result_file)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts and self.prompts.anthology_detect
    if not template then
        local en_prompts = require(plugin_path .. "prompts/en")
        template = en_prompts and en_prompts.anthology_detect
    end
    if not template then return nil, "no_prompt", "anthology_detect prompt missing" end

    local prompt = string.format(template,
        title or "Unknown",
        author or "Unknown",
        subjects or "None",
        description or "None",
        toc_summary or "None"
    )
    prompt = self:sanitize_utf8(prompt)

    local requests, error_code, error_msg = self:buildComprehensiveRequest(nil, nil, nil, prompt)
    if not requests then return nil, error_code or "error_build", error_msg or "Failed to build request" end

    local pid = self:makeRequestAsync(requests, result_file)
    return pid
end

function AIHelper:chapterDeltaRelationsInstruction(batch)
    local scope = batch and "each chapter object in this batch" or "this chapter JSON object"
    return table.concat({
        "RELATIONSHIPS ESTABLISHED, CHANGED OR ENDED IN THIS CHAPTER:",
        "- Also extract FAM/ASSO relationships that THIS chapter text establishes or clearly confirms.",
        "- Only link people who are already in the known-entities manifest OR who appear in new_characters of the same JSON.",
        "- Do NOT invent people who are not already known or extracted in this chapter.",
        "- Blood and family links are mandatory whenever this chapter states or clearly confirms them, including relatives who are only mentioned and do not appear in the scene.",
        "- Distinguish blood/family (kind=FAM) from other links (kind=ASSO).",
        "- FAM type must be one of: spouse, parent, child, sibling, grandparent, grandchild, uncle, aunt, niece, nephew, cousin.",
        "- For parent, `from` is the parent and `to` is the child.",
        "- For child, `from` is the child and `to` is the parent.",
        "- For grandparent, `from` is the grandparent and `to` is the grandchild.",
        "- For uncle or aunt, `from` is the uncle or aunt and `to` is the niece or nephew.",
        "- ASSO needs `from_role`: the role of `from` toward `to`, and `to_role`: the role of `to` toward `from`, both written in the output language. Name roles such as ally, rival, mentor, or servant in that language, never as English words unless the output language is English.",
        "- Keep every role SHORT: one word when possible, three at most, never two roles joined by a slash, a comma or \"and\". It says what the person IS TO THE OTHER ONE (protector, debtor, lord), never their own title, office, trade or what they just did or became. Put such details in `note`.",
        "- For mutual/symmetric relationships (e.g. married, friends, siblings), use `between`: one short shared label for the pair, written in the output language.",
        "- For directed relationships where each person has a different role toward the other, set `from_role` and `to_role` separately and leave `between` empty.",
        "- Example ASSO: {\"kind\":\"ASSO\",\"type\":\"asso\",\"from\":\"Name A\",\"to\":\"Name B\",\"from_role\":\"what A is to B\",\"to_role\":\"what B is to A\",\"between\":\"\",\"note\":\"\",\"quote\":\"\"}",
        "- Example FAM mutual: {\"kind\":\"FAM\",\"type\":\"spouse\",\"from\":\"Name A\",\"to\":\"Name B\",\"from_role\":\"\",\"to_role\":\"\",\"between\":\"married\",\"note\":\"\",\"quote\":\"\"}",
        "- Write one relation object per pair. Do not emit the reverse link as a second object.",
        "- Every relation needs a quote copied word for word from this chapter.",
        "- Skip uncertain guesses. Other links are welcome only when they are real and evidenced. If this chapter establishes, changes and ends no relationship, return an empty relations array.",
        "- LINKS THAT CHANGE: go through KNOWN LINKS one by one and ask whether it is still true at the end of this chapter. When somebody here breaks with, betrays, abandons, leaves the service of, or makes peace with another, even in secret or for a price, return that pair again: the roles say what they are to each other NOW, and `ends` lists the known words that no longer hold, copied exactly from KNOWN LINKS. If nothing takes the place of the old link, the roles say that it is over, like \"former ally\", in the output language.",
        "- The quote of such a change is the passage where it happens. A link that this chapter does not mention, or that is only strained, has not ended. Family ties never end. Whenever an event, a description or a state update of your answer says that a link is broken, `relations` must say it too.",
        "- Example of a change: the notes say `Anna Reed | other: ally | Tom Reed`, and in this chapter Anna sells Tom to his enemies. Return {\"kind\":\"ASSO\",\"type\":\"asso\",\"from\":\"Anna Reed\",\"to\":\"Tom Reed\",\"from_role\":\"traitor\",\"to_role\":\"victim\",\"between\":\"\",\"ends\":[\"ally\"],\"note\":\"\",\"quote\":\"...\"}. Leave `ends` out when nothing ends.",
        "- NAME DISAMBIGUATION: The manifest lists known characters with Age, Born, Role, and Aliases. If a name could match more than one known person, do NOT assume it is the same person. Check age, birth date, role, and existing relationships. If uncertain, do not create the link.",
        "- AGE & LOGIC CHECK: Before creating any FAM link, verify the relationship is logically possible given ages and known facts (e.g. a 35-year-old cannot be the father of a 60-year-old). If ages make a link impossible, skip it.",
        "- Add a `relations` array to " .. scope .. ":",
        '"relations":[{"kind":"ASSO","type":"asso","from":"Name A","to":"Name B","from_role":"what A is to B","to_role":"what B is to A","between":"","note":"","quote":""},{"kind":"FAM","type":"spouse","from":"Name A","to":"Name B","from_role":"","to_role":"","between":"married","note":"","quote":""}]',
    }, "\n")
end

function AIHelper:chapterDeltaIdentityInstruction(batch)
    local scope = batch and "each chapter" or "this chapter"
    return table.concat({
        "NAMED PEOPLE IN THIS CHAPTER:",
        "- Keep every person who is named in " .. scope .. ", including a person mentioned only once, by a title, or by a given name.",
        "- A named person who is not already in the known-entities manifest MUST appear in new_characters, with a sheet: full distinguishing name, role, and what this chapter says about them.",
        "- An already-known person who is named in this chapter does not need a character_profiles entry unless MISSING SHEET FIELDS lists that person. Then fill only the listed fields that this chapter supports.",
        "- Write a character_state_updates entry only when this chapter changes role, status, identity, or another lasting fact. Appearance alone is not a state update.",
        "- Do not drop a named person because they seem minor, absent from the scene, or mentioned only as a relative.",
        "- A shared given name is not identity. If the sentence gives an age, a parent, a title, a spouse, or a place that does not fit the known person, create a distinct character.",
        "- Give that distinct character a distinguishing full name taken from this chapter, such as a parent, title, or place. Do not reuse the known person's sheet.",
        "- Put the bare given name in aliases only when this chapter uses it for that person.",
        "- Then write the relations this chapter states for every such person, including relatives who are only mentioned.",
    }, "\n")
end

-- In English for every language, so that nothing about one language or period is written in the code
function AIHelper:termIdentityInstruction()
    return table.concat({
        "ONE TERM, ONE MEANING:",
        "- A term's aliases are only other ways to write or say that very term: a spelling, a plural, a synonym, an abbreviation.",
        "- Members of one system are DISTINCT terms, however close: the hours of a day, the days or feasts of a calendar, ranks, coins, weights, distances, degrees, weapons of one family. Each gets its own entry and its own definition, never the definition of another member.",
        "- A general entry about the whole system does not carry the names of its members as aliases.",
        "- When a term names a time, a measure or a sum that a reader of today would not know, its definition says roughly what it corresponds to now.",
    }, "\n")
end

function AIHelper:chapterDeltaSpoilerFreeInstruction(batch)
    return table.concat({
        "SPOILER-FREE BASE FIELDS:",
        "- For NEW characters, the base `description` and `role` must contain ONLY information available at the character's first introduction in this chapter.",
        "- Do NOT include future revelations, secrets, plot twists, or later developments in the base `description` or `role`.",
        "- Any new information revealed later in the chapter or book must go into `character_state_updates` with a proper `page` marker, not into the base fields.",
        "- The base `role` must reflect only the character's role at first introduction (e.g. 'Stranger', 'Merchant'), not later status changes (e.g. 'father of a male child').",
        "- State updates carry the evolving role/description gated by `page`. The base fields stay as intro-only information.",
    }, "\n")
end

function AIHelper:chapterDeltaRichFieldsInstruction(batch)
    local scope = batch and "each chapter object in this batch" or "this chapter JSON object"
    return table.concat({
        "RICHER CHARACTER AND CHAPTER FIELDS:",
        "- For NEW characters, state updates, and already-known people who appear in this chapter, also fill any of these fields established by THIS chapter text: gender, occupation, physical_traits, mental_traits, opinions (general views the character holds: political, emotional, moral, social, or other), decisive_actions, first_mention, quotes (important spoken phrases), birth {date, place, estimated}, death {date, place}, age (only if the text states it), events [{type, date, place, note, quote}].",
        "- If THIS chapter states a birth date or a precise age, record it. Search the chapter text for that fact even when it is only mentioned in passing.",
        "- When the chapter states an age, compute the birth year from the story date, mark birth.estimated true, and write it as ABT YYYY. Without a stated age or date, leave birth empty: never guess it from a role, a title, or words such as 'son' and 'young'.",
        "- Never change a birth date the manifest already gives, except through `corrections`.",
        "- `death` only when the text of THIS chapter says that the person is dead.",
        "- Do not invent traits, quotes, or ages that the chapter does not support. An empty field is better than an invented one.",
        "- Add character_profiles only for people listed under MISSING SHEET FIELDS, and only for the missing fields this chapter supports. Do not repeat fields already stored.",
        "- For every new or updated location, add lat, lon, accuracy_km, approximate, wikipedia_title, and wikipedia_url when the place is real or can be placed approximately. Use decimal coordinates. If the exact spot is unknown but the area is clear, set approximate true and accuracy_km to the likely radius in kilometres. If it cannot be placed, omit coordinates.",
        "- Always return timeline_event with date or date_label, place, start, end, span_label, location, note, source_quote, 3 to 7 moments [{at, label, summary, place, characters}], and travels [{from, to, characters, label, summary}] for movements between places in this chapter.",
        "- Each moment must name the place where that scene happens. Each travel must use place names that match known or newly extracted locations.",
        "- When the chapter gives a day, use ISO-like times for start, end, and moment.at: YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS. If only a part of the day is known, keep the calendar date and space the moments in order.",
        "- Keep moments and travels spoiler-safe and limited to this chapter. Character names in moments and travels must match known or newly extracted people.",
        "- The JSON example earlier may show timeline_event as a short string or as an object with only chapter and event. That example is incomplete. Never return timeline_event as a plain string.",
        "- Return timeline_event as this object: {\"chapter\":\"...\",\"event\":\"...\",\"date\":\"YYYY-MM-DD\",\"date_label\":\"...\",\"place\":\"...\",\"start\":\"YYYY-MM-DDTHH:MM:SS\",\"end\":\"YYYY-MM-DDTHH:MM:SS\",\"span_label\":\"...\",\"location\":\"...\",\"note\":\"...\",\"source_quote\":\"...\",\"moments\":[{\"at\":\"YYYY-MM-DDTHH:MM:SS\",\"label\":\"...\",\"summary\":\"...\",\"place\":\"...\",\"characters\":[\"...\"]}],\"travels\":[{\"from\":\"...\",\"to\":\"...\",\"characters\":[\"...\"],\"label\":\"...\",\"summary\":\"...\"}]}",
        "- On every new character, character state update, and character profile, also include gender, occupation, physical_traits, mental_traits, opinions, decisive_actions, first_mention, quotes, birth, death, age, and events when this chapter supports them.",
        "- On every new or updated location, include lat, lon, accuracy_km, approximate, wikipedia_title, and wikipedia_url when the place can be positioned.",
        "- Include a relations array on " .. scope .. ", even when it is empty.",
        "- Add these fields to " .. scope .. ".",
    }, "\n")
end

-- What counts as proof, and how to report a mistake in the notes. English for every language.
function AIHelper:evidenceAndCorrectionsInstruction(batch)
    local scope = batch and "each chapter object in this batch" or "this chapter JSON object"
    return table.concat({
        "PROOF (CHECKED BY A PROGRAM):",
        "- Every relation needs `quote`, every new character needs `evidence`, and every correction needs `quote`. Copy 5 to 30 consecutive words of the chapter EXACTLY as printed, in the language of the book. Never translate, shorten, or reword them. This is the only exception to the output language rule.",
        "- A program looks each quote up in the chapter text and throws the item away when it is not there. Choose the passage that shows the link itself, not just the two names.",
        "- Return a link only when the passage makes it certain who both people are. Do not return a link that merely seems likely.",
        "",
        "CORRECTIONS TO THE NOTES:",
        "- The known entities and KNOWN LINKS come from earlier scans and can contain mistakes. When THIS chapter proves that one of them was wrong all along, report it in `corrections`. Do not quietly contradict it elsewhere in the answer.",
        "- A mistake is not a development of the story. A marriage, a death, a new title, a revealed secret, or a broken friendship is a change: use state updates and relations for it, never a correction.",
        "- A note this chapter does not mention is not wrong. Notes can come from other chapters. A note that is only worded differently, incomplete, or recorded twice is not wrong either.",
        "- Types:",
        '  {"type":"remove_link","link":"parent|spouse|sibling|other","from":"","to":"","rela":"","quote":"","reason":""} : these two are not linked that way. For parent, `from` is the parent. For other, copy the known text into `rela`. Give the right link in `relations`. A known link marked NO PROOF FOUND may be removed with an empty quote when this chapter does not support it.',
        '  {"type":"remove_alias","name":"","alias":"","belongs_to":"","quote":"","reason":""} : the sheet of `name` also holds somebody else\'s name. Put the person it belongs to in `belongs_to`, and in new_characters if unknown.',
        '  {"type":"same_person","name":"","other":"","quote":"","reason":""} : two sheets describe one person. `name` is the sheet to keep. Similar names are not proof.',
        '  {"type":"not_a_person","name":"","quote":"","reason":""} : the sheet describes a thing, a place, or nobody.',
        '  {"type":"fix_fact","name":"","field":"birth_date|death_date|gender|occupation","value":"","quote":"","reason":""} : dates as YYYY, YYYY-MM-DD, or ABT YYYY.',
        "- Example: the notes say `Anna Reed | parent | Tom Reed`, and the chapter says \"Tom, her younger brother, was waiting\". Return remove_link parent Anna Reed to Tom Reed with that quote, and the sibling link in `relations`.",
        "- Names in `name`, `other`, `from`, and `to` must be spelled as in the notes. Never correct what is marked as the reader's correction.",
        "- If in doubt, correct nothing. Add a `corrections` array to " .. scope .. ", empty when there is nothing to correct.",
    }, "\n")
end

-- The notes may be about real people, whose lives the AI knows to the end. One rule for every field.
function AIHelper:noHindsightInstruction(batch)
    local chapter = batch and "the chapter being analyzed" or "this chapter"
    return table.concat({
        "YOU KNOW WHAT COMES NEXT, THE READER DOES NOT:",
        "- This book may be about real people and real events. The reader discovers them page by page. Everything you remember from history, from other books or from films is a spoiler, even when it is true and well known.",
        "- This holds for EVERY field: names, aliases, roles, occupations, descriptions, definitions, traits, statuses, dates, relations and their notes, events, places.",
        "- Before you write anything, ask: which words of " .. chapter .. " say this? If there are none, leave it out. An empty field is right, a true fact from outside is wrong.",
        "- `aliases`, and the `name` of somebody new: only names " .. chapter .. " prints, letter for letter. Somebody already in the notes keeps the name of the notes. Never add the number of a reign, a nickname or a title that somebody receives later or that only historians use. A program looks each alias up in the text and throws away the others.",
        "- Never say or hint what somebody will become, whom they will marry, how or when they will die, who will win, or why they are remembered. No 'future', 'later', 'last of', 'known to history as'.",
        "- Example: the chapter says \"young Edric, the duke's second son, rode in\". Right: role \"The duke's second son\", aliases []. Wrong: role \"Future king\", aliases [\"Edric IV\", \"Edric the Lame\"], death {\"date\":\"1422\"}.",
        "- When the book itself announces what will happen, you may say it, on the page where it does.",
        "- Only exception: the coordinates and the Wikipedia page of a place.",
    }, "\n")
end

local NO_HINDSIGHT_REMINDER = "Reminder: write only what the text below says. What you know of these people from elsewhere is a spoiler."

local function chapter_stable_instructions(helper, batch)
    return table.concat({
        helper:getTargetLanguageMandate(),
        helper:chapterDeltaIdentityInstruction(batch),
        helper:termIdentityInstruction(),
        helper:chapterDeltaRelationsInstruction(batch),
        helper:relationLanguageInstruction(),
        helper:chapterDeltaRichFieldsInstruction(batch),
        helper:chapterDeltaSpoilerFreeInstruction(batch),
        helper:noHindsightInstruction(batch),
        helper:evidenceAndCorrectionsInstruction(batch),
    }, "\n\n")
end

local function split_cached_prompt(stable, variable)
    stable = stable or ""
    variable = variable or ""
    return stable .. "\n\n" .. variable, {
        cache_prefix = stable,
        cache_variable = variable,
    }
end

function AIHelper:buildChapterDeltaPrompt(title, author, chapter_title, manifest_text, chapter_text, chapter_context)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts and self.prompts.chapter_delta
    if not template then
        local en_prompts = require(plugin_path .. "prompts/en")
        template = en_prompts and en_prompts.chapter_delta
    end
    if not template then
        return nil, "no_prompt", "chapter_delta prompt missing"
    end

    local formatted = string.format(template,
        title or "Unknown",
        author or "Unknown",
        manifest_text or "None",
        chapter_text or ""
    )
    local chapter_text_value = chapter_text or ""
    local stable_body = formatted
    if chapter_text_value ~= "" and formatted:sub(-#chapter_text_value) == chapter_text_value then
        stable_body = formatted:sub(1, #formatted - #chapter_text_value)
    end
    local stable = chapter_stable_instructions(self, false) .. "\n\n" .. stable_body
    local variable = table.concat({
        "CHAPTER TO ANALYZE: " .. tostring(chapter_title or "Current Chapter"),
        "Use this chapter title in timeline_event.chapter.",
        chapter_context or "",
        NO_HINDSIGHT_REMINDER,
        chapter_text_value,
    }, "\n")
    local prompt, parts = split_cached_prompt(self:sanitize_utf8(stable), self:sanitize_utf8(variable))
    return prompt, nil, parts
end

function AIHelper:buildBatchChapterDeltaPrompt(title, author, batch_chapters, manifest_text, chapter_context)
    if not self.prompts then self:loadLanguage() end
    local template = self.prompts and self.prompts.batch_chapter_delta
    if not template then
        local en_prompts = require(plugin_path .. "prompts/en")
        template = en_prompts and en_prompts.batch_chapter_delta
    end
    if not template then
        return nil, "no_prompt", "batch_chapter_delta prompt missing"
    end

    batch_chapters = batch_chapters or {}
    local summary_parts = {}
    local text_blocks = {}
    for _, ch in ipairs(batch_chapters) do
        local ch_idx = ch.narrative_chapter or ch.chapter_index or ch.toc_index or 1
        local ch_title = ch.title or ("Chapter " .. tostring(ch_idx))
        table.insert(summary_parts, string.format("[%d] %s", ch_idx, ch_title))
        local block = string.format("=== CHAPTER %d: %s ===\n%s", ch_idx, ch_title, ch.text or "")
        table.insert(text_blocks, block)
    end

    local chapters_summary = table.concat(summary_parts, ", ")
    local combined_texts = table.concat(text_blocks, "\n\n")

    local formatted = string.format(template,
        title or "Unknown",
        author or "Unknown",
        manifest_text or "None",
        combined_texts
    )
    local stable_body = formatted
    if combined_texts ~= "" and formatted:sub(-#combined_texts) == combined_texts then
        stable_body = formatted:sub(1, #formatted - #combined_texts)
    end
    local stable = chapter_stable_instructions(self, true) .. "\n\n" .. stable_body
    local variable = table.concat({
        "CHAPTERS IN THIS BATCH: " .. (chapters_summary ~= "" and chapters_summary or "None"),
        "Use each chapter title in that chapter's timeline_event.chapter.",
        chapter_context or "",
        NO_HINDSIGHT_REMINDER,
        combined_texts,
    }, "\n")
    local prompt, parts = split_cached_prompt(self:sanitize_utf8(stable), self:sanitize_utf8(variable))
    return prompt, nil, parts
end

function AIHelper:buildCompanionRepairPrompt(title, author, chapter_title, manifest_text, chapter_text, needs)
    needs = needs or {}
    local want_relations = needs.relations ~= false
    local want_frieze = needs.frieze ~= false
    local tasks = {}
    if want_relations then
        table.insert(tasks, "relations")
    end
    if want_frieze then
        table.insert(tasks, "timeline_event with date, place, moments, and travels")
    end
    local prompt = table.concat({
        self:getTargetLanguageMandate(),
        self:relationLanguageInstruction(),
        "COMPANION REPAIR:",
        "This chapter was already extracted. Do not rewrite character, location, or term sheets.",
        "Book: " .. tostring(title or "Unknown"),
        "Author: " .. tostring(author or "Unknown"),
        "Chapter: " .. tostring(chapter_title or "Current Chapter"),
        "Return ONLY a JSON object with: " .. table.concat(tasks, "; ") .. ".",
        "Analyze ONLY the chapter text below. Do not use later chapters or outside knowledge.",
        "KNOWN NAMES:",
        manifest_text or "None",
        want_relations and self:chapterDeltaRelationsInstruction(false) or "",
        want_relations and self:evidenceAndCorrectionsInstruction(false) or "",
        want_frieze and table.concat({
            "FRIEZE:",
            "- Return timeline_event as an object with chapter, event, date or date_label, place, start, end, moments, and travels.",
            "- Each moment names the place of that scene. Travels use known place names.",
            "- Keep the frieze limited to this chapter.",
        }, "\n") or "",
        "CHAPTER TEXT:",
        chapter_text or "",
    }, "\n\n")
    return self:sanitize_utf8(prompt)
end

-- Import API keys from a plain text file (e.g. xray_key.txt at storage root or settings dir)
function AIHelper:importFromTextFile(interactive)
    local ok_ds, DataStorage = pcall(require, "datastorage")
    local Utils = require(plugin_path .. "xray_utils")
    
    local candidate_paths = {
        "/mnt/onboard/xray_key.txt",
        "/mnt/us/xray_key.txt",
        "/sdcard/xray_key.txt",
    }
    if ok_ds and DataStorage and DataStorage.getDataDir then
        table.insert(candidate_paths, DataStorage:getDataDir() .. "/xray_key.txt")
    end
    if ok_ds and DataStorage and DataStorage.getSettingsDir then
        table.insert(candidate_paths, DataStorage:getSettingsDir() .. "/xray_key.txt")
        table.insert(candidate_paths, DataStorage:getSettingsDir() .. "/xray/xray_key.txt")
    end
    table.insert(candidate_paths, self.path .. "/xray_key.txt")
    
    local found_file = nil
    local file_content = nil
    for _, p in ipairs(candidate_paths) do
        local f = io.open(p, "r")
        if f then
            file_content = f:read("*a")
            f:close()
            if file_content and #file_content > 0 then
                found_file = p
                break
            end
        end
    end

    if not found_file or not file_content or #file_content == 0 then
        return false, 0, nil
    end

    local imported_keys = {}
    local custom_params = {}
    
    for line in file_content:gmatch("[^\r\n]+") do
        local clean = line:match("^%s*(.-)%s*$")
        if #clean > 0 and not clean:match("^[#%-%/]") then
            local k, v = clean:match("^([%w_]+)%s*[:=]%s*(.+)$")
            if k and v then
                k = k:lower():match("^%s*(.-)%s*$")
                v = v:match("^%s*(.-)%s*$")
                v = v:match('^["\']?(.-)["\']?$')
                if #v > 0 then
                    if k == "gemini" or k == "gemini_api_key" or k == "google" then
                        imported_keys.gemini = v
                    elseif k == "chatgpt" or k == "chatgpt_api_key" or k == "openai" then
                        imported_keys.chatgpt = v
                    elseif k == "deepseek" or k == "deepseek_api_key" then
                        imported_keys.deepseek = v
                    elseif k == "claude" or k == "claude_api_key" or k == "anthropic" then
                        imported_keys.claude = v
                    elseif k == "custom1" or k == "custom1_api_key" or k == "openrouter" then
                        imported_keys.custom1 = v
                    elseif k == "custom1_endpoint" then
                        custom_params.custom1_endpoint = v
                    elseif k == "custom1_model" then
                        custom_params.custom1_model = v
                    elseif k == "custom2" or k == "custom2_api_key" then
                        imported_keys.custom2 = v
                    elseif k == "custom2_endpoint" then
                        custom_params.custom2_endpoint = v
                    elseif k == "custom2_model" then
                        custom_params.custom2_model = v
                    end
                end
            else
                local provider, key = Utils:detectProviderFromKey(clean)
                if provider and key then
                    imported_keys[provider] = key
                elseif #clean >= 15 then
                    local fallback_p = self.default_provider or "gemini"
                    imported_keys[fallback_p] = clean:match('^["\']?(.-)["\']?$')
                end
            end
        end
    end

    local count = 0
    for prov, key in pairs(imported_keys) do
        self:setAPIKey(prov, key)
        self:updateConfigKey(prov .. "_api_key", key)
        count = count + 1
    end
    for param, val in pairs(custom_params) do
        local slot = param:match("^(custom%d)")
        if slot and self.providers[slot] then
            if param:find("endpoint") then
                self.providers[slot].endpoint = val
                self:updateConfigKey(param, val)
            elseif param:find("model") then
                self.providers[slot].model = val
                self:updateConfigKey(param, val)
            end
        end
    end

    if count > 0 then
        pcall(os.rename, found_file, found_file .. ".imported")
        return true, count, found_file
    end

    return false, 0, found_file
end

-- Validate a single provider key with a lightweight ping
function AIHelper:validateProviderKey(provider_id)
    if not self.providers or not self.providers[provider_id] then
        return { ok = false, error = "Provider not found" }
    end
    local prov = self.providers[provider_id]
    local key = prov.api_key or ""
    if #key == 0 then
        return { ok = false, not_configured = true, error = "No key configured" }
    end

    local start_time = os.time()
    local socket_time = socket and socket.gettime and socket.gettime()
    local url, headers, request_body

    if provider_id == "gemini" then
        local model = (self.settings and self.settings.gemini_primary_model)
            or (self.settings and self.settings.primary_ai and self.settings.primary_ai.provider == "gemini" and self.settings.primary_ai.model)
            or prov.primary_model
            or DEFAULT_AI.primary.model
        if model == "gemini-2.5-flash" or model == "gemini-2.5-flash-lite" or model == "gemini-3.5-flash" or model == "gemini-2.5-pro" or model == "gemini-4-argon" then
            model = DEFAULT_AI.primary.model
        end
        url = "https://generativelanguage.googleapis.com/v1beta/models/" .. model .. ":generateContent"
        headers = { ["Content-Type"] = "application/json", ["x-goog-api-key"] = key }
        request_body = json.encode({
            contents = {{ parts = {{ text = "ping" }} }},
            generationConfig = { maxOutputTokens = 5 }
        })
    elseif provider_id == "claude" then
        local model = (self.settings and self.settings.claude_model)
            or (self.settings and self.settings.primary_ai and self.settings.primary_ai.provider == "claude" and self.settings.primary_ai.model)
            or (self.settings and self.settings.secondary_ai and self.settings.secondary_ai.provider == "claude" and self.settings.secondary_ai.model)
            or prov.model
            or "claude-haiku-5-5"
        if model == "claude-3-5-haiku-20241022" or model == "claude-3-5-haiku-latest" or model == "claude-3-5-haiku" or model == "claude-3-haiku-20240307" then
            model = "claude-haiku-4-5"
        elseif model == "claude-3-7-sonnet-latest" or model == "claude-3-7-sonnet" or model == "claude-3.7-sonnet" then
            model = "claude-sonnet-5"
        end
        url = prov.endpoint or "https://api.anthropic.com/v1/messages"
        headers = {
            ["Content-Type"] = "application/json",
            ["x-api-key"] = key,
            ["anthropic-version"] = "2023-06-01"
        }
        request_body = json.encode({
            model = model,
            max_tokens = 5,
            messages = {{ role = "user", content = "ping" }}
        })
    else
        -- OpenAI, DeepSeek, Custom slots
        url = prov.endpoint or "https://api.openai.com/v1/chat/completions"
        headers = {
            ["Content-Type"] = "application/json",
            ["Authorization"] = "Bearer " .. key
        }
        if (url:find("openrouter.ai")) then
            headers["HTTP-Referer"] = "https://github.com/koreader/koreader-xray-plugin"
            headers["X-Title"] = "KOReader X-Ray"
        end
        local model = prov.model or (provider_id == "deepseek" and "deepseek-flash" or "gpt-6-luna")
        request_body = json.encode({
            model = model,
            max_tokens = 5,
            messages = {{ role = "user", content = "ping" }}
        })
    end

    self:applyExtraHeaders(headers, prov)
    local ok, code, response_text, status = self:makeRequest(url, headers, request_body, 10, 15)
    local end_time = socket and socket.gettime and socket.gettime()
    local latency_ms = socket_time and math.floor((end_time - socket_time) * 1000) or 0

    local code_num = tonumber(code)
    if code_num and code_num >= 200 and code_num < 300 then
        return { ok = true, latency_ms = latency_ms }
    else
        local err_msg = "HTTP " .. tostring(code or "Error")
        if response_text then
            local s, err_data = pcall(json.decode, response_text)
            if s and err_data then
                if err_data.error and type(err_data.error) == "table" and err_data.error.message then
                    err_msg = err_data.error.message
                elseif err_data.error and type(err_data.error) == "string" then
                    err_msg = err_data.error
                end
            end
        end
        return { ok = false, error = err_msg, code = code_num }
    end
end

-- Validate all configured provider keys and return summary
function AIHelper:validateAllConfiguredKeys()
    local results = {}
    local provider_ids = { "gemini", "chatgpt", "deepseek", "claude", "custom1", "custom2" }
    for _, id in ipairs(provider_ids) do
        local prov = self.providers and self.providers[id]
        if prov and prov.api_key and #prov.api_key > 0 then
            results[id] = self:validateProviderKey(id)
        else
            results[id] = { not_configured = true }
        end
    end
    return results
end

function AIHelper:clearAllAPIKeys()
    local updates = {
        gemini_api_key = "",
        gemini_use_ui_key = false,
        chatgpt_api_key = "",
        chatgpt_use_ui_key = false,
        deepseek_api_key = "",
        deepseek_use_ui_key = false,
        claude_api_key = "",
        claude_use_ui_key = false,
        custom1_api_key = "",
        custom1_use_ui_key = false,
        custom1_endpoint = "",
        custom1_model = "",
        custom1_is_reasoning = false,
        custom2_api_key = "",
        custom2_use_ui_key = false,
        custom2_endpoint = "",
        custom2_model = "",
        custom2_is_reasoning = false,
        welcome_wizard_dismissed = false,
    }
    -- 1. Wipe UI settings
    self:saveSettings(updates)

    -- 2. Wipe persistent config backup store
    self:saveStoredConfig({})

    -- 3. Wipe xray_config.lua file
    local empty_config = {
        gemini_api_key = "",
        chatgpt_api_key = "",
        deepseek_api_key = "",
        claude_api_key = "",
        custom1_api_key = "",
        custom1_endpoint = "",
        custom1_model = "",
        custom1_format = "",
        custom1_headers = "",
        custom2_api_key = "",
        custom2_endpoint = "",
        custom2_model = "",
        custom2_format = "",
        custom2_headers = "",
    }
    self:writeConfigToFile(empty_config)

    -- 4. Reinitialize in-memory state
    self:init(self.path)
    return true
end

function AIHelper:clearProviderKey(provider_id)
    if not provider_id then return false end
    local updates = {
        [provider_id .. "_api_key"] = "",
        [provider_id .. "_use_ui_key"] = false,
    }
    if provider_id:find("custom") then
        updates[provider_id .. "_endpoint"] = ""
        updates[provider_id .. "_model"] = ""
        updates[provider_id .. "_is_reasoning"] = false
    end
    -- 1. Wipe UI settings for provider
    self:saveSettings(updates)

    -- 2. Wipe provider key from persistent stored config backup
    local stored = self:loadStoredConfig()
    stored[provider_id .. "_api_key"] = ""
    if provider_id:find("custom") then
        stored[provider_id .. "_endpoint"] = ""
        stored[provider_id .. "_model"] = ""
        stored[provider_id .. "_format"] = ""
        stored[provider_id .. "_headers"] = ""
    end
    self:saveStoredConfig(stored)

    -- 3. Wipe provider key from xray_config.lua
    local config_file = self.path .. "/xray_config.lua"
    local ok, config = pcall(dofile, config_file)
    if ok and type(config) == "table" then
        config[provider_id .. "_api_key"] = ""
        if provider_id:find("custom") then
            config[provider_id .. "_endpoint"] = ""
            config[provider_id .. "_model"] = ""
            config[provider_id .. "_format"] = ""
            config[provider_id .. "_headers"] = ""
        end
        self:writeConfigToFile(config)
    end

    -- 4. Reinitialize in-memory state
    self:init(self.path)
    return true
end

return AIHelper

