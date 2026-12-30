-- spec/xray_architecture_contract_spec.lua
-- Architecture Contract Tests: Snapshot & enforce module exports, mixin surface, and plugin lifecycle
require("spec/spec_helper")

local createMockPlugin = _G.createMockPlugin

describe("X-Ray Architecture Contract Spec", function()
    local main_plugin
    local xray_ui
    local xray_fetch
    local xray_data
    local xray_mentions
    local xray_unitscanner
    local xray_entityscanner
    local xray_aihelper
    local xray_utils
    local xray_anthology, xray_booktype, xray_style_cards, xray_menu_builder
    local xray_duplicates, xray_onboarding, xray_horizon, xray_images_ui
    local xray_bottom_popup, xray_log_viewer, xray_series_ui, xray_conductor
    local xray_places, xray_companion

    setup(function()
        main_plugin = dofile("xray.koplugin/main.lua")
        xray_ui = require("xray_ui")
        xray_fetch = require("xray_fetch")
        xray_data = require("xray_data")
        xray_mentions = require("xray_mentions")
        xray_unitscanner = require("xray_unitscanner")
        xray_entityscanner = require("xray_entityscanner")
        xray_anthology = require("xray_anthology")
        xray_booktype = require("xray_booktype")
        xray_style_cards = require("xray_style_cards")
        xray_menu_builder = require("xray_menu_builder")
        xray_duplicates = require("xray_duplicates")
        xray_onboarding = require("xray_onboarding")
        xray_horizon = require("xray_horizon")
        xray_images_ui = require("xray_images_ui")
        xray_bottom_popup = require("xray_bottom_popup")
        xray_log_viewer = require("xray_log_viewer")
        xray_series_ui = require("xray_series_ui")
        xray_aihelper = require("xray_aihelper")
        xray_utils = require("xray_utils")
        xray_conductor = require("xray_conductor")
        xray_places = require("xray_places")
        xray_companion = require("xray_companion")
    end)

    describe("Module Export Contracts", function()
        it("xray_aihelper exports the custom slot reasoning method", function()
            assert.are.equal("function", type(xray_aihelper.configureCustomReasoningPayload))
            assert.are.equal("function", type(xray_aihelper.buildCompanionRepairPrompt))
            assert.are.equal("function", type(xray_aihelper.extractionThinkingConfig))
        end)

        it("extraction cache and slim manifest helpers are exported", function()
            local cache = require("xray_gemini_cache")
            assert.are.equal("function", type(cache.prepare))
            assert.are.equal("function", type(cache.hash))
            assert.are.equal("function", type(xray_fetch.buildChapterPresenceNotes))
            assert.are.equal("function", type(xray_fetch.mergeCompanionRepairDelta))
            local rich = require("xray_rich_fields")
            assert.are.equal("function", type(rich.missingSheetFieldsNote))
            assert.are.equal("function", type(rich.entityMentionedInText))
        end)

        it("xray_ui exports all required methods", function()
            local expected_ui_methods = {
                "showCharacterDetails", "showLocationDetails", "showTermDetails",
                "showTimelineEventDetails", "showHistoricalFigureDetails",
                "showCharacters", "showLocations", "showTerms", "showTimeline", "showHistoricalFigures",
                "showWelcomeCard", "handleWelcomeAction", "showConfigFileGuide",
                "getAPIKeysMenu", "getProviderKeySubMenu", "getAIModelSelectionMenu",
                "findRelatedEntities", "showRelatedEntities",
                "closeAllMenus", "hasXRayData", "_promptNoDataFetch",
                "startFullBookPreGeneration", "confirmAndRebuildXRay",
                "showImages", "showImageActions", "openImageViewer", "jumpToImagePage",
                "showManageSeriesDialog", "showSeriesContextPrompt", "checkSeriesContext",
                "getCurrentDocPage", "getCurrentChapterIndex", "getCurrentTocIndex", "getChapterPageBounds",
                "narrativeChapterForTocIndex", "narrativeChapterMap", "migrateChapterNumbering",
                "migrateGraphChapterNumbering", "pageForNarrativeChapter", "titleForNarrativeChapter",
                "isTocChapterContainer",
                "isPositionGateUnlocked", "getUnlockedAliases", "getUnlockedStateCount",
                "isEntityVisibleAtCurrentPosition", "resolveEntityState", "resolveDescriptionForPage",
                "showPastEvolution", "hasEntityEvolution",
                "viewLog",
                "getDeletedEntries", "canDeleteEntries", "findEntityLocation", "isBlockedByDeletion",
                "filterDeletedItems", "getDeletedNames", "filterSeriesItems", "deleteEntity",
                "restoreDeletedEntry", "restoreDeletedByLookup", "confirmDeleteEntry",
                "getDeleteButton", "showDeletedEntries",
                "getEditableFields", "getFieldValue", "applyFieldEdit", "resetEntityEdits",
                "showEditMenu", "showFieldEditor", "getEditButton", "collectEditedEntries",
                "carryEditsOver", "getSeriesReadyEntry",
                "isPositionAfter", "getUserEdit", "applyUserEdit", "resolveEntityDetail",
                "resolveAIEntityState", "resolveAIDescription",
                "showEditPage", "addEntryButtons",
                "getEditableEntry", "getCurrentPosition", "afterEntriesChanged", "isEditedEntry",
                "getDisplayNameIndex", "getDisplayName", "getMentionNames", "isNameValidHere",
                "getMentionView", "applyNameChoices", "renameEntity", "addEntityAlias",
                "removeEntityAlias", "restoreEntityNames", "mergeNameChoices", "stripNameChoices",
                "showNameEditor", "showAliasEditor", "getNameRows",
                "onEntryContentEdited", "getGeneratedBound", "getRebuildSections", "buildRebuildPrompt",
                "applyRebuild", "cancelEntityRebuild", "runPendingRebuilds",
                "applyTimelineChoices", "editTimelineEvent", "resetTimelineEvent", "deleteTimelineEvent",
                "getDeletedTimelineChoices", "restoreTimelineEvent", "getTimelineEventPages",
                "cancelTimelineRegeneration", "regenerateTimelineEvent", "showTimelineEditor",
                "confirmDeleteTimelineEvent", "getTimelineButtons", "addTimelineButtons",
                "getPromptEntries", "getReaderCorrections", "addIconRow", "applyButtonIcons",
                "showChoiceCard",
                "addCharacterGraphButtons", "showCharacterRelationships", "showCompanionAddress", "exportCompanionZipInBackground",
                "syncSeriesGraphFromBook", "characterGraphSummary", "exportSeriesGedcom",
                "importCharacterMapGedcom", "importGedcomFile", "mergeChapterDeltaRelations",
                "rebuildSeriesGraphFromCaches", "cacheSliceForSeriesGraph",
                "confirmGraphAnalyze", "startGraphAnalyze", "cancelGraphAnalyze",
                "pauseGraphAnalyze", "resumeGraphAnalyze", "isGraphAnalyzeActive",
                "buildGraphAnalyzePrompt", "applyGraphAnalyzeResult",
                "onGraphAnalyzeReaderReady", "showGraphAnalyzePausedDialog",
                "showSeriesScanDialog", "startSeriesScan", "pauseSeriesScan", "resumeSeriesScan",
                "cancelSeriesScan", "isSeriesScanActive", "getSeriesScanProgressText",
                "listSeriesScanBooks", "defaultSeriesScanStart", "buildSeriesScanChapters",
                "isSeriesScanChapterComplete", "openSeriesScanDocument", "onSeriesScanReaderReady",
                "showSeriesScanPausedDialog", "getSeriesScanPausedInstructions"
            }
            for _, m in ipairs(expected_ui_methods) do
                assert.is_not_nil(xray_ui[m], "Missing method on xray_ui: " .. m)
                assert.are.equal("function", type(xray_ui[m]), "Expected function for xray_ui." .. m)
            end
        end)

        it("xray_fetch exports all required methods", function()
            local expected_fetch_methods = {
                "fetchFromAI", "updateFromAI",
                "fetchSingleWord", "_processSingleWordResult",
                "continueWithFetch", "finalizeXRayData",
                "runPostFetchDuplicateCheck", "fetchMoreEntities",
                "fetchMoreCharacters", "fetchMoreTerms", "fetchAuthorInfo",
                "mergeSeriesContext", "fetchSeriesContext",
                "mergeSequentialChapterDelta", "checkpointHorizonScan",
                "queueSequentialChapterScan", "cancelSequentialChapterScan",
                "updateEntityDescPreservingPrior", "markSeriesSyncDirty", "flushSeriesSync",
                "isRequestTimedOut", "cancelActiveAIRequest"
            }
            for _, m in ipairs(expected_fetch_methods) do
                assert.is_not_nil(xray_fetch[m], "Missing method on xray_fetch: " .. m)
                assert.are.equal("function", type(xray_fetch[m]), "Expected function for xray_fetch." .. m)
            end
        end)

        it("xray_temporal_gates exports all required methods", function()
            local xray_temporal_gates = require("xray_temporal_gates")
            for _, m in ipairs({
                "seedGatesFromExisting", "populateBatchTemporalGates", "applyGateRefinement",
                "scheduleGateRefinement", "_cancelGateRefinement", "_computeGatePages",
                "_collectProvisionalEntities", "_startGateRefinementChild",
            }) do
                assert.are.equal("function", type(xray_temporal_gates[m]), "Missing method: " .. m)
            end
        end)

        it("xray_data exports all required methods", function()
            local expected_data_methods = {
                "normalizeChapterName", "isNonNarrativeChapter",
                "isMoreCompleteName", "promoteName", "deduplicateByName",
                "assignTimelinePages", "filterOrphanTimelineEvents",
                "sortTimelineByTOC", "sortDataByFrequency",
                "mergeEntryItems", "mergeEntries", "linkEntriesAcrossStories",
                "mergeEntityTemporalData", "saveCurrentBookCache", "isExternalEntry",
                "adoptPriorEntity", "isUntouchedPriorCopy"
            }
            for _, m in ipairs(expected_data_methods) do
                assert.is_not_nil(xray_data[m], "Missing method on xray_data: " .. m)
                assert.are.equal("function", type(xray_data[m]), "Expected function for xray_data." .. m)
            end
        end)

        it("xray_mentions exports all required methods", function()
            local expected_mentions_methods = {
                "showMentionsForEntity", "buildMentionsMenuItems",
                "updateMentionsMenuInPlace", "showMentionsMenu",
                "highlightMentionsOnPage", "clearHighlightOverlay",
                "showReturnBanner", "saveMentionsToCache",
                "getMentionLayoutKey", "rememberJumpOrigin", "_highlightRolling",
                "_filterNamesOnScreen", "_findScreenBoxes", "_cancelMentionHighlight"
            }
            for _, m in ipairs(expected_mentions_methods) do
                assert.is_not_nil(xray_mentions[m], "Missing method on xray_mentions: " .. m)
                assert.are.equal("function", type(xray_mentions[m]), "Expected function for xray_mentions." .. m)
            end
        end)

        it("the mention page map, worker and analyzer split export what the scan relies on", function()
            local pages = require("xray_mention_pages")
            for _, m in ipairs({ "isSupported", "getDocumentEnd", "build", "pageAt" }) do
                assert.are.equal("function", type(pages[m]), "Missing xray_mention_pages." .. m)
            end
            local worker = require("xray_mention_worker")
            for _, m in ipairs({ "canFork", "startChild", "startScan" }) do
                assert.are.equal("function", type(worker[m]), "Missing xray_mention_worker." .. m)
            end
            local analyzer = require("xray_chapteranalyzer")
            for _, m in ipairs({ "buildMentionToc", "collectMentions", "scanMentionsAsync", "findMentionsInChapter" }) do
                assert.are.equal("function", type(analyzer[m]), "Missing ChapterAnalyzer." .. m)
            end
            assert.are.equal("function", type(require("xray_utils").readChildProgress))
            for _, m in ipairs({ "isGenericNameWord", "isLowerCaseWord" }) do
                assert.are.equal("function", type(require("xray_utils")[m]), "Missing xray_utils." .. m)
            end
            assert.are.equal("function", type(require("xray_entityscanner")._isWholeWordHit))
        end)

        it("xray_unitscanner and xray_entityscanner export all required methods", function()
            local expected_unit_methods = {
                "scanBookForUnits", "saveUnitCache", "loadUnitCache",
                "clearUnitUnderlines", "clearTileCaches", "findUnitBoxAtPoint",
                "showUnitTooltip", "mountTapHandler", "_handleUnitTap",
                "_startUnitScanSubprocess", "_cancelUnitScanChild",
                "_rebuildUnitPageBuckets"
            }
            for _, m in ipairs(expected_unit_methods) do
                assert.is_not_nil(xray_unitscanner[m], "Missing method on xray_unitscanner: " .. m)
                assert.are.equal("function", type(xray_unitscanner[m]), "Expected function for xray_unitscanner." .. m)
            end

            local expected_entity_methods = {
                "scanBookForEntities", "saveEntityCache", "loadEntityCache",
                "clearEntityUnderlines", "addEntityToUnderlines",
                "_startEntityScanSubprocess", "_cancelEntityScanChild",
                "_resolveEntityHighlightBoxes", "_isEntityAllowedByVisibility",
                "mountEntityTapHandler", "_handleEntityTap",
                "_rebuildEntityPageBuckets", "_scheduleRebuildEntityPageBuckets",
                "_refreshVisibleChapterEntityPages", "_deduplicateEntityHits"
            }
            for _, m in ipairs(expected_entity_methods) do
                assert.is_not_nil(xray_entityscanner[m], "Missing method on xray_entityscanner: " .. m)
                assert.are.equal("function", type(xray_entityscanner[m]), "Expected function for xray_entityscanner." .. m)
            end

            local expected_anthology_methods = {
                "detectAnthologyFromMetadata", "isAnthologyMode", "markStoryPresence", "getStoryPresence",
                "migrateStoryPresence", "isEntityRecurring", "getEntityStoryRole", "isStoryAfterCurrent",
                "ensureStoryPresenceScanned", "getCurrentStory", "resolveEntityStory", "isEntityInCurrentStory",
                "collectAnthologySignals", "persistBookData", "retagEntitiesByStory", "ensureAnthologyDecision"
            }
            for _, m in ipairs(expected_anthology_methods) do
                assert.is_not_nil(xray_anthology[m], "Missing method on xray_anthology: " .. m)
                assert.are.equal("function", type(xray_anthology[m]), "Expected function for xray_anthology." .. m)
            end

            local expected_booktype_methods = {
                "detectBookTypeHeuristic", "getEffectiveBookType", "triggerBookTypeDetection",
                "handleBookTypeOverride", "showBookTypeOverrideCard", "getBookTypeFilterMenu"
            }
            for _, m in ipairs(expected_booktype_methods) do
                assert.is_not_nil(xray_booktype[m], "Missing method on xray_booktype: " .. m)
                assert.are.equal("function", type(xray_booktype[m]), "Expected function for xray_booktype." .. m)
            end

            local expected_style_methods = {
                "showUnitStyleCard", "showUnitAutoScanCard", "showUnitScanWrittenNumbersCard",
                "showPopupFontSizeCard", "openReaderMenuToPath", "showUnitConverterNewFeatureCard",
                "showEntityPopupStyleCard", "showEntityMentionModeCard", "showEntityStyleCard",
                "showEntityFootnotesNewFeatureCard"
            }
            for _, m in ipairs(expected_style_methods) do
                assert.is_not_nil(xray_style_cards[m], "Missing method on xray_style_cards: " .. m)
                assert.are.equal("function", type(xray_style_cards[m]), "Expected function for xray_style_cards." .. m)
            end

            local expected_menu_methods = {
                "getMenuCounts", "getSubMenuItems", "addToMainMenu",
                "getSeriesMenuItems", "getCompanionMenuItems"
            }
            for _, m in ipairs(expected_menu_methods) do
                assert.is_not_nil(xray_menu_builder[m], "Missing method on xray_menu_builder: " .. m)
                assert.are.equal("function", type(xray_menu_builder[m]), "Expected function for xray_menu_builder." .. m)
            end

            local expected_dupe_methods = {
                "buildDuplicateCandidates", "resolveDuplicatePair", "makeRejectKey",
                "isPairRejected", "filterValidDuplicatePairs", "walkDuplicatePairs",
                "showAIFindDuplicatesFlow", "showMergeFlow"
            }
            for _, m in ipairs(expected_dupe_methods) do
                assert.is_not_nil(xray_duplicates[m], "Missing method on xray_duplicates: " .. m)
                assert.are.equal("function", type(xray_duplicates[m]), "Expected function for xray_duplicates." .. m)
            end

            local expected_onboarding_methods = {
                "showWelcomeCard", "refreshAPIKeysMenu", "handleWelcomeAction",
                "showEnterKeyProviderDialog", "promptProviderKeyEntry", "showConfigFileGuide",
                "getAPIKeysMenu", "getProviderKeySubMenu", "testSingleProviderConnection",
                "showValidateAllKeysDialog", "getAIModelSelectionMenu"
            }
            for _, m in ipairs(expected_onboarding_methods) do
                assert.is_not_nil(xray_onboarding[m], "Missing method on xray_onboarding: " .. m)
                assert.are.equal("function", type(xray_onboarding[m]), "Expected function for xray_onboarding." .. m)
            end

            local expected_horizon_methods = {
                "getCurrentDocPage", "getCurrentChapterIndex", "getCurrentTocIndex", "hasEntityEvolution",
                "getChapterPageBounds", "narrativeChapterForTocIndex", "narrativeChapterMap",
                "migrateChapterNumbering", "migrateGraphChapterNumbering",
                "pageForNarrativeChapter", "titleForNarrativeChapter", "isTocChapterContainer",
                "isPositionGateUnlocked", "getUnlockedAliases",
                "getUnlockedStateCount", "isEntityVisibleAtCurrentPosition",
                "resolveEntityState", "resolveDescriptionForPage", "showPastEvolution"
            }
            for _, m in ipairs(expected_horizon_methods) do
                assert.is_not_nil(xray_horizon[m], "Missing method on xray_horizon: " .. m)
                assert.are.equal("function", type(xray_horizon[m]), "Expected function for xray_horizon." .. m)
            end

            local expected_images_ui_methods = {
                "showImages", "renameImageDialog", "showImageActions", "openImageViewer",
                "_launchImageViewer", "resumeMinimizedImage", "resumeImagesFeature", "jumpToImagePage"
            }
            for _, m in ipairs(expected_images_ui_methods) do
                assert.is_not_nil(xray_images_ui[m], "Missing method on xray_images_ui: " .. m)
                assert.are.equal("function", type(xray_images_ui[m]), "Expected function for xray_images_ui." .. m)
            end

            local expected_bottom_popup_methods = {
                "calculatePopupFontMetrics", "showBottomPopup", "shouldUseBottomPopup"
            }
            for _, m in ipairs(expected_bottom_popup_methods) do
                assert.is_not_nil(xray_bottom_popup[m], "Missing method on xray_bottom_popup: " .. m)
                assert.are.equal("function", type(xray_bottom_popup[m]), "Expected function for xray_bottom_popup." .. m)
            end

            local expected_log_viewer_methods = {
                "clearLogs", "viewLog"
            }
            for _, m in ipairs(expected_log_viewer_methods) do
                assert.is_not_nil(xray_log_viewer[m], "Missing method on xray_log_viewer: " .. m)
                assert.are.equal("function", type(xray_log_viewer[m]), "Expected function for xray_log_viewer." .. m)
            end

            local expected_series_ui_methods = {
                "toggleSeriesContextEnabled", "manualFetchSeriesContext", "getExpectedPriorIndices",
                "showSeriesContextPrompt", "checkSeriesContext", "getCurrentSeriesInfo", "showManageSeriesDialog"
            }
            for _, m in ipairs(expected_series_ui_methods) do
                assert.is_not_nil(xray_series_ui[m], "Missing method on xray_series_ui: " .. m)
                assert.are.equal("function", type(xray_series_ui[m]), "Expected function for xray_series_ui." .. m)
            end

            local xray_series_graph = require("xray_series_graph")
            for _, m in ipairs({
                "getGraphPath", "getExportPath", "load", "save", "emptyGraph",
                "feedFromBook", "upsertCharacter", "snapshotAt", "listRelations",
                "addSpouse", "addParentChild", "addAssociation", "addSibling",
                "mergeAnalyzedRelations", "resolvePersonRef", "isPersonVisible",
                "relationsFromChapterDelta", "stampChapterRelationGates",
                "importParsedGedcom", "findPersonForGedcom", "firstSeenFromSnapshots",
                "feedChapterNarratives",
            }) do
                assert.are.equal("function", type(xray_series_graph[m]), "Missing xray_series_graph." .. m)
            end
            local xray_gedcom = require("xray_gedcom")
            for _, m in ipairs({ "write", "writeFile", "formatName", "parse", "parseFile", "parseName", "listChapterSnapshots" }) do
                assert.are.equal("function", type(xray_gedcom[m]), "Missing xray_gedcom." .. m)
            end
            local xray_graph_ui = require("xray_graph_ui")
            for _, m in ipairs({
                "addCharacterGraphButtons", "showCharacterRelationships", 
                "syncSeriesGraphFromBook", "characterGraphSummary", "exportSeriesGedcom",
                "importCharacterMapGedcom", "importGedcomFile", "mergeChapterDeltaRelations",
                "rebuildSeriesGraphFromCaches", "cacheSliceForSeriesGraph",
            }) do
                assert.are.equal("function", type(xray_graph_ui[m]), "Missing xray_graph_ui." .. m)
            end
            local xray_series_scan = require("xray_series_scan")
            for _, m in ipairs({
                "showSeriesScanDialog", "startSeriesScan", "pauseSeriesScan", "resumeSeriesScan",
                "cancelSeriesScan", "isSeriesScanActive", "getSeriesScanProgressText",
                "listSeriesScanBooks", "defaultSeriesScanStart", "buildSeriesScanChapters",
                "isSeriesScanChapterComplete", "openSeriesScanDocument", "closeSeriesScanDocument",
                "loadSeriesScanJob", "saveSeriesScanJob", "gedcomCoverageForBook",
                "feedSeriesGraphFromScan", "onSeriesScanReaderReady",
                "extractSeriesScanChapterText",
                "showSeriesScanPausedDialog", "getSeriesScanPausedInstructions",
                "fillSeriesScanChapterPages", "isSeriesScanChapterEnriched",
            }) do
                assert.are.equal("function", type(xray_series_scan[m]), "Missing xray_series_scan." .. m)
            end
            local xray_rich_fields = require("xray_rich_fields")
            for _, m in ipairs({
                "mergeChapterRichFields", "formatCharacterSheet", "formatTimelineSheet",
                "buildSidecar", "writeSidecar", "chapterNeedsEnrichment", "markChapterEnriched",
                "mergeChapterRichFieldsFromDelta", "formatRichCharacterSheet", "formatRichTimelineSheet",
                "restoreNarrativeMoments", "estimateMissingBirths", "scheduleReadingEnrichment",
            }) do
                assert.is_true(xray_rich_fields[m] ~= nil, "Missing xray_rich_fields." .. m)
            end
            local xray_companion = require("xray_companion")
            for _, m in ipairs({
                "companionSettings", "companionConfigured", "companionLiveUrl",
                "syncCompanionNow", "scheduleCompanionSync", "companionSyncPlan",
                "ensureCompanionGraph", "buildCompanionSnapshotPayload",
                "companionGraphMissingFriezes", "companionCacheSignature",
                "companionGraphNeedsRebuild", "noteSyncStep",
            }) do
                assert.is_true(xray_companion[m] ~= nil, "Missing xray_companion." .. m)
            end
            local xray_companion_progress = require("xray_companion_progress")
            for _, m in ipairs({ "forceCompanionSync", "companionSyncText", "noteSyncStep" }) do
                assert.is_true(xray_companion_progress[m] ~= nil, "Missing xray_companion_progress." .. m)
            end
            local xray_graph_analyze = require("xray_graph_analyze")
            for _, m in ipairs({
                "confirmGraphAnalyze", "startGraphAnalyze", "cancelGraphAnalyze",
                "pauseGraphAnalyze", "resumeGraphAnalyze", "isGraphAnalyzeActive",
                "buildGraphAnalyzePrompt", "applyGraphAnalyzeResult", "parseGraphAnalyzePayload",
                "collectGraphAnalyzePeople", "buildGraphAnalyzeManifest",
                "buildGraphAnalyzeBatches", "saveGraphAnalyzeJob", "loadGraphAnalyzeJob",
                "onGraphAnalyzeReaderReady", "showGraphAnalyzePausedDialog",
            }) do
                assert.are.equal("function", type(xray_graph_analyze[m]), "Missing xray_graph_analyze." .. m)
            end

            local expected_timeline_summary_methods = {
                "getTimelineSummaryEvents", "getTimelineSummaryKey", "getSavedTimelineSummary",
                "buildTimelineSummaryPrompt", "generateTimelineSummary", "cancelTimelineSummary",
                "showTimelineSummaryPicker", "showTimelineSummary", "getTimelineBreakDays",
                "captureTimelineReadTime", "recordTimelineReadTime", "shouldOfferTimeline",
                "offerTimeline", "scheduleTimelineOffer", "cancelTimelineOffer",
                "onTimelineReaderReady", "onTimelineSuspend", "onTimelineResume",
                "showTimelineBreakSettings"
            }
            local xray_timeline_summary = require("xray_timeline_summary")
            for _, m in ipairs(expected_timeline_summary_methods) do
                assert.are.equal("function", type(xray_timeline_summary[m]), "Expected function for xray_timeline_summary." .. m)
            end

            local expected_places_methods = {
                "wikipediaTarget", "wikipediaOpener", "placeWikipediaAction", "openPlaceWikipedia",
                "collectCompanionPlaces", "locateRealPlaces", "accuracyKm",
                "applyChapterPlacesFromDelta",
            }
            for _, m in ipairs(expected_places_methods) do
                assert.is_not_nil(xray_places[m], "Missing method on xray_places: " .. m)
                assert.are.equal("function", type(xray_places[m]), "Expected function for xray_places." .. m)
            end

            local expected_conductor_methods = {
                "get", "isAvailable", "register", "runSlot", "reclaimMemory", "getMemoryStatus", "getStats"
            }
            for _, m in ipairs(expected_conductor_methods) do
                assert.is_not_nil(xray_conductor[m], "Missing method on xray_conductor: " .. m)
                assert.are.equal("function", type(xray_conductor[m]), "Expected function for xray_conductor." .. m)
            end
        end)

        it("XRayPlugin class includes all mixin functions", function()
            local core_methods = {
                "init", "destroy", "onCloseDocument", "onReaderClose", "onExit", "onSuspend",
                "onMemoryReclaim", "reclaimMemory", "isXRayForegroundOpen", "cancelBackgroundWork",
                "onReaderReady", "onPageUpdate", "onDispatcherRegisterActions",
                "addToMainMenu", "getSubMenuItems", "getMenuCounts",
                "getSeriesMenuItems", "getCompanionMenuItems",
                "isAnthologyMode", "getCurrentStory", "resolveEntityStory", "ensureAnthologyDecision",
                "detectBookTypeHeuristic", "getEffectiveBookType", "triggerBookTypeDetection",
                "showUnitStyleCard", "showEntityStyleCard", "checkPrefetchHorizon",
                "isCacheOverwriteProtected",
                "stopBackgroundAIForManualRequest",
                "onSaveSettings", "showTimelineSummaryPicker", "isTimelineEventVisible"
            }
            for _, m in ipairs(core_methods) do
                assert.is_not_nil(main_plugin[m], "Missing method on XRayPlugin: " .. m)
                assert.are.equal("function", type(main_plugin[m]), "Expected function for XRayPlugin." .. m)
            end
        end)
    end)

    describe("Plugin Lifecycle Contract", function()
        it("instantiates cleanly, initializes submodules, and destroys with zero leaks", function()
            local inst = createMockPlugin()
            for k, v in pairs(main_plugin) do inst[k] = v end
            inst.path = "xray.koplugin/"
            if inst.init then inst:init() end

            assert.is_not_nil(inst)
            assert.is_not_nil(inst.ai_helper)
            assert.is_not_nil(inst.chapter_analyzer)
            assert.is_not_nil(inst.lookup_manager)
            assert.is_not_nil(inst.series_manager)
            assert.is_not_nil(inst.image_manager)

            -- onLowMemory must execute cleanly without error
            local mem_ok, mem_err = pcall(function() inst:onLowMemory() end)
            assert.is_true(mem_ok, "onLowMemory threw error: " .. tostring(mem_err))

            -- destroy must execute cleanly
            local des_ok, des_err = pcall(function() inst:destroy() end)
            assert.is_true(des_ok, "destroy threw error: " .. tostring(des_err))
            assert.is_true(inst.destroyed)
        end)
    it("xray_companion exports the live sync pull API", function()
            for _, m in ipairs({
                "pullCompanionUpdates", "pullUpdates", "checkForCompanionUpdates", "pullUpdatedGedcom",
                "companionPullUrl", "companionAutoPullEnabled", "companionPullIntervalSeconds",
                "toggleCompanionAutoPull", "cycleCompanionPullInterval", "startCompanionPolling",
                "stopCompanionPolling", "showCompanionSettings", "applyPulledGedcom",
                "applyPulledCompanionData", "loadLiveSyncState", "saveLiveSyncState",
            }) do
                assert.are.equal("function", type(xray_companion[m]), "Missing function xray_companion." .. m)
            end
        end)
    end)
end)
