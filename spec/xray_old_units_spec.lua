require("spec/spec_helper")

describe("old units and money", function()
    local Old = require("xray_old_units")
    local Units = require("xray_units")

    local function read(text, year, asked)
        local out = {}
        for _, found in ipairs(Old.detect(text, { year = year, asked = asked })) do out[#out + 1] = found.original .. " = " .. found.converted end
        return table.concat(out, " | ")
    end

    it("reads numbers as they are written in French", function()
        for text, value in pairs({ ["quatre-vingts"] = 80, ["quatre-vingt-dix-sept"] = 97, ["soixante-quinze"] = 75, ["cent cinquante"] = 150,
            ["deux mille six cents"] = 2600, ["deux cent mille"] = 200000, ["cent quatre-vingts"] = 180, ["10.000"] = 10000,
            ["1 642 649"] = 1642649, ["trois quarts"] = 0.75, ["une demi"] = 0.5, ["trois et demi"] = 3.5, ["une centaine"] = 100 }) do
            local words = {}
            for word in text:gmatch("[^%s%-]+") do words[#words + 1] = word end
            assert.are.equal(value, (Old.readNumber(words)), text)
        end
        assert.are.same({ 10000, 12000 }, { Old.readNumber({ "dix", "à", "douze", "mille" }) })
        assert.are.same({ 3000, 6000 }, { Old.readNumber({ "quelques", "milliers" }) })
        assert.is_nil(Old.readNumber({ "de" }))
    end)

    it("gives distances and measures", function()
        assert.are.equal("dix lieues = ≈ 40 km", read("Le manoir est à dix lieues de la ville.", 1320))
        assert.are.equal("une demi-lieue = ≈ 2 km", read("Encore une demi-lieue, dit-il.", 1320))
        assert.are.equal("Une lieue et demie = ≈ 6 km", read("Une lieue et demie de galop.", 1320))
        assert.are.equal("cent toises = 195 m", read("On s’arrêta à cent toises de là.", 1320))
        assert.are.equal("trente pieds = 9,74 m", read("La tour avait trente pieds de haut.", 1320))
        assert.are.equal("huit aunes = 9,5 m", read("Elle acheta huit aunes de drap.", 1320))
        assert.are.equal("un setier = ≈ 7,5 l", read("Il but un setier de vin.", 1320))
        assert.are.equal("cinq marcs = 1,22 kg", read("Une coupe de cinq marcs d’argent.", 1320))
    end)

    it("leaves alone what only looks like a measure", function()
        for _, text in ipairs({ "Il se leva sur ses deux pieds.", "Il n’a pas fait deux pas.", "Trois hommes sous la tente, cinq sous le chêne.",
            "Elle ouvrit un livre de comptes.", "Il avait lu trois livres dans l’année.", "Une armée de cent mille hommes.", "En 1296 sous le roi." }) do
            assert.are.equal("", read(text, 1320), text)
        end
    end)

    it("tells a weight from a sum", function()
        assert.are.equal("vingt livres = 9,79 kg", read("Elle avait maigri de vingt livres.", 1320))
        assert.are.equal("une livre = 490 g", read("Il acheta une livre de châtaignes.", 1320))
        assert.truthy(read("Il lui devait vingt livres.", 1320):find("salaire d'artisan", 1, true))
    end)

    it("says what a sum was in a craftsman's wages, and that it is an order of magnitude", function()
        local found = Old.detect("Il offrit dix à douze mille livres à son oncle.", { year = 1316 })[1]
        assert.are.equal("dix à douze mille livres", found.original)
        assert.are.equal("≈ 430–520 ans de salaire d'artisan · ≈ 12–14 millions € en salaires d'aujourd'hui", found.converted)
        assert.truthy(found.detail:find("Ordre de grandeur", 1, true))
        assert.are.equal("cent livres = ≈ 4,3 ans de salaire d'artisan · ≈ 120 000 € en salaires d'aujourd'hui", read("Il paya cent livres.", 1316))
        -- The same sum is worth much less three centuries later
        assert.are.equal("cent livres = ≈ 7,4 mois de salaire d'artisan · ≈ 17 000 € en salaires d'aujourd'hui", read("Il paya cent livres.", 1610))
        assert.are.equal("≈ 5 heures de salaire d'artisan · ≈ 59 € en salaires d'aujourd'hui", Old.detect("Il paya un sou d’argent.", { year = 1316 })[1].converted)
    end)

    it("says nothing of a sum when the time of the story is not known", function()
        assert.are.equal("", read("Il paya dix mille livres."))
        assert.are.equal("", read("Il paya dix mille livres.", 1950))
        assert.are.equal("none", Old.fingerprint(nil):match(":(.*)$"))
        assert.are.equal(Old.fingerprint(1316), Old.fingerprint(1319)) -- the book is not searched again for each chapter
    end)

    it("answers a selection through the converter, in French only", function()
        local found = Units.detectMeasurements("dix à douze mille livres", "to_metric", nil, "fr", { year = 1316, asked = true })
        assert.are.equal(1, #found)
        assert.are.equal("money", found[1].category)
        assert.are.equal(1, #Units.detectMeasurements("deux livres", "to_metric", nil, "fr", { year = 1316, asked = true }))
        assert.are.equal(0, #Units.detectMeasurements("deux livres", "to_metric", { money = false, weight = true }, "fr", { year = 1316, asked = true }))
        assert.is_false(Old.supports("en"))
        for _, alias in ipairs(Units.getScanAliases("to_metric", nil, "fr")) do assert.are_not.equal("mille", alias) end
    end)

    it("finds them in a book and starts at the number", function()
        local Scanner = require("xray_unitscanner")
        local asked = {}
        local text = "Combien ? De dix à douze mille livres, dit-il"
        local first, last = text:find("livres", 1, true)
        local doc = { findAllText = function(_, pattern)
                asked[#asked + 1] = pattern
                if not pattern:find("livres", 1, true) then return {} end
                return { { start = "/p." .. first, ["end"] = "/p." .. last, prev_text = text:sub(1, first - 2), matched_text = "livres", next_text = ", dit-il" } }
            end,
            getPrevVisibleWordStart = function(_, xp)
                local at = tonumber(xp:match("%d+$")) - 2
                while at > 1 and text:sub(at - 1, at - 1) ~= " " do at = at - 1 end
                return "/p." .. at
            end,
            getTextFromXPointers = function(_, from, to)
                to = tonumber(to:match("%d+$"))
                return text:sub(tonumber(from:match("%d+$")), to == last and last or to - 1)
            end, getPageFromXPointer = function() return 12 end }
        local plugin = setmetatable({ ui = { document = doc }, book_data = { chapter_narratives = { { start = "1316-07-15" } } } }, { __index = Scanner })
        local found = plugin:_findOldUnits({})
        assert.are.equal(1, #found)
        assert.are.equal("/p." .. text:find("dix", 1, true), found[1].start_xp)
        assert.are.equal("dix à douze mille livres", found[1].original)
        assert.are.equal(12, found[1].page)
        -- A plain list of words: KOReader's search gives up on anything cleverer
        for _, pattern in ipairs(asked) do
            assert.is_nil(pattern:find("[%+%*]"))
            assert.is_nil(pattern:find("(?", 1, true))
        end
    end)

    it("leaves printed codes alone, and reads a range with a dash", function()
        assert.are.equal("", read("ISBN 2-100-20300-1 livre premier", 1316))
        assert.are.equal("", read("Il paya 2-100-20300-100 livres", 1316))
        assert.are.equal(read("Il paya 100 à 120 livres", 1316):match("≈.*"), read("Il paya 100-120 livres", 1316):match("≈.*"))
        assert.is_truthy(read("Il paya 100-120 livres", 1316):find("≈", 1, true))
    end)

    it("leaves alone the end of a longer word", function()
        local Scanner = require("xray_unitscanner")
        for _, case in ipairs({ { "Il compta dix massous", "sous", 0 }, { "Il compta dix ésous", "sous", 0 }, { "Il compta dix sous", "sous", 1 } }) do
            local text, unit = case[1], case[2]
            local first = #text - #unit + 1
            local doc = { findAllText = function(_, pattern)
                    if not pattern:find("|sous", 1, true) then return {} end
                    return { { start = "/p." .. first, ["end"] = "/p." .. (#text + 1), prev_text = text:sub(1, first - 1):gsub("%s+$", ""), matched_text = unit, next_text = "" } }
                end,
                getPrevVisibleWordStart = function() return nil end,
                getTextFromXPointers = function(_, from, to) return text:sub(tonumber(from:match("%d+$")), tonumber(to:match("%d+$")) - 1) end,
                getPageFromXPointer = function() return 1 end }
            local plugin = setmetatable({ ui = { document = doc }, book_data = { chapter_narratives = { { start = "1316-07-15" } } } }, { __index = Scanner })
            assert.are.equal(case[3], #plugin:_findOldUnits({}), text)
        end
    end)

    it("adds the measure to the sheet of a term that is also a unit", function()
        local Scanner, Entities, Sheet = require("xray_unitscanner"), require("xray_entityscanner"), require("xray_sheet")
        local shown
        local plugin = setmetatable({
            ai_helper = { settings = { entity_footnotes_enabled = true } },
            unit_conversion_boxes = { { x = 0, y = 0, w = 100, h = 20, original = "vingt livres", converted = "≈ 10 mois · ≈ 24 000 €" } },
            entity_boxes = { { x = 60, y = 0, w = 40, h = 20, entity_name = "Livre", category = "term" },
                { x = 200, y = 0, w = 40, h = 20, entity_name = "Livre", category = "term" } },
            showEntityFootnote = function(_, box) shown = box end,
        }, { __index = function(_, key) return Scanner[key] or Entities[key] end })
        local UIManager = require("ui/uimanager")
        local before = UIManager.scheduleIn
        UIManager.scheduleIn = function(_, _, work) work() end
        assert.is_true(plugin:_handleEntityTap({ pos = { x = 80, y = 10 } }))
        assert.are.equal("vingt livres\n≈ 10 mois\n≈ 24 000 €", shown.conversion)
        assert.is_nil(plugin.entity_boxes[1].conversion)
        assert.is_true(plugin:_handleEntityTap({ pos = { x = 220, y = 10 } }))
        UIManager.scheduleIn = before
        assert.is_nil(shown.conversion)

        local first = Sheet.fieldsFor(nil, { name = "Livre", definition = "Une monnaie.", conversion = "vingt livres\n≈ 10 mois" }, "term")[1]
        assert.are.equal("IN THIS PASSAGE", first.label)
        assert.are.equal("vingt livres\n≈ 10 mois", first.value)
    end)

    it("looks for French words only in a French book", function()
        local seen = {}
        for _, alias in ipairs(Units.getScanAliases("to_metric", nil, "fr")) do seen[alias] = true end
        assert.is_true(seen["milles"] and seen["acres"])
        for _, word in ipairs({ "cale", "f", "un quart", "quart", "cal", "stop", "foot", "mila", "livres" }) do assert.is_nil(seen[word], word) end
        assert.is_true(#Units.getScanAliases("to_metric", nil, "de") > 100) -- other languages as before
    end)
end)
