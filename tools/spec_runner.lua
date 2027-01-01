local squashfs_root = os.getenv("SQUASHFS_ROOT") or "/home/jimmy/squashfs-root"
package.path = package.path .. ";" .. squashfs_root .. "/usr/lib/koreader/common/?.lua;" .. squashfs_root .. "/usr/lib/koreader/?.lua;xray.koplugin/?.lua;?.lua"

local windows = dofile("spec/support/windows.lua")

-- XRAY_LIBRARY=1: as on a device, where KOReader brings SQLite. Without it the older files are used.
-- These four test the older files themselves
local about_files = arg and arg[1] and (arg[1]:find("cachemanager_spec") or arg[1]:find("prior_copies_spec")
    or arg[1]:find("seriesmanager_spec") or arg[1]:find("volume_store_spec"))
if os.getenv("XRAY_LIBRARY") and not about_files then
    package.preload["lua-ljsqlite3/init"] = function() return dofile("spec/support/sqlite.lua") end
end
-- Each test begins with an empty library of its own
local library_file = os.getenv("XRAY_LIBRARY") and os.tmpname() .. ".sqlite3"
local function empty_library()
    if not library_file then return end
    local ok, library = pcall(require, "xray_library")
    if not ok then return end
    for _, suffix in ipairs({ "", "-journal", "-wal", "-shm", ".day", ".day2" }) do os.remove(library_file .. suffix) end
    for path in pairs(library.sessions) do library.sessions[path] = nil end
    library.options.path = library.options.path or library_file
end

local stats = { passed = 0, failed = 0, skipped = {}, errors = {} }
local before_each_stack = {}
local after_each_stack = {}
local current_describe = {}

local function push_context()
    table.insert(before_each_stack, {})
    table.insert(after_each_stack, {})
end

local function pop_context()
    table.remove(before_each_stack)
    table.remove(after_each_stack)
end

_G.before_each = function(fn)
    local current = before_each_stack[#before_each_stack]
    if current then table.insert(current, fn) end
end

_G.after_each = function(fn)
    local current = after_each_stack[#after_each_stack]
    if current then table.insert(current, fn) end
end

_G.describe = function(name, fn)
    table.insert(current_describe, name)
    push_context()
    local ok, err = pcall(fn)
    if not ok then
        local full_desc = table.concat(current_describe, " -> ")
        print("Error in describe " .. full_desc .. ": " .. tostring(err))
        stats.failed = stats.failed + 1
        table.insert(stats.errors, { name = full_desc, err = err })
    end
    pop_context()
    table.remove(current_describe)
end

_G.it = function(name, fn)
    local full_name = table.concat(current_describe, " -> ") .. " -> " .. name
    local test_err = nil
    empty_library()
    
    -- Run all before_each
    for _, level in ipairs(before_each_stack) do
        for _, before_fn in ipairs(level) do
            local b_ok, b_err = pcall(before_fn)
            if not b_ok and not test_err then
                test_err = "before_each failed: " .. tostring(b_err)
            end
        end
    end
    
    -- Run test if before_each succeeded
    if not test_err then
        local ok, err = pcall(fn)
        if not ok then
            test_err = err
        end
    end
    
    -- Run all after_each
    for _, level in ipairs(after_each_stack) do
        for _, after_fn in ipairs(level) do
            local a_ok, a_err = pcall(after_fn)
            if not a_ok and not test_err then
                test_err = "after_each failed: " .. tostring(a_err)
            end
        end
    end
    
    if not test_err then
        stats.passed = stats.passed + 1
    else
        stats.failed = stats.failed + 1
        table.insert(stats.errors, { name = full_name, err = test_err })
        print("[FAIL] " .. full_name)
        print("       " .. tostring(test_err))
    end
end

-- A test this computer cannot run. It is listed at the end, never counted as passed.
_G.skip = function(name, reason)
    table.insert(stats.skipped, table.concat(current_describe, " -> ") .. " -> " .. name .. " (" .. reason .. ")")
end

_G.setup = function(fn)
    local ok, err = pcall(fn)
    if not ok then
        local full_desc = table.concat(current_describe, " -> ") .. " [setup]"
        stats.failed = stats.failed + 1
        table.insert(stats.errors, { name = full_desc, err = err })
        print("Error in setup: " .. tostring(err))
    end
end
_G.teardown = function(fn)
    local ok, err = pcall(fn)
    if not ok then
        local full_desc = table.concat(current_describe, " -> ") .. " [teardown]"
        stats.failed = stats.failed + 1
        table.insert(stats.errors, { name = full_desc, err = err })
        print("Error in teardown: " .. tostring(err))
    end
end

local function deep_compare(t1, t2)
    if type(t1) ~= type(t2) then return false end
    if type(t1) ~= "table" then return t1 == t2 end
    for k, v in pairs(t1) do
        if not deep_compare(v, t2[k]) then return false end
    end
    for k, v in pairs(t2) do
        if not deep_compare(v, t1[k]) then return false end
    end
    return true
end

_G.assert = {
    is_true = function(val)
        if not val then error("Expected true, got " .. tostring(val), 2) end
    end,
    is_false = function(val)
        if val then error("Expected false, got " .. tostring(val), 2) end
    end,
    is_nil = function(val)
        if val ~= nil then error("Expected nil, got " .. tostring(val), 2) end
    end,
    is_not_nil = function(val)
        if val == nil then error("Expected not nil", 2) end
    end,
    is_table = function(val)
        if type(val) ~= "table" then error("Expected table, got " .. type(val), 2) end
    end,
    is_string = function(val)
        if type(val) ~= "string" then error("Expected string, got " .. type(val), 2) end
    end,
    is_number = function(val)
        if type(val) ~= "number" then error("Expected number, got " .. type(val), 2) end
    end,
    is_boolean = function(val)
        if type(val) ~= "boolean" then error("Expected boolean, got " .. type(val), 2) end
    end,
    truthy = function(val)
        if not val then error("Expected truthy, got " .. tostring(val), 2) end
    end,
    falsy = function(val)
        if val then error("Expected falsy, got " .. tostring(val), 2) end
    end,
    are = {
        equal = function(expected, actual)
            if expected ~= actual then
                error("Expected " .. tostring(expected) .. ", got " .. tostring(actual), 3)
            end
        end,
        same = function(expected, actual)
            if not deep_compare(expected, actual) then
                error("Expected identical values/tables", 3)
            end
        end
    },
    are_not = {
        equal = function(expected, actual)
            if expected == actual then
                error("Expected not equal to " .. tostring(expected), 3)
            end
        end
    }
}
-- Program files call assert() as well
setmetatable(_G.assert, { __call = function(_, value, message, ...)
    if not value then error(message or "assertion failed!", 2) end
    return value, message, ...
end })
_G.assert.equals = _G.assert.are.equal
_G.assert.same = _G.assert.are.same
_G.assert.is_falsy = _G.assert.falsy
_G.assert.is_truthy = _G.assert.truthy

-- List of spec files to execute
local specs = {
    "spec/xray_utils_spec.lua",
    "spec/xray_cachemanager_spec.lua",
    "spec/xray_volume_store_spec.lua",
    "spec/xray_chapteranalyzer_spec.lua",
    "spec/xray_mention_pages_spec.lua",
    "spec/xray_mention_worker_spec.lua",
    "spec/xray_data_spec.lua",
    "spec/xray_entity_edit_spec.lua",
    "spec/xray_entity_fields_spec.lua",
    "spec/xray_entity_names_spec.lua",
    "spec/xray_entity_rebuild_spec.lua",
    "spec/xray_timeline_edit_spec.lua",
    "spec/xray_timeline_summary_spec.lua",
    "spec/xray_fetch_spec.lua",
    "spec/xray_lookupmanager_spec.lua",
    "spec/xray_mentions_spec.lua",
    "spec/xray_registration_spec.lua",
    "spec/xray_ui_spec.lua",
    "spec/json_constraint_spec.lua",
    "spec/reasoning_logic_spec.lua",
    "spec/xray_aihelper_spec.lua",
    "spec/xray_terms_spec.lua",
    "spec/xray_seriesmanager_spec.lua",
    "spec/xray_series_graph_spec.lua",
    "spec/xray_kin_terms_spec.lua",
    "spec/xray_relation_text_spec.lua",
    "spec/xray_prior_copies_spec.lua",
    "spec/xray_ai_wait_spec.lua",
    "spec/xray_old_units_spec.lua",
    "spec/xray_term_category_spec.lua",
    "spec/xray_reader_words_spec.lua",
    "spec/xray_switches_spec.lua",
    "spec/xray_memory_spec.lua",
    "spec/xray_store_spec.lua",
    "spec/xray_view_spec.lua",
    "spec/xray_store_import_spec.lua",
    "spec/xray_store_draft_spec.lua",
    "spec/xray_library_spec.lua",
    "spec/xray_tree_spec.lua",
    "spec/xray_letters_spec.lua",
    "spec/xray_model_cases_spec.lua",
    "spec/xray_companion_rows_spec.lua",
    "spec/xray_namesakes_spec.lua",
    "spec/xray_rows_only_spec.lua",
    "spec/xray_doors_spec.lua",
    "spec/xray_met_names_spec.lua",
    "spec/xray_hindsight_spec.lua",
    "spec/xray_told_spec.lua",
    "spec/xray_links_ending_spec.lua",
    "spec/xray_correct_everywhere_spec.lua",
    "spec/xray_package_shape_spec.lua",
    "spec/xray_rows_both_ways_spec.lua",
    "spec/xray_companion_opening_spec.lua",
    "spec/xray_named_entries_spec.lua",
    "spec/xray_menu_guard_spec.lua",
    "spec/xray_graph_analyze_spec.lua",
    "spec/xray_series_scan_spec.lua",
    "spec/xray_menu_builder_spec.lua",
    "spec/xray_rich_fields_spec.lua",
    "spec/xray_companion_spec.lua",
    "spec/xray_live_sync_spec.lua",
    "spec/xray_companion_edits_spec.lua",
    "spec/xray_companion_open_spec.lua",
    "spec/xray_corrections_spec.lua",
    "spec/xray_passages_spec.lua",
    "spec/xray_duplicate_finder_spec.lua",
    "spec/xray_merge_picker_spec.lua",
    "spec/xray_graph_backup_spec.lua",
    "spec/xray_chapter_marks_spec.lua",
    "spec/xray_ai_queue_spec.lua",
    "spec/xray_kept_answers_spec.lua",
    "spec/xray_adopt_people_spec.lua",
    "spec/xray_given_name_spec.lua",
    "spec/xray_person_dates_spec.lua",
    "spec/xray_person_status_spec.lua",
    "spec/xray_chapter_people_spec.lua",
    "spec/xray_page_turn_spec.lua",
    "spec/xray_wasted_work_spec.lua",
    "spec/xray_sheet_selection_spec.lua",
    "spec/xray_chapter_events_spec.lua",
    "spec/xray_extract_budget_spec.lua",
    "spec/xray_places_spec.lua",
    "spec/xray_sheet_spec.lua",
    "spec/xray_page_layout_spec.lua",
    "spec/xray_crash_recorder_spec.lua",
    "spec/xray_later_text_spec.lua",
    "spec/xray_note_description_spec.lua",
    "spec/xray_fix_ai_spec.lua",
    "spec/xray_book_picker_spec.lua",
    "spec/xray_units_spec.lua",
    "spec/xray_crypto_spec.lua",
    "spec/xray_websetup_spec.lua",
    "spec/xray_imagemanager_spec.lua",
    "spec/xray_imageviewer_spec.lua",
    "spec/xray_nontouch_spec.lua",
    "spec/xray_background_fetch_spec.lua",
    "spec/xray_book_type_spec.lua",
    "spec/xray_low_memory_guard_spec.lua",
    "spec/xray_horizon_spec.lua",
    "spec/xray_reading_position_spec.lua",
    "spec/xray_page_gate_spec.lua",
    "spec/xray_evolution_spec.lua",
    "spec/xray_reference_facts_spec.lua",
    "spec/xray_anthology_spec.lua",
    "spec/xray_story_groups_spec.lua",
    "spec/xray_anthology_detection_spec.lua",
    "spec/xray_anthology_duplicates_spec.lua",
    "spec/xray_updater_spec.lua",
    "spec/xray_unitscanner_async_spec.lua",
    "spec/xray_entityscanner_async_spec.lua",
    "spec/localization_xray_spec.lua",
    "spec/xray_conductor_spec.lua",
    "spec/xray_log_viewer_spec.lua",
    "spec/xray_temporal_gates_spec.lua",
    "spec/xray_architecture_contract_spec.lua",
    "spec/xray_graph_ui_spec.lua",
    "spec/xray_relations_page_spec.lua",
    "spec/xray_entity_merges_spec.lua",
}

if arg and arg[1] then
    specs = { arg[1] }
end

print("=== Running KOReader X-Ray Unit Tests ===")
for _, spec_path in ipairs(specs) do
    print("Loading " .. spec_path .. "...")
    local fn, err = loadfile(spec_path)
    if fn then
        local run_ok, run_err = pcall(fn)
        if not run_ok then
            stats.failed = stats.failed + 1
            table.insert(stats.errors, { name = spec_path .. " [run]", err = run_err })
            print("Error executing spec file " .. spec_path .. ": " .. tostring(run_err))
        end
    else
        stats.failed = stats.failed + 1
        table.insert(stats.errors, { name = spec_path .. " [load]", err = err })
        print("Error loading spec file: " .. tostring(err))
    end
end

print("\n=== Test Results ===")
print("Passed: " .. stats.passed)
print("Failed: " .. stats.failed)
if #stats.skipped > 0 then
    print("Skipped: " .. #stats.skipped)
    for _, name in ipairs(stats.skipped) do print("  * " .. name) end
end
if windows then windows.finish() end

if stats.failed > 0 then
    print("\nFailures:")
    for _, item in ipairs(stats.errors) do
        print("  - " .. item.name .. "\n    " .. tostring(item.err))
    end
    os.exit(1)
else
    print("\nAll tests passed successfully!")
    os.exit(0)
end
