require("spec/spec_helper")

describe("people named in a chapter", function()
    local People = require("xray_chapter_people")
    local Companion = require("xray_companion")
    local host, people
    local ctx = { slug = "s", book_index = 2, chapter_index = 3 }

    local function hit(text, name, page, category)
        return { matched_text = text, entity_name = name, page = page, category = category or "character", start_xp = "x" .. page }
    end

    before_each(function()
        people = {
            I1 = { id = "I1", name = "Anna de Clairval", aliases = { "Anna" } },
            I2 = { id = "I2", name = "Tom Hale", aliases = { "Captain Hale", "Tom" } },
            I3 = { id = "I3", name = "Tom Reed", aliases = { "Tom" } },
        }
        host = setmetatable({ getCurrentChapterIndex = function(_, page) return math.ceil(page / 10) end }, { __index = People })
        host.entity_xp_matches = {
            hit("Anna de Clairval", "Anna de Clairval", 5), hit("Captain Hale", "Tom Hale", 21), hit("Anna", "Anna de Clairval", 25),
            hit("Tom", "Tom", 22), hit("Not Met", "Not Met", 23), hit("Tom Reed", "Tom Reed", 35), hit("Harbour", "Harbour", 24, "location"),
        }
    end)

    it("are found by the names of the text, up to the reader's chapter", function()
        local named = host:peopleNamedByChapter(people, ctx)
        assert.are.same({ "@I1@" }, named[1])
        assert.are.same({ "@I1@", "@I2@" }, named[3]) -- "Tom" alone could be either: nobody
        assert.is_nil(named[4])
    end)

    it("are not guessed from a description or a shared first name", function()
        people.I3.aliases = { "The lame man", "Tom" }
        host.entity_xp_matches = { hit("The lame man", "Tom Reed", 21), hit("Tom", "Tom Reed", 22), hit("Reed", "Tom Hale", 23), hit("Anna de Clairval", "Anna de Clairval", 11) }
        assert.are.same({ "@I3@" }, host:peopleNamedByChapter(people, ctx)[3]) -- "Reed": only one can be called so
        host.characters = { { name = "Mark Reed" }, { name = "Tom Reed" } } -- the reader has not met Mark yet
        assert.is_nil(host:peopleNamedByChapter(people, ctx)[3])
        host.characters, host.entity_xp_matches[3] = nil, nil
        assert.is_nil(host:peopleNamedByChapter(people, ctx)[3])
    end)

    it("have a first page in the reader's chapter", function()
        host.getChapterPageBounds = function() return 21, 30 end
        host.characters = { { name = "Tom Hale", aliases = { "Captain Hale", "Old Hale" } } }
        local pages = host:firstPagesInChapter(ctx)
        assert.are.equal(21, pages["tom hale"])
        assert.are.equal(21, pages["old hale"])
        assert.is_nil(pages["anna de clairval"]) -- only by first name here
        assert.are.equal(pages, host:firstPagesInChapter(ctx))
    end)

    it("come with the places named there, those the companion knows", function()
        table.insert(host.entity_xp_matches, hit("the port", "The Port", 26, "location"))
        table.insert(host.entity_xp_matches, hit("Hidden Cove", "Hidden Cove", 27, "location")) -- not reached yet: not in the list
        table.insert(host.entity_xp_matches, hit("Harbour", "Harbour", 45, "location")) -- a later chapter
        local places = { { name = "Harbour" }, { name = "Orly", aliases = { "The Port" } } }
        assert.are.same({ [3] = { "Harbour", "Orly" } }, host:placesNamedByChapter(places, ctx))
        local sidecar = { places = places, books = { { index = 2, chapters = { { chapter_index = 1 }, { chapter_index = 3 } } } } }
        assert.is_true(host:addNamedPeople(sidecar, people, ctx))
        assert.are.same({ "Harbour", "Orly" }, sidecar.books[1].chapters[2].named_places)
        assert.is_nil(sidecar.books[1].chapters[1].named_places)
    end)

    describe("on the page being read", function()
        local page
        before_each(function()
            page = 22
            host.getCurrentDocPage = function() return page end
            host.ui = { document = { compareXPointers = function(_, a, b) return a < b and 1 or a > b and -1 or 0 end } }
            local function at(text, name, number, from, category)
                local match = hit(text, name, number)
                match.start_xp, match.end_xp, match.category = from, from + #text, category or match.category
                return match
            end
            host.entity_xp_matches = {
                at("Tom Hale", "Tom Hale", 22, 500), at("Anna de Clairval", "Anna de Clairval", 22, 100),
                at("Anna", "Somebody", 22, 100), at("Tom Hale", "Tom Hale", 22, 900),
                at("Orly", "Orly", 22, 50, "location"), at("Tom Hale", "Tom Hale", 25, 10),
            }
            ctx.page = 22
        end)
        local function names(list)
            local out = {}
            for i, id in ipairs(list) do out[i] = people[id:gsub("@", "")].name end
            return table.concat(out, ", ")
        end

        it("come in reading order, each once", function()
            assert.are.equal("Anna de Clairval, Tom Hale", names(host:peopleOnPage(people, ctx)))
            page, ctx.page = 25, 25
            assert.are.equal("Tom Hale", names(host:peopleOnPage(people, ctx)))
        end)

        it("are an empty list when nobody is named, and nothing when it is not known", function()
            page, ctx.page = 23, 23
            assert.are.same({}, host:peopleOnPage(people, ctx))
            page = 90 -- looking at the notes
            assert.is_nil(host:peopleOnPage(people, ctx))
            page, host.entity_xp_matches = 23, nil
            assert.is_nil(host:peopleOnPage(people, ctx))
        end)

        it("are only those already met", function()
            local met = {}
            for id, person in pairs(people) do if person.name ~= "Tom Hale" then met[id] = person end end
            assert.are.equal("Anna de Clairval", names(host:peopleOnPage(met, ctx)))
        end)

        it("are not those of another chapter whose pages were counted in an earlier layout", function()
            local Scanner = require("xray_entityscanner")
            -- Twice as many pages now. This chapter was numbered anew, the one before it was not.
            local now = { [10] = 12, [20] = 40, [30] = 44, [40] = 45 }
            host.livePagesOfMatches = Scanner.livePagesOfMatches
            host.ui.document.getPageCount = function() return 200 end
            host.ui.document.getDocumentRenderingHash = function() return "new" end
            host.ui.document.getPageFromXPointer = function(_, xp) return now[xp] end
            host._entity_pages_partial, host._entity_bucket_render_hash, host._entity_bucket_page_count = true, "new", 200
            host.getChapterPageBounds = function() return 41, 60 end
            local function at(text, name, xp, stored)
                return { matched_text = text, entity_name = name, category = "character", page = stored, start_xp = xp, end_xp = xp + 1 }
            end
            host.entity_xp_matches = {
                at("Tom Reed", "Tom Reed", 20, 45), -- old number of the earlier chapter: the page of now
                at("Tom Hale", "Tom Hale", 30, 44), at("Anna de Clairval", "Anna de Clairval", 40, 45),
            }
            host.entity_matches_by_page = { [44] = { host.entity_xp_matches[2] }, [45] = { host.entity_xp_matches[1], host.entity_xp_matches[3] } }
            page, ctx.page = 45, 45
            assert.are.equal("Anna de Clairval", names(host:peopleOnPage(people, ctx)))
            -- Nor do they count as "named just before"
            assert.are.equal(people.I2, host:personBehindName("Tom", 45, 39, { people.I2, people.I3 }))
            host.characters = { people.I1, people.I2, people.I3 }
            local first = host:firstPagesInChapter(ctx)
            assert.are.equal(44, first["tom hale"])
            assert.is_nil(first["tom reed"])
            host.getCurrentChapterIndex = function(_, number) return number <= 40 and 2 or 3 end
            assert.are.same({ "@I3@" }, host:peopleNamedByChapter(people, ctx)[2])
        end)

        it("travel with the position, and are left out while they are not known", function()
            local graph = { people = people }
            local plugin = setmetatable({ _series_graph = graph, getSeriesGraphStore = function() return { isPersonVisible = function() return true end } end },
                { __index = function(_, key) return Companion[key] or host[key] end })
            local payload = {}
            plugin:addPagePeople(payload, ctx)
            assert.are.equal(2, #payload.page_people)
            page, ctx.page, payload = 23, 23, {}
            plugin:addPagePeople(payload, ctx)
            assert.are.equal(0, #payload.page_people)
            assert.is_true(getmetatable(payload.page_people).__is_luajson_array) -- [] and not {}
            page, payload = 90, {}
            plugin:addPagePeople(payload, ctx)
            assert.is_nil(payload.page_people)
        end)

        it("leave the website at once when their last word goes", function()
            local Words = require("xray_reader_words")
            local filter, posted, synced = Words.filter, {}, 0
            local plugin = setmetatable({ _series_graph = { people = people }, getSeriesGraphStore = function() return { isPersonVisible = function() return true end } end,
                getSeriesGraphContext = function() return ctx end, companionConfigured = function() return true end, scheduleCompanionSync = function() synced = synced + 1 end,
                companionSettings = function() return { url = "http://here", token = "t" } end, buildCompanionManifest = function() return {} end,
                companionNeedsSnapshot = function() return false end, httpPostJsonAsync = function(_, _, payload) table.insert(posted, payload) end,
                _companion_snapshot_at = { named = Companion.NAMED_LISTS } },
                { __index = function(_, key) return Companion[key] or host[key] end })
            plugin:syncCompanionPosition(ctx)
            assert.are.equal("Anna de Clairval, Tom Hale", names(posted[1].page_people))
            assert.is_nil(posted[1].page_people_gone)
            Words.filter = function(_, list)
                local kept = {}
                for _, match in ipairs(list) do if match.matched_text ~= "Tom Hale" then kept[#kept + 1] = match end end
                return kept
            end
            local ok, why = pcall(function()
                plugin:companionNamesChanged()
                assert.are.equal(1, synced)
                assert.is_nil(plugin._companion_snapshot_at.named) -- the chapters go again too
                plugin:syncCompanionPosition(ctx)
                assert.are.equal("Anna de Clairval", names(posted[2].page_people))
                assert.are.equal("Tom Hale", names(posted[2].page_people_gone))
                assert.is_nil((host:peopleNamedByChapter(people, ctx) or {})[9])
            end)
            Words.filter = filter
            if not ok then error(why, 0) end
            plugin:companionNamesChanged()
            plugin:syncCompanionPosition(ctx)
            assert.are.equal("Anna de Clairval, Tom Hale", names(posted[3].page_people))
            assert.is_nil(posted[3].page_people_gone)
        end)

        it("cover both pages of a wide screen", function()
            host.ui.document.getVisiblePageCount = function() return 2 end
            page, ctx.page = 24, 24
            assert.are.equal("Tom Hale", names(host:peopleOnPage(people, ctx)))
        end)

        it("read a first name as a reader does, and keep the reader's own choice", function()
            local lone = hit("Tom", "Somebody", 30)
            lone.start_xp, lone.end_xp = 5, 8
            table.insert(host.entity_xp_matches, lone)
            page, ctx.page = 30, 30
            -- One rule: the one behind the underlines
            local Scanner = require("xray_entityscanner")
            for _, name in ipairs({ "_bareNameClaims", "personAppearsInChapter" }) do host[name] = Scanner[name] end
            host.resolveBarePersonMatch = function(...)
                host._bare_claims = nil -- the texts change under the test within a second
                return Scanner.resolveBarePersonMatch(...)
            end
            host.characters = { people.I1, people.I2, people.I3 }
            local function underline() return (host:resolveBarePersonMatch("Tom", 30, 5)) end
            assert.are.equal(people.I2, underline())
            -- The last one named in full in this chapter
            assert.are.equal("Tom Hale", names(host:peopleOnPage(people, ctx)))
            table.insert(host.entity_xp_matches, { matched_text = "Tom Reed", entity_name = "Tom Reed", category = "character", page = 29, start_xp = 1, end_xp = 9 })
            assert.are.equal("Tom Reed", names(host:peopleOnPage(people, ctx)))
            host.entity_xp_matches[#host.entity_xp_matches].page, host._full_names = 26, nil -- once, pages ago: in passing
            assert.are.equal("Tom Hale", names(host:peopleOnPage(people, ctx)))
            local again = hit("Tom", "Somebody", 28) -- but the name went on being used
            table.insert(host.entity_xp_matches, 1, again)
            assert.are.equal("Tom Reed", names(host:peopleOnPage(people, ctx)))
            table.remove(host.entity_xp_matches, 1)
            host.entity_xp_matches[#host.entity_xp_matches].page, host._full_names = 29, nil
            host.mentionBlockedNames = function() return { ["tom reed"] = true } end -- "it is not him"
            assert.are.equal("Tom Hale", names(host:peopleOnPage(people, ctx)))
            host.mentionBlockedNames = nil
            -- Nobody in this chapter: only the one it nearly always means
            host.getChapterPageBounds = function() return 30, 40 end
            assert.are.equal("Tom Hale", names(host:peopleOnPage(people, ctx))) -- three times against one
            table.insert(host.entity_xp_matches, { matched_text = "Tom Reed", entity_name = "Tom Reed", category = "character", page = 27, start_xp = 1, end_xp = 9 })
            assert.are.same({}, host:peopleOnPage(people, ctx))
            assert.is_nil(underline())
            assert.is_true(select(2, host:resolveBarePersonMatch("Tom", 30, 5)))
            -- Only one of them has a part in this chapter: no guess is needed
            people.I3.states = { { page_hint = 30 } }
            assert.are.equal(people.I3, underline())
            assert.are.equal("Tom Reed", names(host:peopleOnPage(people, ctx)))
            -- Unless the book speaks of another Tom: that part may be a line said in passing
            for _ = 1, 9 do table.insert(host.entity_xp_matches, { matched_text = "Tom Hale", entity_name = "Tom Hale", category = "character", page = 12, start_xp = 1, end_xp = 9 }) end
            assert.is_nil(underline())
            assert.is_true(select(2, host:resolveBarePersonMatch("Tom", 30, 5)))
            for _ = 1, 9 do table.remove(host.entity_xp_matches) end
            assert.are.equal(people.I3, underline())
            host.mentionBindingFor = function(_, text) return text == "Tom" and { item = { name = "Anna de Clairval" } } or nil end
            assert.are.equal("Anna de Clairval", names(host:peopleOnPage(people, ctx)))
        end)
    end)

    it("go to the chapters of the open book only", function()
        local sidecar = { books = { { index = 1, chapters = { { chapter_index = 3 } } }, { index = 2, chapters = { { chapter_index = 1 }, { chapter_index = 2 }, { chapter_index = 3 } } } } }
        assert.is_true(host:addNamedPeople(sidecar, people, ctx))
        assert.is_nil(sidecar.books[1].chapters[1].named)
        assert.are.same({ "@I1@" }, sidecar.books[2].chapters[1].named)
        assert.is_nil(sidecar.books[2].chapters[2].named)
        host.entity_xp_matches = nil
        assert.is_false(host:addNamedPeople(sidecar, people, ctx))
    end)

    it("are sent once the text is known, and only once", function()
        for name, fn in pairs(Companion) do if host[name] == nil then host[name] = fn end end
        host._companion_has_snapshot, host._companion_last = true, { book_index = 2, chapter_index = 3 }
        host._companion_snapshot_at = { book_index = 2, chapter_index = 3 }
        assert.is_true(host:companionNeedsSnapshot(ctx))
        host._companion_snapshot_at.named = Companion.NAMED_LISTS
        assert.is_false(host:companionNeedsSnapshot(ctx))
        host._companion_snapshot_at.named, host.entity_xp_matches = nil, nil
        assert.is_false(host:companionNeedsSnapshot(ctx))
    end)
end)
