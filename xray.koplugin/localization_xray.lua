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
            menu_update_xray = "Update X-Ray Data (Merge)",
            menu_fetch_xray = "Fetch X-Ray Data",
            menu_rebuild_xray = "Rebuild X-Ray Data (Clean Fetch)",
            rebuild_confirm_title = "Rebuild X-Ray Data",
            rebuild_confirm_text = "This will discard all cached X-Ray data for this book and fetch fresh data from AI.\n\nContinue?",
            rebuild_confirm_btn = "Rebuild",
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
            updater_btn_restart = "Restart",
            updater_btn_later = "Later",
            updater_cancelled_update = "Update cancelled.",
            updater_cancelled_check = "Update check cancelled.",
            search_character = "Search Characters...",
            search_character_title = "Character Search",
            search_hint = "Enter character name",
            search_button = "Search",
            character_not_found = "No character found matching '%s'",
            multiple_matches = "Multiple matches for '%s'. Which did you mean?",
            label_name = "NAME",
            label_aliases = "Aliases",
            label_role = "ROLE",
            label_gender = "GENDER",
            attr_gender_male = "Male",
            attr_gender_female = "Female",
            attr_unknown = "Unknown",
            attr_status_alive = "Alive",
            attr_status_dead = "Deceased",
            attr_status_missing = "Missing",
            ui_role_change = "Role: %s → %s",
            ui_status_change = "Status: %s → %s",
            ui_pill_first_seen = "FIRST SEEN",
            ui_pill_current = "CURRENT",
            ui_pill_new_details = "NEW DETAILS",
            ui_pill_reworded = "REWORDED",
            ui_reference_image = "Reference Image",
            ui_page_n = "Page %s",
            ui_chapter = "Chapter",
            ui_chapter_n = "Chapter %s",
            ui_chapter_abbr = "Ch. %s",
            ui_page_abbr = "p. %s",
            ui_part_n_of = "%s (Part %d/%d)",
            ui_milestone_n = "Milestone %s",
            ui_milestone_of = "Milestone %d of %d",
            ui_page_of = "Page %d of %d",
            ui_story_n = "Story %s",
            ui_current_story = "Current Story",
            ui_go_to_page = "Go to page",
            ui_go = "Go",
            ui_recap = "Recap",
            ui_future_revealed_locked = "Revealed future milestones (spoiler protection disabled).",
            ui_future_revealed_all = "Future milestones revealed (all %d milestones are already within current reading position%s).",
            ui_future_hidden_locked = "Future milestones hidden (spoiler protection active).",
            ui_future_hidden_all = "Spoiler protection active (all %d milestones are already within current reading position%s).",
            ui_milestone_locked_toast = "Locked by spoiler protection. Keep reading to unlock this milestone.",
            ui_milestone_locked_label = "%s · Hidden by spoiler protection",
            ui_milestone_locked_msg = "This milestone is hidden by spoiler protection because it occurs beyond your current reading position.\n\nTap below to reveal future milestones for testing.",
            ui_reworded_only = "Reworded only: no new facts recorded since the previous milestone.",
            ui_initial_intro = "Initial character introduction.",
            ui_what_changed = "WHAT CHANGED",
            ui_at_this_point = "AT THIS POINT",
            ui_read_full_desc = "Read Full Description...",
            ui_current_book_prefix = "Current Book: %s",
            ui_current_book_timeline = "Current Book Timeline",
            ui_no_items_matching = "No items matching “%s”",
            ui_prior_books_in_series = "Prior Books in Series",
            ui_section = "Section",
            ui_story_arc_error = "Could not display story arc: %s",
            ui_maps_only = "Maps & Diagrams Only",
            ui_all_images = "All Images",
            ui_image = "Image",
            ui_image_load_failed = "Failed to load image",
            ui_cover_image = "Cover Image",
            ui_cover = "Cover",
            ui_untitled = "Untitled",
            ui_entity = "Entity",
            ui_unit_conversion = "Unit Conversion",
            ui_entity_underlines_found = "X-Ray: Found %d entity underline(s).",
            ui_unit_conversions_found = "%d unit conversions found",
            ui_book_n = "Book %d",
            ui_edit_book = "Edit Book",
            img_fav_add = "Add to Favorites",
            img_fav_remove = "Remove from Favorites",
            img_fav_add_desc = "Pin this image to the favorites tab",
            img_fav_remove_desc = "Unpin from the favorites tab",
            img_series_add = "Add to Series References",
            img_series_remove = "Remove from Series References",
            img_series_remove_desc = "Remove this map from the series-wide collection",
            img_series_add_desc = "Keep map accessible across all %s volumes",
            img_rename_desc = "Edit custom image title and description",
            img_jump_page = "Jump to Page %d",
            img_jump_desc = "Navigate directly to this illustration in reader",
            img_hide = "Hide Image",
            img_unhide = "Unhide Image",
            img_hide_desc = "Remove decorative image from gallery",
            img_unhide_desc = "Restore image to main gallery",
            img_open_gallery = "Open Image Gallery",
            img_open_gallery_desc = "Browse all illustrations and maps in book",
            unit_cat_length_label = "Length (mile, feet, inch, m, km...)",
            unit_cat_weight_label = "Weight / Mass (pound, ounce, kg, g...)",
            unit_cat_temperature_label = "Temperature (fahrenheit, celsius)",
            unit_cat_volume_label = "Volume (gallon, cup, liter, ml...)",
            unit_cat_speed_label = "Speed (mph, km/h)",
            unit_cat_area_label = "Area (acre, hectare, m², sq ft...)",
            ob_gemini_recommended = "Google Gemini (Free / Recommended)",
            ob_api_key_title = "%s API Key",
            ob_enter_openai_key = "Enter your OpenAI API key (starts with sk-...):",
            ob_enter_deepseek_key = "Enter your DeepSeek API key (starts with sk-...):",
            ob_enter_claude_key = "Enter your Anthropic Claude API key (starts with sk-ant-...):",
            ob_imported_keys = "Imported %d API key(s) from %s",
            ob_key_saved = "Saved %s API key!",
            ob_use_config_key = "Use key from config.lua: %s",
            ob_use_ui_key = "Use UI override key: %s",
            ob_not_set = "(Not set)",
            ob_connected_ok = "Connected successfully!",
            ob_no_key_configured = "No API key configured.",
            ob_connection_failed = "Connection failed",
            ob_connected_ms = "Connected (%d ms)",
            ob_not_configured = "Not configured",
            ob_failed = "Failed: %s",
            ob_unknown_error = "Unknown error",
            ob_custom_api_n = "Custom API %d: %s",
            ob_configure_in_keys = "(configure in API Keys)",
            ob_model_hint = "e.g., %s",
            ob_ai_set_to = "%s AI set to %s",
            style_popup_desc = "Select how entity details are displayed when tapping an underlined entity in the book:",
            style_popup_about = "• [B]Footnote Panel (Full Actions):[/B] Opens the standard X-Ray bottom panel with actions for Occurrences, Timeline, Story Arc, Wikipedia, and AI Ask.\n\n• [B]Compact Tooltip (Bubble):[/B] Displays a pointing arrow bubble directly over/under the tapped name with an auto-dismiss timer.",
            style_mention_desc = "Select how often entity mentions are underlined on each page:",
            style_mention_about = "• [B]All Mentions per Page:[/B] Underlines every occurrence of recognized characters, locations, and terms on each page.\n\n• [B]First Mention per Page Only:[/B] Underlines only the first appearance of each unique entity per page, preventing repeated names from cluttering paragraphs.",
            style_preview_desc = "Consulting detective in London",
            story_depth_about = "Controls which level of the Table of Contents defines individual story boundaries in Anthology mode.\n\n[B]• Auto-Detect (Recommended):[/B] Automatically detects whether top-level entries are stories or structural wrapper parts/volumes.\n[B]• Level 1:[/B] Top-level ToC entries are each treated as a story.\n[B]• Level 2:[/B] Entries nested under top-level parts/volumes are treated as stories.\n[B]• Level 3:[/B] For deeply nested collections.",
            horizon_about = "When reading offline (airplane mode or commuting), X-Ray cannot query the AI. The Prefetch Horizon scans N chapters ahead in the background while connected to Wi-Fi. All future character states and events remain strictly hidden until you reach their respective chapters.",
            pregen_preparing_batch = "Preparing next batch...",
            pregen_working = "Working...",
            pregen_progress_segments = "• Progress: Chapter %d of %d (%d of %d segments processed)",
            pregen_progress_chapters = "• Progress: %d of %d chapters processed",
            pregen_status_text = "Pre-generation is currently running in the background.\n\n%s\n• Current Batch:\n  • %s\n• Status: %s (%ds elapsed)\n",
            pregen_failed = "Pre-generation could not be completed: %s",
            pregen_ai_failed = "AI request failed",
            pregen_all_done_prompt = "All %d chapters (%d segments) have already been scanned and are stored in the X-Ray cache.\n\nWould you like to re-generate the entire book from scratch? (This will re-analyze all chapters with updated prompts and page gating)",
            pregen_resume_prompt = "%d of %d chapters have already been scanned (%d remaining).\n\nWould you like to resume scanning the remaining chapters, or re-generate all chapters from scratch?",
            pregen_start_segments_prompt = "This will sequentially scan and analyze all %d chapters (%d segments) in the background. Newly discovered character states, locations, and glossary terms will remain spoiler-free until you reach them.\n\nContinue?",
            ai_config_header = "[B]AI Model Configurations[/B]",
            api_credentials_header = "[B]API Key Credentials[/B]",
            reasoning_desc = "Controls internal 'thinking' time for supported reasoning models.",
            dup_locations_prompt = "AI found %d possible duplicate location(s) from the last fetch. Review now?",
            ws_relay_unreachable = "Could not reach Cloud Relay (%s). Check your Wi-Fi connection.",
            ws_relay_unreachable_local = "Could not reach Cloud Relay (%s). Check your Wi-Fi or try Local Wi-Fi mode.",
            ws_network_error = "Network error",
            ws_invalid_response = "Invalid response from Cloud Relay.",
            ws_relay_steps = "1. Scan the QR code or visit the link on your phone/PC.\n2. Paste your API key on the web page and tap Save.",
            ws_launch_error = "Error launching Web Setup: %s",
            ws_timeout = "Pairing session timed out. Please try again.",
            ws_local_port_error = "Could not start local server on port 8088–8095.",
            ws_local_steps = "1. Connect phone/PC to the same Wi-Fi.\n2. Scan the QR code above or open the URL in your browser.\n3. Paste your API key on the web page and tap Save.",
            ws_local_launch_error = "Error launching Local Web Setup: %s",
            attr_cat_acronym = "Acronym",
            attr_cat_technical_term = "Technical Term",
            attr_cat_concept = "Concept",
            attr_cat_jargon = "Jargon",
            attr_cat_faction = "Faction",
            attr_cat_magic_system = "Magic System",
            attr_cat_technology = "Technology",
            attr_cat_creature = "Creature",
            attr_cat_organization = "Organization",
            attr_cat_lore = "Lore",
            attr_cat_language = "Language",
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
            error_html_response_desc = "The AI server returned a web page (HTML) instead of a response. This usually means a gateway or proxy error (e.g. Cloudflare 502/524) or an overloaded provider. Please try again in a few minutes.\n\nDetails: %s",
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
            series_context_enabled_toggle = "Enable Series Context",
            series_context_prompt_title = "Series Detected",
            series_context_prompt_text = "This appears to be Book %d of '%s'. Load a recap of the previous %d book(s)?\n\n(You can disable this in Settings → Series Context)",
            fetching_series_context = "Fetching series context: Book %d of %d…",
            series_context_loaded = "Series context loaded (%d prior books).",
            series_prior_label = "[Prior]",
            series_prior_books_header = "── Prior Books ──",
            series_no_prior_detected = "No prior books detected for this series.",
            menu_fetch_series_context = "Fetch / Refresh Series Context",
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
