require("spec/spec_helper")

describe("categories of terms", function()
    local Category = require("xray_term_category")
    local Sheet = require("xray_sheet")
    local french = { t = function(_, key) return ({ term_category_organization = "Organisation", term_category_measure = "Monnaie ou mesure",
        term_category_lore = "Histoire et traditions", label_category = "CATÉGORIE" })[key] or key end }

    local function plugin(terms, more)
        local one = { loc = french, terms = terms, book_data = {}, log = function() end, ui = { document = { file = "/book.epub" } } }
        for k, v in pairs(more or {}) do one[k] = v end
        return one
    end

    it("shows them in the reader's language, whatever the AI wrote", function()
        local p = plugin({})
        assert.are.equal("Organisation", Category.shown(p, { name = "Guild", category = "Organization" }))
        assert.are.equal("Monnaie ou mesure", Category.shown(p, { name = "Verge", category = "measure" }))
        assert.are.equal("Histoire et traditions", Category.shown(p, { name = "Verge", category = "Lore" }))
        assert.are.equal("Expression locale", Category.shown(p, { name = "Verge", category = "Expression locale" }))
        assert.is_nil(Category.shown(p, { name = "Verge" }))
        assert.are.equal("Animal or creature", Category.shown(nil, { name = "Hound", category = "Créature" }))
        local fields = Sheet.fieldsFor(p, { name = "Guild", category = "Organization", definition = "Traders." }, "term")
        assert.are.equal("CATÉGORIE", fields[1].label)
        assert.are.equal("Organisation", fields[1].value)
    end)

    it("asks about terms without a category, or called Lore, and only once", function()
        local asked, saved = {}, 0
        local terms = { { name = "Verge", category = "Lore", definition = "A measure of length." }, { name = "Guild", category = "Organization", definition = "Traders." },
            { name = "Mint", definition = "Where coins are made." }, { name = "Fog", definition = "Mist." }, { name = "Empty" } }
        local p = plugin(terms, {
            ai_helper = { askInBackground = function(_, prompt, _, pause)
                asked[#asked + 1] = prompt
                pause()
                return { term_categories = { ["1"] = "measure", ["2"] = "Organization", ["3"] = "weather" } }
            end },
            cache_manager = { asyncSaveCache = function() saved = saved + 1 end },
        })
        local UIManager = require("ui/uimanager")
        local before = UIManager.scheduleIn
        UIManager.scheduleIn = function(_, _, work) work() end
        assert.is_true(Category.sortInBackground(p))
        assert.is_false(Category.sortInBackground(p))
        UIManager.scheduleIn = before
        assert.are.equal(1, #asked)
        assert.are.equal(1, saved)
        assert.is_truthy(asked[1]:find("1. Verge: A measure of length.", 1, true))
        assert.is_nil(asked[1]:find("Guild", 1, true))
        assert.are.equal("Monnaie ou mesure", Category.shown(p, terms[1]))
        assert.are.equal("Organisation", Category.shown(p, terms[3]))
        assert.is_nil(Category.shown(p, terms[4]))
        assert.is_nil(terms[1].conversion)
        assert.are.equal("Lore", terms[1].category) -- what the scan wrote is left alone
    end)

    it("changes nothing when the request fails, and stops there", function()
        local count = 0
        local p = plugin({ { name = "Mint", definition = "Coins." } }, { ai_helper = { askInBackground = function() count = count + 1 return nil, "error_api", "HTTP 401" end } })
        assert.is_true(Category.sortInBackground(p))
        assert.are.equal(1, count)
        assert.is_nil(p.book_data.term_categories)
        assert.is_nil(p._sorting_terms)
        assert.are.equal(1, #Category.unsorted(p))
    end)

    it("does not underline a word joined to another by a hyphen", function()
        local Scanner = require("xray_entityscanner")
        local function found(text, word, name)
            local first = text:find(word, 1, true)
            local function at(xp) return tonumber(xp:match("(%d+)$")) end
            local doc = {
                findAllText = function(_, pattern) return pattern:find(word, 1, true)
                    and { { start = "/p." .. (first - 1), ["end"] = "/p." .. (first - 1 + #word), matched_text = word } } or {} end,
                getTextFromXPointers = function(_, from, to) return text:sub(at(from) + 1, at(to)) end,
                getNextVisibleChar = function(_, xp) return at(xp) < #text and "/p." .. (at(xp) + 1) or nil end,
                getPageFromXPointer = function() return 1 end,
            }
            local p = setmetatable({ ui = { document = doc }, characters = {}, historical_figures = {}, locations = {},
                terms = { { name = name, definition = "x" } } }, { __index = Scanner })
            return #p:_computeEntityMatches({}, {})
        end
        assert.are.equal(1, found("il avait un bas noir", "bas", "Bas"))
        assert.are.equal(0, found("on eût dit que là-bas, au bout", "bas", "Bas"))
        assert.are.equal(0, found("sur le bas-côté du chemin", "bas", "Bas"))
        assert.are.equal(1, found("à une demi-verge de front", "verge", "Verge"))
        assert.are.equal(1, found("cette verge-là est courte", "verge", "Verge"))
    end)

    it("asks for one entry for each meaning, in scans and in the search for duplicates", function()
        local ai = setmetatable({ prompts = dofile("xray.koplugin/prompts/en.lua") }, { __index = require("xray_aihelper") })
        local rule = ai:termIdentityInstruction()
        for _, prompt in ipairs({ (ai:buildChapterDeltaPrompt("T", "A", "One", "", "Text.", "")), (ai:buildBatchChapterDeltaPrompt("T", "A", { { title = "One", text = "Text." } }, "", "")) }) do
            assert.is_truthy(prompt:find(rule, 1, true))
        end
        assert.is_truthy(ai:duplicatesPrompt("T", "A", { { name = "Verge" }, { name = "Mint" } }, "terms", 10):find("Members of one system", 1, true))
    end)

    it("keeps the answer as it came", function()
        local AIHelper = require("xray_aihelper")
        local answer = { term_categories = { ["1"] = "measure" } }
        assert.are.equal(answer, AIHelper:validateAndCleanData(answer))
    end)

    it("is asked for in each chapter scan, in every language", function()
        for _, lang in ipairs({ "en", "fr", "de", "zh_CN" }) do
            local file = io.open("xray.koplugin/prompts/" .. lang .. ".lua", "rb")
            local text = file:read("*a")
            file:close()
            local with = 0
            for block in text:gmatch('"new_terms": %[(.-)%]') do if block:find('"category"', 1, true) then with = with + 1 end end
            assert.are.equal(2, with, lang)
        end
    end)
end)
