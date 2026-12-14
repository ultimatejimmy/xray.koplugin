-- xray_utils_spec.lua
require("spec.spec_helper")
local utils = require("xray_utils")
local device = require("device")

describe("xray_utils", function()
    describe("HTTP error details", function()
        local loc = { t = function(_, key, arg) return arg and (key .. ":" .. tostring(arg)) or key end }

        it("reduces an HTML error page to its title", function()
            local body = "<!DOCTYPE html>\n<html><head><title>example.com | 524: A timeout occurred</title></head><body>...</body></html>"
            assert.is_true(utils.looksLikeHTML(body))
            assert.are.equal("HTTP 524 (HTML): example.com | 524: A timeout occurred", utils.describeHttpError(524, body))
        end)

        it("keeps JSON provider messages", function()
            -- Stub the decoder: the test environment may lack a real JSON library.
            local saved = package.loaded["json"]
            package.loaded["json"] = { decode = function() return { error = { message = "model not found" } } end }
            local ok, err = pcall(function()
                assert.is_false(utils.looksLikeHTML('{"error":{"message":"model not found"}}'))
                assert.are.equal("HTTP 404: model not found", utils.describeHttpError(404, '{"error":{"message":"model not found"}}'))
                assert.are.equal("HTTP 500", utils.describeHttpError(500, ""))
            end)
            package.loaded["json"] = saved
            if not ok then error(err, 0) end
        end)

        it("explains HTML responses instead of reporting an unknown error", function()
            local title, desc = utils:getFriendlyError("error_api", "HTTP 502 (HTML): Bad gateway", loc)
            assert.are.equal("error_service_down_title", title)
            assert.are.equal("error_html_response_desc:HTTP 502 (HTML): Bad gateway", desc)
        end)

        it("maps any 5xx (e.g. Cloudflare 520-524) to service unavailable and 408 to timeout", function()
            assert.are.equal("error_service_down_title", (utils:getFriendlyError("error_api", "HTTP 522", loc)))
            assert.are.equal("error_timeout_title", (utils:getFriendlyError("error_api", "HTTP 408", loc)))
            assert.are.equal("error_api_key_title", (utils:getFriendlyError("error_api", "HTTP 401: Invalid key", loc)))
            assert.are.equal("error_quota_title", (utils:getFriendlyError("error_api", "HTTP 429 (HTML): Too Many Requests", loc)))
        end)
    end)

    describe("polishRoleScore", function()
        it("ranks Polish role labels", function()
            assert.are.equal(100, utils.polishRoleScore("główny bohater"))
            assert.are.equal(90, utils.polishRoleScore("prywatny detektyw"))
            assert.are.equal(30, utils.polishRoleScore("młodszy brat"))
        end)

        it("only matches stems at a word start", function()
            assert.is_nil(utils.polishRoleScore("celebrated detective"))
            assert.is_nil(utils.polishRoleScore("supermatka"))
        end)
    end)

    describe("translateStatus", function()
        local loc = { t = function(_, key)
            return ({ attr_status_alive = "Żyje", attr_status_dead = "Nie żyje" })[key] or key
        end }

        it("translates status codes without hiding any of them", function()
            assert.are.equal("Żyje", utils.translateStatus("alive", loc))
            assert.are.equal("Nie żyje", utils.translateStatus(" Deceased ", loc))
            assert.are.equal("ranny", utils.translateStatus("ranny", loc))
        end)
    end)

    describe("localizeAttribute", function()
        local pl = {
            attr_gender_male = "Mężczyzna", attr_gender_female = "Kobieta", attr_unknown = "Nieznana",
            attr_status_alive = "Żyje", attr_status_dead = "Nie żyje", attr_status_missing = "Zaginiony",
        }
        local loc = { t = function(_, key) return pl[key] or key end }

        it("translates English gender and status values", function()
            assert.are.equal("Kobieta", utils.localizeAttribute("gender", "Female", loc))
            assert.are.equal("Mężczyzna", utils.localizeAttribute("gender", " male ", loc))
            assert.are.equal("Nie żyje", utils.localizeAttribute("status", "deceased", loc))
        end)

        it("hides values that carry no information", function()
            assert.is_nil(utils.localizeAttribute("gender", "Unknown", loc))
            assert.is_nil(utils.localizeAttribute("gender", "Nieznana", loc))
            assert.is_nil(utils.localizeAttribute("status", "alive", loc))
            assert.is_nil(utils.localizeAttribute("status", "żyje", loc))
            assert.is_nil(utils.localizeAttribute("gender", "---", loc))
        end)

        it("passes through values already in the reader's language", function()
            assert.are.equal("Kobieta", utils.localizeAttribute("gender", "Kobieta", loc))
            assert.are.equal("ranny", utils.localizeAttribute("status", "ranny", loc))
        end)
    end)

    it("identifies PW1 (K5) as a low power device", function()
        device.isKindle = function() return true end
        device.getModel = function() return "K5" end
        assert.is_true(utils:isLowPowerDevice())
    end)

    it("identifies modern devices as not low power", function()
        device.isKindle = function() return true end
        device.getModel = function() return "K11" end -- Newer Kindle
        assert.is_false(utils:isLowPowerDevice())
    end)

    it("identifies older Kobo devices as low power", function()
        device.isKindle = function() return false end
        device.isKobo = function() return true end
        device.isKoboV2 = function() return false end
        assert.is_true(utils:isLowPowerDevice())
    end)

    describe("isLowPowerForScan", function()
        it("identifies modern Kindles (K11) as low power for scanning", function()
            device.isKindle = function() return true end
            device.isKobo = function() return false end
            device.isPocketBook = function() return false end
            device.isAndroid = function() return false end
            assert.is_true(utils:isLowPowerForScan())
        end)

        it("identifies WSL/desktop as not low power for scanning", function()
            device.isKindle = function() return false end
            device.isKobo = function() return false end
            device.isPocketBook = function() return false end
            device.isAndroid = function() return false end
            assert.is_false(utils:isLowPowerForScan())
            device.isKindle = function() return true end
        end)
    end)

    describe("name words (#184)", function()
        it("treats titles, pronouns and numbers as generic", function()
            for _, w in ipairs({ "His", "your", "One", "Majesty", "Sir", "Little", "THEIR's", "\"Her\"" }) do
                assert.is_true(utils:isGenericNameWord(w), w)
            end
            assert.is_true(utils:isGenericNameWord(nil))
            assert.is_true(utils:isGenericNameWord(""))
        end)

        it("does not treat real names as generic", function()
            for _, w in ipairs({ "Martha", "Cratchit", "Hiss", "Onesimus", "Zo\195\171" }) do
                assert.is_false(utils:isGenericNameWord(w), w)
            end
        end)

        it("recognises lower-case words", function()
            assert.is_true(utils:isLowerCaseWord("one"))
            assert.is_true(utils:isLowerCaseWord("\"one"))
            assert.is_false(utils:isLowerCaseWord("One"))
            assert.is_false(utils:isLowerCaseWord(""))
        end)
    end)

    describe("getFriendlyError", function()
        local loc = {
            t = function(self, key, arg)
                if arg then return key .. ":" .. tostring(arg) end
                return key
            end
        }

        it("maps error_quota to quota exceeded", function()
            local title, desc = utils:getFriendlyError("error_quota", nil, loc)
            assert.are.equal("error_quota_title", title)
            assert.are.equal("error_quota_desc", desc)
        end)

        it("maps error_timeout to timeout", function()
            local title, desc = utils:getFriendlyError("error_timeout", nil, loc)
            assert.are.equal("error_timeout_title", title)
            assert.are.equal("error_timeout_desc", desc)
        end)

        it("maps 401 API error to invalid api key", function()
            local title, desc = utils:getFriendlyError("error_api", "401 Unauthorized", loc)
            assert.are.equal("error_api_key_title", title)
            assert.are.equal("error_api_key_desc", desc)
        end)

        it("maps 403 API error to permission denied", function()
            local title, desc = utils:getFriendlyError("error_api", "403 Forbidden", loc)
            assert.are.equal("error_model_access_title", title)
            assert.are.equal("error_model_access_desc", desc)
        end)

        it("maps 429 API error to quota exceeded", function()
            local title, desc = utils:getFriendlyError("error_api", "Error 429: Rate Limit", loc)
            assert.are.equal("error_quota_title", title)
            assert.are.equal("error_quota_desc", desc)
        end)

        it("maps 503 API error to service unavailable", function()
            local title, desc = utils:getFriendlyError("error_api", "503 Service Unavailable", loc)
            assert.are.equal("error_service_down_title", title)
            assert.are.equal("error_service_down_desc", desc)
        end)

        it("maps 404 API error to model not found", function()
            local title, desc = utils:getFriendlyError("error_api", "404 Not Found", loc)
            assert.are.equal("error_model_not_found_title", title)
            assert.are.equal("error_model_not_found_desc", desc)
        end)

        it("surfaces 400 API error details instead of blaming the API key", function()
            -- Issue #86: a 400 is a malformed/rejected request (e.g. invalid
            -- model name), not an authentication failure. Show the detail.
            local title, desc = utils:getFriendlyError("error_api", "HTTP 400: custom1 is not a valid model ID", loc)
            assert.are.equal("error_unknown_title", title)
            assert.are.equal("error_unknown_desc:HTTP 400: custom1 is not a valid model ID", desc)
        end)

        it("handles unknown errors by returning the raw message", function()
            local title, desc = utils:getFriendlyError("error_something_weird", "Crazy error", loc)
            assert.are.equal("error_unknown_title", title)
            assert.are.equal("error_unknown_desc:Crazy error", desc)
        end)
    end)

    describe("readChildProgress", function()
        local orig_read
        before_each(function() orig_read = utils._readFD end)
        after_each(function() utils._readFD = orig_read end)

        local function fakeFFI(pending)
            return { getNonBlockingReadSize = function() return #pending end }
        end

        it("returns the latest complete progress value and keeps the buffer", function()
            local pending = "p:10\np:42\n"
            utils._readFD = function(_, size) return pending:sub(1, size) end
            local buf, pct = utils:readChildProgress(fakeFFI(pending), 5, "")
            assert.are.equal(42, pct)
            assert.are.equal("p:10\np:42\n", buf)
        end)

        it("ignores a half-written line until it completes", function()
            utils._readFD = function() return "p:5" end
            local buf, pct = utils:readChildProgress(fakeFFI("p:5"), 5, "p:20\n")
            assert.are.equal(20, pct)
            utils._readFD = function() return "5\n" end
            buf, pct = utils:readChildProgress(fakeFFI("5\n"), 5, buf)
            assert.are.equal(55, pct)
        end)

        it("does nothing when nothing is waiting, or the size is unavailable", function()
            utils._readFD = function() error("must not read") end
            local buf, pct = utils:readChildProgress(fakeFFI(""), 5, "ok:3\n")
            assert.are.equal("ok:3\n", buf)
            assert.is_nil(pct)
            buf, pct = utils:readChildProgress({ getNonBlockingReadSize = function() end }, 5, "")
            assert.are.equal("", buf)
            buf = utils:readChildProgress({}, nil, nil)
            assert.are.equal("", buf)
        end)

        it("returns an empty string when the real read fails", function()
            utils._readFD = orig_read
            assert.are.equal("", utils._readFD("not_an_fd", 8))
        end)
    end)

    describe("flattenTOC", function()
        it("flattens a nested TOC structure with array children", function()
            local nested_toc = {
                { title = "Title Page", page = 1 },
                {
                    title = "Part I", page = 2,
                    { title = "Chapter 1", page = 3 },
                    { title = "Chapter 2", page = 10, { title = "Section 2.1", page = 12 } }
                },
                { title = "Part II", page = 20 }
            }

            local flat = utils:flattenTOC(nested_toc)
            assert.are.equal(6, #flat)
            assert.are.equal("Title Page", flat[1].title)
            assert.are.equal("Part I", flat[2].title)
            assert.are.equal("Chapter 1", flat[3].title)
            assert.are.equal("Chapter 2", flat[4].title)
            assert.are.equal("Section 2.1", flat[5].title)
            assert.are.equal("Part II", flat[6].title)
        end)
    end)

    describe("detectProviderFromKey", function()
        it("detects modern Google Gemini AQ.* keys", function()
            local prov, key = utils:detectProviderFromKey("AQ.TEST_GEMINI_MOCK_KEY_1234567890abcdef")
            assert.are.equal("gemini", prov)
            assert.are.equal("AQ.TEST_GEMINI_MOCK_KEY_1234567890abcdef", key)
        end)

        it("detects classic Google Gemini AIza* keys", function()
            local prov, key = utils:detectProviderFromKey("AIzaSyD-9xK1234567890abcdefghijklmnopqr")
            assert.are.equal("gemini", prov)
            assert.are.equal("AIzaSyD-9xK1234567890abcdefghijklmnopqr", key)
        end)

        it("detects Anthropic Claude sk-ant-* keys", function()
            local prov, key = utils:detectProviderFromKey("sk-ant-api03-abcdef1234567890ghijklmnopqrstuv")
            assert.are.equal("claude", prov)
            assert.are.equal("sk-ant-api03-abcdef1234567890ghijklmnopqrstuv", key)
        end)

        it("detects OpenRouter sk-or-* keys", function()
            local prov, key = utils:detectProviderFromKey("sk-or-v1-abcdef1234567890abcdef1234567890")
            assert.are.equal("custom1", prov)
            assert.are.equal("sk-or-v1-abcdef1234567890abcdef1234567890", key)
        end)

        it("detects OpenAI sk-proj-* and sk-* keys", function()
            local prov, key = utils:detectProviderFromKey("sk-proj-abcdef1234567890abcdef1234567890")
            assert.are.equal("chatgpt", prov)
            assert.are.equal("sk-proj-abcdef1234567890abcdef1234567890", key)
        end)
    end)

    describe("utf8Lower", function()
        it("lowercases ASCII text", function()
            assert.are.equal("hello world", utils:utf8Lower("HELLO WORLD"))
            assert.are.equal("john watson", utils:utf8Lower("John Watson"))
        end)

        it("lowercases Cyrillic text (Russian, Ukrainian, Serbian, Belarusian, Macedonian)", function()
            assert.are.equal("раскольников", utils:utf8Lower("Раскольников"))
            assert.are.equal("раскольников", utils:utf8Lower("РАСКОЛЬНИКОВ"))
            assert.are.equal("война и мир", utils:utf8Lower("Война и Мир"))
            assert.are.equal("ёж", utils:utf8Lower("ЁЖ"))
            assert.are.equal("київ", utils:utf8Lower("КИЇВ"))
            assert.are.equal("україна", utils:utf8Lower("Україна"))
            assert.are.equal("беларусь", utils:utf8Lower("БЕЛАРУСЬ"))
            assert.are.equal("крагујевац", utils:utf8Lower("Крагујевац"))
        end)

        it("lowercases Latin Extended & accented characters", function()
            assert.are.equal("émile zola", utils:utf8Lower("ÉMILE ZOLA"))
            assert.are.equal("łódź", utils:utf8Lower("ŁÓDŹ"))
            assert.are.equal("kraków", utils:utf8Lower("KRAKÓW"))
            assert.are.equal("čapek", utils:utf8Lower("ČAPEK"))
            assert.are.equal("žižek", utils:utf8Lower("ŽIŽEK"))
        end)

        it("lowercases Greek text", function()
            assert.are.equal("αθήνα", utils:utf8Lower("ΑΘΉΝΑ"))
            assert.are.equal("σωκράτησ", utils:utf8Lower("ΣΩΚΡΆΤΗΣ"))
            assert.are.equal("ελλάδα", utils:utf8Lower("ΕΛΛΆΔΑ"))
        end)
    end)

    describe("trimPunctuation", function()
        it("trims ASCII punctuation and whitespace", function()
            assert.are.equal("Hello", utils:trimPunctuation("...Hello!"))
            assert.are.equal("John's", utils:trimPunctuation("  John's  "))
            assert.are.equal("Watson", utils:trimPunctuation("Watson,"))
        end)

        it("trims Unicode quotes, guillemets, and dashes without harming Cyrillic letters", function()
            assert.are.equal("Раскольников", utils:trimPunctuation("«Раскольников»"))
            assert.are.equal("Раскольников", utils:trimPunctuation("“Раскольников”"))
            assert.are.equal("Раскольников", utils:trimPunctuation("—Раскольников—"))
            assert.are.equal("Раскольников", utils:trimPunctuation("...Раскольников!"))
            assert.are.equal("Война и мир", utils:trimPunctuation("«Война и мир»"))
        end)

        it("trims CJK punctuation", function()
            assert.are.equal("阿Q", utils:trimPunctuation("「阿Q」"))
            assert.are.equal("红楼梦", utils:trimPunctuation("《红楼梦》"))
            assert.are.equal("贾宝玉", utils:trimPunctuation("【贾宝玉】"))
        end)
    end)

    describe("Arabic & CJK script detection", function()
        it("detects Arabic script correctly", function()
            assert.is_true(utils:textHasArabic("باريستان سلمي"))
            assert.is_true(utils:textHasArabic("فارس وحارس الملكة"))
            assert.is_true(utils:textHasArabic("Aliases: باريستان الجسور"))
            assert.is_false(utils:textHasArabic("Barristan Selmy"))
            assert.is_false(utils:textHasArabic("Раскольников"))
            assert.is_false(utils:textHasArabic("红楼梦"))
            assert.is_false(utils:textHasArabic(""))
            assert.is_false(utils:textHasArabic(nil))
        end)

        it("detects Arabic font families correctly", function()
            assert.is_true(utils:isArabicFontFamily("Amiri"))
            assert.is_true(utils:isArabicFontFamily("Noto Sans Arabic"))
            assert.is_true(utils:isArabicFontFamily("Scheherazade New"))
            assert.is_true(utils:isArabicFontFamily("Naskh Regular"))
            assert.is_false(utils:isArabicFontFamily("Bookerly"))
            assert.is_false(utils:isArabicFontFamily("Noto Serif"))
            assert.is_false(utils:isArabicFontFamily(nil))
        end)

        it("detects Arabic in entities", function()
            local ar_entity = {
                name = "باريستان سلمي",
                role = "Supporting Protagonist",
                description = "فارس شجاع ومخلص يخدم كحارس لملكة ميرين",
            }
            assert.is_true(utils:entityHasArabic(ar_entity))

            local en_entity = {
                name = "Barristan Selmy",
                role = "Supporting Protagonist",
                description = "A bold knight.",
            }
            assert.is_false(utils:entityHasArabic(en_entity))
        end)

        it("detects CJK in entities", function()
            local cjk_entity = {
                name = "贾宝玉",
                role = "Protagonist",
                description = "红楼梦主角",
            }
            assert.is_true(utils:entityHasCJK(cjk_entity))

            local en_entity = {
                name = "Barristan Selmy",
                role = "Supporting Protagonist",
                description = "A bold knight.",
            }
            assert.is_false(utils:entityHasCJK(en_entity))
        end)
    end)

    describe("Slovak/Czech declension helpers", function()
        it("lowercases Slovak-only capitals", function()
            assert.are.equal("ľudovít", utils:utf8Lower("Ľudovít"))
            assert.are.equal("ĺ ŕ", utils:utf8Lower("Ĺ Ŕ"))
            assert.are.equal("ěšť", utils:utf8Lower("ĚŠŤ"))
        end)

        it("recognizes declined forms of names", function()
            assert.is_true(utils:isInflectedForm("peter", "petra"))
            assert.is_true(utils:isInflectedForm("peter", "petrovi"))
            assert.is_true(utils:isInflectedForm("pavol", "pavlom"))
            assert.is_true(utils:isInflectedForm("janko", "janka"))
            assert.is_true(utils:isInflectedForm("bratislava", "bratislave"))
            assert.is_true(utils:isInflectedForm("mária", "márie"))
            assert.is_true(utils:isInflectedForm("tomáš", "tomášovi"))
            assert.is_true(utils:isInflectedForm("harry", "harryho"))
            -- Czech
            assert.is_true(utils:isInflectedForm("petr", "petrovi"))
            assert.is_true(utils:isInflectedForm("karel", "karla"))
            assert.is_true(utils:isInflectedForm("olomouc", "olomouci"))
            assert.is_true(utils:isInflectedForm("ostrava", "ostravě"))
            assert.is_true(utils:isInflectedForm("brno", "brně"))
            assert.is_true(utils:isInflectedForm("olga", "olgou"))
            -- 4-letter names ending in a vowel
            assert.is_true(utils:isInflectedForm("jana", "janou"))
            assert.is_true(utils:isInflectedForm("anna", "anny"))
            assert.is_true(utils:isInflectedForm("paľo", "paľovi"))
        end)

        it("rejects unrelated words and too-short names", function()
            assert.is_false(utils:isInflectedForm("peter", "pavol"))
            assert.is_false(utils:isInflectedForm("peter", "petržalka"))
            assert.is_false(utils:isInflectedForm("eva", "evy"))
            assert.is_false(utils:isInflectedForm("jana", "január"))
            assert.is_false(utils:isInflectedForm("hana", "hanobiť"))
            assert.is_false(utils:isInflectedForm("bratislava", "bratislavskejšieho"))
        end)

        it("detects Slovak from the X-Ray language or the book language", function()
            assert.is_true(utils:usesInflection({ ai_helper = { current_language = "sk" } }))
            assert.is_true(utils:usesInflection({ ai_helper = { current_language = "cs" } }))
            assert.is_true(utils:usesInflection({ ui = { document = { getProps = function() return { language = "sk-SK" } end } } }))
            assert.is_true(utils:usesInflection({ ui = { document = { getProps = function() return { language = "cs" } end } } }))
            assert.is_false(utils:usesInflection({ ai_helper = { current_language = "en" },
                ui = { document = { getProps = function() return { language = "en-US" } end } } }))
            assert.is_false(utils:usesInflection(nil))
            assert.is_true(utils:usesInflection({ ui = { document = { getProps = function() return { language = "slk" } end } } }))
            assert.is_true(utils:usesInflection({ ui = { document = { getProps = function() return { language = "cze" } end } } }))
            assert.is_false(utils:usesInflection({ ui = { document = { getProps = function() return { language = "slovenian" } end } } }))
        end)

        it("maps ISO 639-2 book language codes", function()
            assert.are.equal("sk", utils:languageFromIso639_2("slk"))
            assert.are.equal("cs", utils:languageFromIso639_2("ces-CZ"))
            assert.are.equal("de", utils:languageFromIso639_2("ger"))
            assert.is_nil(utils:languageFromIso639_2("sk"))
            assert.is_nil(utils:languageFromIso639_2("slovenian"))
        end)
    end)

    describe("isSilentNetworkAvailable", function()
        local orig_net, orig_device

        before_each(function()
            orig_net = package.loaded["ui/network/manager"]
            orig_device = package.loaded["device"]
        end)

        after_each(function()
            package.loaded["ui/network/manager"] = orig_net
            package.loaded["device"] = orig_device
        end)

        it("returns true when connected and has default route, never calling isOnline", function()
            local online_called = false
            package.loaded["ui/network/manager"] = {
                isConnected = function() return true end,
                hasDefaultRoute = function() return true end,
                isOnline = function()
                    online_called = true
                    error("isOnline should never be called for silent checks!")
                end,
            }
            package.loaded["device"] = { hasWifiToggle = function() return true end }

            assert.is_true(utils:isSilentNetworkAvailable())
            assert.is_false(online_called)
        end)

        it("returns false when connected but hasDefaultRoute is false, never calling isOnline", function()
            local online_called = false
            package.loaded["ui/network/manager"] = {
                isConnected = function() return true end,
                hasDefaultRoute = function() return false end,
                isOnline = function()
                    online_called = true
                    error("isOnline should not be called!")
                end,
            }
            package.loaded["device"] = { hasWifiToggle = function() return true end }

            assert.is_false(utils:isSilentNetworkAvailable())
            assert.is_false(online_called)
        end)

        it("returns false when disconnected, without checking hasDefaultRoute or isOnline", function()
            local route_called = false
            local online_called = false
            package.loaded["ui/network/manager"] = {
                isConnected = function() return false end,
                hasDefaultRoute = function()
                    route_called = true
                    return true
                end,
                isOnline = function()
                    online_called = true
                    return true
                end,
            }
            package.loaded["device"] = { hasWifiToggle = function() return true end }

            assert.is_false(utils:isSilentNetworkAvailable())
            assert.is_false(route_called)
            assert.is_false(online_called)
        end)

        it("returns true on desktop (!hasWifiToggle) when hasDefaultRoute returns nil", function()
            package.loaded["ui/network/manager"] = {
                isConnected = function() return true end,
                hasDefaultRoute = function() return nil end,
                isOnline = function() return true end,
            }
            package.loaded["device"] = { hasWifiToggle = function() return false end }

            assert.is_true(utils:isSilentNetworkAvailable())
        end)

        it("falls back to isOnline when hasDefaultRoute is absent", function()
            package.loaded["ui/network/manager"] = {
                isConnected = function() return true end,
                isOnline = function() return true end,
            }
            package.loaded["device"] = { hasWifiToggle = function() return true end }

            assert.is_true(utils:isSilentNetworkAvailable())
        end)
    end)
end)
