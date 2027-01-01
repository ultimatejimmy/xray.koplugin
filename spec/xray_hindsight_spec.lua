require("spec/spec_helper")
local Evidence, Hindsight = require("xray_evidence"), require("xray_hindsight")

-- The AI knows how the lives of real people went on
describe("what the chapter cannot have told", function()
    local index = Evidence.index("[PAGE 3] In May 1410 young Edric, the duke's second son, rode in. “The Fox!” they cried. He had sworn to be back before 1412.")
    local function clean(person, field, extra)
        local delta = { timeline_event = { date = "1410-05-02" } }
        delta[field or "new_characters"] = { person }
        for key, value in pairs(extra or {}) do delta[key] = value end
        local said = {}
        local count = Hindsight.clean(delta, index, function(what, why) said[#said + 1] = what .. ": " .. why end)
        return person, count, table.concat(said, "\n")
    end

    it("keeps only other names that are printed in it", function()
        for _, field in ipairs({ "new_characters", "character_state_updates", "character_profiles" }) do
            local edric, count, said = clean({ name = "Edric", aliases = { "the Fox", "Edric IV", "Edric the Lame", "young Edric" } }, field)
            assert.are.same({ "the Fox", "young Edric" }, edric.aliases)
            assert.are.equal(2, count)
            assert.is_nil(said:find("Lame", 1, true)) -- the log must not spoil either
        end
    end)

    it("allows case endings, not another number", function()
        local russian = Evidence.index("Она увидела Марию Ковалеву у ворот.")
        assert.is_true(Evidence.printed(russian, "Мария Ковалева"))
        assert.is_false(Evidence.printed(russian, "Мария Петрова"))
        local kings = Evidence.index("Then Edric IV spoke.")
        assert.is_true(Evidence.printed(kings, "Edric IV"))
        assert.is_false(Evidence.printed(kings, "Edric I"))
        assert.is_false(Evidence.printed(kings, "Edric V"))
        assert.is_true(Evidence.printed(Evidence.index("花子は弟の太郎を門で見た。"), "太郎"))
        assert.is_false(Evidence.printed(kings, ""))
    end)

    it("leaves out a death it does not tell", function()
        assert.is_nil(clean({ name = "Edric", status = "alive", death = { date = "1422", place = "Port" } }).death)
        assert.is_nil(clean({ name = "Edric", death_date = "1422" }).death_date)
        assert.is_nil(clean({ name = "Edric", death_place = "Port" }).death_place)
        assert.are.equal("1422", clean({ name = "Edric", status = "deceased", death_date = "1422" }).death_date)
        assert.are.equal("1412", clean({ name = "Edric", death = { date = "1412" } }).death.date)
    end)

    it("leaves out the sentences that name a year to come", function()
        local edric = clean({ name = "Edric", role = "King from 1415 to 1422",
            description = "The duke's second son. He reigns from 1415. He has sworn to be back before 1412.", evidence = "crowned in 1415" })
        assert.are.equal("The duke's second son. He has sworn to be back before 1412.", edric.description)
        assert.is_nil(edric.role)
        assert.are.equal("crowned in 1415", edric.evidence)
        assert.are.equal("A rider.", clean({ name = "Edric", description = "A rider (1390-1422)." }).description)
        assert.are.equal("Born in 1390, owes 2000 crowns.", clean({ name = "Edric", description = "Born in 1390, owes 2000 crowns." }).description)
        assert.are.equal("Allies.", clean({ from = "Edric", to = "Nora", note = "Allies. They marry in 1416." }, "relations").note)
    end)

    it("leaves texts alone when the chapter has no date", function()
        local text = "He reigns from 1415."
        assert.are.equal(text, clean({ name = "Edric", description = text }, nil, { timeline_event = { event = "He rides in." } }).description)
        assert.are.equal(0, Hindsight.clean({}, index))
    end)
end)

describe("the instructions of a scan", function()
    it("ask for nothing from outside the chapter, once in the rules and once before the text", function()
        local AIHelper = require("xray_aihelper")
        local text = AIHelper:noHindsightInstruction(false)
        assert.truthy(text:find("letter for letter", 1, true))
        assert.truthy(AIHelper:noHindsightInstruction(true):find("the chapter being analyzed", 1, true))
        local prompt = AIHelper:buildChapterDeltaPrompt("T", "A", "One", "None", "THE TEXT OF THE CHAPTER", "")
        assert.truthy(prompt:find("YOU KNOW WHAT COMES NEXT", 1, true))
        local reminder, chapter = prompt:find("Reminder: write only", 1, true), prompt:find("THE TEXT OF THE CHAPTER", 1, true)
        assert.truthy(reminder and chapter and reminder < chapter)
    end)
end)
