require("spec/spec_helper")

describe("chapter extraction token budget", function()
    local AIHelper

    setup(function()
        AIHelper = require("xray_aihelper")
        AIHelper.path = "xray.koplugin"
        AIHelper.current_language = "en"
        AIHelper:loadLanguage()
    end)

    it("keeps names for everything, and place and term descriptions only for this chapter", function()
        local fetch = require("xray_fetch")
        local plugin = {
            characters = {
                { name = "Marie de Cressay", aliases = { "Damoiselle de Cressay" }, role = "Heroine", status = "alive", description = "Young noblewoman of Neauphle." },
                { name = "Marie of Hungary", aliases = { "Marie" }, role = "Queen", status = "alive", description = "Queen who does not appear here." },
            },
            locations = {
                { name = "Neauphle", description = "The castle of the Cressay family." },
                { name = "Paris", description = "The capital, absent from this chapter." },
            },
            terms = {
                { name = "bailli", description = "A royal officer." },
                { name = "Templar", description = "A knight of the Temple." },
            },
        }
        for k, v in pairs(fetch) do plugin[k] = v end

        local manifest = plugin:buildCompactEntityManifest()
        assert.truthy(manifest:find("Marie de Cressay", 1, true))
        assert.truthy(manifest:find("Damoiselle de Cressay", 1, true))
        assert.truthy(manifest:find("Marie of Hungary", 1, true))
        assert.truthy(manifest:find("Aliases: Marie", 1, true))
        -- The start of each person's text tells namesakes apart; places and terms have names only
        assert.truthy(manifest:find("Desc: Young noblewoman", 1, true))
        assert.is_nil(manifest:find("castle of the Cressay", 1, true))
        assert.is_nil(manifest:find("royal officer", 1, true))

        local notes = plugin:buildChapterPresenceNotes(nil, "Marie de Cressay waits at Neauphle for the bailli.")
        assert.truthy(notes:find("Young noblewoman of Neauphle.", 1, true))
        assert.truthy(notes:find("castle of the Cressay", 1, true))
        assert.truthy(notes:find("royal officer", 1, true))
        assert.is_nil(notes:find("Queen who does not appear", 1, true))
        assert.is_nil(notes:find("capital, absent", 1, true))
        assert.is_nil(notes:find("knight of the Temple", 1, true))
    end)

    it("describes only the people who can be taken for one another", function()
        local fetch = require("xray_fetch")
        local function alike(...)
            local people = { ... }
            local set, names = fetch.confusablePeople(people), {}
            for _, person in ipairs(people) do if set[person] then table.insert(names, person.name) end end
            return table.concat(names, ", ")
        end
        assert.are.equal("Princess Joan, Joan of Kent", alike({ name = "Princess Joan" }, { name = "Joan of Kent" }, { name = "Princess Anna" }))
        assert.are.equal("Hugh of Clare, Lady of Clare", alike({ name = "Hugh of Clare", aliases = { "Clare" } }, { name = "Lady of Clare" }, { name = "Tom Hale" }))
        assert.are.equal("Tom Hale, The Sailor", alike({ name = "Tom Hale", aliases = { "Old Salt" } }, { name = "The Sailor", aliases = { "old salt" } }))
        -- A shared place, title or generic alias is no reason to confuse two people
        assert.are.equal("", alike({ name = "Hugh of Clare" }, { name = "Mark of Clare" }, { name = "Count of Clare" }, { name = "Count of Kent" }))
        assert.are.equal("", alike({ name = "Mark Cole", aliases = { "The King" } }, { name = "Paul Reed", aliases = { "The King" } }))

        local host = setmetatable({ terms = {}, locations = {}, characters = {
            { name = "Joan Reed", description = "A weaver." }, { name = "Joan Hale", description = ("é"):rep(200) }, { name = "Mark Cole", role = "Smith", description = "A quiet man." },
        } }, { __index = fetch })
        local manifest = host:buildCompactEntityManifest()
        assert.truthy(manifest:find("Desc: A weaver.", 1, true))
        assert.truthy(manifest:find("Role: Smith", 1, true))
        assert.is_nil(manifest:find("A quiet man", 1, true))
        assert.truthy(manifest:find("Desc: " .. ("é"):rep(80) .. "...", 1, true))
    end)

    it("puts stable instructions and the manifest before the chapter text", function()
        local prompt, _, parts = AIHelper:buildChapterDeltaPrompt(
            "The Iron King", "Maurice Druon", "VI", "- Marie de Cressay", "Marie waits.", "MISSING SHEET FIELDS:\n- Marie de Cressay: birth"
        )
        local manifest_at = prompt:find("- Marie de Cressay", 1, true)
        local text_at = prompt:find("Marie waits.", 1, true)
        local missing_at = prompt:find("- Marie de Cressay: birth", 1, true)
        assert.truthy(manifest_at and text_at and manifest_at < text_at)
        assert.truthy(missing_at and missing_at > manifest_at and missing_at < text_at)
        assert.truthy(parts.cache_prefix:find("- Marie de Cressay", 1, true))
        assert.is_nil(parts.cache_prefix:find("Marie waits.", 1, true))
        assert.truthy(parts.cache_variable:find("Marie waits.", 1, true))
        assert.truthy(prompt:find("shared given name", 1, true) or prompt:find("given name", 1, true))
    end)

    it("asks only for missing sheet fields", function()
        local RichFields = require("xray_rich_fields")
        local note = RichFields.missingSheetFieldsNote({
            characters = {
                { name = "Eliabel", gender = "Female", birth_date = "ABT 1275", quotes = { "Stay." }, occupation = "Lady", physical_traits = "tall", mental_traits = "proud", opinions = "loyal" },
                { name = "Guccio", gender = "Male" },
            },
        }, "Guccio rides to Neauphle. Eliabel waits.")
        assert.truthy(note:find("Guccio:", 1, true))
        assert.truthy(note:find("birth", 1, true))
        assert.is_nil(note:find("Eliabel:", 1, true))
        local instruction = AIHelper:chapterDeltaRichFieldsInstruction(false)
        assert.truthy(instruction:find("MISSING SHEET FIELDS", 1, true))
        assert.is_nil(instruction:find("every already-known person", 1, true))
    end)

    it("builds a short repair prompt for relations and the frieze", function()
        local prompt = AIHelper:buildCompanionRepairPrompt(
            "The Iron King", "Maurice Druon", "VI", "- Marie de Cressay", "Marie waits.",
            { relations = true, frieze = true }
        )
        assert.truthy(prompt:find("COMPANION REPAIR", 1, true))
        assert.truthy(prompt:find("Do not rewrite character", 1, true))
        assert.truthy(prompt:find("Marie waits.", 1, true))
        assert.truthy(prompt:find("relations", 1, true))
        assert.truthy(prompt:find("FRIEZE", 1, true))
    end)

    it("uses low Gemini thinking for extraction when no effort is set", function()
        local thinking = AIHelper:extractionThinkingConfig("gemini-3.8-flash")
        assert.are.equal("low", thinking.thinkingLevel)
        assert.is_false(thinking.includeThoughts)
        AIHelper.settings = {
            primary_ai = { provider = "gemini", model = "gemini-3.8-flash" },
            secondary_ai = { provider = "gemini", model = "gemini-3.5-flash-lite" },
        }
        AIHelper.providers.gemini.api_key = "test_key"
        local requests = AIHelper:buildComprehensiveRequest(nil, nil, nil, "extract", { extraction = true })
        assert.are.equal("gemini", requests[1].provider)
        local body = require("json").decode(requests[1].body)
        if body.generationConfig then
            assert.are.equal("low", body.generationConfig.thinkingConfig.thinkingLevel)
        end
    end)

    it("keeps an explicit reasoning effort", function()
        AIHelper.settings = {
            primary_ai = { provider = "gemini", model = "gemini-3.8-flash" },
            reasoning_effort = "high",
        }
        AIHelper.providers.gemini.api_key = "test_key"
        local requests = AIHelper:buildComprehensiveRequest(nil, nil, nil, "extract", { extraction = true })
        local body = require("json").decode(requests[1].body)
        if body.generationConfig then
            assert.are.equal("high", body.generationConfig.thinkingConfig.thinkingLevel)
        else
            assert.are.equal("high", AIHelper.settings.reasoning_effort)
        end
    end)

    it("reuses a stored Gemini cache and sends only the chapter text", function()
        local Cache = require("xray_gemini_cache")
        local path = "/tmp/xray_gemini_prompt_cache.json"
        local prefix = string.rep("manifest ", 2000)
        local key = Cache.hash("gemini-3.8-flash\nSYS\n" .. prefix)
        Cache.save(path, { key = key, name = "cachedContents/abc", expires_at = os.time() + 600 })
        local req = {
            provider = "gemini",
            model = "gemini-3.8-flash",
            headers = {},
            body = '{"generationConfig":{"temperature":0.2},"safetySettings":[]}',
            cache_prefix = prefix,
            cache_variable = "CHAPTER TEXT",
            cache_system = "SYS",
            cache_file = path,
        }
        local creates = 0
        Cache.prepare(req, function()
            creates = creates + 1
            return 500, ""
        end, function() end)
        assert.are.equal(0, creates)
        local body = require("json").decode(req.body)
        assert.are.equal("cachedContents/abc", body.cachedContent)
        assert.are.equal("CHAPTER TEXT", body.contents[1].parts[1].text)
        assert.is_nil(body.system_instruction)
        os.remove(path)
    end)
end)
