-- Localization Manager for X-Ray Plugin (with .po support)

local logger = require("logger")
local json = require("json")
local ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok or type(lfs) ~= "table" then
    ok, lfs = pcall(require, "lfs")
end
if not ok then
    logger.error("Localization: lfs module not found!")
end
local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""
if plugin_path ~= "" then
    local path_to_dir = plugin_path:gsub("%.", "/")
    if not package.path:find(path_to_dir) then
        package.path = package.path .. ";" .. path_to_dir .. "?.lua"
    end
end


local Localization = {
    current_language = "en",
    translations = {},
    available_languages = {},
}

-- Simple .po file parser
function Localization:parsePO(filepath)
    local translations = {}
    local file = io.open(filepath, "r")
    
    if not file then
        logger.warn("Localization: Cannot open .po file:", filepath)
        return nil
    end
    
    local msgid = nil
    local msgstr = nil
    local in_msgid = false
    local in_msgstr = false
    
    for line in file:lines() do
        -- Skip comments and empty lines
        if not (line:match("^#") or line:match("^%s*$")) then
            -- Start of msgid
            if line:match('^msgid%s+"') then
                -- Save previous translation
                if msgid and msgstr then
                    translations[msgid] = msgstr
                end
                
                msgid = line:match('^msgid%s+"(.-)"')
                msgstr = nil
                in_msgid = true
                in_msgstr = false
            
            -- Start of msgstr
            elseif line:match('^msgstr%s+"') then
                msgstr = line:match('^msgstr%s+"(.-)"')
                in_msgid = false
                in_msgstr = true
            
            -- Continuation line
            elseif line:match('^"') then
                local continuation = line:match('^"(.-)"')
                if in_msgid and msgid then
                    msgid = msgid .. continuation
                elseif in_msgstr and msgstr then
                    msgstr = msgstr .. continuation
                end
            end
        end

    end
    
    -- Save last translation
    if msgid and msgstr then
        translations[msgid] = msgstr
    end
    
    file:close()
    
    -- Process escape sequences
    for key, value in pairs(translations) do
        value = value:gsub("\\n", "\n")
        value = value:gsub("\\t", "\t")
        value = value:gsub('\\"', '"')
        value = value:gsub("\\\\", "\\")
        translations[key] = value
    end
    
    return translations
end

-- Initialize localization system
function Localization:init(path)
    logger.info("Localization: Initializing...")
    
    -- Use provided path or hardcoded default
    self.path = path or "plugins/xray.koplugin"
    
    -- Robust path handling for Windows/Unix
    self.path = self.path:gsub("\\", "/")
    
    -- Discover available language files
    self:discoverLanguages()
    
    -- Load saved language preference
    self:loadLanguage()
    
    -- Load translation file
    self:loadTranslations()
    
    logger.info("Localization: Initialized with language:", self.current_language)
end

-- Discover available .po files
function Localization:discoverLanguages()
    local lang_dir = self.path .. "/languages"
    
    self.available_languages = {}
    
    if not lfs then
        logger.error("Localization: lfs not available, skipping language discovery")
        return
    end
    local attr = lfs.attributes(lang_dir)

    if not attr or attr.mode ~= "directory" then
        logger.warn("Localization: Languages directory not found:", lang_dir)
        -- Try fallback to hardcoded path if current path failed
        if self.path ~= "plugins/xray.koplugin" then
            self.path = "plugins/xray.koplugin"
            lang_dir = self.path .. "/languages"
            attr = lfs.attributes(lang_dir)
            if not attr or attr.mode ~= "directory" then
                logger.error("Localization: Languages directory NOT found even with fallback!")
                return
            end
        else
            return
        end
    end
    
    for file in lfs.dir(lang_dir) do

        if file:match("%.po$") then
            local lang_code = file:match("^(.+)%.po$")
            if lang_code then
                table.insert(self.available_languages, lang_code)
                logger.info("Localization: Found language:", lang_code)
            end
        end
    end
    
    table.sort(self.available_languages)
    logger.info("Localization: Discovered", #self.available_languages, "languages")
end

-- Load translations from .po file
function Localization:loadTranslations()
    local po_file = self.path .. "/languages/" .. self.current_language .. ".po"
    
    logger.info("Localization: Loading translations from:", po_file)
    
    local translations = self:parsePO(po_file)
    
    if translations then
        self.translations = translations
        logger.info("Localization: Loaded", self:tableSize(translations), "translations")
    else
        logger.warn("Localization: Failed to load .po file:", po_file)
        
        -- Fallback to English
        if self.current_language ~= "en" then
            logger.info("Localization: Falling back to English")
            self.current_language = "en"
            po_file = self.path .. "/languages/en.po"
            translations = self:parsePO(po_file)
            if translations then
                self.translations = translations
            else
                self.translations = {}
                logger.error("Localization: Failed to load fallback!")
            end
        else
            self.translations = {}
        end
    end
end

-- Helper: count table size
function Localization:tableSize(t)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count
end

-- Get translated string with better error handling
function Localization:t(key, ...)
    local translation = self.translations[key]
    
    if not translation or translation == "" then
        logger.warn("Localization: Missing translation key:", key)
        -- Return a user-friendly fallback instead of the key
        local fallbacks = {
            msg_suggest_lang = "This book is in %s. Switch X-Ray language to match?",
            cache_saved = "[Saved]",
            cache_save_failed = "✗ Cache failed.",
            ai_fetch_complete = "Fetched from %s\n\nBook: %s\nAuthor: %s\n\nCharacters: %d | Locations: %d | Themes: %d | Events: %d | History: %d\n\n%s\n\n%s",
            fetching_ai = "Fetching from %s...",
            updating_ai = "Updating X-Ray...",
            fetching_author = "Fetching author info from %s...",
            menu_this_book = "This book",
            menu_series = "Series",
            menu_scan_help = "When to use these actions",
            menu_update_xray = "Update this book with newly read pages",
            menu_fetch_xray = "Fetch characters of this book",
            menu_pregenerate_book = "Scan remaining chapters of this book",
            menu_force_scan_current = "Force scan and relations of the current chapter",
            menu_force_scan_next = "Force scan and relations of the next chapter",
            force_scan_busy = "A scan is already running. Try again in a moment.",
            force_scan_offline = "This scan needs a connection.",
            force_scan_no_next = "There is no next chapter to scan.",
            force_scan_no_current = "The current chapter could not be found.",
            force_scan_started = "Chapter scan started in the background. Unread pages stay hidden.",
            force_scan_failed = "The chapter scan did not finish.",
            force_scan_done_companion = "Chapter scan finished. The companion has the new data.",
            force_scan_done_next = "Next chapter scan finished. It stays hidden on the companion until you reach that chapter.",
            force_scan_done_local = "Chapter scan finished and saved. The companion could not be updated.",
            analyze_selection = "Analyze this name with AI",
            not_this_person = "This name means something else",
            none_of_these_people = "None of these",
            mention_correction_wait = "Reading this passage again...",
            mention_correction_failed = "The passage could not be reassigned.",
            mention_correction_same = "This passage still points to the same entry.",
            mention_correction_hint_title = "What does this name mean?",
            mention_correction_hint_description = "Optional hint for the AI. Nothing changes until you accept the answer.",
            mention_correction_hint_placeholder = "e.g. Philip's daughter, under five years old",
            mention_correction_analyze = "Analyze again",
            label_age = "Age",
            birth_about = "c. ",
            years_old = "years",
            age_in_this_chapter = "in this chapter",
            label_sex = "SEX",
            sex_female = "Female",
            sex_male = "Male",
            status_alive = "Alive",
            status_dead = "Deceased",
            edit_quotes_title = "Quotes (one per line)",
            label_events = "EVENTS",
            correct_this_person = "Fix this sheet",
            character_correction_hint_title = "Fix this sheet",
            character_correction_hint_description = "The AI rewrites the sheet from the passage and your note.",
            character_correction_hint_placeholder = "What is wrong? e.g. under 5 years old in June 1316",
            character_correction_analyze = "Correct",
            character_correction_failed = "Could not correct the sheet.",
            force_scan_next_confirm = "Scan the next chapter in the background? Characters, places, timeline and relations stay hidden until you reach it.",
            force_scan_next_go = "Scan next chapter",
            menu_rebuild_xray = "Erase and rescan this book from scratch",
            rebuild_confirm_title = "Erase and rescan this book from scratch",
            rebuild_confirm_text = "This deletes this book's cached X-Ray data, then fetches it again. It does not repair the series graph.\n\nContinue?",
            rebuild_confirm_btn = "Erase and rescan",
            scan_actions_help = "Use these actions for different jobs.\n\nThis book\n• Fetch characters of this book: first extraction for the open book.\n• Update this book with newly read pages: add what you have read since the last fetch. Existing data is kept.\n• Scan remaining chapters of this book: background scan of this book only, up to the end or your chosen range.\n\nSeries\n• Scan the other books of the series: read previous volumes in the background and fill their caches. A finished scan rebuilds the series graph. After an enriching scan, missing relationships are caught up automatically. The launch screen has a checkbox if you want to turn that off.\n• Catch up missing relationships: do not reread book text. Use this only when characters are already cached but family or other links are missing.\n• See full chronological tree / Live companion: view the series graph. They do not scan.\n\nMaintenance\n• Erase and rescan this book from scratch: deletes this book's cache, then fetches it again. Do not use this to repair a series graph.",
            menu_fetch_more_chars = "Fetch More Characters",
            no_api_key = "No API key set!",
            ai_key_required = "An AI API key is required.",
            ai_error = "AI Error: ",
            no_author_data_fetch = "No author biography available. Fetch now?",
            xray_mode_desc = "Adds an 'X-Ray' button to dictionary and selection menus for instant lookups.",
            no_data_prompt = "No X-Ray data found for this book. Would you like to fetch it from AI now?",
            menu_clear_logs = "Clear Logs",
            menu_view_log = "View Log",
            log_empty = "Log is empty.",
            log_tail_notice = "[... %d earlier line(s) omitted ...]",
            log_loading = "Loading log...",
            logs_cleared = "Logs cleared!",
            spoiler_free_option = "Spoiler-free Mode (Up to %d%% of the book)",
            spoiler_free_about = "Spoiler-free mode limits AI extraction to the pages you have already read (up to your current page), preventing spoilers from future chapters.\n\n[B]Full Book Mode:[/B] Analyzes the entire book, which [B]may contain spoilers[/B].",
            updater_check = "Check for Updates",
            updater_checking = "Checking for updates...",
            updater_error_checking = "Error checking for updates.",
            updater_error_checking_detail = "Error checking for updates: %s",
            updater_up_to_date = "X-Ray is up to date (%s).",
            updater_available_header = "X-Ray %s is available!\nYou have %s.",
            updater_download_prompt = "\n\nDownload and install now?",
            updater_whats_new = "What's new:",
            updater_no_asset = "No automatic update file was found.\n\nOpen the releases page on GitHub?",
            updater_btn_open_browser = "Open in browser",
            updater_btn_back = "Back",
            updater_btn_view_notes = "View full release notes",
            updater_release_notes_title = "X-Ray %s Release Notes",
            updater_btn_cancel = "Cancel",
            updater_btn_download = "Download and install",
            updater_downloading = "Downloading X-Ray %s...",
            updater_err_download = "Download error: %s",
            updater_err_extract = "Extraction error: %s",
            updater_success_restart = "X-Ray %s successfully installed.\n\nRestart KOReader to apply the update?",
            updater_success_quit = "X-Ray %s successfully installed.\n\nQuit KOReader to apply the update?",
            updater_btn_restart = "Restart",
            updater_btn_quit_koreader = "Quit KOReader",
            updater_btn_later = "Later",
            updater_cancelled_update = "Update cancelled.",
            updater_cancelled_check = "Update check cancelled.",
            search_character = "Search Characters...",
            search_character_title = "Character Search",
            search_hint = "Enter character name",
            search_button = "Search",
            character_not_found = "No character found matching '%s'",
            multiple_matches = "Multiple matches for '%s'. Which did you mean?",
            analyze_selection = "Analyze this name with AI",
            not_this_person = "This name means something else",
            none_of_these_people = "None of these",
            mention_correction_wait = "Reading this passage again...",
            mention_correction_failed = "The passage could not be reassigned.",
            mention_correction_same = "This passage still points to the same entry.",
            mention_correction_hint_title = "What does this name mean?",
            mention_correction_hint_description = "Optional hint for the AI. Nothing changes until you accept the answer.",
            mention_correction_hint_placeholder = "e.g. Philip's daughter, under five years old",
            mention_correction_analyze = "Analyze again",
            label_age = "Age",
            birth_about = "c. ",
            years_old = "years",
            correct_this_person = "Fix this sheet",
            character_correction_hint_title = "Fix this sheet",
            character_correction_hint_description = "The AI rewrites the sheet from the passage and your note.",
            character_correction_hint_placeholder = "What is wrong? e.g. under 5 years old in June 1316",
            character_correction_analyze = "Correct",
            character_correction_failed = "Could not correct the sheet.",
            label_name = "NAME",
            label_aliases = "Aliases",
            label_role = "ROLE",
            label_status = "STATUS",
            label_gender = "GENDER",
            label_sex = "SEX",
            sex_female = "Female",
            sex_male = "Male",
            age_in_this_chapter = "in this chapter",
            label_events = "EVENTS",
            label_occupation = "OCCUPATION",
            label_description = "DESCRIPTION",
            msg_added_characters = "Added %d new characters!",
            msg_no_bio = "No biography available.",
            menu_mentions_settings = "Mentions Settings",
            mentions_enabled = "Enabled",
            mentions_disabled = "Disabled",
            mentions_scanning = "Scanning... %1 of %2 chapters",
            cancel_scan = "Cancel Scan",
            mentions_setting_title = "Mentions Settings",
            mentions_setting_desc = "Mentions scanning allows you to find every occurrence of a character or location in the book. This happens [B]automatically[/B] in the background to ensure the reader stays responsive.\n\nDisabling this will stop all background scanning and hide the [B]Find Mentions[/B] button.",
            mentions_preference_desc = "Select your preference for character and location mentions:",
            auto_dupe_check_enabled = "Enabled",
            auto_dupe_check_disabled = "Disabled",
            auto_dupe_check_setting_title = "Duplicate Check",
            auto_dupe_check_preference_desc = "Select your preference for automatic AI duplicate detection:",
            auto_dupe_check_setting_desc = "When enabled, X-Ray automatically asks the AI to check for duplicate characters and locations after every data fetch. If duplicates are detected, you will be prompted to review and merge them.\n\nDisabling this will stop all background duplicate scanning. You can still merge duplicates manually via the Characters or Locations menu.\n\n[B]Note:[/B] each check uses [B]one[/B] AI API call. Users on free-tier or quota-limited plans may prefer to disable this.",
            mentions_title = "Mentions: %s",
            mentions_none = "No mentions found for '%s' yet.",
            mentions_refresh = "Refresh Mentions",
            mentions_at_location = "Mention: %s",
            find_mentions = "Find Mentions",
            sort_by = "Sort By",
            sort_frequency = "Frequency of Mentions (Default)",
            sort_appearance = "Order of Appearance",
            sort_alphabetical = "Alphabetical (A–Z)",
            menu_about = "About",
            menu_frequency = "Frequency",
            auto_update_ultra = "Ultra: checks every %d pages",
            auto_fetch_page_interval_prompt = "Page Interval",
            menu_reasoning_effort = "AI Model Reasoning Effort",
            reasoning_low = "Low",
            reasoning_medium = "Medium",
            reasoning_high = "High",
            reasoning_unset = "Unset (Default)",
            reasoning_about = "Controls [B]thinking[/B] depth for reasoning models:\n\n• Unset: No specific instruction sent; model uses its internal defaults.\n• Low: Fast, economical extraction for simple books.\n• Medium: Balanced depth for most narratives.\n• High: Detailed analysis for complex character webs.\n\n[B]Applies to:[/B] GPT-5.x (o1/o3/gpt-5), Claude (sonnet/opus/haiku), and Gemini 2.5+.\n\n[B]Note:[/B] DeepSeek V4 reasons [B]inherently[/B] — this setting has no effect on it.",
            label_reasoning = "AI Reasoning",
            linked_entries = "Linked Entries",
            more_actions = "More…",
            menu_linked_entries_settings = "Linked Entries Settings",
            linked_entries_enabled = "Enabled",
            linked_entries_disabled = "Disabled",
            linked_entries_setting_desc = "Linked Entries automatically connects characters, locations, and historical figures when they are mentioned in each other's descriptions.\n\nDisabling this will hide the [B]Linked Entries[/B] button from detail dialogs.",
            past_evolution = "Story Arc",
            evolution_title = "Story Arc: %s",
            menu_evolution_settings = "Story Arc Settings",
            evolution_enabled = "Enabled",
            evolution_disabled = "Disabled",
            evolution_setting_desc = "Story Arc tracks how characters, locations, and terms evolve across chapters and milestones.\n\nDisabling this will hide the Story Arc button from lookup popups and detail dialogs.",
            entity_type_character = "Character",
            entity_type_location = "Location",
            entity_type_historical = "Historical Figure",
            entity_type_term = "Term",
            no_linked_entries = "No linked entries found",
            linked_with_title = "Linked with: %s",
            linked_none = "No linked entries found for '%s'.",
            quick_menu_title = "X-Ray Quick Menu",
            merge_duplicates = "⋈ Merge Duplicates...",
            merge_pick_primary = "Choose the entry to KEEP",
            merge_pick_secondary = "Choose the entry to REMOVE",
            merge_confirm = "Merge %s into %s? The secondary entry will be deleted and its aliases absorbed.",
            merge_success = "Entries merged successfully.",
            merge_failed = "Merge failed.",
            merge_back = "← Back",
            menu_display_ui_settings = "Display & UI Settings",
            menu_content_fetch_settings = "Content & Fetch Settings",
            menu_entity_ui_mode = "Entity Description Style",
            entity_ui_style_both = "Modern Popup (Both)",
            entity_ui_style_in_text = "Modern Popup (In-text only)",
            entity_ui_style_menu = "Modern Popup (Menu only)",
            entity_ui_style_classic = "Classic Dialog",
            entity_ui_style_desc = "Select when to use the new Modern Popup UI instead of the Classic Dialog for entity descriptions.",
            merging_smartly = "Merging...",
            custom_api_name = "Custom API %d (OpenAI-compatible)",
            custom_api_endpoint_title = "Custom API %d — Endpoint URL",
            custom_api_key_title = "Custom API %d — API Key",
            custom_api_model_title = "Custom API %d — Default Model",
            custom_api_endpoint_hint = "e.g., https://openrouter.ai/api/v1/chat/completions",
            custom_api_model_hint = "e.g., google/gemini-3.8-flash or openai/gpt-6-luna",
            custom_api_saved = "Custom API %d configuration saved.",
            custom_api_is_reasoning = "Is Reasoning Model (e.g. DeepSeek-R1)",
            menu_web_setup = "Set API Key from Phone/PC (QR Code)",
            menu_set_keys_device = "Set API Key from Phone/PC",
            menu_setup_cloud = "Cloud Relay (Recommended — works anywhere)",
            menu_setup_local = "Local Wi-Fi (Offline LAN)",
            cloud_setup_title = "Connect via Phone/PC",
            local_setup_title = "Connect via Local Wi-Fi",
            web_setup_title = "Connect via Phone/PC",
            web_setup_msg = "1. Connect your phone/PC to the same Wi-Fi.\n2. Scan this QR code or visit:\n\n%s\n\n3. Paste your API key and tap Save.",
            web_setup_success = "API key for %s received and saved!",
            web_setup_no_wifi = "Wi-Fi is disconnected. Please connect to Wi-Fi to use Web Setup.",
            web_setup_local_unsupported = "Local Wi-Fi server is not supported on Kindle devices due to OS firewall restrictions. Please use Cloud Relay.",
            menu_validate_all_keys = "Test & Validate All API Keys",
            menu_test_key = "Re-test",
            testing_api_keys = "Testing API key connections...",
            validate_keys_title = "API Key Status & Validation",
            key_status_ok = "[OK] Connected (%d ms)",
            key_status_err = "[ERR] Failed: %s",
            key_status_not_set = "[--] Not configured",
            menu_import_file = "Import Keys from xray_key.txt",
            import_file_success = "Successfully imported %d API key(s) from %s!",
            import_file_not_found = "No xray_key.txt file found in storage root or settings directory.",
            btn_paste = "Paste",
            menu_paste_clipboard = "Paste %s Key from Clipboard",
            paste_clipboard_confirm = "Use the API key found in clipboard for %s?",
            menu_desc_length_settings = "Description Length",
            desc_len_short = "Short",
            desc_len_default = "Default",
            desc_len_detailed = "Detailed",
            desc_len_v_detailed = "Very Detailed",
            desc_len_about_chars = "Controls how much detail the AI includes in each character's profile.\n\n[B]Size options[/B]\n• Short (~80 chars): Name, role, and a brief note.\n• Default (~200 chars): Standard analysis.\n• Detailed (~350 chars): Rich character study with traits and motivations.\n• Very Detailed (~500 chars): Full deep analysis.\n\n[B]Trade-off[/B]\nLonger descriptions consume more tokens, meaning [B]fewer[/B] characters are returned during initial fetches.",
            desc_len_about_locs = "Controls how much detail the AI includes in each location's description.\n\n[B]Size options[/B]\n• Short (~50 chars): Place name and one-line context.\n• Default (~100 chars): Standard description.\n• Detailed (~200 chars): Atmosphere, significance, and events.\n• Very Detailed (~300 chars): Comprehensive description.\n\n[B]Trade-off[/B]\nLonger descriptions consume more tokens, meaning [B]fewer[/B] locations are returned during initial fetches.",
            desc_len_about_hist = "Controls how much detail the AI includes in each historical figure's biography.\n\n[B]Size options[/B]\n• Short (~50 chars): Name and primary role.\n• Default (~100 chars): Standard biography.\n• Detailed (~200 chars): Life, significance, and book context.\n• Very Detailed (~300 chars): Comprehensive biography.\n\n[B]Trade-off[/B]\nLonger biographies consume more tokens, meaning [B]fewer[/B] figures are returned during initial fetches.",
            desc_len_about_timeline = "Controls how much detail the AI includes in each summary on the book timeline.\n\n[B]Size options[/B]\n• Short (~50 chars): Brief one-phrase summary.\n• Default (~80 chars): Standard summary.\n• Detailed (~150 chars): Includes context and consequences.\n\n[B]Note:[/B] the timeline always has exactly one entry per chapter, so there is no size trade-off.",
            mention_return_label = "← Back to p.%d",
            mention_return_btn = "← Back",
            mention_dismiss_btn = "✕",
            msg_fetch_failed = "AI request failed. Please check your connection or API settings.",
            menu_beta_channel = "Beta Channel Settings",
            beta_enabled = "Beta Channel Enabled",
            beta_disabled = "Stable Channel (Recommended)",
            beta_channel_desc = "The beta channel allows you to receive pre-release versions of the X-Ray plugin. These versions include the latest features and bug fixes but may be [B]less stable[/B] than the regular release.",
            error_busy_title = "Request in Progress",
            error_busy_desc = "Another AI request is already running in the background. Please wait for it to finish or try again shortly.",
            error_busy_author = "Another AI request is already running.\n\nCancel it and fetch author info instead?",
            error_quota_title = "Quota Exceeded",
            error_quota_desc = "Your API credits are exhausted or you have reached the rate limit. Please check your billing status or wait a while before trying again.",
            error_api_key_title = "Invalid API Key",
            error_api_key_desc = "The API key provided was rejected. Please check your settings and ensure the key is correct.",
            error_model_access_title = "Permission Denied",
            error_model_access_desc = "Your API key does not have access to the selected model. You might need to use a different model or provider.",
            error_service_down_title = "Service Unavailable",
            error_service_down_desc = "The AI service is temporarily unavailable or overloaded. Please try again in a few minutes.",
            error_timeout_title = "Connection Timed Out",
            error_timeout_desc = "The request took too long. This can happen with complex books or slow network connections.",
            error_parse_title = "Data Error",
            error_parse_desc = "The AI returned a response that could not be processed. This might be a temporary glitch.",
            error_unknown_title = "Fetch Failed",
            error_unknown_desc = "An unexpected error occurred: %s",
            error_model_not_found_title = "Model Not Found",
            error_model_not_found_desc = "The selected AI model is unavailable or the endpoint URL is incorrect.",
            menu_terms = "Glossary",
            menu_book_mode = "Book Type",
            search_term = "Search Terms",
            label_expanded = "STANDS FOR",
            label_category = "CATEGORY",
            label_definition = "DEFINITION",
            no_terms_data = "No terms data yet. Please use 'Fetch X-Ray Data' first.",
            term_not_found = "No term found matching '%s'",
            msg_added_terms = "Added %d new terms!",
            extracting_more_terms = "Extracting additional terms...",
            book_mode_desc = "Select the type for this book:",
            book_mode_auto = "Auto",
            book_mode_fiction = "Fiction",
            book_mode_nonfiction = "Non-Fiction",
            book_mode_saved = "Book mode saved!",
            current_mode = "Current: ",
            menu_fetch_more_terms = "Fetch More Terms",
            model_free = "free",
            model_paid = "paid",
            menu_series_context = "Series Context",
            menu_timeline = "Timeline",
            series_context_enabled_toggle = "Enable recap of previous books",
            series_context_prompt_title = "Series Detected",
            series_context_prompt_text = "This appears to be Book %d of '%s'. Load a recap of the previous %d book(s)?\n\n(You can disable this in X-Ray → Series)",
            fetching_series_context = "Fetching series context: Book %d of %d…",
            series_context_loaded = "Series context loaded (%d prior books).",
            series_from_book_label = "[From Book %s]",
            series_book_n_title = "Book %s: %s",
            series_book_n = "Book %s",
            series_prior_book = "Prior Book",
            series_recap_badge = "Recap",
            series_current_book_header = "Current Book: %s",
            series_current_book_timeline = "Current Book Timeline",
            series_prior_label = "[Prior]",
            series_prior_books_header = "── Prior Books ──",
            series_no_prior_detected = "No prior books detected for this series.",
            menu_fetch_series_context = "Refresh recap of previous books",
            menu_manage_series = "Manage Series",
            manage_series_series_name = "Series Name",
            manage_series_unnamed = "(Tap to name series)",
            manage_series_add_book = "Add Book…",
            manage_series_choose_book = "Choose Book to Add",
            manage_series_current_book = "(Current Book)",
            manage_series_edit_entry = "Edit Volume # & Title",
            manage_series_remove_entry = "Remove from Series",
            manage_series_volume_label = "Volume #",
            manage_series_title_label = "Title",
            manage_series_edit_title = "Edit Book Title",
            manage_series_saved = "Series saved.",
            manage_series_name_required = "Please specify a series name before saving.",
            manage_series_already_added = "This book is already in the series roster.",
            manage_series_pick_index = "Select Volume #",
            manage_series_custom_index = "Custom number…",
            manage_series_enter_index = "Enter Volume Number",
            picker_list_view = "List",
            picker_cover_view = "Covers",
            picker_items_count = "%d folders, %d books",
            picker_no_books_found = "No ebook files found in this folder.",
            menu_clear_series_cache = "Clear Series Cache",
            graph_relationships = "Relationships",
            graph_character_map = "See full chronological tree",
            graph_relations_count = "%d relationship(s)",
            graph_asso_out = "%s of",
            graph_asso_in = "linked as %s",
            graph_rel_sentence = "%s is %s of %s",
            graph_rel_pair = "%s and %s are %s",
            graph_role_spouse = "Spouse",
            graph_role_spouse_m = "husband",
            graph_role_spouse_f = "wife",
            graph_role_spouse_n = "spouse",
            graph_role_parent = "Parent",
            graph_role_parent_m = "father",
            graph_role_parent_f = "mother",
            graph_role_parent_n = "parent",
            graph_role_child = "Child",
            graph_role_child_m = "son",
            graph_role_child_f = "daughter",
            graph_role_child_n = "child",
            graph_role_sibling = "Sibling",
            graph_role_sibling_m = "brother",
            graph_role_sibling_f = "sister",
            graph_role_sibling_n = "sibling",
            graph_role_grandparent_m = "grandfather",
            graph_role_grandparent_f = "grandmother",
            graph_role_grandparent_n = "grandparent",
            graph_role_grandchild_m = "grandson",
            graph_role_grandchild_f = "granddaughter",
            graph_role_grandchild_n = "grandchild",
            graph_role_uncle_m = "uncle",
            graph_role_uncle_f = "aunt",
            graph_role_uncle_n = "uncle or aunt",
            graph_role_niece_m = "nephew",
            graph_role_niece_f = "niece",
            graph_role_niece_n = "niece or nephew",
            graph_role_cousin_m = "cousin",
            graph_role_cousin_f = "cousin",
            graph_role_cousin_n = "cousin",
            back = "Back",
            companion_check_every = "Check for updates every:",
            companion_server_address = "Address of the X-Ray Companion server",
            companion_server_menu = "Server address and token…",
            menu_corrections = "Corrections made by the AI",
            corrections_empty = "The AI has not corrected anything yet.",
            correction_link = "Wrong link removed: %s — %s — %s",
            correction_link_parent = "parent of",
            correction_link_spouse = "spouse of",
            correction_link_sibling = "brother or sister of",
            correction_link_other = "link",
            correction_alias = "“%s” is not another name of %s",
            correction_merge = "%s and %s are the same person",
            correction_delete = "%s is not a person",
            correction_where = "Volume %s, chapter %s",
            correction_undo = "Undo",
            correction_merge_final = "Two merged sheets cannot be separated again automatically.",
            correction_delete_where = "It can be restored in Maintenance → Deleted Entries.",
            force_scan_range_read = "Everything read so far, to check and fix it",
            force_scan_corrected = "%d mistakes corrected. See Maintenance → Corrections made by the AI.",
            series_scan_mode_fix = "Read everything again and fix mistakes",
            fix_link_parent = "child of",
            fix_link_child = "parent of",
            fix_link_spouse = "married to",
            fix_link_sibling = "brother or sister of",
            fix_alias_add = "Add the name “%s”",
            fix_alias_remove = "Remove the name “%s”",
            fix_link_remove = "Remove: %s",
            fix_title_name = "Other names",
            fix_title_link = "Relationship",
            fix_before = "BEFORE",
            fix_after = "AFTER",
            fix_nothing = "nothing",
            fix_removed = "removed",
            fix_proof = "IN THE BOOK (volume %s, chapter %s)",
            fix_from_note = "From your note, not from the book.",
            fix_own = "⚠ You chose the current value yourself.",
            fix_refuse = "Refuse",
            fix_accept = "Accept",
            fix_list = "All changes",
            fix_apply = "Apply the %d checked changes",
            fix_apply_none = "Refuse everything",
            fix_failed = "The changes could not be saved.",
            fix_done = "%d changes saved.",
            fix_review_title = "Proposed changes: %s",
            fix_ai_failed = "The AI could not be asked.",
            fix_reading = "The AI is reading %d passages about %s…",
            fix_nothing_found = "The AI read %d passages and found nothing to change that the book proves.",
            fix_no_text = "The text of this book could not be read.",
            fix_no_passage = "not named here",
            fix_count = "%d passages",
            fix_count_cut = "%d of %d passages",
            fix_cost = "about %s tokens",
            fix_scope_series = "The series so far",
            fix_scope_book = "This book so far",
            fix_scope_chapter = "This chapter",
            fix_scope_full = "The whole text of this chapter",
            fix_opening = "Reading volume %d of %d: %s\n\nThis is slow only the first time.",
            fix_series_ready = "volumes 1 to %s",
            fix_series_open = "the earlier volumes are opened first",
            fix_nowhere = "None of the names was found.",
            fix_unread = "Could not be read: %s",
            fix_go = "Ask the AI",
            fix_forget = "Forget the %d changes I refused",
            fix_where = "Where should the AI look?\n\nOnly the passages naming %s are sent, up to the page you have reached.",
            fix_searching = "Looking for %s in the book…",
            fix_note_hint = "What is wrong? You can leave this empty.",
            entity_label_terms = "terms",
            dup_title = "Possible duplicate",
            dup_keep = "KEEP",
            dup_merge_into = "MERGE INTO IT",
            dup_swap = "Swap",
            dup_different = "Not the same",
            dup_born = "born %s",
            dup_also = "Also: %s",
            dup_same_name = "“%s” names both",
            dup_shared_name = "both are also called “%s”",
            dup_same_page = "same Wikipedia page",
            dup_spelling = "nearly the same spelling",
            dup_part = "one name is part of the other",
            merge_pick_title = "Merge by hand",
            merge_search = "Search a name…",
            merge_search_for = "Search: %s",
            merge_show_all = "Show all",
            merge_tick_two = "Tick the entries that are the same one",
            merge_ticked = "Merge the %d ticked entries…",
            merge_keep_which = "Which one do you want to keep? The others become its other names.",
            merge_warn_title = "These may be different people:",
            merge_warn_number = "their numbers differ (like Edric III and Edric IV)",
            merge_warn_gender = "one is a man, the other a woman",
            merge_warn_birth = "their birth dates differ",
            merge_warn_relatives = "they are recorded as relatives of each other",
            merge_warn_verified = "verified facts say they are two people",
            merge_warn_final = "A merge cannot be undone automatically.",
            merge_anyway = "Merge anyway",
            merge_done = "%d entries merged into %s.",
            force_scan_continue = "Continue",
            force_scan_cost = "%d chapters, about %d AI requests",
            force_scan_kind_characters = "Characters & relationships",
            force_scan_kind_places = "Places",
            force_scan_kind_terms = "Terms",
            force_scan_menu = "Force AI scan…",
            force_scan_no_new = "No new pages since the last scan.",
            force_scan_nothing = "nothing to scan",
            force_scan_pick_one = "Choose at least one thing to scan.",
            force_scan_range_current = "Current chapter",
            force_scan_range_new = "Pages read since the last scan",
            force_scan_range_next = "Next chapter",
            force_scan_range_remaining = "All chapters not scanned yet",
            force_scan_what = "What should the AI look for?\n\nThe timeline is updated when everything is selected.",
            force_scan_where = "Which pages should it read?\n\nAnything you have not read yet stays hidden.",
            graph_find_missing = "Look for missing links with AI (known sheets only)",
            menu_companion_settings = "X-Ray Companion",
            menu_force_sync_companion = "Force Sync with X-Ray Companion",
            companion_auto_sync_menu = "X-Ray Companion Automatic Sync",
            sync_title = "Sync with X-Ray Companion",
            sync_step_edits = "Get the changes made on the website",
            sync_step_graph = "Bring the family graph up to date",
            sync_step_prepare = "Prepare what you can see at this page",
            sync_step_send = "Send it to X-Ray Companion",
            sync_detail_send = "%d people, up to chapter %s",
            sync_detail_no_edits = "Nothing new",
            sync_detail_edits = "%d received",
            sync_detail_failed = "%d could not be applied (see the website)",
            menu_book_versions = "Restore an earlier version of this book",
            versions_none = "No earlier version of this book has been kept yet. One is made each day the analysis changes, and whenever entries disappear.",
            versions_line = "%s · %d characters, %d places, %d terms",
            version_daily = "daily copy",
            version_lost = "before entries disappeared",
            version_cleared = "before clearing",
            version_before_restore = "before a restore",
            version_other = "kept copy",
            version_unreadable = "This version cannot be read.",
            version_missing = "This version has %d entries that are no longer in the book:",
            version_nothing = "Nothing from this version is missing from the book.",
            version_put_back = "Put back what is missing",
            version_replace = "Replace everything",
            version_replace_confirm = "Replace this book's whole analysis with this version? What was added since will go. The current analysis is kept as a version first.",
            version_put_back_done = "%d entries put back.",
            version_replace_done = "The earlier version is back.",
            version_failed = "Nothing was changed: the current analysis could not be copied first.",
            loss_title = "Entries have disappeared",
            loss_text = "%d entries of “%s” are gone, and you did not delete them. A copy from before was kept.",
            loss_details = "Many details of “%s” are gone (texts, quotes or relationships). A copy from before was kept.",
            loss_other_book = "To put them back, open that book, then X-Ray → Maintenance → Restore an earlier version.",
            loss_later = "Later",
            loss_see_copy = "See the copy",
            loss_faded = "%d entries of “%s” are still listed, but lost what this book said of them. A copy from before was kept.",
            loss_faded_too = "%d others are still listed, but lost what this book said of them.",
            version_faded = "%d entries are still in the book, with what earlier books say of them, but without this book's own notes. This version has those notes:",
            version_put_back_notes = "Put back this book's notes too",
            versions_hidden = "%d from chapters you have not read yet, not named here",
            and_more = "and %d more",
            kind_timeline = "Timeline",
            sync_detail_clash = "%d also changed here: choose on the website",
            companion_clash = "The same detail was changed here and on the website. This device's value was kept. To choose, press Sync on the website.",
            sync_done = "Done. The website is up to date.",
            sync_hide = "Continue in the background",
            sync_error_token = "The server refused the token. Check it in X-Ray → X-Ray Companion.",
            sync_error_server = "The server answered with an error (%s).",
            sync_error_series = "This book is not part of a series X-Ray knows, so there is nothing to sync.",
            sync_error_unreachable = "The server did not answer. Check the Wi-Fi and that X-Ray Companion is running.",
            menu_include_volumes = "Show earlier volumes in this book",
            menu_open_companion = "Open X-Ray Companion",
            menu_rebuild_series = "Rebuild the series from its volumes (no AI)",
            menu_reimport_volumes = "Import earlier volumes again",
            menu_scan_volumes = "Scan several volumes with AI…",
            series_index_rebuilt = "Series rebuilt from %d volumes. No AI was used.",
            graph_deduced_hint = "This link is deduced from recorded parent and sibling links. To change it, change those.",
            graph_edit_type = "Change to a family link…",
            graph_section_deduced = "Deduced from the family tree",
            graph_section_family = "Recorded family links (hold to change)",
            graph_section_other = "Other links (hold to change)",
            graph_role_half_sibling_m = "half-brother",
            graph_role_half_sibling_f = "half-sister",
            graph_role_half_sibling_n = "half-sibling",
            graph_role_great_grandparent_m = "great-grandfather",
            graph_role_great_grandparent_f = "great-grandmother",
            graph_role_great_grandparent_n = "great-grandparent",
            graph_role_great_grandchild_m = "great-grandson",
            graph_role_great_grandchild_f = "great-granddaughter",
            graph_role_great_grandchild_n = "great-grandchild",
            graph_role_ancestor_m = "ancestor",
            graph_role_ancestor_f = "ancestor",
            graph_role_ancestor_n = "ancestor",
            graph_role_descendant_m = "descendant",
            graph_role_descendant_f = "descendant",
            graph_role_descendant_n = "descendant",
            graph_role_great_uncle_m = "great-uncle",
            graph_role_great_uncle_f = "great-aunt",
            graph_role_great_uncle_n = "great-uncle or great-aunt",
            graph_role_great_niece_m = "great-nephew",
            graph_role_great_niece_f = "great-niece",
            graph_role_great_niece_n = "great-niece or great-nephew",
            graph_role_distant_cousin_m = "distant cousin",
            graph_role_distant_cousin_f = "distant cousin",
            graph_role_distant_cousin_n = "distant cousin",
            graph_role_distant_relative_m = "distant relative",
            graph_role_distant_relative_f = "distant relative",
            graph_role_distant_relative_n = "distant relative",
            graph_determine_ai = "Determine the link with AI",
            graph_determine_ai_progress = "AI is reading the cached sheets for this link…",
            graph_determine_ai_done = "Link added from the cached sheets.",
            graph_determine_ai_none = "The cache does not establish a real link between these two characters.",
            graph_determine_ai_failed = "The link could not be determined.",
            graph_no_person = "This character is not in the series graph yet.",
            graph_fix_relation = "Fix with AI",
            graph_fix_relation_desc = "The AI will correct the relationship from the passage and your note.",
            graph_fix_relation_analyze = "Fix",
            graph_fix_relation_done = "Relationship updated.",
            graph_edit_relation = "Edit relation",
            graph_edit_title = "Edit relation: %s",
            graph_edit_kind = "Kind",
            graph_edit_rela = "Relation",
            graph_edit_from_role = "From role",
            graph_edit_to_role = "To role",
            graph_edit_between = "Between label",
            graph_edit_note = "Note",
            graph_edit_quote = "Quote",
            graph_edit_no_relation = "No relation found to edit.",
            graph_remove_relation = "Remove",
            graph_sheet_header = "%s — %s",
            graph_add_relation = "Add relationship…",
            graph_export_map = "See full chronological tree",
            companion_settings = "Live companion server",
            companion_pull_updates = "Pull updates from companion",
            companion_sync_settings = "Live sync settings",
            companion_sync_title = "Live sync",
            companion_sync_desc = "Pull updates made on the companion website to this device.\nAuto-pull is off by default.",
            companion_pull_now = "Pull updates now",
            companion_auto_pull = "Auto-pull: %s",
            companion_pull_interval = "Poll interval: %ds",
            companion_updated = "Updated from companion.",
            companion_up_to_date = "Already up to date.",
            companion_pull_failed = "Could not update from companion: %s",
            companion_settings_hint = "Enter the companion server URL hosted on your Mac or home server.",
            companion_next_token = "Next: token",
            companion_token = "Companion token",
            companion_token_hint = "Token printed by the local server",
            companion_saved = "Companion server saved. Live updates are on.",
            companion_scan = "Scan this code with your phone, or open the address on any device on the same network.\n\nIt contains your private key: share it only with people you trust.",
            companion_scan_no_server = "No companion server is set up. Scan this code to open the public website, then load the file made by Maintenance → Export companion zip.",
            companion_copy_address = "Copy the address",
            companion_address_copied = "Address copied.",
            companion_address_not_copied = "This device could not copy the address.",
            companion_open_site = "Open the website on this device",
            companion_no_browser = "No app on this device can open the website. Scan the QR code with your phone, or copy the address.",
            companion_zip_about = "This file lets you open your series on the website without a server. It holds, up to the page you have reached:\n\n• the family tree (.ged)\n• the characters, places and chapter timelines (.xray.json)\n• the series, volume and page it was made at (manifest.json)",
            companion_zip_running = "Preparing the file… You can keep reading meanwhile.",
            companion_export_zip = "Export companion zip",
            companion_zip_saved = "Companion zip saved to:\n%s",
            places_open_wikipedia = "Wikipedia",
            places_start_companion = "Start the companion to see more details.",
            graph_no_relations = "No relationships recorded at this point.",
            graph_person_not_in_book = "%s is in the series graph but not in this book's X-Ray list.",
            graph_need_other_person = "Add another visible character before creating a relationship.",
            graph_pick_person = "Related character",
            graph_pick_type = "How is %s related to %s?",
            graph_add_as_parent = "Other is parent",
            graph_add_as_child = "Other is child",
            graph_add_asso = "Other link (ally, rival…)",
            graph_asso_prompt = "%s is … of %s",
            graph_asso_hint = "Ally, Rival, Mentor…",
            graph_export_failed = "Could not export the GEDCOM file: %s",
            graph_open_instructions = "A GEDCOM snapshot of the series at your current reading position was saved to:\n%s\n\nThe character-map website cannot load a file from this e-reader automatically. After the site opens, use the file picker and choose that .ged file.",
            graph_share_instructions = "A GEDCOM snapshot of the series at your current reading position was saved to:\n%s\n\nThis device cannot open a browser from KOReader. Copy the file to a phone or computer, open:\n%s\nand load the .ged with the file picker.",
            graph_analyze = "Catch up missing relationships",
            graph_analyze_confirm = "Catch up missing relationships among %d known characters by rereading cached sheets in %d batch(es), up to your reading position?",
            graph_analyze_progress = "Analyzing relationships among known characters...",
            graph_analyze_progress_batch = "X-Ray - Relationships: batch %s/%s",
            graph_analyze_busy = "X-Ray is busy with another request. Try again shortly.",
            graph_analyze_offline = "Relationship analysis needs a connection and an API key.",
            graph_analyze_no_people = "Need at least two visible characters before analyzing relationships.",
            graph_analyze_failed = "The relationship analysis could not be read.",
            graph_analyze_error = "Relationship analysis failed: %s",
            graph_analyze_done = "Added %d relationship(s) to the series graph.",
            graph_analyze_none = "No new relationships were found among the known characters.",
            graph_analyze_started = "X-Ray - Relationship catch-up started in the background.",
            graph_analyze_paused = "X-Ray - Relationship analysis paused",
            graph_analyze_paused_menu = "Relationship analysis paused",
            graph_analyze_paused_dialog = "You can resume the analysis now, or later as follows:\n1. Tap the top of the screen to open the KOReader menu.\n2. Tap the tools tab (wrench icon).\n3. Tap %s.\n4. Tap %s.\n5. Tap %s.\n6. Tap %s.",
            graph_analyze_pause = "Pause",
            graph_analyze_resume = "Resume",
            graph_analyze_resume_now = "Resume analysis",
            graph_analyze_cancel = "Cancel analysis",
            graph_analyze_cancelled = "X-Ray - Relationship analysis cancelled.",
            graph_analyze_nothing_to_resume = "No paused relationship analysis to resume.",
            graph_analyze_low_memory = "X-Ray - Relationship analysis paused: device memory is low.",
            series_scan_menu = "Scan the other books of the series",
            series_scan_paused_menu = "Series scan paused",
            series_scan_progress = "X-Ray - Series scan: tome %s, chapter %s/%s",
            series_scan_pick_books = "Select series books to scan",
            series_scan_continue = "Continue with selected books",
            series_scan_current = "(current)",
            series_scan_none_found = "No series books were found on this device.",
            series_scan_no_books = "No series books selected.",
            series_scan_pick_start = "Start chapter for %s",
            series_scan_review = "Scan these books in the background?",
            series_scan_book_start = "%s\nStart at: %s",
            series_scan_use_default = "Use this start chapter",
            series_scan_change_start = "Choose another chapter",
            series_scan_start = "Start scan",
            series_scan_started = "X-Ray - Series scan started in the background.",
            series_scan_pause = "Pause",
            series_scan_resume = "Resume",
            series_scan_resume_scan = "Resume scan",
            series_scan_cancel = "Cancel scan",
            series_scan_paused = "X-Ray - Series scan paused",
            series_scan_paused_dialog = "You can resume the scan now, or later as follows:\n1. Tap the top of the screen to open the KOReader menu.\n2. Tap the tools tab (wrench icon).\n3. Tap %s.\n4. Tap %s.\n5. Tap %s.\n6. Tap %s.",
            series_scan_cancelled = "X-Ray - Series scan cancelled.",
            series_scan_done = "X-Ray - Series scan finished.",
            series_scan_error = "X-Ray - Series scan stopped: %s",
            series_scan_low_memory = "X-Ray - Series scan paused: device memory is low.",
            series_scan_open_failed = "Could not open %s: %s",
            series_scan_nothing_to_resume = "No paused series scan to resume.",
            series_scan_resume_hint = "A series scan is paused. Resume it from X-Ray → Series.",
            series_scan_analyze_offer = "Scan finished. Catch up missing relationships among known characters now?",
            series_scan_analyze_now = "Catch up missing relationships",
            series_scan_later = "Later",
            series_scan_busy_pregenerate = "A series scan is running. Pause it before scanning the remaining chapters of this book.",
            pregeneration_progress = "Scanning this book: chapter %d of %d...",
            auto_chapter_scan_started = "Automatic chapter scan started in the background.",
            auto_chapter_scan_done = "Automatic chapter scan finished.",
            auto_chapter_scan_failed = "Automatic chapter scan did not finish.",
            auto_chapter_fetch_started = "Extracting the current chapter in the background.",
            auto_chapter_fetch_done = "Chapter extraction finished.",
            auto_chapter_fetch_failed = "Chapter extraction did not finish.",
            series_scan_mode_title = "How should already scanned chapters be handled?\n\nEnrich (recommended): re-read cached chapters in the background, keep existing characters, and add missing relations plus richer fields.\nFix: read every chapter again and correct what the book proves wrong.\nSkip: leave already complete chapters unchanged.",
            series_scan_mode_enrich = "Enrich already cached chapters",
            series_scan_mode_skip = "Skip already complete chapters",
            series_scan_review_enrich = "Already cached chapters will be re-read in the background. Existing characters are kept; missing relations and richer fields are added.",
            series_scan_review_skip = "Already complete chapters will be skipped.",
            series_scan_then_analyze_checkbox = "Catch up missing relationships when the scan finishes",
            series_scan_review_then_analyze = "When the scan finishes, missing relationships will be caught up in the background.",
            series_scan_analyze_chained = "X-Ray - Series scan finished. Catching up missing relationships in the background.",
            series_scan_book_start_enrich = "%s\nEnrich from: %s",
            label_physical_traits = "Physical traits",
            label_mental_traits = "Mental traits",
            label_opinions = "Opinions",
            label_political_opinions = "Opinions",
            label_decisive_actions = "Decisive actions",
            label_birth = "Birth",
            label_death = "Death",
            label_first_mention = "First mention",
            label_quotes = "Quotes",
            label_when = "When",
            label_place = "Place",
            graph_import_map = "Import character map / GEDCOM",
            graph_import_pick = "Choose a GEDCOM file",
            graph_import_found = "Import %s",
            graph_import_failed = "Could not import the GEDCOM file: %s",
            graph_import_done = "Imported %d people, %d families, %d associations.",
            graph_import_none = "No GEDCOM file found. Copy a .ged file to the device and try again.",
            series_cache_cleared = "Series cache cleared for '%s'.",
            no_series_to_clear = "No series detected for this book.",
            later = "Later",
            dont_ask_again = "Don't ask again",
            series_ask_later_msg = "Series recap postponed. We will ask again when you open/resume this book.",
            series_disabled_msg = "Auto-prompt disabled for this book. You can manually fetch recap from X-Ray menu.",
            relookup_button = "Re-lookup '%s'",
            low_conf_match = "Partial match — showing '%s' for your query. Tap below to fetch the exact term.",
            ai_scanning_duplicates = "AI is scanning for duplicates...",
            no_duplicates_found = "No duplicates found.",
            ai_merged_n = "Merged %d pair(s) successfully.",
            ai_merge_confirm_title = "AI Duplicate Detected",
            no_merges_performed = "No merges performed.",
            merge_button = "Merge",
            skip = "Skip",
            reject_pair = "Reject",
            stop = "Stop",
            reason = "Reason",
            entity_label_characters = "characters",
            entity_label_locations = "locations",
            pending_duplicates_prompt = "AI found %d possible duplicate(s) from the last fetch. Review now?",
            review = "Review",
            pair_rejected = "Pair marked as not a duplicate.",
            unit_auto_scan_settings = "Auto-Scan Settings",
            unit_auto_scan_desc = "Scan books for units automatically:",
            unit_auto_scan_enabled = "Enabled",
            unit_auto_scan_disabled = "Disabled",
            unit_auto_scan_about = "Scanning can take up to 15-20 seconds for large books. This only happens the first time the book is opened, and the results are saved for the future.",
            unit_manual_scan_button = "Scan/Rescan",
            unit_underline_double = "Double",
            unit_scanning_book = "Scanning book for units...",
            unit_scanning_title = "X-Ray: Unit Converter",
            unit_scan_waiting_fetch = "Unit scan will start after the X-Ray fetch finishes.",
            unit_scan_running_menu = "Scanning…",
            unit_scan_cancelled = "Unit scan cancelled",
            unit_book_type_filter = "Book Type Filter",
            unit_book_type_detected = "Detected Book Type",
            unit_book_type_override = "Override for this book",
            unit_book_type_auto = "Auto-detect",
            unit_book_type_manage = "Manage Enabled Types",
            unit_book_type_prose_fiction = "Fiction (Novels, Stories)",
            unit_book_type_prose_nonfiction = "Non-Fiction (History, Science, etc.)",
            unit_book_type_manga = "Manga",
            unit_book_type_graphic_novel = "Graphic Novels & Comics",
            unit_book_type_children = "Children's Books",
            unit_book_type_poetry = "Poetry & Verse",
            unit_book_type_cookbook = "Cookbooks & Recipes",
            unit_book_type_textbook = "Textbooks & Academic",
            unit_book_type_travel = "Travel Guides",
            unit_book_type_unknown = "Unknown/Other",
            unit_book_type_manage_about = "Manage which book types trigger unit scanning. Disabling a type stops unit conversion outlines for all books classified under that format globally.",
            welcome_tag = "WELCOME TO X-RAY",
            welcome_select_provider = "Select AI Provider",
            welcome_headline = "Set Up AI Provider",
            welcome_desc = "To get started, choose how you would like to connect your API key:",
            welcome_opt_phone_title = "Set from Phone/PC (Recommended)",
            welcome_opt_phone_desc = "Scan a QR code to enter your key online via Cloud Relay or local Wi-Fi.",
            welcome_opt_ereader_title = "Enter Key on E-Reader",
            welcome_opt_ereader_desc = "Type or paste your API key directly using the on-screen keyboard.",
            welcome_opt_file_title = "Import via Text File (xray_key.txt) or Config",
            welcome_opt_file_desc = "Place key in koreader/settings/xray_key.txt or select existing configured provider.",
            welcome_opt_all_title = "Open All Provider Settings",
            welcome_opt_all_desc = "Configure custom endpoints, OpenAI, DeepSeek, Claude, or OpenRouter.",
            welcome_action_continue = "Continue",
            welcome_action_ask_later = "Ask Me Later",
            welcome_action_dont_ask = "Don't Ask Again",
            welcome_file_guide_title = "Config & Text File Setup...",
            welcome_file_guide_desc = "How to configure API keys via text file:\n\n1. Create a file named 'xray_key.txt' on your device or computer.\n2. Place it in your KOReader folder (e.g. koreader/ or koreader/settings/).\n3. Add your key inside on a single line:\n   • Gemini: gemini = YOUR_KEY (or simply paste raw key)\n   • OpenAI: openai = sk-...\n   • DeepSeek / Claude: deepseek = ..., claude = ...\n4. Tap 'Import Now' below to load your keys.\n\nManual Config: You can also edit koreader/plugins/xray.koplugin/xray_config.lua.",
            welcome_file_guide_scan = "Scan QR to view API Key Setup wiki guide",
            welcome_btn_import_now = "Import Now",
            welcome_no_file_found = "No xray_key.txt found in KOReader directory.",
            menu_welcome_quick_setup = "Welcome & Quick Setup...",
            menu_clear_all_keys = "Clear All API Keys...",
            confirm_clear_all_keys = "Are you sure you want to clear all configured API keys and custom endpoints?\n\nThis will remove all saved keys from this device.",
            btn_clear_keys = "Clear All Keys",
            keys_cleared = "All API keys cleared.",
            menu_clear_single_key = "Clear %s Key...",
            confirm_clear_single_key = "Clear the configured API key for %s?",
            btn_clear_key = "Clear Key",
            single_key_cleared = "%s API key cleared.",
            menu_popup_font_size = "Popup Font Size",
            popup_font_size_desc = "Adjust font size for footnote popups and detail dialogs:",
            popup_font_size_auto = "Auto (Recommended)",
            popup_font_size_small = "Small",
            popup_font_size_normal = "Normal",
            popup_font_size_large = "Large",
            popup_font_size_xlarge = "Extra Large",
            popup_font_size_about = "Popup font sizes automatically adjust based on your current book font size and optimize for languages with complex scripts like Arabic. Use this setting to adjust the overall display to your reading preference.",
        }
        translation = fallbacks[key] or key
    end

    return self:format(translation, key, ...)
end

-- Format a translation template with arguments, supporting positional
-- placeholders like %1$d. `key` is only used for log messages.
function Localization:format(translation, key, ...)
    local arg_count = select('#', ...)
    if arg_count > 0 then
        -- Convert nil arguments to "???" to avoid string.format errors
        local args = {}
        for i = 1, arg_count do
            local arg = select(i, ...)
            if arg == nil then
                args[i] = "???"
            else
                args[i] = arg
            end
        end
        
        -- Check if it contains positional arguments like %1$d or %2$s
        if translation:find("%%%d+%$") then
            local success, result = pcall(function()
                return string.gsub(translation, "%%(%d+)%$([-+ #0]?%d*%.?%d*[cdeEfgGiouuxXsqp%%])", function(index, spec)
                    local idx = tonumber(index)
                    local val = args[idx]
                    if val == nil then val = "???" end
                    if spec == "%" then return "%" end
                    return string.format("%" .. spec, val)
                end)
            end)
            if success then
                return result
            else
                logger.warn("Localization: Positional format error for key:", key)
                logger.warn("Localization: Error:", result)
                return translation
            end
        else
            local success, result = pcall(string.format, translation, (unpack or table.unpack)(args))
            if success then
                return result
            else
                logger.warn("Localization: Format error for key:", key)
                logger.warn("Localization: Error:", result)
                return translation
            end
        end
    end
    
    return translation
end

-- Load/save language preference (same as before)
function Localization:loadLanguage()
    local DataStorage = require("datastorage")
    local settings_dir = DataStorage:getSettingsDir()
    local xray_dir = settings_dir .. "/xray"
    local settings_file = xray_dir .. "/settings.json"
    local legacy_file   = xray_dir .. "/language.txt"
    
    -- 1. Graceful migration: read old language.txt if it exists, then delete it
    local migrated_lang = nil
    local legacy_f = io.open(legacy_file, "r")
    if legacy_f then
        local val = legacy_f:read("*a"):match("^%s*(.-)%s*$")
        legacy_f:close()
        os.remove(legacy_file)
        if val and #val > 0 then migrated_lang = val end
        logger.info("Localization: Migrated language.txt -> settings.json")
    end
    
    -- 2. Read from settings.json
    local lang = migrated_lang
    local sf = io.open(settings_file, "r")
    local file_corrupted = false
    if sf then
        local content = sf:read("*a")
        sf:close()
        local ok_j, decoded = pcall(json.decode, content)
        if ok_j and type(decoded) == "table" and decoded.language then
            lang = decoded.language  -- settings.json wins if key exists
        elseif content and #content > 0 and (not ok_j or type(decoded) ~= "table") then
            file_corrupted = true
            logger.warn("Localization: settings.json is corrupted or invalid JSON")
        end
    end
    
    -- 3. If we migrated a value but settings.json didn't have one, persist it now
    if migrated_lang and not lang and not file_corrupted then
        lang = migrated_lang
        self:saveLanguageToJson(xray_dir, settings_file, lang)
    end
    
    if lang and self:languageExists(lang) then
        self.current_language = lang
    else
        self.current_language = "en"
    end
end

function Localization:languageExists(lang_code)
    for _, code in ipairs(self.available_languages) do
        if code == lang_code then return true end
    end
    return false
end

function Localization:getLanguage()
    return self.current_language
end

function Localization:getLanguageName()
    return self.translations["language_name"] or self.current_language
end

function Localization:setLanguage(lang_code)
    if not self:languageExists(lang_code) then
        logger.warn("Localization: Cannot set non-existent language:", lang_code)
        return false
    end
    
    if self.current_language == lang_code and self.translations and next(self.translations) then
        return true
    end
    
    self.current_language = lang_code
    
    local DataStorage = require("datastorage")
    local settings_dir = DataStorage:getSettingsDir()
    local xray_dir = settings_dir .. "/xray"
    if lfs and lfs.mkdir then
        pcall(lfs.mkdir, xray_dir)
    end
    
    local settings_file = xray_dir .. "/settings.json"
    self:saveLanguageToJson(xray_dir, settings_file, lang_code)
    
    self:loadTranslations()
    
    local AIHelper = require(plugin_path .. "xray_aihelper")
    if AIHelper then
        AIHelper:loadLanguage()
    end
    
    return true
end

function Localization:saveLanguageToJson(xray_dir, settings_file, lang_code)
    local existing = {}
    local sf = io.open(settings_file, "r")
    if sf then
        local content = sf:read("*a")
        sf:close()
        local ok, decoded = pcall(json.decode, content)
        if ok and type(decoded) == "table" then
            existing = decoded
        elseif content and #content > 0 then
            logger.warn("Localization: settings.json is unreadable, not overwriting it")
            return false
        end
    end
    
    -- Never overwrite dynamic language preferences ("auto", "book") or identical language
    if existing.language == lang_code or existing.language == "auto" or existing.language == "book" then
        return true
    end
    
    existing.language = lang_code
    local encoded = json.encode(existing)
    
    local ok_utils, utils = pcall(require, plugin_path .. "xray_utils")
    if not ok_utils or not utils or type(utils.atomicWriteFile) ~= "function" then
        pcall(function() utils = require("xray_utils") end)
    end
    
    local ok_write, write_err
    if utils and type(utils.atomicWriteFile) == "function" then
        ok_write, write_err = utils:atomicWriteFile(settings_file, encoded)
    else
        local temp_file = settings_file .. ".tmp." .. tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999))
        local out = io.open(temp_file, "w")
        if out then
            out:write(encoded)
            out:flush()
            out:close()
            local ren_ok = os.rename(temp_file, settings_file)
            if not ren_ok then
                pcall(os.remove, settings_file)
                ren_ok = os.rename(temp_file, settings_file)
            end
            if not ren_ok then pcall(os.remove, temp_file) end
            ok_write = ren_ok
        end
    end
    
    if ok_write then
        logger.info("Localization: Language saved to settings.json:", lang_code)
        return true
    else
        logger.warn("Localization: Failed to save language to settings.json:", tostring(write_err))
        return false
    end
end

-- Reload translations (call this after editing .po files)
function Localization:reload()
    logger.info("Localization: Reloading translations...")
    self:loadTranslations()
    
    -- Clear cached translations in AIHelper if it exists
    local AIHelper = require(plugin_path .. "xray_aihelper")
    if AIHelper and AIHelper.localization then
        AIHelper.localization = nil
    end
    
    logger.info("Localization: Reload complete")
end

return Localization
