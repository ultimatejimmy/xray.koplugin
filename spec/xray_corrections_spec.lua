require("spec/spec_helper")

local Evidence = require("xray_evidence")

describe("Evidence", function()
    local text = "[PAGE 3]\nTom, her younger brother, was waiting by the gate.\n[PAGE 4] “Anna!” he cried; she had not seen him for\nten years."
    local index = Evidence.index(text)

    it("finds a passage whatever the quotation marks, line breaks and page markers", function()
        assert.is_true(Evidence.hasQuote(index, "Tom, her younger brother, was waiting"))
        assert.is_true(Evidence.hasQuote(index, "\"Anna!\" he cried; she had not seen him for ten years"))
        assert.is_true(Evidence.hasQuote(index, "her younger brother ... had not seen him"))
    end)

    it("forgives one slip in a long passage, not an invented one", function()
        assert.is_true(Evidence.hasQuote(index, "Tom, her younger brother, was waiting by the gate. Anna, he cried; she had never seen him for ten years"))
        assert.is_false(Evidence.hasQuote(index, "Tom was the son of Anna"))
        assert.is_false(Evidence.hasQuote(index, "her brother"))
        assert.is_false(Evidence.hasQuote(index, ""))
        assert.is_false(Evidence.hasQuote(index, nil))
    end)

    it("works for other scripts", function()
        assert.is_true(Evidence.hasQuote(Evidence.index("Анна увидела своего брата Ивана у ворот."), "увидела своего брата Ивана"))
        assert.is_true(Evidence.hasQuote(Evidence.index("花子は弟の太郎を門で見た。"), "弟の太郎を"))
        assert.is_false(Evidence.hasQuote(Evidence.index("花子は弟の太郎を門で見た。"), "太郎は父である"))
        assert.is_true(Evidence.names(Evidence.index("Она увидела Марию."), "Мария Ковалева", {}))
    end)

    it("knows who is named", function()
        assert.is_true(Evidence.names(index, "Anna Reed", {}))
        assert.is_true(Evidence.names(index, "Thomas Reed", { "Tom" }))
        assert.is_false(Evidence.names(index, "Marta Cole", { "Mrs Cole" }))
    end)
end)

describe("Corrections by a scan", function()
    local Corrections, Store, SeriesGraph, store, graph, plugin, files, ctx, original
    local chapter = Evidence.index("Tom, her younger brother, was waiting for Anna Reed. The sloop Marigold lay at anchor. "
        .. "Mrs Cole, the baker, was no relation of Anna's. The stranger known as Captain Grey was Jonas Hale himself, as all could now see.")

    local function id_of(name) return (store:findPersonByPrimaryName(graph, name) or {}).id end
    local function links(a, b)
        local out = {}
        for _, item in ipairs(store:linksBetween(graph, id_of(a), id_of(b))) do table.insert(out, item.link) end
        return table.concat(out, ",")
    end
    local function scan(delta, chapter_index)
        plugin:checkChapterEvidence(delta, chapter, chapter_index or 5, 1)
        plugin:mergeChapterDeltaRelations(delta, { book_index = 1, chapter_index = chapter_index or 5, characters = plugin.characters })
    end
    local function names(list)
        local out = {}
        for _, item in ipairs(list) do table.insert(out, item.name) end
        table.sort(out)
        return table.concat(out, ", ")
    end

    before_each(function()
        Corrections, Store = require("xray_corrections"), require("xray_correction_store")
        SeriesGraph = require("xray_series_graph")
        original = { load = Store.load, save = Store.save }
        files = {}
        Store.load = function(slug) files[slug or "?"] = files[slug or "?"] or {}; return files[slug or "?"] end
        Store.save = function(slug, list) files[slug] = list; return true end
        store = SeriesGraph:new()
        store.save = function(self, slug, g) self:applyReferenceFacts(slug, g); return true end
        graph = store:emptyGraph("saga", "Saga")
        ctx = { slug = "saga", book_index = 1, chapter_index = 6, page = 60 }
        local gate = function(c) return { book_index = 1, chapter_index = c } end
        plugin = setmetatable({
            book_data = { series_index = 1 },
            characters = {
                { name = "Anna Reed", aliases = { "Mrs Cole" }, visible_from = gate(1) },
                { name = "Tom Reed", aliases = {}, birth_date = "1801", visible_from = gate(1) },
                { name = "Marigold", aliases = {}, visible_from = gate(5) },
                { name = "Captain Grey", aliases = {}, visible_from = gate(2) },
                { name = "Jonas Hale", aliases = {}, visible_from = gate(3) },
            },
            loadOrCreateSeriesGraph = function() return graph, ctx, store end,
            getSeriesGraphStore = function() return store end,
            getSeriesGraphContext = function() return ctx end,
            log = function() end,
            _series_graph = graph,
        }, { __index = function(_, key)
            return Corrections[key] or require("xray_duplicates")[key] or require("xray_data")[key] or require("xray_graph_ui")[key]
        end })
        store:feedFromBook(graph, { characters = plugin.characters }, { book_index = 1 })
        store:mergeAnalyzedRelations(graph, { relations = {
            { kind = "FAM", type = "parent", from = "Anna Reed", to = "Tom Reed", quote = "x", visible_from = gate(2) },
        } }, { book_index = 1, chapter_index = 6, full_book = true })
        assert.are.equal("parent", links("Anna Reed", "Tom Reed"))
    end)
    after_each(function() Store.load, Store.save = original.load, original.save end)

    local BROTHER = "Tom, her younger brother, was waiting"
    local function fix_brother()
        return {
            relations = { { kind = "FAM", type = "sibling", from = "Anna Reed", to = "Tom Reed", quote = BROTHER } },
            corrections = { { type = "remove_link", link = "parent", from = "Anna Reed", to = "Tom Reed", quote = BROTHER } },
        }
    end

    it("replaces a wrong link, and the next rebuild does not bring it back", function()
        scan(fix_brother())
        assert.are.equal("sibling", links("Anna Reed", "Tom Reed"))
        store:mergeAnalyzedRelations(graph, { relations = {
            { kind = "FAM", type = "parent", from = "Anna Reed", to = "Tom Reed", quote = "x" },
        } }, { book_index = 1, chapter_index = 6, full_book = true })
        store:save("saga", graph)
        assert.are.equal("sibling", links("Anna Reed", "Tom Reed"))
    end)

    it("replaces an inexact degree with the right one, from both sides", function()
        local text = "Captain Grey was Jonas Hale himself"
        scan({ relations = { { kind = "ASSO", from = "Jonas Hale", to = "Tom Reed", from_role = "uncle of the crew", to_role = "ward", quote = text } } })
        assert.are.equal("other,other", links("Jonas Hale", "Tom Reed"))
        local note = plugin:knownLinksNote({ { text = "Jonas Hale met Tom Reed.", narrative_chapter = 7 } }, 1)
        local _, times = note:gsub("Jonas Hale", "")
        assert.are.equal(1, times)
        scan({
            corrections = { { type = "remove_link", link = "other", from = "Jonas Hale", to = "Tom Reed", rela = "uncle of the crew", quote = text } },
            relations = { { kind = "ASSO", from = "Jonas Hale", to = "Tom Reed", from_role = "great-uncle of the crew", quote = text } },
        })
        local left = store:linksBetween(graph, id_of("Jonas Hale"), id_of("Tom Reed"))
        assert.are.equal(1, #left)
        assert.are.equal("great-uncle of the crew", left[1].rela:lower())
    end)

    it("refuses links and people the chapter does not prove", function()
        local delta = {
            new_characters = { { name = "Victor Lang", evidence = "Victor Lang came in" }, { name = "Mrs Cole", evidence = "" } },
            relations = {
                { kind = "ASSO", from = "Anna Reed", to = "Jonas Hale", from_role = "friend" },
                { kind = "ASSO", from = "Anna Reed", to = "Jonas Hale", from_role = "friend", quote = "they had been friends for years" },
                { kind = "FAM", type = "sibling", from = "Anna Reed", to = "Tom Reed", quote = BROTHER }, -- the known link was not corrected
            },
        }
        scan(delta)
        assert.are.equal("Mrs Cole", names(delta.new_characters))
        assert.are.equal("", links("Anna Reed", "Jonas Hale"))
        assert.are.equal("parent", links("Anna Reed", "Tom Reed"))
    end)

    it("needs proof to correct, unless the chapter never said it", function()
        local delta = fix_brother()
        delta.corrections[1].quote = "Anna was not his mother"
        scan(delta)
        assert.are.equal("parent", links("Anna Reed", "Tom Reed")) -- stated by chapter 2
        delta = fix_brother()
        delta.corrections[1].quote = ""
        scan(delta, 2) -- chapter 2 itself holds no such passage
        assert.are.equal("sibling", links("Anna Reed", "Tom Reed"))
    end)

    it("never touches a link the reader edited", function()
        store:markPairEdited(graph, id_of("Anna Reed"), id_of("Tom Reed"))
        scan(fix_brother())
        assert.are.equal("parent", links("Anna Reed", "Tom Reed"))
    end)

    it("separates, merges and removes people, and corrects a date", function()
        scan({ corrections = {
            { type = "remove_alias", name = "Anna Reed", alias = "Mrs Cole", belongs_to = "Mrs Cole", quote = "Mrs Cole, the baker, was no relation of Anna's" },
            { type = "same_person", name = "Jonas Hale", other = "Captain Grey", quote = "Captain Grey was Jonas Hale himself" },
            { type = "not_a_person", name = "Marigold", quote = "The sloop Marigold lay at anchor" },
            { type = "not_a_person", name = "Tom Reed", quote = BROTHER }, -- known from another chapter
            { type = "fix_fact", name = "Tom Reed", field = "birth_date", value = "1811", quote = BROTHER },
            { type = "fix_fact", name = "Tom Reed", field = "birth_date", value = "long ago", quote = BROTHER },
        } })
        assert.are.equal("Anna Reed, Jonas Hale, Tom Reed", names(plugin.characters))
        assert.are.equal(0, #plugin.characters[1].aliases)
        assert.are.equal("1811", plugin.characters[2].birth_date)
        assert.are.equal("1811", graph.people[id_of("Tom Reed")].birth_date)
        assert.is_nil(id_of("Marigold"))
        assert.is_nil(id_of("Captain Grey"))
        assert.are.equal("Marigold", plugin.book_data.deleted_entities[1].name)
        assert.are.equal(4, plugin._scan_corrections)
    end)

    it("does not merge relatives or people of different genders", function()
        plugin.characters[4].gender, plugin.characters[5].gender = "male", "femme"
        scan({ corrections = {
            { type = "same_person", name = "Jonas Hale", other = "Captain Grey", quote = "Captain Grey was Jonas Hale himself" },
            { type = "same_person", name = "Anna Reed", other = "Tom Reed", quote = BROTHER },
        } })
        assert.are.equal(5, #plugin.characters)
    end)

    it("keeps a correction from an unread chapter until the reader is there", function()
        ctx.chapter_index = 3
        scan(fix_brother())
        assert.are.equal("parent", links("Anna Reed", "Tom Reed"))
        assert.are.equal(0, plugin:activateReachedCorrections())
        ctx.chapter_index = 5
        assert.are.equal(1, plugin:activateReachedCorrections())
        assert.are.equal("", links("Anna Reed", "Tom Reed"))
    end)

    it("can be undone, and is not made again", function()
        scan(fix_brother())
        plugin:undoCorrection(files.saga[1])
        store:dropLink(graph, "sibling", id_of("Anna Reed"), id_of("Tom Reed"))
        store:addParentChild(graph, id_of("Anna Reed"), id_of("Tom Reed"), {})
        scan({ corrections = fix_brother().corrections })
        assert.are.equal("parent", links("Anna Reed", "Tom Reed"))
    end)

    it("lets a later scan prove the link after all", function()
        scan({ corrections = fix_brother().corrections })
        assert.are.equal("", links("Anna Reed", "Tom Reed"))
        scan({ relations = { { kind = "FAM", type = "parent", from = "Anna Reed", to = "Tom Reed", quote = BROTHER } } })
        assert.are.equal("parent", links("Anna Reed", "Tom Reed"))
    end)

    it("shows the AI the known links, and which have no proof in the chapter", function()
        local note = plugin:knownLinksNote({ { text = "Anna Reed and Tom Reed went home.", narrative_chapter = 2 } }, 1)
        assert.truthy(note:find("- R1 | Anna Reed | parent | Tom Reed | NO PROOF FOUND", 1, true))
        assert.truthy(note:find("link_review", 1, true))
        note = plugin:knownLinksNote({ { text = "Anna Reed and Tom Reed went home.", narrative_chapter = 4 } }, 1)
        assert.truthy(note:find("- Anna Reed | parent | Tom Reed", 1, true))
        assert.is_nil(note:find("link_review", 1, true))
    end)

    it("keeps what an earlier scan of the chapter proved, unless this one corrects it", function()
        local baker = { kind = "ASSO", from = "Tom Reed", to = "Jonas Hale", from_role = "friend", quote = "Captain Grey was Jonas Hale himself" }
        plugin.book_data.chapter_relations = { ["1:5"] = {
            baker,
            { kind = "ASSO", from = "Anna Reed", to = "Jonas Hale", from_role = "friend", quote = "never in the text at all" },
            { kind = "FAM", type = "parent", from = "Anna Reed", to = "Tom Reed", quote = BROTHER },
        } }
        local delta = fix_brother()
        plugin:checkChapterEvidence(delta, chapter, 5, 1)
        assert.are.equal(2, #delta.relations)
        assert.are.equal("sibling", delta.relations[1].type)
        assert.are.equal(baker, delta.relations[2])
    end)
end)
