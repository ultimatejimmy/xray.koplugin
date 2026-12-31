require("spec/spec_helper")

describe("entries named in a text", function()
    local Named = require("xray_named_entries")
    local Fetch = require("xray_fetch")
    local text = "Anna Reed poussa la porte. « Où est Cole ? » dit-elle. Le Comte ne répondit pas ; l’auberge d’Élan était vide."

    it("sees whole names, aliases, and one telling word of a name", function()
        local names = Named.namer(text)
        assert.is_true(names({ name = "Anna Reed" }, true))
        assert.is_true(names({ name = "Mark Cole" }, true))
        assert.is_false(names({ name = "Mark Cole" }, false)) -- for terms, the whole name only
        assert.is_true(names({ name = "The inn", aliases = { "auberge d'Élan" } }, true))
        assert.is_true(names({ name = "Porte" }, false))
    end)

    it("does not take a title, a part of a word or an everyday word for a name", function()
        local names = Named.namer(text)
        assert.is_false(names({ name = "Comte de Brest" }, true))
        assert.is_false(names({ name = "Ann" }, true))
        assert.is_false(names({ name = "Porte Brune" }, true)) -- "porte" is written small
        assert.is_false(names({ name = "" }, true))
        assert.is_false(names({}, true))
    end)

    it("works in other scripts", function()
        assert.is_true(Named.namer("Анна Рид открыла дверь.")({ name = "Анна Рид" }, true))
        assert.is_true(Named.namer("昨日、田中太郎は来た。")({ name = "田中太郎" }, true))
        assert.is_false(Named.namer("昨日、田中太郎は来た。")({ name = "山田花子" }, true))
    end)

    it("gives the sheet line of the named ones and the bare name of all the others", function()
        local plugin = setmetatable({ characters = { { name = "Anna Reed", role = "Innkeeper", aliases = { "Annie" } }, { name = "Tom Hale", role = "Smith", aliases = { "Tommy" } } },
            locations = { { name = "Brest" } }, terms = { { name = "Verge", aliases = { "Verges" } } } }, { __index = Fetch })
        local long, short = plugin:buildCompactEntityManifest(), plugin:buildCompactEntityManifest(nil, text)
        assert.is_truthy(long:find("Smith", 1, true))
        assert.is_nil(long:find("by name only", 1, true))
        assert.is_truthy(short:find("Innkeeper", 1, true))
        assert.is_nil(short:find("Smith", 1, true))
        for _, name in ipairs({ "Tom Hale", "Brest", "Verge" }) do assert.is_truthy(short:find("by name only: " .. name, 1, true), name) end
    end)

end)
