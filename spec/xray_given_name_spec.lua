require("spec/spec_helper")

local Scanner = require("xray_entityscanner")

describe("bare given names", function()
    local function plugin_with(characters)
        local plugin = {
            characters = characters,
            historical_figures = {},
            locations = {},
            terms = {},
            ai_helper = { settings = {} },
            getCurrentChapterIndex = function() return 6 end,
            titleForNarrativeChapter = function() return "VI DE NEAUPHLE À SAINT-MARCEL" end,
            getChapterPageBounds = function() return 72, 90 end,
            isEntityVisibleAtCurrentPosition = function() return true end,
        }
        for name, fn in pairs(Scanner) do
            if type(fn) == "function" then plugin[name] = fn end
        end
        return plugin
    end

    it("drops a one-word alias only when another person could claim it", function()
        local Fetch = require("xray_fetch")
        local plugin = { characters = {
            { name = "Hugues de Bouville", aliases = { "Bouville", "Messire de Bouville" } },
            { name = "Madame de Bouville", aliases = {} },
            { name = "Robert d'Artois", aliases = { "D'Artois" } },
            { name = "Comtesse d’Artois" },
            { name = "Dame Eudeline", aliases = { "Eudeline" } },
            { name = "Eudeline la petite", aliases = { "Petite" } },
        } }
        for k, v in pairs(Fetch) do plugin[k] = v end
        plugin:stripHomonymAliasesFromCharacters()
        assert.are.equal("Bouville,Messire de Bouville", table.concat(plugin.characters[1].aliases, ","))
        assert.are.equal(0, #plugin.characters[3].aliases)
        assert.are.equal(0, #plugin.characters[5].aliases)
        assert.are.equal("Petite", plugin.characters[6].aliases[1])
    end)

    it("takes the given name from a particle name and from a titled alias", function()
        local from_particle = Scanner._derivePersonSubNames("Eliabel de Cressay")
        assert.are.equal("Eliabel", from_particle[1])
        assert.is_nil(from_particle[2])
        local from_title = Scanner._derivePersonSubNames("Dame Eliabel")
        assert.are.equal("Eliabel", from_title[1])
    end)

    it("takes neither the title nor the place from a titled name", function()
        assert.are.same({ "Jeanne" }, Scanner._derivePersonSubNames("Princesse Jeanne"))
        assert.are.same({}, Scanner._derivePersonSubNames("Comte de Clairval"))
        assert.are.same({ "Marie" }, Scanner._derivePersonSubNames("Reine Marie de Clairval"))
        assert.are.same({}, Scanner._derivePersonSubNames("Évêque de Clairval"))
    end)

    it("still scans a given name shared by two people", function()
        local plugin = plugin_with({
            { name = "Marie de Cressay", aliases = { "Damoiselle de Cressay" } },
            { name = "Marie de Hongrie", aliases = { "Reine Marie" } },
        })
        local terms, lookup = Scanner._collectEntityTerms(plugin, {})
        local found = false
        for _, term in ipairs(terms) do
            if term == "Marie" then found = true end
        end
        assert.is_true(found)
        assert.is_true(lookup.marie.ambiguous)
        local eliabel = plugin_with({
            { name = "Eliabel de Cressay", aliases = { "Dame Eliabel" } },
        })
        local eliabel_terms, eliabel_lookup = Scanner._collectEntityTerms(eliabel, {})
        local has_eliabel = false
        for _, term in ipairs(eliabel_terms) do
            if term == "Eliabel" then has_eliabel = true end
        end
        assert.is_true(has_eliabel)
        assert.are.equal("Eliabel de Cressay", eliabel_lookup.eliabel.canonical)
    end)

    it("assigns a shared given name to the person who appears in this chapter", function()
        local cressay = {
            name = "Marie de Cressay",
            states = {{ chapter_title = "VI DE NEAUPHLE À SAINT-MARCEL", page_hint = 87 }},
        }
        local hongrie = {
            name = "Marie de Hongrie",
            aliases = { "Reine Marie" },
            history = {{ chapter = "VI LA CHASSE AUX CARDINAUX", page = 184 }},
        }
        local plugin = plugin_with({ cressay, hongrie })
        local owner, ambiguous = plugin:resolveBarePersonMatch("Marie", 87, "xp-marie")
        assert.is_false(ambiguous)
        assert.are.equal("Marie de Cressay", owner.name)
    end)

    it("keeps a shared given name ambiguous when both people appear in the chapter", function()
        local plugin = plugin_with({
            { name = "Marie de Cressay", states = {{ chapter_title = "VI DE NEAUPHLE À SAINT-MARCEL", page_hint = 80 }} },
            { name = "Marie de Hongrie", states = {{ chapter_title = "VI DE NEAUPHLE À SAINT-MARCEL", page_hint = 84 }} },
        })
        local owner, ambiguous = plugin:resolveBarePersonMatch("Marie", 87, "xp-marie")
        assert.is_nil(owner)
        assert.is_true(ambiguous)
    end)

    it("reuses a saved choice for the same occurrence", function()
        local chosen = { name = "Marie de Cressay" }
        local plugin = plugin_with({
            chosen,
            { name = "Marie de Hongrie", states = {{ chapter_title = "VI DE NEAUPHLE À SAINT-MARCEL", page_hint = 84 }} },
        })
        plugin.mentionBindingFor = function(_, text, opts)
            if text == "Marie" and opts.start_xp == "xp-marie" then
                return { item = chosen, item_type = "character" }
            end
        end
        local owner, ambiguous = plugin:resolveBarePersonMatch("Marie", 87, "xp-marie")
        assert.is_false(ambiguous)
        assert.are.equal("Marie de Cressay", owner.name)
    end)
end)
