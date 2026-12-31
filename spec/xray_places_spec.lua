require("spec/spec_helper")

local Places = require("xray_places")

describe("xray_places", function()
    it("prefers the Wikipedia page whose title matches the place", function()
        local payload = {
            query = {
                pages = {
                    ["1"] = {
                        title = "Conciergerie de Paris",
                        fullurl = "https://fr.wikipedia.org/wiki/Conciergerie_de_Paris",
                        coordinates = { { lat = 48.85, lon = 2.34 } },
                    },
                    ["2"] = {
                        title = "Palais de la Cité",
                        fullurl = "https://fr.wikipedia.org/wiki/Palais_de_la_Cité",
                        coordinates = { { lat = 48.8558, lon = 2.3446 } },
                    },
                },
            },
        }
        local hit = Places.pickSearchHit(payload, "Palais de la Cité", "fr")
        assert.are.equal("Palais de la Cité", hit.wikipedia_title)
        assert.are.equal(48.8558, hit.lat)
        assert.are.equal("fr", hit.wikipedia_lang)
    end)

    it("ignores pages without coordinates and weak title matches", function()
        local payload = {
            query = {
                pages = {
                    ["1"] = {
                        title = "Philippe IV le Bel",
                        fullurl = "https://fr.wikipedia.org/wiki/Philippe_IV_le_Bel",
                    },
                    ["2"] = {
                        title = "Conciergerie de Paris",
                        fullurl = "https://fr.wikipedia.org/wiki/Conciergerie_de_Paris",
                        coordinates = { { lat = 48.85, lon = 2.34 } },
                    },
                },
            },
        }
        assert.is_nil(Places.pickSearchHit(payload, "Palais imaginaire", "fr"))
    end)

    it("builds a French Wikipedia search URL for the plugin language", function()
        local url = Places.searchUrl("Vincennes", "fr")
        assert.truthy(url:find("fr.wikipedia.org", 1, true))
        assert.truthy(url:find("Vincennes", 1, true))
    end)

    it("does not export a place that has no coordinates", function()
        assert.is_nil(Places.placeRecord({ name = "Château inventé", geo_status = "unresolved" }))
        local record = Places.placeRecord({
            name = "Paris",
            lat = 48.85,
            lon = 2.35,
        })
        assert.are.equal("Paris", record.name)
    end)

    it("knows a place is reached although the pages have moved since it was scanned", function()
        local gate = { chapter_index = 5, page_hint = 67, chapter_pct = 0, ch_start_page = 67, ch_end_page = 79 }
        local later = { chapter_index = 5, page_hint = 73, chapter_pct = 0.5, ch_start_page = 67, ch_end_page = 79 }
        local plugin = setmetatable({ locations = {
            { name = "Orly", lat = 1, lon = 2, visible_from = gate },
            { name = "Villemont", lat = 1, lon = 2, visible_from = later },
        }, cache_manager = {} }, { __index = require("xray_places") })
        local pct = 0
        local ctx = { book_index = 1, chapter_index = 5, page = 61, is_gate_unlocked = function(g) return g.chapter_pct <= pct end }
        assert.are.equal("Orly", plugin:collectCompanionPlaces(ctx)[1].name)
        assert.are.equal(1, plugin:placesReached(ctx))
        assert.are.same({ villemont = true }, plugin:unreachedPlaces(ctx))
        pct = 0.6
        assert.are.equal(2, #plugin:collectCompanionPlaces(ctx))
        assert.are.equal(2, plugin:placesReached(ctx)) -- one more: the website gets it
    end)

    it("says on the sheet that it is a place, and whether it is on the map", function()
        local Sheet = require("xray_sheet")
        local function kind(place) return Sheet.fieldsFor({}, place, "location")[1].value end
        assert.are.equal("Place", kind({ name = "Orly", lat = 1, lon = 2 }))
        assert.are.equal("Place, approximate position on the map", kind({ name = "Orly", lat = 1, lon = 2, geo_accuracy_km = 3 }))
        assert.are.equal("Place, not on the map yet", kind({ name = "Orly" }))
    end)

    describe("shown on the companion's map from its sheet", function()
        local UIManager, plugin, shown, sent, answer, original
        before_each(function()
            UIManager, shown, sent, answer = require("ui/uimanager"), {}, {}, { 200, '{"ok":true,"page_open":true}' }
            original = UIManager.show
            UIManager.show = function(_, w) table.insert(shown, w) end
            plugin = setmetatable({
                companionConfigured = function() return true end,
                companionSettings = function() return { url = "http://pc/", token = "secret" } end,
                getSeriesGraphContext = function() return { slug = "saga", series_name = "Saga" } end,
                httpRequestAsync = function(_, method, url, body, token, callback)
                    table.insert(sent, { method, url, require("json").decode(body), token })
                    callback(answer[1], answer[2])
                end,
                companionAddress = function() return "address", true end,
                openCompanionSite = function(self, address) self.opened = address end,
            }, { __index = require("xray_places") })
        end)
        after_each(function() UIManager.show = original end)
        local place = { name = "Orly", lat = 1.5, lon = 2.5, geo_accuracy_km = 2 }

        it("sends the whole place to the page that is open", function()
            assert.is_true(plugin:canShowPlaceOnMap(place))
            plugin:showPlaceOnMap(place)
            assert.are.equal("http://pc/api/live/show-place", sent[1][2])
            assert.are.equal("saga", sent[1][3].series_slug)
            assert.are.equal(1.5, sent[1][3].place.lat)
            assert.are.equal(2, sent[1][3].place.geo_accuracy_km)
            assert.is_truthy(shown[1].args.text:find("Orly", 1, true))
        end)

        it("offers to open the website when no page is open, and says when nobody answers", function()
            answer[2] = '{"ok":true,"page_open":false}'
            plugin:showPlaceOnMap(place)
            shown[1].buttons[1][2].callback()
            assert.are.equal("address", plugin.opened)
            answer = { nil, "timeout" }
            plugin:showPlaceOnMap(place)
            assert.are.equal("X-Ray: the companion does not answer.", shown[2].args.text)
            plugin.companionConfigured = function() return false end
            assert.is_false(plugin:canShowPlaceOnMap(place))
        end)

        it("looks for the coordinates first when there are none", function()
            local missing, asked = { name = "Brest" }, nil
            plugin.locateRealPlacesInBackground = function(_, opts, after) asked = opts.only after() end
            plugin:showPlaceOnMap(missing)
            assert.are.equal(missing, asked)
            assert.are.equal(0, #sent)
            plugin.locateRealPlacesInBackground = function(_, opts, after) opts.only.lat, opts.only.lon = 1, 2 after() end
            plugin:showPlaceOnMap(missing)
            assert.are.equal("Brest", sent[1][3].place.name)
        end)
    end)

    it("keeps an approximate place with its error margin in kilometres", function()
        local parsed = Places.parseAiPlaces({
            places = {
                {
                    name = "Manoir de Cressay",
                    real = false,
                    approximate = true,
                    lat = 48.81,
                    lon = 1.90,
                    accuracy_km = 6,
                },
            },
        }, "fr")
        local hit = parsed[Places.fold("Manoir de Cressay")]
        assert.are.equal("approximate", hit.geo_status)
        assert.are.equal(6, hit.geo_accuracy_km)
        local location = { name = "Manoir de Cressay" }
        Places.applyResult(location, hit)
        local record = Places.placeRecord(location)
        assert.are.equal(48.81, record.lat)
        assert.are.equal(6, record.geo_accuracy_km)
        assert.are.equal("approximate", record.geo_status)
    end)

    it("applies coordinates returned with a chapter location", function()
        local plugin = {
            loc = { getLanguage = function() return "fr" end },
            locations = { { name = "Palais de la Cité" } },
        }
        local applied = Places.applyChapterPlaces(plugin, {
            new_locations = {
                {
                    name = "Palais de la Cité",
                    lat = 48.8558,
                    lon = 2.3446,
                    wikipedia_title = "Palais de la Cité",
                },
            },
        })
        assert.are.equal(1, applied)
        assert.are.equal(48.8558, plugin.locations[1].lat)
        assert.truthy(plugin.locations[1].wikipedia_url:find("Palais_de_la_Cit", 1, true))
    end)

    it("asks again for a place left unresolved before approximate placement", function()
        assert.is_true(Places.needsLookup({ name = "Cabinet de Nogaret", geo_status = "unresolved" }))
        assert.is_false(Places.needsLookup({
            name = "Cabinet de Nogaret",
            geo_status = "unresolved",
            geo_approx_checked = true,
        }))
    end)

    it("reads coordinates and a French Wikipedia title from the AI answer", function()
        local parsed = Places.parseAiPlaces({
            places = {
                { name = "Palais de la Cité", real = true, lat = 48.8558, lon = 2.3446, wikipedia_title = "Palais de la Cité" },
                { name = "Château inventé", real = false },
            },
        }, "fr")
        local cite = parsed[Places.fold("Palais de la Cité")]
        assert.are.equal(48.8558, cite.lat)
        assert.truthy(cite.wikipedia_url:find("fr.wikipedia.org/wiki/Palais_de_la_Cit", 1, true))
        assert.are.equal("unresolved", parsed[Places.fold("Château inventé")].geo_status)
    end)

    it("puts the series and place descriptions in the AI prompt", function()
        local prompt = Places.buildLocatePrompt({
            { name = "Vincennes", aliases = { "Manoir de Vincennes" }, description = "Résidence royale." },
        }, { lang = "fr", series_name = "Les Rois maudits", book_title = "La Loi des mâles" })
        assert.truthy(prompt:find("Les Rois maudits", 1, true))
        assert.truthy(prompt:find("Vincennes", 1, true))
        assert.truthy(prompt:find("Résidence royale.", 1, true))
        assert.truthy(prompt:find("language 'fr'", 1, true))
        assert.truthy(prompt:find("accuracy_km", 1, true))
    end)

    it("keeps coordinates and the Wikipedia link off the place sheet", function()
        local Sheet = require("xray_sheet")
        local fields = Sheet.fieldsFor(nil, {
            name = "Vincennes",
            description = "Résidence royale.",
            lat = 48.847,
            lon = 2.439,
            wikipedia_title = "Château de Vincennes",
            wikipedia_url = "https://fr.wikipedia.org/wiki/Château_de_Vincennes",
        }, "location")
        local text = Sheet.plainText(fields)
        assert.truthy(text:find("Résidence royale.", 1, true))
        assert.is_nil(text:find("48.847", 1, true))
        assert.is_nil(text:find("Château de Vincennes", 1, true))
        assert.is_nil(text:find("wikipedia.org", 1, true))
    end)

    it("reads the associated Wikipedia page from the stored title or URL", function()
        local from_title = Places.wikipediaTarget({
            wikipedia_title = "Château de Vincennes",
            wikipedia_lang = "fr",
        }, "en")
        assert.are.equal("Château de Vincennes", from_title.title)
        assert.are.equal("fr", from_title.lang)
        assert.truthy(from_title.url:find("fr.wikipedia.org/wiki/", 1, true))

        local from_url = Places.wikipediaTarget({
            wikipedia_url = "https://fr.wikipedia.org/wiki/Palais_de_la_Cit%C3%A9",
        }, "en")
        assert.are.equal("Palais de la Cité", from_url.title)
        assert.are.equal("fr", from_url.lang)
        assert.is_nil(Places.wikipediaTarget({ name = "Lieu inventé" }, "fr"))
    end)

    it("opens Wikipedia with the KOReader reader, then the browser, then asks for the companion", function()
        local place = {
            wikipedia_title = "Château de Vincennes",
            wikipedia_lang = "fr",
            wikipedia_url = "https://fr.wikipedia.org/wiki/Château_de_Vincennes",
        }
        local seen
        local closed
        local UIManager = require("ui/uimanager")
        local previous_close = UIManager.close
        UIManager.close = function(_, widget) closed = widget end
        local list = { name = "places" }
        local plugin = {
            loc = { getLanguage = function() return "fr" end },
            loc_menu = list,
            ui = {
                wikipedia = { onLookupWikipedia = function() end },
                handleEvent = function(_, event) seen = event end,
            },
        }
        assert.are.equal("wiki", Places.wikipediaOpener(plugin))
        assert.are.equal("button", Places.placeWikipediaAction(plugin, place))

        local previous_event = package.loaded["ui/event"]
        package.loaded["ui/event"] = {
            new = function(_, name, ...)
                return { name = name, args = { ... } }
            end,
        }
        assert.is_true(Places.openPlaceWikipedia(plugin, place))
        package.loaded["ui/event"] = previous_event
        UIManager.close = previous_close
        assert.are.equal(list, closed)
        assert.is_nil(plugin.loc_menu)
        assert.are.equal("LookupWikipedia", seen.name)
        assert.are.equal("Château de Vincennes", seen.args[1])
        assert.is_true(seen.args[4])
        assert.are.equal("fr", seen.args[5])

        local opened
        local Device = require("device")
        local previous_can, previous_open = Device.canOpenLink, Device.openLink
        Device.canOpenLink = function() return true end
        Device.openLink = function(_, url) opened = url end
        local browser_plugin = { ui = {} }
        assert.are.equal("browser", Places.wikipediaOpener(browser_plugin))
        assert.is_true(Places.openPlaceWikipedia(browser_plugin, place))
        assert.are.equal(place.wikipedia_url, opened)
        Device.canOpenLink, Device.openLink = previous_can, previous_open

        local bare = { ui = {}, loc = { t = function(_, key) return key end } }
        assert.are.equal("companion", Places.wikipediaOpener(bare))
        assert.are.equal("message", Places.placeWikipediaAction(bare, place))
        assert.is_nil(Places.placeWikipediaAction(bare, { name = "Lieu inventé" }))
        assert.is_false(Places.openPlaceWikipedia(bare, place))
        local shown = _G.ui_tracker.last_shown
        assert.are.equal("InfoMessage", shown.type)
        assert.are.equal("places_start_companion", shown.args.text)
    end)
end)
