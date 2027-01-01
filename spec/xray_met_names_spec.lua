require("spec/spec_helper")
local Met, Sheet = require("xray_met_names"), require("xray_sheet")

-- The AI knows from history what somebody will be called one day
describe("names the book has not used yet", function()
    local plugin, karl, folder, old_settings
    local function found(text, page) return { matched_text = text, page = page, category = "character", entity_name = "Karl Holt", start_xp = text } end
    local function shown() return table.concat(plugin:namesMet(karl, karl.aliases), ", ") end

    before_each(function()
        karl = { name = "Karl Holt", aliases = { "the Fox", "Karl the Tall", "Karl V", "L’ami" } }
        plugin = setmetatable({
            page = 50, getSpoilerPage = function(self) return self.page end,
            ai_helper = { settings = { spoiler_setting = "spoiler_free" } },
            entity_xp_matches = { found("THE FOX", 20), found("the Fox", 70), found("Karl the Tall", 80), found("l'ami", 10) },
            _earlier_names = { path = "/two.epub", words = {} },
            ui = { document = { file = "/two.epub" } },
        }, { __index = Met })
    end)

    it("wait for their page", function()
        assert.are.equal("the Fox, L’ami", shown())
        plugin.page = 80
        assert.are.equal("the Fox, Karl the Tall, L’ami", shown())
        plugin.page = 15
        assert.are.equal("L’ami", shown())
    end)

    it("follow the page numbers of the present layout", function()
        plugin.livePagesOfMatches = function() return function(match) return match.page * 2 end end
        assert.are.equal("the Fox, L’ami", shown())
        plugin.page = 30
        assert.are.equal("L’ami", shown())
    end)

    it("are known from an earlier volume", function()
        plugin._earlier_names.words["karl the tall"] = true
        assert.are.equal("the Fox, Karl the Tall, L’ami", shown())
    end)

    it("are known inside a longer name, as whole words", function()
        karl.aliases = { "Fox", "Fo" }
        assert.are.equal("Fox", shown())
    end)

    it("stay when the reader wrote them, or chose the whole book", function()
        karl.name_backup = { added = { "Karl V" } }
        assert.are.equal("the Fox, Karl V, L’ami", shown())
        assert.are.equal("the Fox, Karl the Tall, Karl V, L’ami", table.concat(plugin:namesMet(karl, karl.aliases, { "karl the tall" }), ", "))
        karl.name_backup = nil
        plugin.ai_helper.settings.spoiler_setting = "full_book"
        assert.are.equal(4, #plugin:namesMet(karl, karl.aliases))
    end)

    it("all show when the text was never searched, and wait while the answer is being read", function()
        plugin.entity_xp_matches = nil
        assert.are.equal(4, #plugin:namesMet(karl, karl.aliases))
        local file = os.tmpname()
        local f = io.open(file, "w"); f:write("x"); f:close()
        plugin._getEntityCachePath = function() return file end
        assert.are.equal("", shown())
        os.remove(file)
        plugin.ai_helper.settings.entity_cat_characters = false
        assert.are.equal(4, #plugin:namesMet(karl, karl.aliases))
    end)

    it("are left out of the sheet, not out of the entry", function()
        local function aliases()
            for _, field in ipairs(Sheet.fieldsFor(plugin, karl, "character")) do
                for _, value in pairs(field) do if type(value) == "string" and value:find("the Fox", 1, true) then return value end end
            end
        end
        assert.are.equal("the Fox · L’ami", aliases())
        assert.are.equal(4, #karl.aliases)
    end)
end)
