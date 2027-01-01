require("spec/spec_helper")
local SQ3 = dofile("spec/support/sqlite.lua")
local Store = require("xray_store")
local View = require("xray_view")
local Rules = require("xray_model_rules")

if not SQ3.available then
    describe("xray_view", function() skip("all of it", "no SQLite library on this computer") end)
    return
end

-- The hard cases of docs/model-trial, on the real store. People and stories are invented.
describe("xray_view", function()
    local store, id
    local function novel(story, series, number)
        store:put("book", { id = "book-" .. story, title = story, series_id = series, series_number = number })
        store:put("story", { id = story, book_id = "book-" .. story, number = 1 })
    end
    before_each(function()
        store = Store.open(":memory:", { SQ3 = SQ3, now = function() return 1 end })
        id = {}
        novel("novel")
    end)
    after_each(function() store:close() end)

    -- at: chapter, or { story, chapter, how far }
    local function add(tbl, at, row, replaced)
        if type(at) ~= "table" then at = { "novel", at, 0 } end
        row.known_story, row.known_chapter, row.known_at = at[1], at[2], at[3] or 0
        if tbl ~= "event_entity" and tbl ~= "decision" then row.source = row.source or "ai" end
        return store:add(tbl, row, replaced)
    end
    local function entity(key, at, kind, name, scope)
        id[key] = store:add("entity", { scope_kind = scope or "story", scope_id = "novel" })
        add("name", at or 1, { entity_id = id[key], text = name or key, key = (name or key):lower(), kind = "main" })
        add("fact", at or 1, { entity_id = id[key], field = "kind", value = kind or "person" })
        return id[key]
    end
    local function link(kind, a, b, at, more, replaced)
        local row = { kind = kind, from_id = id[a], to_id = id[b] }
        for k, v in pairs(more or {}) do row[k] = v end
        return add("link", at, row, replaced)
    end
    local function fact(key, at, field, value, more, replaced)
        local row = { entity_id = id[key], field = field, value = value }
        for k, v in pairs(more or {}) do row[k] = v end
        return add("fact", at, row, replaced)
    end
    local function at(chapter, story, more)
        local position = { story = story or "novel", chapter = chapter, at = 1 }
        for k, v in pairs(more or {}) do position[k] = v end
        return View.new(store, position)
    end
    local function people(view, ids)
        local out = {}
        for _, one in ipairs(ids or view:entities()) do out[#out + 1] = view:nameOf(one) end
        table.sort(out)
        return table.concat(out, ", ")
    end

    describe("which book is open", function()
        local seen
        before_each(function()
            novel("v1", "saga", 1); novel("v2", "saga", 2); novel("v4", "saga", 4)
            store:put("book", { id = "tales", title = "Tales" })
            store:put("story", { id = "tale1", book_id = "tales", number = 1 })
            store:put("story", { id = "tale8", book_id = "tales", number = 8 })
            local function reached(story, chapter, how_far)
                store:put("reading", { story_id = story, chapter = chapter, at = how_far })
            end
            reached("v2", 3, 0); reached("v4", 16, 0.4); reached("tale8", 99, 1); reached("tale1", 2, 0.5)
            seen = function(place, open, chapter, how_far, whole, scope)
                local key = "k" .. math.random()
                entity(key, place, "person", key, scope)
                return at(chapter, open, { at = how_far, whole = whole }):isKnown(id[key])
            end
        end)
        it("shows the open volume up to the page", function()
            assert.is_true(seen({ "v4", 16, 0.2 }, "v4", 16, 0.4))
            assert.is_true(seen({ "v4", 16, 0.4 }, "v4", 16, 0.4))
            assert.is_false(seen({ "v4", 16, 0.9 }, "v4", 16, 0.4))
            assert.is_false(seen({ "v4", 20, 0.1 }, "v4", 16, 0.4))
        end)
        it("counts earlier volumes as read, even left unfinished or never opened here", function()
            assert.is_true(seen({ "v2", 9, 0 }, "v4", 16, 0.4))
            assert.is_true(seen({ "v1", 8, 0 }, "v4", 16, 0.4))
        end)
        it("hides what comes later when an earlier volume is opened again", function()
            assert.is_false(seen({ "v1", 8, 0 }, "v1", 5, 0))
            assert.is_false(seen({ "v4", 2, 0 }, "v1", 5, 0))
            assert.is_true(seen({ "v1", 8, 0 }, "v1", 5, 0, true))
            assert.is_false(seen({ "v4", 2, 0 }, "v1", 5, 0, true))
            assert.is_false(seen({ "v4", 2, 0 }, "v1", 5, 0, true, "library"))
        end)
        it("keeps the stories of a collection apart, except for who is in both", function()
            assert.is_false(seen({ "tale8", 1, 0 }, "tale1", 2, 0.5))
            assert.is_true(seen({ "tale8", 1, 0 }, "tale1", 2, 0.5, false, "book"))
            assert.is_false(seen({ "tale1", 3, 0 }, "tale8", 1, 0, false, "book"))
            assert.is_false(seen({ "tale8", 1, 0 }, "v4", 16, 0.4, false, "book"))
        end)
    end)

    it("hides an entity until one of its names is known", function()
        entity("Late", 7)
        assert.is_false(at(6):isKnown(id.Late))
        assert.are.equal(0, #at(6):entities())
        assert.is_nil(at(6):kindOf(id.Late))
        assert.is_true(at(7):isKnown(id.Late))
    end)

    it("believes one father, then learns of another, and refuses a third parent", function()
        for _, name in ipairs({ "Paul", "Anna", "Hugo", "Duke", "Leo" }) do entity(name) end
        link("parent", "Paul", "Anna", 1, { nature = "birth" })
        link("parent", "Paul", "Hugo", 1, { nature = "believed" })
        link("parent", "Paul", "Duke", 20, { nature = "birth" })
        assert.are.equal(2, #at(5):links("parent", id.Paul))
        assert.are.equal(3, #at(20):links("parent", id.Paul))
        local function check(a, b, chapter, nature)
            local _, why = Rules.check({ kind = "parent", from_id = id[a], to_id = id[b], nature = nature or "birth" }, at(chapter))
            return why
        end
        assert.are.equal("too_many", check("Paul", "Leo", 20))
        assert.is_nil(check("Paul", "Leo", 5))
        assert.are.equal("circle", check("Duke", "Paul", 20))
        assert.are.equal("to_itself", check("Leo", "Leo", 20))
        assert.are.equal("already_there", check("Paul", "Anna", 5))
        assert.are.equal("unknown_nature", check("Leo", "Anna", 5, "imaginary"))
    end)

    it("ends a marriage without telling it before its time", function()
        entity("Tom"); entity("Clara")
        local first = link("union", "Tom", "Clara", 2, { nature = "marriage", since = "1310" })
        link("union", "Tom", "Clara", 9, { nature = "marriage", since = "1310", ["until"] = "1322" }, { first })
        assert.are.equal(0, #at(1):links("union"))
        assert.are.equal(1, #at(5):links("union"))
        assert.is_nil(at(5):links("union")[1]["until"])
        assert.are.equal(1, #at(9):links("union"))
        assert.are.equal("1322", at(9):links("union")[1]["until"])
    end)

    it("turns an ally into an enemy at the right page", function()
        entity("Hugo"); entity("Karl")
        local first = link("tie", "Hugo", "Karl", 2, { nature = "alliance", word_both = "allies" })
        link("tie", "Hugo", "Karl", 11, { nature = "conflict", word_both = "enemies" }, { first })
        assert.are.equal("allies", at(5):links("tie", id.Karl)[1].word_both)
        assert.are.equal("enemies", at(11):links("tie", id.Karl)[1].word_both)
    end)

    it("knows a spy by both camps only once unmasked, and joins only what may be joined", function()
        entity("Iris"); entity("North", 1, "group"); entity("South", 1, "group"); entity("Tower", 1, "place")
        link("tie", "North", "South", 1, { nature = "conflict", word_both = "at war" })
        link("member", "Iris", "North", 3, { nature = "believed" })
        link("member", "Iris", "South", 15, { nature = "real" })
        assert.are.equal(1, #at(5):links("member"))
        assert.are.equal(2, #at(15):links("member", id.Iris))
        local function check(kind, a, b)
            local _, why = Rules.check({ kind = kind, from_id = id[a], to_id = id[b], nature = kind == "member" and "real" or nil }, at(5))
            return why
        end
        assert.are.equal("wrong_kind", check("member", "North", "Iris"))
        assert.are.equal("wrong_kind", check("tie", "Iris", "Tower"))
        assert.are.equal("missing_degree", check("kin", "Iris", "North"))
        assert.is_nil(check("tie", "Iris", "North"))
    end)

    it("gives each its own again when a wrong merge is undone, without changing a row", function()
        entity("Count"); entity("Baron")
        fact("Count", 1, "role", "lord of the north")
        local merge = link("same", "Baron", "Count", 1, { nature = "mistake" })
        fact("Count", 6, "role", "ruined", { named_as = "baron" })
        assert.are.equal("ruined", at(6):fact(id.Baron, "role"))
        assert.are.equal("Count", at(6):nameOf(id.Baron))
        assert.are.equal(1, #at(6):entities())
        link("same", "Baron", "Count", 1, { nature = "not", source = "reader" }, { merge })
        assert.are.equal("lord of the north", at(6):fact(id.Count, "role"))
        assert.are.equal("ruined", at(6):fact(id.Baron, "role"))
        assert.are.equal("Baron, Count", people(at(6)))
    end)

    it("shows two people until they are revealed to be one", function()
        entity("Stranger", 2); entity("King", 1)
        fact("Stranger", 2, "role", "guest at the inn")
        link("same", "Stranger", "King", 20, { nature = "revealed" })
        assert.are.equal("King, Stranger", people(at(10)))
        assert.are.equal(1, #at(10):names(id.King))
        assert.are.equal("King", people(at(20)))
        assert.are.equal("King, Stranger", table.concat(at(20):names(id.Stranger), ", "))
    end)

    it("joins three in any direction, in the same way", function()
        entity("A"); entity("B"); entity("C")
        link("same", "A", "B", 1, { nature = "mistake" })
        link("same", "B", "A", 1, { nature = "mistake" })
        link("same", "C", "B", 1, { nature = "mistake" })
        assert.are.equal(1, #at(1):entities())
        assert.are.equal(3, #at(1):names(id.C))
    end)

    it("names the one behind the mask later", function()
        entity("Victim"); entity("Karl")
        local event = add("event", 4, { summary = "A masked man kills." })
        add("event_entity", 4, { event_id = event, entity_id = id.Victim, role = "who" })
        add("event_entity", 14, { event_id = event, entity_id = id.Karl, role = "who" })
        add("event", 4, { part_of = event, position = 1, summary = "A moment." })
        assert.are.equal(0, #at(3):events())
        assert.are.equal(1, #at(4):events())
        assert.are.equal(1, #at(4):partsOf(event))
        assert.are.equal("Victim", people(at(4), at(4):tookPart(event, "who")))
        assert.are.equal("Karl, Victim", people(at(14), at(14):tookPart(event, "who")))
    end)

    it("keeps a correction until the story moves on, and for good when the thing never changes", function()
        entity("Hugo")
        local first = fact("Hugo", 2, "role", "banker")
        fact("Hugo", 2, "role", "notary", { source = "reader" }, { first })
        fact("Hugo", 9, "role", "prisoner")
        fact("Hugo", 2, "birth_date", "1280", { source = "reader" })
        fact("Hugo", 9, "birth_date", "1290")
        assert.is_nil((at(1):fact(id.Hugo, "role")))
        assert.are.equal("notary", at(5):fact(id.Hugo, "role"))
        assert.are.equal("prisoner", at(9):fact(id.Hugo, "role"))
        assert.are.equal("1280", at(9):fact(id.Hugo, "birth_date"))
    end)

    it("shows one text for each volume, this one first, then backwards", function()
        novel("v1", "saga", 1); novel("v2", "saga", 2); novel("v3", "saga", 3)
        entity("Hugo", { "v1", 1, 0 }, "person", "Hugo", "series")
        fact("Hugo", { "v1", 1, 0 }, "description", "one, early")
        fact("Hugo", { "v1", 30, 0 }, "description", "one, late")
        fact("Hugo", { "v2", 2, 0 }, "description", "two")
        fact("Hugo", { "v3", 4, 0 }, "description", "three")
        fact("Hugo", { "v3", 12, 0 }, "description", "three, not reached")
        local texts = {}
        for _, item in ipairs(at(5, "v3"):factByStory(id.Hugo, "description")) do texts[#texts + 1] = item.value end
        assert.are.equal("three | two | one, late", table.concat(texts, " | "))
        assert.are.equal("one, early", at(5, "v1"):fact(id.Hugo, "description"))
    end)

    it("shares one historical person between two series, each up to the place reached", function()
        novel("saga-1", "saga", 1); novel("other-1", "other", 1)
        entity("Queen", { "saga-1", 1, 0 }, "person", "Queen", "library")
        fact("Queen", { "saga-1", 3, 0 }, "role", "regent")
        add("name", { "other-1", 2, 0 }, { entity_id = id.Queen, text = "Queen", key = "queen", kind = "main" })
        fact("Queen", { "other-1", 8, 0 }, "role", "exile")
        assert.is_nil((at(2, "other-1"):fact(id.Queen, "role")))
        store:put("reading", { story_id = "saga-1", chapter = 9, at = 1 })
        assert.are.equal("regent", at(2, "other-1"):fact(id.Queen, "role"))
        assert.are.equal("exile", at(8, "other-1"):fact(id.Queen, "role"))
    end)

    it("compares names in any script", function()
        for i, pair in ipairs({ { "ÉLODIE", "élodie" }, { "ИВАН", "иван" }, { "ΆΝΝΑ", "άννα" }, { "ŁUCJA", "łucja" },
            { "محمد", "محمد" }, { "山田", "山田" }, { "한나", "한나" } }) do
            local key = "p" .. i
            entity(key, 1, "person", pair[1])
            add("name", 1, { entity_id = id[key], text = pair[2], key = pair[2], kind = "alias" })
            assert.are.equal(1, #at(1):names(id[key]))
        end
    end)

    it("holds codes, never words of a language, in the file of rules", function()
        local function walk(value)
            if type(value) == "table" then
                for k, v in pairs(value) do
                    if type(k) == "string" then walk(k) end
                    walk(v)
                end
            elseif type(value) == "string" then
                assert.is_not_nil(value:match("^[a-z_]+$"))
            end
        end
        walk(Rules.data)
        -- A word of the book, in whatever language, is no obstacle and is never read as a rule
        entity("Иван"); entity("Пётр")
        link("tie", "Иван", "Пётр", 1, { nature = "conflict", word_both = "враги" })
        assert.are.equal("враги", at(1):links("tie")[1].word_both)
    end)

    it("takes away a refused name and a deleted entity", function()
        entity("Hugo")
        add("name", 1, { entity_id = id.Hugo, text = "the Bear", key = "the bear", kind = "alias" })
        assert.are.equal(2, #at(3):names(id.Hugo))
        add("name", 1, { entity_id = id.Hugo, text = "The bear", key = "the bear", kind = "refused", source = "reader" })
        assert.are.equal(1, #at(3):names(id.Hugo))
        add("decision", 1, { kind = "deleted", subject = id.Hugo })
        assert.are.equal(0, #at(3):entities())
        assert.is_nil((at(3):fact(id.Hugo, "kind")))
    end)

    -- The test that never goes away: at every place, nothing says anything that comes later.
    it("lets nothing from a later page through, in any table", function()
        novel("v1", "saga", 1); novel("v2", "saga", 2); novel("v3", "saga", 3)
        math.randomseed(7)
        local ids = {}
        store:write(function()
            for i = 1, 60 do
                local place = { "v" .. math.random(1, 3), math.random(1, 9), math.random() }
                local mark = string.format("%s/%d/%.6f", place[1], place[2], place[3])
                entity("p" .. i, place, "person", mark, i % 5 == 0 and "library" or "series")
                ids[i] = id["p" .. i]
            end
            for _ = 1, 400 do
                local place = { "v" .. math.random(1, 3), math.random(1, 9), math.random() }
                local mark = string.format("%s/%d/%.6f", place[1], place[2], place[3])
                local a, b = ids[math.random(#ids)], ids[math.random(#ids)]
                add("fact", place, { entity_id = a, field = "role", value = mark })
                add("name", place, { entity_id = a, text = mark, key = mark, kind = "alias" })
                if a ~= b then add("link", place, { kind = "tie", from_id = a, to_id = b, word_both = mark }) end
                add("event", place, { summary = mark })
            end
            for i = 1, 8 do add("link", { "v2", i, 0.5 }, { kind = "same", from_id = ids[i], to_id = ids[i + 20], nature = "revealed" }) end
        end)
        local checked = 0
        for volume = 1, 3 do
            for chapter = 0, 9, 3 do
                local view = at(chapter, "v" .. volume, { at = 0.5 })
                local function fine(mark)
                    local v, c, h = mark:match("^v(%d)/(%d+)/([%d.]+)$")
                    v, c, h = tonumber(v), tonumber(c), tonumber(h)
                    checked = checked + 1
                    assert.is_true(v < volume or v == volume and (c < chapter or c == chapter and h <= 0.500001))
                end
                for _, one in ipairs(view:entities()) do
                    for _, name in ipairs(view:names(one)) do fine(name) end
                    local role = view:fact(one, "role")
                    if role then fine(role) end
                end
                for _, item in ipairs(view:links()) do fine(item.word_both) end
                for v = 1, 3 do for _, event in ipairs(view:events("v" .. v)) do fine(event.summary) end end
            end
        end
        assert.is_true(checked > 2000)
    end)
end)
