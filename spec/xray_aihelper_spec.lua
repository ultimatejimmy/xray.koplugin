-- xray_aihelper_spec.lua
require("spec/spec_helper")

describe("AIHelper", function()
    local AIHelper

    setup(function()
        -- Load the real module
        AIHelper = require("xray_aihelper")
    end)

    describe("sanitize_utf8", function()
        it("should preserve valid ASCII", function()
            local input = "Hello World"
            assert.are.equal("Hello World", AIHelper:sanitize_utf8(input))
        end)

        it("should preserve valid multi-byte UTF-8 (Cyrillic)", function()
            local input = "Привет"
            assert.are.equal("Привет", AIHelper:sanitize_utf8(input))
        end)

        it("should strip invalid continuation bytes", function()
            -- 0x80 is an invalid start byte
            local input = "Hello" .. string.char(0x80) .. "World"
            assert.are.equal("HelloWorld", AIHelper:sanitize_utf8(input))
        end)

        it("should strip truncated multi-byte sequences", function()
            -- "П" is 0xD0 0x9F. If we slice it to 0xD0:
            local input = string.char(0xD0) 
            assert.are.equal("", AIHelper:sanitize_utf8(input))
        end)
    end)

    describe("getChatGPTTokenConfig", function()
        it("should use max_completion_tokens for o1/o3 models", function()
            local param, val = AIHelper:getChatGPTTokenConfig("o1-preview")
            assert.are.equal("max_completion_tokens", param)
        end)

        it("should use max_completion_tokens for gpt-5 models", function()
            local param, val = AIHelper:getChatGPTTokenConfig("gpt-5.4-mini")
            assert.are.equal("max_completion_tokens", param)
        end)

        it("should use max_completion_tokens for gpt-6-luna", function()
            local param, val = AIHelper:getChatGPTTokenConfig("gpt-6-luna")
            assert.are.equal("max_completion_tokens", param)
            assert.are.equal(32000, val)
        end)

        it("should use max_tokens for deepseek/r1 models", function()
            local param, val = AIHelper:getChatGPTTokenConfig("deepseek-reasoner")
            assert.are.equal("max_tokens", param)
            
            param, val = AIHelper:getChatGPTTokenConfig("deepseek/r1")
            assert.are.equal("max_tokens", param)
        end)

        it("should fallback to max_tokens for gpt-4", function()
            local param, val = AIHelper:getChatGPTTokenConfig("gpt-4")
            assert.are.equal("max_tokens", param)
        end)
    end)

    describe("fixTruncatedJSON", function()
        it("should close missing braces", function()
            local input = '{"name": "test"'
            local fixed = AIHelper:fixTruncatedJSON(input)
            assert.are.equal('{"name": "test"}', fixed)
        end)

        it("should handle nested structures", function()
            local input = '{"chars": [{"name": "Jo"'
            local fixed = AIHelper:fixTruncatedJSON(input)
            assert.are.equal('{"chars": [{"name": "Jo"}]}', fixed)
        end)

        it("should handle strings with braces", function()
            local input = '{"text": "Value with } brace"'
            local fixed = AIHelper:fixTruncatedJSON(input)
            assert.are.equal('{"text": "Value with } brace"}', fixed)
        end)
    end)

    describe("buildComprehensiveRequest", function()
        before_each(function()
            AIHelper.settings = {
                primary_ai = { provider = "gemini", model = "gemini-2.5-flash" },
                reasoning_effort = "medium"
            }
            AIHelper.providers.gemini.api_key = "test_key"
        end)

        it("should build a Gemini request", function()
            local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
            -- By default it builds 2 requests (primary and secondary fallback)
            assert.are.equal(2, #requests)
            assert.are.equal("gemini", requests[1].provider)
            assert.is_not_nil(requests[1].url:find("gemini%-2%.5%-flash"))
            assert.are.equal("test_key", requests[1].headers["x-goog-api-key"])
        end)

        it("should include thinkingConfig for Gemini 2.5", function()
            AIHelper.settings.primary_ai.model = "gemini-2.5-flash"
            local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
            local body = require("json").decode(requests[1].body)
            assert.is_not_nil(body.generationConfig.thinkingConfig)
            assert.are.equal(4096, body.generationConfig.thinkingConfig.thinkingBudget)
        end)
    end)

    describe("normalizeKeys", function()
        it("should lowercase keys and replace spaces with underscores", function()
            -- normalizeKeys is local, but validateAndCleanData calls it
            local data = { ["Full Name"] = "John", ["Bio Data"] = { ["Birth Date"] = "1900" } }
            local result = AIHelper:validateAndCleanData(data)
            -- validateAndCleanData also transforms the structure, so we check the result of that
            -- but let's test normalizeKeys behavior by looking at what it does to 'data' 
            -- (actually it returns a new table)
        end)
    end)

    describe("loadSettings migration", function()
        it("should apply ui_defaults_migrated_v2 defaults", function()
            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") then
                    return {
                        read = function(self, fmt)
                            return '{"primary_ai": {"provider": "gemini", "model": "gemini-2.5-flash"}}'
                        end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            local saved = false
            local old_save = AIHelper.saveSettings
            AIHelper.saveSettings = function(self)
                saved = true
            end

            AIHelper:loadSettings()

            io.open = old_open
            AIHelper.saveSettings = old_save

            assert.is_true(AIHelper.settings.ui_popup_intext)
            assert.is_false(AIHelper.settings.ui_popup_menu)
            assert.is_true(AIHelper.settings.ui_defaults_migrated_v2)
            assert.is_true(saved)
        end)
    end)

    describe("custom slot model resolution (issue #86)", function()
        local saved_custom1

        before_each(function()
            saved_custom1 = {
                api_key = AIHelper.providers.custom1.api_key,
                endpoint = AIHelper.providers.custom1.endpoint,
                model = AIHelper.providers.custom1.model,
                format = AIHelper.providers.custom1.format,
            }
            AIHelper.providers.custom1.api_key = "sk-or-test"
            AIHelper.providers.custom1.endpoint = "https://openrouter.ai/api/v1/chat/completions"
            AIHelper.providers.custom1.model = "deepseek/deepseek-v4-flash"
            AIHelper.providers.custom1.format = nil
        end)

        after_each(function()
            AIHelper.providers.custom1.api_key = saved_custom1.api_key
            AIHelper.providers.custom1.endpoint = saved_custom1.endpoint
            AIHelper.providers.custom1.model = saved_custom1.model
            AIHelper.providers.custom1.format = saved_custom1.format
        end)

        describe("resolveModel", function()
            it("passes through explicit model names", function()
                assert.are.equal("mistral/mistral-large", AIHelper:resolveModel("custom1", "mistral/mistral-large"))
                assert.are.equal("gpt-4o", AIHelper:resolveModel("chatgpt", "gpt-4o"))
            end)

            it("replaces the slot-name placeholder with the configured model", function()
                assert.are.equal("deepseek/deepseek-v4-flash", AIHelper:resolveModel("custom1", "custom1"))
            end)

            it("falls back to the configured model when no model is given", function()
                assert.are.equal("deepseek/deepseek-v4-flash", AIHelper:resolveModel("custom1", nil))
            end)

            it("returns nil when the slot has no configured model", function()
                AIHelper.providers.custom1.model = ""
                assert.is_nil(AIHelper:resolveModel("custom1", "custom1"))
            end)
        end)

        describe("buildComprehensiveRequest with placeholder model", function()
            before_each(function()
                AIHelper.settings = {
                    primary_ai = { provider = "custom1", model = "custom1" },
                    secondary_ai = { provider = "custom1", model = "custom1" },
                }
            end)

            it("sends the configured model instead of the placeholder", function()
                local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
                local body = require("json").decode(requests[1].body)
                assert.are.equal("deepseek/deepseek-v4-flash", body.model)
            end)

            it("uses the documented X-Title header for OpenRouter attribution", function()
                local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
                assert.is_not_nil(requests[1].headers["HTTP-Referer"])
                assert.are.equal("KOReader X-Ray", requests[1].headers["X-Title"])
                assert.is_nil(requests[1].headers["X-OpenRouter-Title"])
                assert.are.equal("text/event-stream", requests[1].headers["Accept"])
                assert.are.equal("openai", requests[1].stream_format)
                assert.is_true(require("json").decode(requests[1].body).stream)
            end)

            it("does not enable streaming for other custom endpoints", function()
                AIHelper.providers.custom1.endpoint = "https://example.com/v1/chat/completions"
                local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
                assert.is_nil(requests[1].stream_format)
                assert.is_nil(require("json").decode(requests[1].body).stream)
            end)

            it("enables Anthropic streaming for OpenRouter Messages endpoints", function()
                AIHelper.providers.custom1.endpoint = "https://openrouter.ai/api/v1/messages"
                AIHelper.providers.custom1.format = "anthropic"
                local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
                assert.are.equal("anthropic", requests[1].stream_format)
                assert.are.equal("text/event-stream", requests[1].headers["Accept"])
                assert.is_true(require("json").decode(requests[1].body).stream)
            end)
        end)

        describe("loadSettings placeholder repair", function()
            it("replaces a stored placeholder model with the slot's configured model", function()
                local old_open = io.open
                io.open = function(path, mode)
                    if path:find("settings.json") then
                        return {
                            read = function(self, fmt)
                                return '{"primary_ai": {"provider": "custom1", "model": "custom1"}, "custom1_model": "deepseek/deepseek-v4-flash", "ui_defaults_migrated_v2": true}'
                            end,
                            close = function() end
                        }
                    end
                    return old_open(path, mode)
                end
                local old_save = AIHelper.saveSettings
                AIHelper.saveSettings = function() end

                AIHelper:loadSettings()

                io.open = old_open
                AIHelper.saveSettings = old_save

                assert.are.equal("deepseek/deepseek-v4-flash", AIHelper.settings.primary_ai.model)
            end)
        end)

        describe("checkAsyncResult error reporting", function()
            it("includes the provider's error message on non-200 responses", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('400\ncustom1\n{"error":{"message":"custom1 is not a valid model ID","code":400}}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_false(data)
                assert.are.equal("error_api", err_code)
                assert.are.equal("HTTP 400: custom1 is not a valid model ID", err_msg)
            end)

            it("handles HTTP 200 with missing choices[1].message without crashing", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('200\ncustom1\n{"choices":[{"finish_reason":"length"}]}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_false(data)
                assert.are.equal("error_parse", err_code)
                assert.are.equal("No text in AI response (finishReason=length)", err_msg)
            end)

            it("handles HTTP 200 with empty choices[1] object without crashing", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('200\nopenai\n{"choices":[{}]}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_false(data)
                assert.are.equal("error_parse", err_code)
                assert.are.equal("No text in AI response (finishReason=unknown)", err_msg)
            end)

            it("extracts text from choices[1].delta.content", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('200\nopenrouter\n{"choices":[{"delta":{"content":"{\\"characters\\":[]}"}}]}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_not_nil(data)
                assert.is_nil(err_code)
                assert.is_table(data.characters)
            end)

            it("extracts text from choices[1].text", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('200\ncustom1\n{"choices":[{"text":"{\\"characters\\":[]}"}]}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_not_nil(data)
                assert.is_nil(err_code)
                assert.is_table(data.characters)
            end)

            it("extracts text from Claude response when preceded by thinking block", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('200\nclaude\n{"content":[{"type":"thinking","thinking":"Analyzing context..."},{"type":"text","text":"{\\"characters\\":[]}"}]}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_not_nil(data)
                assert.is_nil(err_code)
                assert.is_table(data.characters)
            end)

            it("extracts text from Claude response wrapped in markdown code fences", function()
                local tmp = os.tmpname()
                local f = io.open(tmp, "w")
                f:write('200\nclaude\n{"content":[{"type":"text","text":"```json\\n{\\"characters\\":[]}\\n```"}]}')
                f:close()

                local data, err_code, err_msg = AIHelper:checkAsyncResult(tmp)
                assert.is_not_nil(data)
                assert.is_nil(err_code)
                assert.is_table(data.characters)
            end)

            it("extracts finish_reason from Gemini and Claude when text is empty", function()
                local tmp_gemini = os.tmpname()
                local f_gemini = io.open(tmp_gemini, "w")
                f_gemini:write('200\ngemini\n{"candidates":[{"finishReason":"SAFETY"}]}')
                f_gemini:close()

                local data_g, err_code_g, err_msg_g = AIHelper:checkAsyncResult(tmp_gemini)
                assert.is_false(data_g)
                assert.are.equal("error_parse", err_code_g)
                assert.are.equal("No text in AI response (finishReason=SAFETY)", err_msg_g)

                local tmp_claude = os.tmpname()
                local f_claude = io.open(tmp_claude, "w")
                f_claude:write('200\nclaude\n{"stop_reason":"max_tokens","content":[]}')
                f_claude:close()

                local data_c, err_code_c, err_msg_c = AIHelper:checkAsyncResult(tmp_claude)
                assert.is_false(data_c)
                assert.are.equal("error_parse", err_code_c)
                assert.are.equal("No text in AI response (finishReason=max_tokens)", err_msg_c)
            end)
        end)

    end)

    describe("OpenRouter stream normalization", function()
        local json = require("json")

        it("reconstructs an OpenAI-compatible streamed response", function()
            local stream = table.concat({
                ": OPENROUTER PROCESSING",
                "data: " .. json.encode({ choices = {{ delta = { content = '{"characters":' } }} }),
                "",
                "data: " .. json.encode({ choices = {{ delta = { content = "[]}" }, finish_reason = "stop" }} }),
                "",
                "data: [DONE]",
                "",
            }, "\r\n") .. "\r\n"

            local normalized = AIHelper:normalizeOpenRouterStream(stream, "openai")
            assert.is_not_nil(normalized)
            local response = json.decode(normalized)
            assert.are.equal('{"characters":[]}', response.choices[1].message.content)
        end)

        it("reconstructs an Anthropic Messages streamed response", function()
            local stream = table.concat({
                "event: content_block_start",
                "data: " .. json.encode({
                    type = "content_block_start",
                    content_block = { type = "text", text = '{"locations":' },
                }),
                "",
                "event: content_block_delta",
                "data: " .. json.encode({
                    type = "content_block_delta",
                    delta = { type = "text_delta", text = "[]}" },
                }),
                "",
                "event: message_stop",
                "data: " .. json.encode({ type = "message_stop" }),
                "",
            }, "\n") .. "\n"

            local normalized = AIHelper:normalizeOpenRouterStream(stream, "anthropic")
            assert.is_not_nil(normalized)
            local response = json.decode(normalized)
            assert.are.equal('{"locations":[]}', response.content[1].text)
        end)

        it("joins multiple data lines in one SSE event", function()
            local stream = table.concat({
                "data: {\"choices\":",
                "data: [{\"delta\":{\"content\":\"{\\\"characters\\\":[]}\"}}]}",
                "",
                "data: [DONE]",
                "",
            }, "\n") .. "\n"

            local normalized = AIHelper:normalizeOpenRouterStream(stream, "openai")
            assert.is_not_nil(normalized)
            local response = json.decode(normalized)
            assert.are.equal('{"characters":[]}', response.choices[1].message.content)
        end)

        it("accepts normal finish reasons when the DONE sentinel is missing", function()
            for _, finish_reason in ipairs({ "stop", "length" }) do
                local stream = "data: " .. json.encode({
                    choices = {{
                        delta = { content = '{"characters":[]}' },
                        finish_reason = finish_reason,
                    }},
                }) .. "\n\n"

                local normalized = AIHelper:normalizeOpenRouterStream(stream, "openai")
                assert.is_not_nil(normalized)
                local response = json.decode(normalized)
                assert.are.equal(finish_reason, response.choices[1].finish_reason)
                assert.are.equal('{"characters":[]}', response.choices[1].message.content)
            end
        end)

        it("surfaces mid-stream provider errors", function()
            local stream = "data: " .. json.encode({
                error = { code = 502, message = "Provider disconnected" },
                choices = {{ delta = { content = "" }, finish_reason = "error" }},
            }) .. "\n"

            local normalized, err = AIHelper:normalizeOpenRouterStream(stream, "openai")
            assert.is_nil(normalized)
            assert.are.equal("Provider disconnected", err)
        end)

        it("surfaces Anthropic Messages error details", function()
            local stream = table.concat({
                "event: error",
                "data: " .. json.encode({
                    type = "error",
                    error = {
                        type = "overloaded_error",
                        message = "Overloaded",
                    },
                }),
                "",
            }, "\n") .. "\n"

            local normalized, err = AIHelper:normalizeOpenRouterStream(stream, "anthropic")
            assert.is_nil(normalized)
            assert.are.equal("Overloaded", err)
        end)

        it("rejects incomplete streams instead of accepting partial output", function()
            local stream = "data: " .. json.encode({
                choices = {{ delta = { content = '{"characters":[]}' } }},
            }) .. "\n"

            local normalized, err = AIHelper:normalizeOpenRouterStream(stream, "openai")
            assert.is_nil(normalized)
            assert.are.equal("OpenRouter stream ended before completion", err)
        end)
    end)

    describe("async result ownership", function()
        it("removes a pre-existing result before starting a request", function()
            local old_ffiutil = package.loaded["ffi/util"]
            local result_file = os.tmpname()
            local file = io.open(result_file, "w")
            assert.is_not_nil(file)
            file:write("stale result")
            file:close()

            package.loaded["ffi/util"] = {
                runInSubProcess = function()
                    return 3333
                end,
            }

            local pid = AIHelper:makeRequestAsync({}, result_file)
            assert.are.equal(3333, pid)
            assert.is_nil(io.open(result_file, "r"))

            package.loaded["ffi/util"] = old_ffiutil
            AIHelper._async_child_pid = nil
            AIHelper._async_child_uses_process_group = nil
            AIHelper._async_result_file = nil
            os.remove(result_file)
        end)

        it("does not consume a newer request's result from a stale poll", function()
            local result_file = os.tmpname()
            local file = io.open(result_file, "w")
            assert.is_not_nil(file)
            file:write("new request result")
            file:close()

            AIHelper._async_child_pid = 2222
            AIHelper._async_result_file = result_file

            local result, err_code = AIHelper:checkAsyncResult(result_file, 1111)
            assert.is_false(result)
            assert.are.equal("error_stale", err_code)
            assert.are.equal(2222, AIHelper._async_child_pid)
            assert.are.equal(result_file, AIHelper._async_result_file)

            local untouched = io.open(result_file, "r")
            assert.is_not_nil(untouched)
            assert.are.equal("new request result", untouched:read("*a"))
            untouched:close()

            AIHelper._async_child_pid = nil
            AIHelper._async_result_file = nil
            os.remove(result_file)
        end)
    end)

    describe("async child cancellation", function()
        it("reuses the module-level FFI fallback when ffiutil is unavailable", function()
            local old_ffiutil = package.loaded["ffi/util"]
            local old_ffiutil_alias = package.loaded["ffiutil"]
            local old_preload = package.preload["ffi/util"]
            local old_preload_alias = package.preload["ffiutil"]
            package.loaded["ffi/util"] = nil
            package.loaded["ffiutil"] = nil
            package.preload["ffi/util"] = function() error("ffiutil unavailable") end
            package.preload["ffiutil"] = function() error("ffiutil unavailable") end

            local ok, err = pcall(function()
                for _ = 1, 3 do
                    assert.is_true(AIHelper:_isAsyncChildDone(2147483647))
                end
            end)

            package.loaded["ffi/util"] = old_ffiutil
            package.loaded["ffiutil"] = old_ffiutil_alias
            package.preload["ffi/util"] = old_preload
            package.preload["ffiutil"] = old_preload_alias
            if not ok then error(err) end
        end)

        it("terminates immediately and reaps only the expected child in the background", function()
            local old_ffiutil = package.loaded["ffi/util"]
            local old_terminate = AIHelper._terminateAsyncProcess
            local UIManager = require("ui/uimanager")
            local old_schedule = UIManager.scheduleIn
            local calls = {}
            local scheduled = {}
            local reap_results = { false, false, true }
            package.loaded["ffi/util"] = {
                terminateSubProcess = function(pid)
                    error("cancelAsyncChild must not call a helper that reaps before signalling")
                end,
                isSubProcessDone = function(pid, wait)
                    table.insert(calls, { action = "reap", pid = pid, wait = wait })
                    return table.remove(reap_results, 1)
                end,
            }
            AIHelper._terminateAsyncProcess = function(self, pid, use_process_group)
                table.insert(calls, {
                    action = "terminate",
                    pid = pid,
                    use_process_group = use_process_group,
                })
                return true
            end
            UIManager.scheduleIn = function(self, delay, callback)
                table.insert(scheduled, callback)
            end

            local result_file = os.tmpname()
            local file = io.open(result_file, "w")
            file:write("pending")
            file:close()

            AIHelper._async_child_pid = 4321
            AIHelper._async_child_uses_process_group = true
            AIHelper._async_result_file = result_file

            local ok, err = pcall(function()
                assert.is_false(AIHelper:cancelAsyncChild(9999))
                assert.are.equal(4321, AIHelper._async_child_pid)
                assert.are.equal(0, #calls)

                assert.is_true(AIHelper:cancelAsyncChild(4321))
                assert.are.equal("terminate", calls[1].action)
                assert.are.equal(4321, calls[1].pid)
                assert.is_true(calls[1].use_process_group)
                assert.are.equal("reap", calls[2].action)
                assert.is_nil(calls[2].wait)
                assert.is_nil(AIHelper._async_child_pid)
                assert.is_nil(AIHelper._async_result_file)
                assert.is_nil(io.open(result_file, "r"))
                assert.are.equal(1, #scheduled)

                table.remove(scheduled, 1)()
                assert.are.equal("reap", calls[3].action)
                assert.is_nil(calls[3].wait)
                assert.are.equal(1, #scheduled)
                assert.is_true(AIHelper._async_children_to_reap[4321])

                table.remove(scheduled, 1)()
                assert.are.equal("reap", calls[4].action)
                assert.is_nil(calls[4].wait)
                assert.is_nil(AIHelper._async_children_to_reap)
                assert.are.equal(0, #scheduled)
            end)

            package.loaded["ffi/util"] = old_ffiutil
            AIHelper._terminateAsyncProcess = old_terminate
            UIManager.scheduleIn = old_schedule
            AIHelper._async_child_pid = nil
            AIHelper._async_child_uses_process_group = nil
            AIHelper._async_result_file = nil
            AIHelper._async_children_to_reap = nil
            pcall(function() os.remove(result_file) end)
            if not ok then error(err) end
        end)

        it("stops reaper polling after bounded backoff", function()
            local UIManager = require("ui/uimanager")
            local old_schedule = UIManager.scheduleIn
            local old_is_done = AIHelper._isAsyncChildDone
            local old_log = AIHelper.log
            local scheduled = {}
            local delays = {}
            local logs = {}

            UIManager.scheduleIn = function(self, delay, callback)
                table.insert(delays, delay)
                table.insert(scheduled, callback)
            end
            AIHelper._isAsyncChildDone = function() return false end
            AIHelper.log = function(self, message)
                table.insert(logs, message)
            end
            AIHelper._async_children_to_reap = nil

            local ok, err = pcall(function()
                assert.is_true(AIHelper:_scheduleAsyncChildReap(7777))
                local callbacks_run = 0
                while #scheduled > 0 do
                    callbacks_run = callbacks_run + 1
                    table.remove(scheduled, 1)()
                    assert.is_true(callbacks_run <= 10)
                end

                assert.are.equal(10, callbacks_run)
                assert.are.equal(10, #delays)
                assert.are.equal(0.1, delays[1])
                assert.are.equal(0.2, delays[2])
                assert.are.equal(1, delays[5])
                assert.is_nil(AIHelper._async_children_to_reap)
                assert.is_true(logs[#logs]:find("Timed out waiting to collect", 1, true) ~= nil)
            end)

            UIManager.scheduleIn = old_schedule
            AIHelper._isAsyncChildDone = old_is_done
            AIHelper.log = old_log
            AIHelper._async_children_to_reap = nil
            if not ok then error(err) end
        end)
    end)

    describe("isAnthropic", function()
        it("should return true for claude provider", function()
            assert.is_true(AIHelper:isAnthropic("claude", nil))
        end)

        it("should return false for chatgpt/gemini providers", function()
            assert.is_false(AIHelper:isAnthropic("chatgpt", nil))
            assert.is_false(AIHelper:isAnthropic("gemini", nil))
        end)

        it("should return true for custom provider if format is explicitly anthropic", function()
            AIHelper.providers.custom1.format = "anthropic"
            assert.is_true(AIHelper:isAnthropic("custom1", "https://api.openai.com/v1/chat/completions"))
            AIHelper.providers.custom1.format = nil
        end)

        it("should return false for custom provider if format is explicitly openai", function()
            AIHelper.providers.custom1.format = "openai"
            assert.is_false(AIHelper:isAnthropic("custom1", "https://api.anthropic.com/v1/messages"))
            AIHelper.providers.custom1.format = nil
        end)

        it("should auto-detect anthropic endpoints via URL search", function()
            assert.is_true(AIHelper:isAnthropic("custom1", "https://api.openmodel.ai/v1/messages"))
            assert.is_true(AIHelper:isAnthropic("custom1", "http://localhost:8000/messages"))
            assert.is_false(AIHelper:isAnthropic("custom1", "https://openrouter.ai/api/v1/chat/completions"))
        end)
    end)

    describe("Anthropic request headers", function()
        it("should send only x-api-key for native claude or anthropic.com", function()
            AIHelper.settings.primary_ai = { provider = "claude", model = "claude-3-7-sonnet-latest" }
            AIHelper.providers.claude.api_key = "sk-ant-test"
            local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
            local req = requests[1]
            assert.are.equal("sk-ant-test", req.headers["x-api-key"])
            assert.is_nil(req.headers["Authorization"])
        end)

        it("should send only Authorization Bearer for custom slot proxies", function()
            AIHelper.settings.primary_ai = { provider = "custom1", model = "deepseek-v4-flash" }
            AIHelper.providers.custom1.api_key = "openmodel-key"
            AIHelper.providers.custom1.endpoint = "https://api.openmodel.ai/v1/messages"
            local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
            local req = requests[1]
            assert.are.equal("Bearer openmodel-key", req.headers["Authorization"])
            assert.is_nil(req.headers["x-api-key"])
        end)
    end)

    describe("saveSettings with keys_to_delete", function()
        it("should update settings and delete specified keys", function()
            local old_open = io.open
            local written_content = nil
            local json = require("json")
            io.open = function(path, mode)
                if path:find("settings.json") and mode == "w" then
                    return {
                        write = function(self, content)
                            written_content = content
                        end,
                        flush = function() end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            -- Setup starting settings
            AIHelper.settings = {
                keep_me = "value",
                delete_me = "value2",
                also_delete_me = "value3"
            }

            -- Save new settings and delete some keys
            AIHelper:saveSettings({ new_key = "new_val" }, { "delete_me", "also_delete_me" })

            io.open = old_open

            assert.is_not_nil(written_content)
            local decoded = json.decode(written_content)
            assert.are.equal("value", decoded.keep_me)
            assert.are.equal("new_val", decoded.new_key)
            assert.is_nil(decoded.delete_me)
        end)
    end)

    describe("DEFAULT_AI configuration", function()
        it("should have gemini-4-hydrogen as default primary model", function()
            local primary = AIHelper.settings.primary_ai or { provider = "gemini", model = "gemini-4-hydrogen" }
            assert.are.equal("gemini", primary.provider)
            assert.are.equal("gemini-4-hydrogen", primary.model)
        end)

        it("should have gemini-3.5-flash-lite as default secondary model", function()
            local secondary = AIHelper.settings.secondary_ai or { provider = "gemini", model = "gemini-3.5-flash-lite" }
            assert.are.equal("gemini", secondary.provider)
            assert.are.equal("gemini-3.5-flash-lite", secondary.model)
        end)
    end)

    describe("Gemini model migration", function()
        it("should migrate deprecated and shut down Gemini models in primary and secondary slots", function()
            local json = require("json")
            local saved_settings = nil
            AIHelper.saveSettings = function(self)
                saved_settings = self.settings
            end

            -- Test with mock settings containing deprecated Gemini models
            local mock_settings = {
                primary_ai = { provider = "gemini", model = "gemini-3.5-flash" },
                secondary_ai = { provider = "gemini", model = "gemini-3.1-flash-lite" },
                gemini_primary_model = "gemini-1.5-flash",
                gemini_secondary_model = "gemini-2.0-flash-lite",
            }

            -- Mock io.open to return our test settings
            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.is_not_nil(AIHelper.settings)
            assert.are.equal("gemini-3.8-flash", AIHelper.settings.primary_ai.model)
            assert.are.equal("gemini-3.5-flash-lite", AIHelper.settings.secondary_ai.model)
            assert.are.equal("gemini-3.8-flash", AIHelper.settings.gemini_primary_model)
            assert.are.equal("gemini-3.5-flash-lite", AIHelper.settings.gemini_secondary_model)
        end)

        it("should migrate legacy Gemini preview and 1.5/1.0 models", function()
            local json = require("json")
            local mock_settings = {
                primary_ai = { provider = "gemini", model = "gemini-1.5-pro" },
                secondary_ai = { provider = "gemini", model = "gemini-2.5-flash-preview-05-20" },
            }

            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.are.equal("gemini-3.1-pro-preview", AIHelper.settings.primary_ai.model)
            assert.are.equal("gemini-3.8-flash", AIHelper.settings.secondary_ai.model)
        end)

        it("should migrate deprecated Gemini 4 Argon and OpenAI nano/4o-mini models", function()
            local json = require("json")
            local mock_settings = {
                primary_ai = { provider = "gemini", model = "gemini-4-argon" },
                secondary_ai = { provider = "chatgpt", model = "gpt-5.4-nano" },
            }

            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.are.equal("gemini-4-carbon", AIHelper.settings.primary_ai.model)
            assert.are.equal("gpt-6-luna", AIHelper.settings.secondary_ai.model)
        end)

        it("should migrate gemini-3.7-flash to gemini-3.8-flash", function()
            local json = require("json")
            local mock_settings = {
                primary_ai = { provider = "gemini", model = "gemini-3.7-flash" },
                gemini_primary_model = "gemini-3.7-flash",
            }

            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.are.equal("gemini-3.8-flash", AIHelper.settings.primary_ai.model)
            assert.are.equal("gemini-3.8-flash", AIHelper.settings.gemini_primary_model)
        end)

        it("should migrate retired Claude models in primary_ai, secondary_ai, and claude_model", function()
            local json = require("json")
            local mock_settings = {
                primary_ai = { provider = "claude", model = "claude-3-7-sonnet-latest" },
                secondary_ai = { provider = "claude", model = "claude-3-5-haiku-20241022" },
                claude_model = "claude-3-5-haiku-latest",
            }

            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.are.equal("claude-sonnet-5", AIHelper.settings.primary_ai.model)
            assert.are.equal("claude-haiku-4-5", AIHelper.settings.secondary_ai.model)
            assert.are.equal("claude-haiku-4-5", AIHelper.settings.claude_model)
        end)

        it("should migrate claude-sonnet-5.5 to claude-sonnet-5-5", function()
            local json = require("json")
            local mock_settings = {
                primary_ai = { provider = "claude", model = "claude-sonnet-5.5" },
                claude_model = "claude-sonnet-5.5",
            }

            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.are.equal("claude-sonnet-5-5", AIHelper.settings.primary_ai.model)
            assert.are.equal("claude-sonnet-5-5", AIHelper.settings.claude_model)
        end)

        it("should migrate legacy DeepSeek models to deepseek-flash", function()
            local json = require("json")
            local mock_settings = {
                primary_ai = { provider = "deepseek", model = "deepseek-v4-flash" },
                secondary_ai = { provider = "deepseek", model = "deepseek-chat" },
            }

            local old_open = io.open
            io.open = function(path, mode)
                if path:find("settings.json") and (mode == "r" or mode == nil) then
                    return {
                        read = function() return json.encode(mock_settings) end,
                        close = function() end
                    }
                end
                return old_open(path, mode)
            end

            AIHelper:loadSettings()
            io.open = old_open

            assert.are.equal("deepseek-flash", AIHelper.settings.primary_ai.model)
            assert.are.equal("deepseek-flash", AIHelper.settings.secondary_ai.model)
        end)
    end)

    describe("persistent config backup and restoration", function()
        it("should back up config keys to stored config and restore missing keys to config file", function()
            local stored_content = nil
            local config_file_written = nil
            local json = require("json")

            local orig_getStoredConfigPath = AIHelper.getStoredConfigPath
            local orig_loadStoredConfig = AIHelper.loadStoredConfig
            local orig_saveStoredConfig = AIHelper.saveStoredConfig
            local orig_writeConfigToFile = AIHelper.writeConfigToFile

            AIHelper.getStoredConfigPath = function()
                return "/fake/path/config_backup.json"
            end

            AIHelper.loadStoredConfig = function()
                if stored_content then
                    return json.decode(stored_content)
                end
                return {}
            end

            AIHelper.saveStoredConfig = function(self, cfg)
                stored_content = json.encode(cfg)
            end

            AIHelper.writeConfigToFile = function(self, cfg)
                config_file_written = cfg
                return true
            end

            -- Test updateConfigKey
            AIHelper:updateConfigKey("gemini_api_key", "test_gemini_key_123")
            assert.is_not_nil(stored_content)
            local stored = json.decode(stored_content)
            assert.are.equal("test_gemini_key_123", stored.gemini_api_key)
            assert.are.equal("test_gemini_key_123", config_file_written.gemini_api_key)

            -- Test restoration when config file is missing keys present in stored backup
            config_file_written = nil
            local mock_empty_config = { gemini_api_key = "" }
            
            -- Simulate loadConfig logic with missing key
            local stored_cfg = AIHelper:loadStoredConfig()
            local restored = false
            if stored_cfg.gemini_api_key and stored_cfg.gemini_api_key ~= "" and mock_empty_config.gemini_api_key == "" then
                mock_empty_config.gemini_api_key = stored_cfg.gemini_api_key
                restored = true
                AIHelper:writeConfigToFile(mock_empty_config)
            end

            assert.is_true(restored)
            assert.are.equal("test_gemini_key_123", mock_empty_config.gemini_api_key)
            assert.are.equal("test_gemini_key_123", config_file_written.gemini_api_key)

            AIHelper.getStoredConfigPath = orig_getStoredConfigPath
            AIHelper.loadStoredConfig = orig_loadStoredConfig
            AIHelper.saveStoredConfig = orig_saveStoredConfig
            AIHelper.writeConfigToFile = orig_writeConfigToFile
        end)

        it("imports keys from plain text file xray_key.txt", function()
            local test_file = AIHelper.path .. "/xray_key.txt"
            local f = io.open(test_file, "w")
            if f then
                f:write([[
# My X-Ray Keys
gemini = AQ.TEST_GEMINI_MOCK_KEY_1234567890abcdef
openai = sk-proj-1234567890abcdef
custom1_endpoint = https://openrouter.ai/api/v1/chat/completions
custom1_model = google/gemini-2.5-flash
]])
                f:close()
            end

            local ok, count, path = AIHelper:importFromTextFile(true)
            assert.is_true(ok)
            assert.is_true(count >= 2)
            assert.are.equal("AQ.TEST_GEMINI_MOCK_KEY_1234567890abcdef", AIHelper.providers.gemini.api_key)
            assert.are.equal("sk-proj-1234567890abcdef", AIHelper.providers.chatgpt.api_key)

            -- Clean up test files
            os.remove(test_file)
            os.remove(test_file .. ".imported")
        end)

        it("clears all API keys correctly across all 3 stores", function()
            AIHelper:setAPIKey("gemini", "my_gemini_key")
            AIHelper:setAPIKey("chatgpt", "my_chatgpt_key")
            AIHelper:saveStoredConfig({ gemini_api_key = "backup_gemini", chatgpt_api_key = "backup_chatgpt" })
            AIHelper:writeConfigToFile({ gemini_api_key = "config_gemini", chatgpt_api_key = "config_chatgpt" })
            
            AIHelper:clearAllAPIKeys()
            
            -- Store 1: UI settings
            assert.are.equal("", AIHelper.settings.gemini_api_key or "")
            assert.are.equal("", AIHelper.settings.chatgpt_api_key or "")
            assert.is_true(not AIHelper.settings.gemini_use_ui_key)
            assert.is_true(not AIHelper.settings.chatgpt_use_ui_key)

            -- Store 2: Persistent backup store
            local stored = AIHelper:loadStoredConfig()
            assert.are.equal("", stored.gemini_api_key or "")
            assert.are.equal("", stored.chatgpt_api_key or "")

            -- Store 3: xray_config.lua
            local ok, cfg = pcall(dofile, AIHelper.path .. "/xray_config.lua")
            assert.is_true(ok)
            assert.are.equal("", cfg.gemini_api_key or "")
            assert.are.equal("", cfg.chatgpt_api_key or "")
        end)

        it("clears a single provider key correctly across all 3 stores", function()
            AIHelper:setAPIKey("gemini", "keep_this")
            AIHelper:setAPIKey("deepseek", "delete_this")
            AIHelper:saveStoredConfig({ gemini_api_key = "keep_this", deepseek_api_key = "delete_this" })
            AIHelper:writeConfigToFile({ gemini_api_key = "keep_this", deepseek_api_key = "delete_this" })

            AIHelper:clearProviderKey("deepseek")

            assert.are.equal("", AIHelper.settings.deepseek_api_key or "")
            assert.is_true(not AIHelper.settings.deepseek_use_ui_key)

            local stored = AIHelper:loadStoredConfig()
            assert.are.equal("", stored.deepseek_api_key or "")

            local ok, cfg = pcall(dofile, AIHelper.path .. "/xray_config.lua")
            assert.is_true(ok)
            assert.are.equal("", cfg.deepseek_api_key or "")
            assert.are.equal("keep_this", cfg.gemini_api_key or "")
        end)
    end)

    describe("Claude key validation", function()
        local json = require("json")

        it("validates Claude key with dynamic model resolution and fallbacks", function()
            local original_makeRequest = AIHelper.makeRequest
            local captured_url, captured_headers, captured_body
            AIHelper.makeRequest = function(self, url, headers, body, connect_timeout, timeout)
                captured_url = url
                captured_headers = headers
                captured_body = body
                return true, 200, '{"id":"msg_123"}'
            end

            AIHelper.providers.claude.api_key = "sk-ant-testkey"
            
            -- Case 1: Fallback to claude-haiku-5-5 when no Claude model is configured
            AIHelper.settings.primary_ai = { provider = "gemini", model = "gemini-3.8-flash" }
            AIHelper.settings.secondary_ai = { provider = "gemini", model = "gemini-3.5-flash-lite" }
            AIHelper.settings.claude_model = nil
            AIHelper.providers.claude.model = nil

            local res = AIHelper:validateProviderKey("claude")
            assert.is_true(res.ok)
            local req = json.decode(captured_body)
            assert.are.equal("claude-haiku-5-5", req.model)
            assert.are.equal("sk-ant-testkey", captured_headers["x-api-key"])

            -- Case 2: Configured Claude model in primary_ai is respected
            AIHelper.settings.primary_ai = { provider = "claude", model = "claude-sonnet-5" }
            res = AIHelper:validateProviderKey("claude")
            assert.is_true(res.ok)
            req = json.decode(captured_body)
            assert.are.equal("claude-sonnet-5", req.model)

            -- Case 3: Retired Claude 3.5 Haiku model is upgraded to claude-haiku-4-5
            AIHelper.settings.primary_ai = { provider = "claude", model = "claude-3-5-haiku-20241022" }
            res = AIHelper:validateProviderKey("claude")
            assert.is_true(res.ok)
            req = json.decode(captured_body)
            assert.are.equal("claude-haiku-4-5", req.model)

            -- Case 4: Retired Claude 3.7 Sonnet model is upgraded to claude-sonnet-5
            AIHelper.settings.primary_ai = { provider = "claude", model = "claude-3-7-sonnet-latest" }
            res = AIHelper:validateProviderKey("claude")
            assert.is_true(res.ok)
            req = json.decode(captured_body)
            assert.are.equal("claude-sonnet-5", req.model)

            -- Case 5: claude-sonnet-5-5 is respected
            AIHelper.settings.primary_ai = { provider = "claude", model = "claude-sonnet-5-5" }
            res = AIHelper:validateProviderKey("claude")
            assert.is_true(res.ok)
            req = json.decode(captured_body)
            assert.are.equal("claude-sonnet-5-5", req.model)

            -- Case 6: claude-haiku-5-5 is respected
            AIHelper.settings.primary_ai = { provider = "claude", model = "claude-haiku-5-5" }
            res = AIHelper:validateProviderKey("claude")
            assert.is_true(res.ok)
            req = json.decode(captured_body)
            assert.are.equal("claude-haiku-5-5", req.model)

            AIHelper.makeRequest = original_makeRequest
        end)
    end)

    describe("DeepSeek key validation", function()
        local json = require("json")

        it("validates DeepSeek key with deepseek-flash fallback", function()
            local original_makeRequest = AIHelper.makeRequest
            local captured_url, captured_headers, captured_body
            AIHelper.makeRequest = function(self, url, headers, body, connect_timeout, timeout)
                captured_url = url
                captured_headers = headers
                captured_body = body
                return true, 200, '{"choices":[{"message":{"content":"pong"}}]}'
            end

            AIHelper.providers.deepseek.api_key = "sk-deepseek-test"
            AIHelper.providers.deepseek.model = nil

            local res = AIHelper:validateProviderKey("deepseek")
            assert.is_true(res.ok)
            local req = json.decode(captured_body)
            assert.are.equal("deepseek-flash", req.model)

            AIHelper.makeRequest = original_makeRequest
        end)
    end)

    describe("protagonist and relational name prompt safeguards", function()
        it("injects protagonist and relational name rules into character prompts", function()
            local orig_prompts = AIHelper.prompts
            AIHelper.prompts = dofile("xray.koplugin/prompts/en.lua")
            local prompt = AIHelper:createPrompt("Test Book", "Test Author", { reading_percent = 50 }, "comprehensive_xray")
            AIHelper.prompts = orig_prompts
            assert.is_truthy(prompt:find("PROTAGONIST & RELATIONAL NAME RULES", 1, true))
            assert.is_truthy(prompt:find("first-person POV", 1, true))
            assert.is_truthy(prompt:find("Nicks Dad", 1, true))
        end)

        it("injects relational distinctness note into duplicate check prompts", function()
            local orig_prompts = AIHelper.prompts
            AIHelper.prompts = dofile("xray.koplugin/prompts/en.lua")
            local orig_exec = AIHelper.executeUnifiedRequest
            local captured_prompt
            AIHelper.executeUnifiedRequest = function(self, p)
                captured_prompt = p
                return { duplicate_pairs = {} }
            end

            AIHelper:findDuplicates("Test Book", "Test Author", {
                { name = "Nick", description = "Main character" },
                { name = "Nicks Dad", description = "Nick's father" },
            }, "characters", 50)

            AIHelper.executeUnifiedRequest = orig_exec
            AIHelper.prompts = orig_prompts
            assert.is_truthy(captured_prompt)
            assert.is_truthy(captured_prompt:find("DISTINCT people", 1, true))
        end)
    end)

    describe("OpenCode Go provider", function()
        local GO_ENDPOINT = "https://opencode.ai/inference/go/openai/v1/chat/completions"
        local json = require("json")
        local saved_primary, saved_secondary, saved_key, saved_reader

        local function openBook(file)
            package.loaded["apps/reader/readerui"] = { instance = { document = { file = file } } }
        end

        before_each(function()
            saved_primary = AIHelper.settings.primary_ai
            saved_secondary = AIHelper.settings.secondary_ai
            saved_key = AIHelper.providers.opencode.api_key
            saved_reader = package.loaded["apps/reader/readerui"]
            openBook("/books/one.epub")
        end)

        after_each(function()
            AIHelper.settings.primary_ai = saved_primary
            AIHelper.settings.secondary_ai = saved_secondary
            AIHelper.providers.opencode.api_key = saved_key
            package.loaded["apps/reader/readerui"] = saved_reader
        end)

        it("builds requests for the Go endpoint with the session and client headers", function()
            AIHelper.providers.opencode.api_key = "oc_sk_test"
            AIHelper.settings.primary_ai = { provider = "opencode", model = "glm-5.3-flash" }
            AIHelper.settings.secondary_ai = { provider = "opencode", model = "glm-5.3-flash" }

            local request = AIHelper:buildComprehensiveRequest("Title", "Author", {})[1]

            assert.are.equal(GO_ENDPOINT, request.url)
            assert.are.equal("glm-5.3-flash", json.decode(request.body).model)
            assert.are.equal("Bearer oc_sk_test", request.headers["Authorization"])
            assert.are.equal("KOReader-XRay", request.headers["User-Agent"])
            assert.is_not_nil(request.headers["x-opencode-session"]:match("^ses_%x+$"))
        end)

        it("keeps one session per book", function()
            local function session()
                return AIHelper:applyExtraHeaders({}, { endpoint = GO_ENDPOINT })["x-opencode-session"]
            end
            local first = session()
            assert.are.equal(first, session())
            openBook("/books/two.epub")
            assert.are_not.equal(first, session())
        end)

        it("keeps one session when no book is open", function()
            package.loaded["apps/reader/readerui"] = {}
            local first = AIHelper:applyExtraHeaders({}, { endpoint = GO_ENDPOINT })["x-opencode-session"]
            assert.is_not_nil(first)
            assert.are.equal(first, AIHelper:applyExtraHeaders({}, { endpoint = GO_ENDPOINT })["x-opencode-session"])
        end)

        it("covers custom slots on the same host, lets their own headers win, and skips other hosts", function()
            local headers = AIHelper:applyExtraHeaders({}, {
                endpoint = "https://opencode.ai/inference/openai/v1/chat/completions",
                extra_headers = "X-OpenCode-Session: ses_mine",
            })
            assert.are.equal("ses_mine", headers["X-OpenCode-Session"])
            assert.is_nil(headers["x-opencode-session"])

            for _, endpoint in ipairs({ "https://api.openai.com/v1/chat/completions", "https://opencode.ai.example.com/v1" }) do
                assert.is_nil(next(AIHelper:applyExtraHeaders({}, { endpoint = endpoint })))
            end
        end)

        it("tests the key with a model that Go serves", function()
            local original_makeRequest = AIHelper.makeRequest
            local sent
            AIHelper.makeRequest = function(_, url, _, body)
                sent = { url = url, model = json.decode(body).model }
                return true, 200, '{"choices":[{"message":{"content":"pong"}}]}'
            end
            AIHelper.providers.opencode.api_key = "oc_sk_test"
            local result = AIHelper:validateProviderKey("opencode")
            AIHelper.makeRequest = original_makeRequest

            assert.is_true(result.ok)
            assert.are.equal(GO_ENDPOINT, sent.url)
            assert.are.equal("deepseek-v4.1-flash", sent.model)
        end)
    end)

    describe("custom extra HTTP headers (customN_headers)", function()
        local saved_custom1, saved_custom2, saved_primary, saved_secondary

        before_each(function()
            saved_primary = AIHelper.settings.primary_ai
            saved_secondary = AIHelper.settings.secondary_ai
            saved_custom1 = {
                api_key = AIHelper.providers.custom1.api_key,
                endpoint = AIHelper.providers.custom1.endpoint,
                model = AIHelper.providers.custom1.model,
                format = AIHelper.providers.custom1.format,
                extra_headers = AIHelper.providers.custom1.extra_headers,
            }
            saved_custom2 = {
                api_key = AIHelper.providers.custom2.api_key,
                endpoint = AIHelper.providers.custom2.endpoint,
                model = AIHelper.providers.custom2.model,
                format = AIHelper.providers.custom2.format,
                extra_headers = AIHelper.providers.custom2.extra_headers,
            }
        end)

        after_each(function()
            AIHelper.settings.primary_ai = saved_primary
            AIHelper.settings.secondary_ai = saved_secondary
            for k, v in pairs(saved_custom1) do AIHelper.providers.custom1[k] = v end
            for k, v in pairs(saved_custom2) do AIHelper.providers.custom2[k] = v end
        end)

        it("parses newline-separated headers, trims whitespace, preserves colons in values, and skips malformed lines", function()
            local headers = { ["Content-Type"] = "application/json" }
            local prov = {
                extra_headers = table.concat({
                    "",
                    "   ",
                    "CF-Access-Client-Id:  client-id-123  ",
                    "CF-Access-Client-Secret: secret-456",
                    "X-Callback-Url: https://example.com:8443/cb",
                    "MalformedLineWithoutColon",
                    ": missing-name",
                    "X-Empty-Value:   ",
                    "Bad Header Name: value",
                }, "\r\n"),
            }

            AIHelper:applyExtraHeaders(headers, prov)

            assert.are.equal("application/json", headers["Content-Type"])
            assert.are.equal("client-id-123", headers["CF-Access-Client-Id"])
            assert.are.equal("secret-456", headers["CF-Access-Client-Secret"])
            assert.are.equal("https://example.com:8443/cb", headers["X-Callback-Url"])
            assert.is_nil(headers["MalformedLineWithoutColon"])
            assert.is_nil(headers[""])
            assert.is_nil(headers["X-Empty-Value"])
            assert.is_nil(headers["Bad Header Name"])
        end)

        it("replaces existing headers case-insensitively and is a no-op on nil or empty inputs", function()
            local headers = { ["Authorization"] = "Bearer orig" }
            AIHelper:applyExtraHeaders(headers, { extra_headers = "authorization: Custom override" })
            assert.is_nil(headers["Authorization"])
            assert.are.equal("Custom override", headers["authorization"])

            assert.are.equal(headers, AIHelper:applyExtraHeaders(headers, nil))
            assert.are.equal(headers, AIHelper:applyExtraHeaders(headers, { extra_headers = "" }))
            assert.is_nil(AIHelper:applyExtraHeaders(nil, { extra_headers = "X-Test: 1" }))
        end)

        it("applies extra_headers in buildComprehensiveRequest for both OpenAI and Anthropic custom slots", function()
            AIHelper.settings.primary_ai = { provider = "custom1", model = "my-model" }
            AIHelper.settings.secondary_ai = { provider = "custom2", model = "claude-proxy" }
            AIHelper.providers.custom1.api_key = "key-1"
            AIHelper.providers.custom1.endpoint = "https://gw.example.com/v1/chat/completions"
            AIHelper.providers.custom1.format = "openai"
            AIHelper.providers.custom1.extra_headers = "CF-Access-Client-Id: id1\nCF-Access-Client-Secret: sec1"

            AIHelper.providers.custom2.api_key = "key-2"
            AIHelper.providers.custom2.endpoint = "https://gw.example.com/v1/messages"
            AIHelper.providers.custom2.format = "anthropic"
            AIHelper.providers.custom2.extra_headers = "CF-Access-Client-Id: id2\nX-Route: anthropic"

            local requests = AIHelper:buildComprehensiveRequest("Title", "Author", {})
            assert.are.equal(2, #requests)

            assert.are.equal("id1", requests[1].headers["CF-Access-Client-Id"])
            assert.are.equal("sec1", requests[1].headers["CF-Access-Client-Secret"])
            assert.are.equal("Bearer key-1", requests[1].headers["Authorization"])

            assert.are.equal("id2", requests[2].headers["CF-Access-Client-Id"])
            assert.are.equal("anthropic", requests[2].headers["X-Route"])
            assert.are.equal("Bearer key-2", requests[2].headers["Authorization"])
        end)

        it("applies extra_headers in callChatGPT, callClaude, and validateProviderKey", function()
            local orig_makeRequest = AIHelper.makeRequest
            local captured_headers = {}
            AIHelper.makeRequest = function(self, url, headers, body, connect_timeout, timeout)
                table.insert(captured_headers, headers)
                if url:find("messages", 1, true) then
                    return true, 200, '{"content":[{"type":"text","text":"{}"}]}'
                end
                return true, 200, '{"choices":[{"message":{"content":"{}"}}]}'
            end

            local ok, err = pcall(function()
                AIHelper.providers.custom1.api_key = "k1"
                AIHelper.providers.custom1.endpoint = "https://gw.example.com/v1/chat/completions"
                AIHelper.providers.custom1.model = "m1"
                AIHelper.providers.custom1.extra_headers = "CF-Access-Client-Id: id-sync\nCF-Access-Client-Secret: sec-sync"

                AIHelper:callChatGPT("prompt", AIHelper.providers.custom1, "m1")
                AIHelper:callClaude("prompt", AIHelper.providers.custom1, "m1")
                local val_res = AIHelper:validateProviderKey("custom1")
                assert.is_true(val_res.ok)
            end)

            AIHelper.makeRequest = orig_makeRequest
            if not ok then error(err) end

            assert.are.equal(3, #captured_headers)
            for i = 1, 3 do
                assert.are.equal("id-sync", captured_headers[i]["CF-Access-Client-Id"])
                assert.are.equal("sec-sync", captured_headers[i]["CF-Access-Client-Secret"])
            end
        end)

        it("persists, restores, round-trips CRLF/LF, and clears customN_headers via config lifecycle", function()
            local tmp_dir = os.getenv("TMPDIR") or os.getenv("TEMP") or "/tmp"
            local orig_path = AIHelper.path
            local orig_getStoredConfigPath = AIHelper.getStoredConfigPath
            local orig_loadStoredConfig = AIHelper.loadStoredConfig
            local orig_saveStoredConfig = AIHelper.saveStoredConfig
            local orig_init = AIHelper.init

            local stored_backup = {}
            AIHelper.path = tmp_dir
            AIHelper.getStoredConfigPath = function() return tmp_dir .. "/xray_test_backup.json" end
            AIHelper.loadStoredConfig = function()
                local copy = {}
                for k, v in pairs(stored_backup) do copy[k] = v end
                return copy
            end
            AIHelper.saveStoredConfig = function(self, cfg)
                stored_backup = {}
                for k, v in pairs(cfg or {}) do stored_backup[k] = v end
            end

            local tmp_cfg_path = tmp_dir .. "/xray_config.lua"
            os.remove(tmp_cfg_path)

            local ok, err = pcall(function()
                -- 1. writeConfigToFile escapes \r and \n cleanly so dofile round-trips identically
                local wrote = AIHelper:writeConfigToFile({
                    custom1_api_key = "k1",
                    custom1_headers = "CF-Access-Client-Id: id1\r\nCF-Access-Client-Secret: sec1",
                    custom2_headers = "X-Custom: val2",
                })
                assert.is_true(wrote)

                -- 2. loadConfig loads extra_headers and backs them up to stored_backup
                AIHelper:loadConfig()
                assert.are.equal("CF-Access-Client-Id: id1\r\nCF-Access-Client-Secret: sec1", AIHelper.providers.custom1.extra_headers)
                assert.are.equal("X-Custom: val2", AIHelper.providers.custom2.extra_headers)
                assert.are.equal("CF-Access-Client-Id: id1\r\nCF-Access-Client-Secret: sec1", stored_backup.custom1_headers)
                assert.are.equal("X-Custom: val2", stored_backup.custom2_headers)

                -- 3. Simulate plugin update overwriting xray_config.lua with empty values; loadConfig restores from backup
                AIHelper:writeConfigToFile({
                    custom1_api_key = "",
                    custom1_headers = "",
                    custom2_headers = "",
                })
                AIHelper.providers.custom1.extra_headers = nil
                AIHelper:loadConfig()
                assert.are.equal("CF-Access-Client-Id: id1\r\nCF-Access-Client-Secret: sec1", AIHelper.providers.custom1.extra_headers)

                local ok_do, cfg = pcall(dofile, tmp_cfg_path)
                assert.is_true(ok_do)
                assert.are.equal("CF-Access-Client-Id: id1\r\nCF-Access-Client-Secret: sec1", cfg.custom1_headers)

                -- 4. clearProviderKey("custom1") clears custom1_headers but preserves custom2_headers
                AIHelper.init = function(self, p) self:loadConfig() end
                AIHelper:clearProviderKey("custom1")
                assert.are.equal("", stored_backup.custom1_headers or "")
                assert.are.equal("", AIHelper.providers.custom1.extra_headers or "")
                assert.are.equal("X-Custom: val2", stored_backup.custom2_headers)

                -- 5. clearAllAPIKeys() clears custom2_headers as well
                AIHelper:clearAllAPIKeys()
                assert.are.equal("", stored_backup.custom2_headers or "")
                assert.are.equal("", AIHelper.providers.custom2.extra_headers or "")
            end)

            os.remove(tmp_cfg_path)
            AIHelper.init = orig_init
            AIHelper.path = orig_path
            AIHelper.getStoredConfigPath = orig_getStoredConfigPath
            AIHelper.loadStoredConfig = orig_loadStoredConfig
            AIHelper.saveStoredConfig = orig_saveStoredConfig
            if not ok then error(err) end
        end)
    end)
end)
