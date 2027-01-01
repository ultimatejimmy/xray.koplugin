require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")

describe("the cases both programs must pass", function()
    if not SQ3.available then skip("all of them", "no SQLite library on this computer") return end
    it("are what the plugin answers today: run tools/make_model_cases.lua when a rule changes on purpose", function()
        local Cases = dofile("tools/make_model_cases.lua")
        for name, expected in pairs({ [Cases.FILE] = Cases.text(), [Cases.SCHEMA_FILE] = Cases.schema() }) do
            local file = io.open(name, "rb")
            assert.is_not_nil(file)
            local text = file:read("*a"):gsub("\r\n", "\n")
            file:close()
            assert.is_true(text == expected)
        end
    end)
end)
