require("spec/spec_helper")

local Sheet = require("xray_sheet")

describe("xray_sheet", function()
    local function field_value(fields, label)
        for _, field in ipairs(fields) do
            if field.label == label then return field.value end
        end
    end

    it("shows sex and companion fields copied from the series graph", function()
        local plugin = {
            loc = {
                t = function(_, key) return key end,
                getLanguage = function() return "fr" end,
            },
            loadOrCreateSeriesGraph = function()
                local person = {
                    name = "Eliabel de Cressay",
                    sex = "F",
                    quotes = { "Tout notre bien est dans nos serfs." },
                    opinions = "La noblesse ne protège pas de la famine.",
                    physical_traits = "Visage gris",
                    mental_traits = "Charitable",
                    first_mention = "Soit, nous allons bien le recevoir.",
                }
                local graph = { people = { I0029 = person } }
                local store = {
                    findPersonByName = function() return person end,
                    isPersonVisible = function() return true end,
                    resolvePersonAt = function(_, found) return found end,
                }
                return graph, { book_index = 4, chapter_index = 6 }, store
            end,
        }
        local fields = Sheet.fieldsFor(plugin, {
            name = "Eliabel de Cressay",
            graph_id = "I0029",
            gender = "Féminin",
            quotes = {},
        }, "character")
        assert.are.equal("Female", field_value(fields, "SEX"))
        assert.truthy(field_value(fields, "QUOTES"):find("Tout notre bien", 1, true))
        assert.are.equal("La noblesse ne protège pas de la famine.", field_value(fields, "OPINIONS"))
        assert.are.equal("Visage gris", field_value(fields, "PHYSICAL TRAITS"))
        assert.truthy(field_value(fields, "FIRST MENTION"):find("Soit, nous allons", 1, true))
    end)

    it("keeps the sheet header below the top edge and adds a close control", function()
        package.loaded["ui/widget/button"] = {
            new = function(_, args)
                args = args or {}
                args.callback = args.callback
                return args
            end,
        }
        local components = {}
        local closed = false
        Sheet.appendHeader(components, "Eliabel de Cressay", {
            width = 400,
            fs = 22,
            on_close = function() closed = true end,
        })
        assert.is_true(#components >= 2)
        assert.are.equal("VerticalSpan", components[1].type)
        assert.is_true((components[1].args and components[1].args.width or 0) >= 12)
        local row = components[2]
        assert.are.equal("HorizontalGroup", row.type)
        local close = row[3]
        assert.is_not_nil(close)
        assert.is_true((close.width or 0) >= 40)
        close.callback()
        assert.is_true(closed)
    end)
end)
