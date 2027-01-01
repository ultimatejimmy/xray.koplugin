require("spec/spec_helper")
local UIManager = require("ui/uimanager")
local Met, Sheet = require("xray_met_names"), require("xray_sheet")

-- The AI knows from history what somebody will be called one day
describe("names the story has not used yet", function()
    local plugin, karl, queue, folder, old_schedule, old_dir, looked
    local DataStorage = require("datastorage")
    local function found(text, page) return { matched_text = text, page = page, category = "character", entity_name = "Karl Holt", start_xp = text } end
    local function shown() return table.concat(plugin:namesMet(karl, karl.aliases), ", ") end
    local function run() while queue[1] do table.remove(queue, 1)() end end

    before_each(function()
        queue, looked = {}, {}
        old_schedule, old_dir = UIManager.scheduleIn, DataStorage.getSettingsDir
        UIManager.scheduleIn = function(_, _, work) table.insert(queue, work) end
        folder = os.tmpname():gsub("\\", "/") .. "_names"
        os.remove(folder)
        DataStorage.getSettingsDir = function() return folder end
        os.execute("mkdir -p " .. folder .. "/xray/text")
        karl = { name = "Karl Holt", aliases = { "the Fox", "Karl the Tall", "Karl V", "L’ami" } }
        local function fresh()
            return setmetatable({
                page = 50, getSpoilerPage = function(self) return self.page end,
                getCurrentChapterIndex = function(_, page) return math.floor(page / 20) end,
                getSeriesGraphContext = function() return { slug = "saga", book_index = 2 } end,
                earlierVolumes = function() return { { index = 1, path = "/one.epub" } } end,
                storedVolumeChapters = function() table.insert(looked, "one"); return { { text = "KARL THE TALL came in." } } end,
                currentBookChapters = function() table.insert(looked, "here"); return { { text = "He met «\194\160l'ami\194\160» at the gate." } } end,
                ai_helper = { settings = { spoiler_setting = "spoiler_free" } }, characters = { karl },
                entity_xp_matches = { found("THE FOX", 20), found("the Fox", 70), found("Karl V", 80) },
                ui = { document = { file = "/two.epub" } },
            }, { __index = Met })
        end
        plugin = fresh()
        plugin.again = fresh
    end)
    after_each(function()
        UIManager.scheduleIn, DataStorage.getSettingsDir = old_schedule, old_dir
        os.remove(folder .. "/xray/text/saga_names.lua")
    end)

    it("wait for their page, and for the texts to be read", function()
        assert.are.equal("the Fox", shown())
        run()
        assert.are.equal("the Fox, Karl the Tall, L’ami", shown())
        plugin.page = 80
        assert.are.equal("the Fox, Karl the Tall, Karl V, L’ami", shown())
        plugin.page = 15 -- back: only what an earlier volume said
        assert.are.equal("Karl the Tall", shown())
    end)

    it("are looked up once a chapter, and once for all in an earlier volume", function()
        shown(); shown(); run()
        assert.are.same({ "one", "here" }, looked)
        shown(); run()
        assert.are.equal(2, #looked)
        plugin.page = 65
        shown(); run()
        assert.are.same({ "one", "here", "here" }, looked)
        looked = {}
        plugin = plugin.again()
        assert.are.equal("the Fox, Karl the Tall", shown())
        run()
        assert.are.same({ "here" }, looked)
        -- a scan brings a new name
        table.insert(karl.aliases, "Old Karl")
        shown(); run()
        assert.are.same({ "here", "one", "here" }, looked)
    end)

    it("are remembered from this volume for the next one", function()
        shown(); run()
        plugin = plugin.again()
        plugin.entity_xp_matches = nil
        plugin.getSeriesGraphContext = function() return { slug = "saga", book_index = 3 } end
        plugin.storedVolumeChapters = function() end
        assert.are.equal("Karl the Tall, L’ami", shown())
    end)

    it("are noted with their chapter and their share of it", function()
        plugin.libraryPlace = function() return { chapter = 6, at = 0.5 } end
        plugin.currentBookChapters = function() return { { chapter_index = 5, text = "Nobody here. " }, { chapter_index = 6, text = "12345678 l'ami and more" } } end
        plugin.storedVolumeChapters = function() return { { chapter_index = 1, text = "x" }, { chapter_index = 3, text = "Karl the Tall. Karl the Tall." } } end
        shown(); run()
        assert.are.equal(3, math.floor(plugin._names_said.volumes[1]["karl the tall"]))
        assert.are.equal(false, plugin._names_said.volumes[1]["karl v"])
        local at = plugin._names_said.volumes[2]["l'ami"]
        assert.is_true(at > 6.1 and at < 6.3) -- half of the chapter was given: a third of it is a sixth of the whole
    end)

    it("are written for the website at a new chapter, whatever happens", function()
        local Library = require("xray_library")
        local names, keep, kept, done = Library.personNames, Library.keepNamesMet, 0, 0
        Library.personNames = function() return { { text = "Karl V" }, { text = "L’ami" } } end
        Library.keepNamesMet = function(_, volumes, upto) kept = kept + 1; assert.are.equal(2, upto); assert.truthy(volumes[2]["l'ami"]) end
        local ok, why = pcall(function()
            local function go() plugin:keepNamesMet(function() done = done + 1 end); run() end
            go(); go()
            assert.are.same({ "one", "here" }, looked)
            plugin.page = 65
            go()
            assert.are.same({ "one", "here", "here" }, looked)
            assert.are.equal(3, kept)
            Library.keepNamesMet = function() error("full") end
            go()
            assert.are.equal(4, done)
        end)
        Library.personNames, Library.keepNamesMet = names, keep
        if not ok then error(why, 0) end
    end)

    it("follow the page numbers of the present layout", function()
        plugin.livePagesOfMatches = function() return function(match) return match.page * 3 end end
        assert.are.equal("", shown())
    end)

    it("stay when the reader wrote them, or chose the whole book", function()
        karl.name_backup = { added = { "Karl V" } }
        assert.are.equal("the Fox, Karl V", shown())
        assert.are.equal("the Fox, Karl the Tall, Karl V", table.concat(plugin:namesMet(karl, karl.aliases, { "karl the tall" }), ", "))
        plugin.ai_helper.settings.spoiler_setting = "full_book"
        assert.are.equal(4, #plugin:namesMet(karl, karl.aliases))
    end)

    it("all show in a book that has no text", function()
        plugin.currentBookChapters = function() return { { text = "\n" } } end
        shown(); run()
        assert.are.equal(4, #plugin:namesMet(karl, karl.aliases))
    end)

    it("are whole words, in any script", function()
        assert.is_true(Met.saysName("The Count\194\160of Port, he said.", "the count of Port"))
        assert.is_true(Met.saysName("“Édric V”…", "édric v"))
        assert.is_false(Met.saysName("Edric VI spoke", "Edric V"))
        assert.is_false(Met.saysName("les Édrics", "Édric"))
        assert.is_false(Met.saysName("préÉdric", "Édric"))
        assert.is_true(Met.saysName("花子は弟の太郎を門で見た。", "太郎"))
        assert.is_false(Met.saysName("anything", ""))
    end)

    it("are left out of the sheet, not out of the entry", function()
        local value
        for _, field in ipairs(Sheet.fieldsFor(plugin, karl, "character")) do
            for _, text in pairs(field) do if type(text) == "string" and text:find("the Fox", 1, true) then value = text end end
        end
        assert.are.equal("the Fox", value)
        assert.are.equal(4, #karl.aliases)
    end)
end)
