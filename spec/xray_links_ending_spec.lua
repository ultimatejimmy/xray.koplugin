require("spec/spec_helper")
local SeriesGraph, Text = require("xray_series_graph"), require("xray_relation_text")

-- A link the story breaks: the old word goes at the place of the break, and is still there before it.
describe("links that end", function()
    local store, graph
    local function gate(chapter) return { book_index = 1, chapter_index = chapter } end
    local function at(chapter) return { book_index = 1, chapter_index = chapter, page = 1 } end
    local function say(chapter, item)
        item.kind, item.type, item.visible_from = item.kind or "ASSO", item.type or "asso", gate(chapter)
        item.from, item.to = item.from or "Anna Reed", item.to or "Tom Cole"
        store:mergeAnalyzedRelations(graph, { relations = { item } }, { book_index = 1, chapter_index = chapter, language = "en" })
    end
    -- What A is to B, and B to A, on the screen
    local function shown(chapter, graph_)
        local out = {}
        for _, asso in ipairs(store:snapshotAt(graph_ or graph, at(chapter)).associations) do
            out[asso.from] = asso.rela
            out[asso.to] = out[asso.to] or asso.to_role
        end
        return out.I1, out.I2
    end
    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("saga_ending")
        graph.pair_language = "en"
        graph.people = {
            I1 = { id = "I1", name = "Anna Reed", aliases = {}, sex = "F", visible_from = gate(1) },
            I2 = { id = "I2", name = "Tom Cole", aliases = {}, sex = "M", visible_from = gate(1) },
        }
        graph.next_indi = 3
    end)

    it("lose the old word where it ends, on both sides", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(7, { from_role = "traitor", to_role = "victim", ends = { "ally" } })
        local a, b = shown(6)
        assert.are.equal("ally", a:lower())
        assert.are.equal("ally", (b or a):lower())
        a, b = shown(7)
        assert.are.equal("traitor", a)
        assert.are.equal("victim", b)
    end)

    it("do not lose what the break leaves standing, nor a family tie", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(3, { from_role = "creditor", to_role = "debtor" })
        say(4, { from_role = "cousin", to_role = "cousin" })
        say(7, { from_role = "enemy", to_role = "enemy", ends = "ally / cousin" })
        local words = {}
        for _, asso in ipairs(graph.associations) do words[#words + 1] = tostring(store:standingWords(asso, at(7))):lower() end
        local all = table.concat(words, " | ")
        assert.is_nil(all:find("ally", 1, true))
        for _, word in ipairs({ "creditor", "enemy", "cousin" }) do assert.truthy(all:find(word, 1, true), word .. " in " .. all) end
    end)

    it("can begin again, and the order in which chapters come does not matter", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(7, { from_role = "enemy", to_role = "enemy", ends = { "ally" } })
        say(5, { from_role = "ally", to_role = "ally" }) -- scanned again: before the break
        assert.are.equal("enemy", shown(8):lower())
        say(9, { from_role = "ally", to_role = "ally", ends = { "enemy" } })
        assert.are.equal("enemy", shown(8):lower())
        assert.are.equal("ally", shown(9):lower())
        say(7, { from_role = "enemy", to_role = "enemy", ends = { "ally" } }) -- fed again
        assert.are.equal("ally", shown(9):lower())
        assert.are.equal("enemy", shown(8):lower())
    end)

    it("do not show the shared word once it is over", function()
        say(2, { between = "allies" })
        say(7, { from_role = "traitor", to_role = "victim", ends = { "allies" } })
        local function row(chapter)
            for _, one in ipairs(store:buildStoredRelationRows(graph, "I1", at(chapter))) do if one.kind == "asso" then return one end end
        end
        assert.are.equal("allies", row(6).between_label)
        assert.is_nil(row(7).between_label)
        assert.are.equal("traitor", row(7).role)
    end)

    it("are not taken for what replaces them, when it holds the same word", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(3, { from_role = "cousin", to_role = "cousin" })
        say(7, { from_role = "former political ally", to_role = "former political ally", ends = { "ally" } })
        local all = tostring(shown(7)) .. tostring(select(2, shown(7)))
        assert.truthy(all:find("former political ally", 1, true), all)
        assert.is_nil(tostring(shown(6)):find("former", 1, true))
    end)

    it("keep what the reader wrote", function()
        say(2, { from_role = "ally", to_role = "ally" })
        store:editAssociation(graph, graph.associations[1], "rela", "old comrade")
        store:endWords(graph, "I1", "I2", { "old comrade" }, gate(7), function() return "enemy" end)
        assert.are.equal("old comrade", shown(8))
    end)

    it("ignore an end that contradicts itself or names no known word", function()
        say(2, { from_role = "ally", to_role = "ally" })
        say(7, { from_role = "ally", to_role = "ally", ends = { "ally" } })
        say(7, { from_role = "creditor", to_role = "debtor", ends = { "jailer" } })
        local words = tostring(store:standingWords(graph.associations[1], at(8))):lower()
        assert.truthy(words:find("ally", 1, true))
    end)

    it("disappear when nothing takes their place", function()
        say(2, { from_role = "ally", to_role = "ally" })
        store:endWords(graph, "I1", "I2", { "ally" }, gate(7), function() end)
        assert.are.equal(1, #store:snapshotAt(graph, at(6)).associations)
        assert.are.equal(0, #store:snapshotAt(graph, at(7)).associations)
    end)

    describe("when the reader says so", function()
        local function here(chapter) return { book_index = 1, chapter_index = chapter, chapter_pct = 0.3, page = 1, is_gate_unlocked = function(g) return g.chapter_index <= chapter end } end
        local function both(chapter)
            local list = store:snapshotAt(graph, here(chapter)).associations
            local out = {}
            for _, asso in ipairs(list) do out[asso.from] = asso.rela out[asso.to] = out[asso.to] or asso.to_role end
            return tostring(out.I1):lower(), tostring(out.I2):lower()
        end

        it("keep the old word before, and show the new one from here", function()
            say(2, { from_role = "ally", to_role = "ally", between = "allies" })
            local asso = graph.associations[1]
            assert.is_true(store:mayChangeFrom(graph, asso, "rela", here(7)))
            assert.is_false(store:mayChangeFrom(graph, asso, "rela", here(2)))
            assert.is_false(store:mayChangeFrom(graph, asso, "note", here(7)))
            assert.is_true(store:changeWordFrom(graph, asso, "rela", "almost a father to this lost child", here(7)))
            assert.are.equal("ally", (both(6)))
            local a, b = both(7)
            assert.are.equal("almost a father to this lost child", a)
            assert.are.equal("ally", b)
            assert.is_true(store:changeWordFrom(graph, asso, "to_role", "ward", here(7)))
            a, b = both(7)
            assert.are.equal("ward", b)
            assert.is_nil(store:betweenAt(graph, asso, here(7)))
            assert.are.equal("allies", tostring(store:betweenAt(graph, asso, here(6))):lower())
            a, b = both(6)
            assert.are.equal("ally|ally", a .. "|" .. b)
        end)

        it("end what was corrected everywhere before, and forgive a slip", function()
            say(2, { from_role = "ally", to_role = "ally" })
            local asso = graph.associations[1]
            store:editAssociation(graph, asso, "rela", "comrade / rival")
            assert.is_true(store:changeWordFrom(graph, asso, "rela", "enmy", here(7)))
            assert.is_true(store:changeWordFrom(graph, asso, "rela", "enemy", here(7)))
            assert.are.equal("enemy", (both(7)))
            assert.are.equal("comrade / rival", (both(5)))
            asso = graph.associations[1] -- drawing the tree makes it again
            assert.is_nil(store:standingWords(asso, here(8)):find("enmy", 1, true))
            assert.is_false(store:changeWordFrom(graph, asso, "rela", "enemy", here(8)))
            assert.are.equal("comrade / rival", Text.ownWords(asso):lower())
            assert.is_true(store:changeWordFrom(graph, asso, "rela", "rival", here(9)))
            assert.are.equal("rival", (both(9)))
            assert.are.equal("enemy", (both(8)))
        end)

        it("leave the family tie that is said with the rest, and can say what nobody said yet", function()
            graph.associations = { { from = "I1", to = "I2", rela = "ally / cousin", visible_from = gate(2), aspects = { { text = "ally", visible_from = gate(2) }, { text = "cousin", visible_from = gate(3) } } } }
            local asso = graph.associations[1]
            assert.is_true(store:mayChangeFrom(graph, asso, "rela", here(7)))
            assert.is_true(store:changeWordFrom(graph, asso, "rela", "enemy", here(7)))
            local words = store:standingWords(asso, here(7))
            assert.truthy(words:find("cousin", 1, true))
            assert.truthy(words:find("enemy", 1, true))
            assert.is_nil(words:find("ally", 1, true))
            assert.truthy(store:standingWords(asso, here(6)):find("ally", 1, true))
            assert.is_true(store:mayChangeFrom(graph, asso, "to_role", here(7)))
            assert.is_true(store:changeWordFrom(graph, asso, "to_role", "victim", here(7)))
            assert.are.equal("victim", (store:linkText(graph, store:otherSide(graph, asso, here(7)), here(7))))
            assert.is_nil(store:otherSide(graph, asso, here(6)))
        end)

        it("take a word written better, and keep the reason of the change with the change", function()
            say(2, { from_role = "ally", to_role = "ally", note = "They fight together.", quote = "Side by side." })
            local asso = graph.associations[1]
            assert.is_false(store:setReason(graph, asso, "note", "x", here(7)))
            store:changeWordFrom(graph, asso, "rela", "enemy", here(7))
            assert.is_true(store:changeWordFrom(graph, asso, "rela", "Enemy", here(8)))
            assert.are.equal("Enemy", (store:linkText(graph, asso, here(8))))
            assert.are.equal("ally", (store:linkText(graph, asso, here(6))):lower())
            assert.is_false(store:changeWordFrom(graph, asso, "rela", "Enemy", here(8)))
            assert.is_true(store:setReason(graph, asso, "note", "He was paid.", here(8)))
            assert.is_true(store:setReason(graph, asso, "quote", "Gold.", here(8)))
            assert.are.equal("He was paid.", store:noteAt(asso, here(7)))
            assert.are.equal("Gold.", store:quoteAt(asso, here(7)))
            assert.are.equal(asso.note, store:noteAt(asso, here(6)))
            assert.are_not.equal("He was paid.", asso.note)
        end)

        it("change the word for the two of them at once", function()
            say(2, { from_role = "ally", to_role = "ally", between = "allies" })
            local asso = graph.associations[1]
            assert.is_true(store:mayChangeFrom(graph, asso, "between_label", here(7)))
            assert.is_true(store:changeWordFrom(graph, asso, "between_label", "enemies", here(7)))
            assert.are.equal("enemies", store:betweenAt(graph, asso, here(7)))
            assert.are.equal("allies", store:betweenAt(graph, asso, here(6)):lower())
            assert.are.equal("enemies", (both(7)))
            assert.are.equal("ally", (both(6)))
        end)

        it("are changed on a page that shows what they are, and ask which of the two it is", function()
            local UIManager, UI = require("ui/uimanager"), require("xray_graph_ui")
            local InputDialog, ButtonDialog = require("ui/widget/inputdialog"), require("ui/widget/buttondialog")
            local real = { UIManager.show, UIManager.close, InputDialog.new, ButtonDialog.new }
            local dialog, args, typed, saved, drawn = nil, nil, "enemy", 0, 0
            UIManager.show = function(_, widget) dialog = widget end
            UIManager.close = function() end
            local function plain(_, o) o.getInputText = function() return typed end return o end
            InputDialog.new, ButtonDialog.new = plain, plain
            local save = store.save
            store.save = function() saved = saved + 1 return true end
            local ok, why = pcall(function()
                say(2, { from_role = "ally", to_role = "ally" })
                local plugin = setmetatable({ showEditPage = function(_, a) args = a return { refresh = function() drawn = drawn + 1 end, close = function() end } end }, { __index = UI })
                local function open(chapter)
                    plugin:editRelationDialog({}, graph.people.I2, { asso = graph.associations[1] }, graph.people.I1, graph, here(chapter), store, {})
                    return args.content()
                end
                local fields, _, _, footer = open(7)
                assert.are.equal("Anna Reed and Tom Cole", args.title)
                assert.are.equal("Anna Reed is", fields[1].label)
                assert.are.equal("ally", fields[1].value:lower())
                assert.are.equal("Tom Cole is", fields[2].label)
                assert.are.equal("ally", fields[2].value:lower())
                assert.truthy(footer.text)
                local function change() args.content()[1].callback() dialog.buttons[1][2].callback() return dialog end
                args.content()[1].callback()
                assert.is_true(dialog.modal) -- or it opens under the page
                change().buttons[3][1].callback()
                assert.are.equal(0, saved)
                change().buttons[2][1].callback()
                assert.are.equal(1, saved)
                assert.are.equal(1, drawn)
                assert.are.equal("enemy", args.content()[1].value)
                assert.are.equal("ally", args.content()[2].value:lower())
                assert.are.equal("ally", (both(6)))
                graph.associations = { { from = "I1", to = "I2", rela = "ally", visible_from = gate(7) } }
                open(7)
                change() -- told in this very chapter: no question
                assert.are.equal(2, saved)
                assert.are.equal("enemy", graph.associations[1].rela)
            end)
            store.save = save
            UIManager.show, UIManager.close, InputDialog.new, ButtonDialog.new = real[1], real[2], real[3], real[4]
            if not ok then error(why, 0) end
        end)

        it("do not come back with a scan of the same chapter, and leave family ties alone", function()
            say(2, { from_role = "ally", to_role = "ally" })
            store:changeWordFrom(graph, graph.associations[1], "rela", "enemy", here(7))
            graph.edited_pairs = nil -- as when the website wrote it
            say(7, { from_role = "ally", to_role = "ally" })
            assert.are.equal("enemy", (both(7)))
            say(3, { from_role = "ally", to_role = "ally" })
            assert.are.equal("enemy", (both(7)))
            graph.associations = { { from = "I1", to = "I2", rela = "cousin", visible_from = gate(2) } }
            assert.is_false(store:mayChangeFrom(graph, graph.associations[1], "rela", here(7)))
        end)
    end)

    it("know a word by what it means", function()
        assert.are.equal(Text.meaning("ally"), Text.meaning("political ally"))
        assert.is_nil(Text.meaning("Constable of France"))
        assert.is_true(Text.holds({ text = "x" }))
    end)
end)
