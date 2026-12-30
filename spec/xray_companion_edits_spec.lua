require("spec/spec_helper")

local SeriesGraph = require("xray_series_graph")
local Gedcom = require("xray_gedcom")
local RichFields = require("xray_rich_fields")
local Companion = require("xray_companion")
local Edits = require("xray_companion_edits")

describe("edits made on the companion website", function()
    local store, graph, plugin, state, saved, snapshots
    local ctx = { slug = "s", series_name = "S", book_index = 4, chapter_index = 10 }

    local function person(id, name, extra)
        graph.people[id] = { id = id, name = name, aliases = {}, books = { 4 } }
        for k, v in pairs(extra or {}) do graph.people[id][k] = v end
    end
    local function role(from, to)
        for _, row in ipairs(store:listRelations(graph, from, ctx)) do
            if row.other_id == to then return row.role end
        end
    end
    local function feed(character)
        store:feedFromBook(graph, { characters = { character } }, { book_index = 4 })
    end

    before_each(function()
        store = SeriesGraph:new()
        graph = store:emptyGraph("s", "S")
        person("I0001", "Louis X de France", { sex = "M" })
        person("I0002", "Clémence de Hongrie", { sex = "F", role = "Reine", description = "Une longue description écrite par l'IA." })
        person("I0003", "Béatrice de Hongrie", { sex = "F" })
        person("I0004", "Charles Martel de Hongrie", { sex = "M" })
        store:addParentChild(graph, "I0004", "I0002", {})
        store:addParentChild(graph, "I0004", "I0003", {})
        state, saved, snapshots = { series = {} }, 0, 0
        plugin = {}
        for _, mod in ipairs({ Companion, Edits }) do
            for k, v in pairs(mod) do plugin[k] = v end
        end
        plugin.store = setmetatable({ save = function() saved = saved + 1; return true end }, { __index = store })
        plugin.ensureCompanionGraph = function() return graph, ctx, plugin.store end
        plugin.loadLiveSyncState = function() return state end
        plugin.saveLiveSyncState = function(_, s) state = s; return true end
        plugin.scheduleCompanionSnapshot = function() snapshots = snapshots + 1 end
    end)

    it("applies each edit once and acknowledges the last one", function()
        local edits = {
            { id = 1798589191002, kind = "relation", action = "add", role = "other", me = "@I0002@", other = "@I0001@", myRole = "Conseillère", theirRole = "Souverain" },
            { id = 1798589191001, kind = "person", person = "@I0002@", fields = { occupation = "Reine de France" } },
        }
        assert.are.equal(2, plugin:applyCompanionEdits(edits, "s"))
        assert.are.equal(1798589191002, plugin:appliedCompanionEdits("s"))
        assert.are.equal("Reine de France", graph.people.I0002.occupation)
        assert.are.equal(2, #graph.associations)
        assert.are.equal(0, plugin:applyCompanionEdits(edits, "s"))
        assert.are.equal(2, #graph.associations)
        assert.are.equal(1, saved)
    end)

    it("does not acknowledge what could not be saved", function()
        plugin.store = setmetatable({ save = function() return false end }, { __index = store })
        assert.is_nil(plugin:applyCompanionEdits({ { id = 5, kind = "person", person = "I0002", fields = { occupation = "x" } } }, "s"))
        assert.are.equal(0, plugin:appliedCompanionEdits("s"))
    end)

    it("skips an edit it cannot apply without blocking the next ones", function()
        assert.are.equal(3, plugin:applyCompanionEdits({
            { id = 1, kind = "person", person = "@I0999@", fields = { occupation = "x" } },
            { id = 2, kind = "relation", action = "add", role = "parent", me = "@I0004@", other = "@I0002@" },
            { id = 3, kind = "person", person = "@I0001@", fields = { occupation = "Roi" } },
        }, "s"))
        assert.are.equal("Roi", graph.people.I0001.occupation)
        assert.are.equal("parent", role("I0002", "I0004"))
    end)

    it("reports an edit it could not apply until the server knows", function()
        local _, failed = plugin:applyCompanionEdits({
            { id = 1, kind = "person", person = "@I0999@", fields = { occupation = "x" } },
            { id = 2, kind = "relation", action = "remove", role = "spouse", me = "@I0004@", other = "@I0002@" },
        }, "s")
        assert.are.equal(1, failed) -- removing a link that is already gone is no failure
        assert.are.equal(1, plugin:failedCompanionEdits("s")[1].id)
        assert.are.equal("missing_person", plugin:failedCompanionEdits("s")[1].reason)
        plugin:forgetFailedCompanionEdits("s", 2)
        assert.is_nil(plugin:failedCompanionEdits("s"))
        assert.are.equal(2, plugin:appliedCompanionEdits("s"))
    end)

    it("keeps corrections when the books feed the graph again", function()
        plugin:applyCompanionEdits({ { id = 1, kind = "person", person = "@I0002@", fields = {
            aliases = { "La Reine blanche" }, traits = { description = "Courte." }, occupation = "", birth = false,
        } } }, "s")
        graph.people.I0002.aliases = { "La Reine blanche" }
        feed({ name = "Clémence de Hongrie", aliases = {}, occupation = "Reine", birth_date = "ABT 1293",
            description = "Une longue description écrite par l'IA, encore plus longue." })
        local view = store:resolvePersonAt(graph.people.I0002, ctx)
        assert.are.equal("La Reine blanche", table.concat(view.aliases, ","))
        assert.are.equal("Courte.", view.description)
        assert.is_nil(view.occupation)
        assert.is_nil(view.birth_date)
    end)

    it("keeps a removed alias out, and still accepts one revealed later", function()
        graph.people.I0002.aliases = { "La reine", "Donna Clemenza" }
        plugin:applyCompanionEdits({ { id = 1, kind = "person", person = "@I0002@", fields = { aliases = { "Donna Clemenza", "La Reine blanche" } } } }, "s")
        feed({ name = "Clémence de Hongrie", aliases = { "La reine", "Reine Clémence" } })
        assert.are.equal("Donna Clemenza,La Reine blanche,Reine Clémence", table.concat(store:resolvePersonAt(graph.people.I0002, ctx).aliases, ","))
    end)

    describe("once the reader has decided how two people are linked", function()
        local function analyzed(rela, note, chapter)
            store:mergeAnalyzedRelations(graph, { relations = { {
                kind = "ASSO", from = "Louis X de France", to = "Béatrice de Hongrie", from_role = rela, to_role = "Adversaire",
                note = note, label = "ennemis", visible_from = { book_index = 4, chapter_index = chapter or 2 },
            } } }, { book_index = 4, chapter_index = 10 })
        end
        local function links()
            local out = {}
            for _, a in ipairs(graph.associations) do table.insert(out, a.from .. ":" .. a.rela .. ":" .. tostring(a.note)) end
            table.sort(out)
            return table.concat(out, "|")
        end
        local function edited(...)
            local list = { ... }
            for i, edit in ipairs(list) do edit.id, edit.kind, edit.me, edit.other = i, "relation", "I0001", "I0003" end
            plugin:applyCompanionEdits(list, "s")
        end
        before_each(function()
            graph.built_book, graph.built_chapter = 4, 10
            analyzed("Rival", "Note de l'IA.")
        end)

        it("keeps a changed role, its note and its label through a new feed", function()
            edited({ action = "remove", role = "other", rela = "Rival", otherRela = "Adversaire" },
                { action = "add", role = "other", myRole = "Protecteur", theirRole = "Protégée", note = "Corrigé." })
            local before = links()
            assert.truthy(before:find("I0001:Protecteur:Corrigé.", 1, true))
            analyzed("Rival", "Note de l'IA.")
            analyzed("Protecteur", "Autre note de l'IA.")
            store:normalizeAssociations(graph)
            assert.are.equal(before, links())
            for _, entry in pairs(store:snapshotAt(graph, ctx).pair_labels) do assert.are_not.equal("ennemis", entry.label) end
        end)

        it("keeps a removed link out, and lets a later chapter add a new one", function()
            edited({ action = "remove", role = "other", rela = "Rival", otherRela = "Adversaire" })
            analyzed("Rival", "x")
            analyzed("Cousin", "x")
            assert.are.equal("", links())
            analyzed("Allié", "Ils se réconcilient.", 12)
            assert.truthy(links():find("Allié", 1, true))
        end)

        it("does the same for a text changed on the device, on both people", function()
            local asso
            for _, a in ipairs(graph.associations) do if a.from == "I0001" then asso = a end end
            store:editAssociation(graph, asso, "rela", "Protecteur")
            store:editAssociation(graph, asso, "to_role", "Protégée")
            store:editAssociation(graph, asso, "note", "Corrigé.")
            assert.are.equal("I0001:Protecteur:Corrigé.|I0003:Protégée:Corrigé.", links())
            analyzed("Rival", "Note de l'IA.")
            assert.are.equal("I0001:Protecteur:Corrigé.|I0003:Protégée:Corrigé.", links())
            local ged = Gedcom.write(store:snapshotAt(graph, ctx), {})
            assert.truthy(ged:find("2 FROM Protecteur\n2 TO Protégée", 1, true))
        end)

        it("still answers when the reader asks the AI about that pair", function()
            edited({ action = "remove", role = "other", rela = "Rival", otherRela = "Adversaire" })
            assert.is_true(store:stateRelation(graph, "I0001", "I0003", nil, function()
                analyzed("Mécène", "Demandé.")
                return true
            end))
            assert.truthy(links():find("Mécène", 1, true))
        end)
    end)

    describe("on the device's own character sheet", function()
        local sheet, refreshes, rebuilds
        before_each(function()
            local mock = createMockPlugin()
            for _, name in ipairs({ "xray_data", "xray_fetch", "xray_temporal_gates", "xray_horizon", "xray_entity_edit", "xray_entity_names" }) do
                for k, v in pairs(require(name)) do if type(v) == "function" or type(v) == "boolean" then mock[k] = v end end
            end
            for k, v in pairs(plugin) do mock[k] = v end
            plugin = mock
            plugin.getCurrentDocPage = function() return 50 end
            plugin.getCurrentChapterIndex = function() return 10 end
            plugin.getChapterPageBounds = function() return nil, nil end
            plugin.cache_manager = { isReadOnly = function() return false end, loadCache = function() return {} end }
            sheet = { name = "Clémence de Hongrie", graph_id = "I0002", aliases = { "La reine", "Donna Clemenza", "Sœur Clémence" },
                alias_visible_from = { ["sœur clémence"] = { chapter_index = 20, page_hint = 300 } }, description = "Reine." }
            graph.people.I0002.aliases = { "La reine", "Donna Clemenza" }
            plugin.characters, plugin.locations, plugin.terms, plugin.historical_figures = { sheet }, {}, {}, {}
            plugin.book_data = { characters = plugin.characters }
            refreshes, rebuilds = 0, 0
            plugin.afterEntriesChanged = function() refreshes = refreshes + 1 end
            plugin.onEntryContentEdited = function() rebuilds = rebuilds + 1 end
        end)

        it("shows a name and aliases changed on the website, and keeps later aliases", function()
            plugin:applyCompanionEdits({ { id = 1, kind = "person", person = "@I0002@", fields = {
                name = "Clémence d'Anjou", aliases = { "Donna Clemenza", "La Reine blanche" }, occupation = "Reine",
            } } }, "s")
            assert.are.equal("Clémence d'Anjou", sheet.name)
            assert.are.equal("Donna Clemenza,Sœur Clémence,La Reine blanche", table.concat(sheet.aliases, ","))
            assert.are.equal("Clémence de Hongrie", sheet.match_names[1])
            assert.are.equal(1, refreshes)
            assert.are.equal(0, rebuilds)
            assert.are.equal("function", type(plugin.pinReaderEdit))
        end)

        it("sends a name and aliases changed on the device, without later aliases", function()
            assert.is_true(plugin:renameEntity(sheet, "Clémence d'Anjou", "book"))
            plugin:removeEntityAlias(sheet, "La reine", "book")
            plugin:addEntityAlias(sheet, "La Reine blanche", "book")
            -- Another volume still uses the old name and alias.
            feed({ name = "Clémence de Hongrie", aliases = { "La reine" } })
            local view = store:resolvePersonAt(graph.people.I0002, ctx)
            assert.are.equal("Clémence d'Anjou", view.name)
            assert.are.equal("Donna Clemenza,La Reine blanche", table.concat(view.aliases, ","))
        end)

        it("gives the old name back on reset", function()
            plugin:renameEntity(sheet, "Clémence d'Anjou", "book")
            plugin:resetEntityEdits(sheet)
            assert.are.equal("Clémence de Hongrie", graph.people.I0002.name)
            assert.are.equal("La reine,Donna Clemenza", table.concat(graph.people.I0002.aliases, ","))
        end)
    end)

    it("lets a later chapter update a corrected role, but not an earlier one", function()
        graph.people.I0002.states = { { book_index = 4, chapter_index = 3, role = "Ancien" }, { book_index = 4, chapter_index = 12, role = "Exilée" } }
        plugin:applyCompanionEdits({ { id = 1, kind = "person", person = "I0002", fields = { traits = { role = "Régente" } } } }, "s")
        assert.are.equal("Régente", store:resolvePersonAt(graph.people.I0002, ctx).role)
        assert.are.equal("Exilée", store:resolvePersonAt(graph.people.I0002, { book_index = 4, chapter_index = 13 }).role)
    end)

    it("still recognises a renamed person under the old name", function()
        plugin:applyCompanionEdits({ { id = 1, kind = "person", person = "I0002", fields = { name = "Clémence d'Anjou" } } }, "s")
        feed({ name = "Clémence de Hongrie", role = "Reine" })
        local count = 0
        for _ in pairs(graph.people) do count = count + 1 end
        assert.are.equal(4, count)
        assert.are.equal("Clémence d'Anjou", graph.people.I0002.name)
    end)

    it("removes a parent for good, with the siblings that came from him", function()
        assert.are.equal("sibling", role("I0002", "I0003"))
        plugin:applyCompanionEdits({ { id = 1, kind = "relation", action = "remove", role = "parent", me = "@I0003@", other = "@I0004@" } }, "s")
        assert.is_nil(role("I0003", "I0004"))
        assert.is_nil(role("I0002", "I0003"))
        assert.is_true(graph.deleted_relationships["I0004|I0003|parent"])
        plugin:applyCompanionEdits({ { id = 2, kind = "relation", action = "add", role = "parent", me = "@I0003@", other = "@I0004@" } }, "s")
        assert.are.equal("parent", role("I0003", "I0004"))
    end)

    it("removes an association on both sides", function()
        plugin:applyCompanionEdits({
            { id = 1, kind = "relation", action = "add", role = "other", me = "I0001", other = "I0003", myRole = "Rival", theirRole = "Ennemie" },
            { id = 2, kind = "relation", action = "remove", role = "other", me = "I0001", other = "I0003", rela = "Rival", otherRela = "Ennemie" },
        }, "s")
        assert.are.equal(0, #graph.associations)
    end)

    it("adds and deletes people", function()
        plugin:applyCompanionEdits({
            { id = 1, kind = "person", person = "@I912345@", create = true, fields = { name = "Guccio Baglioni", sex = "M", death = { date = "", place = "" } } },
            { id = 2, kind = "relation", action = "add", role = "spouse", me = "@I912345@", other = "@I0003@" },
            { id = 3, kind = "delete", person = "@I0001@" },
        }, "s")
        assert.are.equal("spouse", role("I912345", "I0003"))
        assert.is_nil(graph.people.I0001)
        assert.truthy(Gedcom.write(store:snapshotAt(graph, ctx), {}):find("1 DEAT", 1, true))
    end)

    it("tells the website which links were removed", function()
        graph.deleted_relationships = { ["I0002|I0003|sibling"] = true }
        local sidecar = RichFields.buildSidecar(store:snapshotAt(graph, ctx), ctx)
        assert.are.equal("I0002|I0003|sibling", table.concat(sidecar.removed_links, ","))
    end)

    it("carries an edit made on the device, and drops it on reset", function()
        plugin:pinReaderEdit({ name = "Clémence de Hongrie" }, "description", "Corrigé ici.")
        assert.are.equal("Corrigé ici.", store:resolvePersonAt(graph.people.I0002, ctx).description)
        plugin:unpinReaderEdits({ name = "Clémence de Hongrie" })
        assert.is_nil(graph.people.I0002.pins)
        feed({ name = "Clémence de Hongrie", description = "De l'IA." })
        assert.are.equal("De l'IA.", graph.people.I0002.description)
    end)

    it("sends a snapshot that acknowledges the edits it just took in", function()
        plugin:receiveCompanionEdits({ { id = 7, kind = "person", person = "I0001", fields = { occupation = "Roi" } } }, "s", { silent = true })
        assert.are.equal(1, snapshots)
        assert.are.equal(7, plugin:appliedCompanionEdits("s"))
        plugin:receiveCompanionEdits({}, "s", { silent = true })
        assert.are.equal(1, snapshots)
    end)

    describe("over the network", function()
        local json = require("json")
        local ui = package.loaded["ui/uimanager"]
        local decode, schedule, url, answer
        before_each(function()
            decode, schedule = json.decode, ui.scheduleIn
            json.decode = function(body) return body end
            ui.scheduleIn = function(_, _, callback) callback() end
            plugin.ai_helper = { settings = { companion_url = "http://c.test", companion_token = "k" } }
            plugin.getSeriesGraphContext = function() return ctx end
            plugin.httpGetJsonAsync = function(_, u, _, callback) url = u; callback(200, answer) end
            plugin.liveSyncStatePath = function() return nil end
        end)
        after_each(function() json.decode, ui.scheduleIn = decode, schedule end)

        it("fetches waiting edits when a sync answer announces them", function()
            answer = { ok = true, edits = { { id = 9, kind = "person", person = "I0001", fields = { occupation = "Roi" } } } }
            assert.is_false(plugin:noticeCompanionEdits({ state = { pending_edits = 0 } }))
            assert.is_nil(url)
            assert.is_true(plugin:noticeCompanionEdits({ state = { pending_edits = 1 } }))
            assert.truthy(url:find("edits_only=1", 1, true))
            assert.are.equal("Roi", graph.people.I0001.occupation)
            assert.are.equal(1, snapshots)
            assert.is_false(plugin._live_sync_in_progress)
        end)

        it("sends a snapshot when the website asks for one", function()
            answer = { ok = true, edits = {}, sync_requested = true }
            assert.is_true(plugin:noticeCompanionEdits({ state = { pending_edits = 0, sync_requested_at = "2026-12-30T10:00:00Z" } }))
            assert.are.equal(1, snapshots)
            answer.sync_requested = false
            plugin:pullCompanionUpdates({ silent = true })
            assert.are.equal(1, snapshots)
        end)
    end)
end)
