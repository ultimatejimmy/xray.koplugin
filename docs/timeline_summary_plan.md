# Plan: Timeline Summary & Reading-Break Reminder

Status: **built** on `feature/timeline-summary` (planned 2026-12-07, built 2026-12-10). Not yet tested on a device. One change from the steps below: `isPositionGateUnlocked` needed an `enforce_position` option, because it ignored the position under `full_book`.

Origin: a lighter take on the "Story So Far" idea from PR #181 by @Pepe-PL, which was declined. Credit Pepe-PL in the release notes when this ships. Pepe also published the full feature as a separate user patch ([Pepe-PL/X-Ray_Story-So-Far-Patch](https://github.com/Pepe-PL/X-Ray_Story-So-Far-Patch)), listed on the wiki's User Patches page.

This document has two parts:
- **Overview:** the plan in plain language, for people.
- **Implementation steps:** the same plan as atomic steps for a worker agent, in the format from `.agents/rules/planning.md`.

The steps are the source of truth if the two ever disagree.

## Overview

### What the code looks like today

Line counts and line numbers are from 2026-12-07.

- **Timeline viewer:** the `EntityListOverlay` in `mode = "timeline"` (`xray_entity_list.lua`).
  - Its header buttons are Search, Sort (anthology books only) and Close, added through `addHeaderAction(...)`, which already handles D-pad focus.
  - Which events are visible is decided inside the overlay (around lines 779–805), using `isPositionGateUnlocked` and the anthology story checks.
- **AI request model:** `regenerateTimelineEvent` in `xray_timeline_edit.lua` already makes a one-off AI call the way the rules require.
  - It keeps the job's pid, result file and timer, and cancels through `cancelTimelineRegeneration()`.
  - It falls back to the English prompt when a language file doesn't have that prompt yet.
  - The new feature copies this pattern.
- **Storage:** per-book data goes in `book_data` and is saved with `saveCurrentBookCache`. Global settings go through `ai_helper:saveSettings` and are edited on `XRaySettingsCard` screens.
- **Size limits:** `main.lua` is at 1,898 lines (limit 2,000) and `xray_ui.lua` at 3,449 (limit 3,500). The feature lives in its own module and touches `main.lua` only lightly. It doesn't touch `xray_ui.lua` at all.

### 1. Shared visibility check (`xray_horizon.lua`)

- Move the timeline part of the overlay's visibility check into `isTimelineEventVisible(ev, cur_chap, cur_page, opts)`. The overlay and the summary both call it, so the summary can never include an event the list hides.
- The overlay must behave exactly as it does now. Regression tests prove that.

### 2. New module `xray_timeline_summary.lua` (mixin, about 300 lines)

- **`getTimelineSummaryEvents()`:** the visible events from the current book only, in order.
  - Series events from earlier books are left out.
  - The search filter and the "reveal future" toggle are ignored.
  - It always stops at the reader's current position, even with the `full_book` spoiler setting, because a "so far" summary has to end there.
- **Signature:** a cheap hash of each event's chapter, page and text.
- **Saved summaries:** stored in `book_data.timeline_summaries[story_id or "book"][length]` as `{ text, signature, through_chapter, event_count, generated_at }`. A saved summary is shown only when its signature matches the current events exactly. That one check covers three cases:
  - new events were added;
  - an event was edited or deleted;
  - the reader went back to an earlier page. The saved summary must not be shown then, because it would spoil the events now hidden.
- **Tapping the button:** a small dialog offers Short or Detailed and marks which ones are already saved. Picking one shows the saved summary if it still matches, or generates a new one.
- **Request:** follows the `regenerateTimelineEvent` pattern, with `self._timeline_summary_job` and a cancel function. It refuses with "X-Ray is busy" if another AI request is running, and it needs a connection and an API key.
- **Summary screen:** a `TextViewer` showing "Summary through: Chapter N", with Regenerate and Close buttons.

### 3. Prompt `timeline_summary` (`prompts/en.lua`)

- **Inputs:** title, author, length guidance and the list of events.
- **Rules for the AI:** use only these events, no outside knowledge of the book, plain prose.
- **Output:** `{"summary": "..."}`.
- **Translation:** translate it into the other 19 prompt files with `tools/translate_all.py`, then run `--audit` on each. Translating needs `GEMINI_API_KEY`. Without it, the English fallback still works.

### 4. Summarize button (`xray_entity_list.lua`)

- Add `addHeaderAction("summary", "book-open.svg", ...)` in timeline mode only. The icon already exists, so no new asset is needed.
- Hide the button when there are no visible events.

### 5. "Open the Timeline after a break" reminder (same module)

- **Setting:** `timeline_break_days`, with options Off / 3 / 7 / 14 / 30. **Default: Off.**
- **Tracking time away:**
  - Write `xray_last_read_time` to `doc_settings` in `onSaveSettings`. KOReader broadcasts SaveSettings on autosave and on close, then flushes doc settings itself.
  - When the book opens, read the old value before anything overwrites it.
  - Remember when the device was suspended, so a long sleep with the book still open also counts.
- **Offer conditions:** only when the setting is on, at least one timeline event is visible, and no X-Ray dialog or AI job is active. It appears about 4 seconds after the book is ready or the device wakes.
- **The popup:** "You haven't read this book in N days. Open the timeline?" with Open timeline / Not now / Don't ask again. "Don't ask again" turns the setting Off.
- **Cleanup:** the offer timer handle is stored and cancelled in `destroy()` and `onSuspend`. A running summary request is cancelled on suspend too.

### 6. Wiring

- **`main.lua`:** `safeRequireMixin("xray_timeline_summary")`, calls in `onReaderReady`, `onSuspend`, `onResume` and `destroy`, and a new `onSaveSettings`. About 12 lines in total.
- **`xray_menu_builder.lua`:** a "Timeline Reminder" entry under Settings, opening a settings card with an About text.
- Saved summaries are just a few short strings in `book_data`, so no extra low-memory cleanup is needed.

### 7. Tests and checks

- **New spec `spec/xray_timeline_summary_spec.lua`:**
  - spoiler gating, anthology story scope, earlier-book events left out, and the cap at the current page under `full_book`;
  - the signature changes for a new event, an edit, a deletion and going back;
  - a saved summary used, or regenerated;
  - cancel and destroy remove the pid, result file and timer;
  - reminder decisions: Off, under the threshold, no events, busy, and both the open and resume paths;
  - "Don't ask again".
- **Regression spec:** the timeline list's visibility is unchanged after the refactor in step 1.
- Register the new methods in `spec/xray_architecture_contract_spec.lua`.
- Run `python tools/sync_translations.py`, then `tools/wsl_test.ps1`.

---

## Decisions already made

| Topic | Decision |
| :--- | :--- |
| Summary source | **Only the timeline events the Timeline view shows.** No raw book text goes to the AI, so the summary can never reveal more than the list already does. |
| Summary position cap | Always stops at the reader's current position, **even with the `full_book` spoiler setting**. A "so far" summary must end where the reader is. |
| Earlier series books | Events with `source == "series_prior"` or a `source_book` are **left out**. Current book only. |
| Anthology books | Only events from the current story (`cur_story`). |
| Lengths | Two lengths, picked when you tap the button: **Short** (about one paragraph) and **Detailed** (4–6 paragraphs). No settings screen for length. |
| Saving | Summaries are **saved** in `book_data`, one per story and length. A saved summary is shown only when the visible events match it **exactly** (by signature). |
| Reminder setting | `timeline_break_days`: Off / 3 / 7 / 14 / 30. **Default Off.** |
| Reminder action | Offers to **open the Timeline** (not to summarize). Buttons: Open timeline / Not now / Don't ask again. |
| "Don't ask again" | Sets `timeline_break_days = 0` (global, every book). |
| Button icon | Reuse the existing `assets/book-open.svg`. No new asset. |

---

## Implementation steps

### 1. Context
* **Goal:** Add an on-demand AI summary button to the Timeline view (built only from visible timeline events, saved per book) and an optional reminder that offers to open the Timeline after a reading break.
* **Stack:** Lua (KOReader plugin), busted-style specs run by `tools/spec_runner.lua` under WSL LuaJIT.

### 2. Globals
* **Structure:**
  ```
  koreader-xray-plugin/
  ├── docs/timeline_summary_plan.md            (this file)
  ├── spec/
  │   ├── xray_timeline_summary_spec.lua       (NEW)
  │   ├── xray_horizon_timeline_visibility_spec.lua (NEW)
  │   └── xray_architecture_contract_spec.lua  (EDIT: register methods)
  ├── tools/spec_runner.lua                    (EDIT: add new specs to the list)
  └── xray.koplugin/
      ├── main.lua                             (EDIT: mixin + 5 small hook calls, ~12 lines)
      ├── xray_horizon.lua                     (EDIT: add isTimelineEventVisible)
      ├── xray_entity_list.lua                 (EDIT: use isTimelineEventVisible; add header button)
      ├── xray_timeline_summary.lua            (NEW mixin, target <= 350 lines)
      ├── xray_menu_builder.lua                (EDIT: settings entry)
      ├── prompts/en.lua                       (EDIT: timeline_summary prompt)
      ├── prompts/<19 other langs>.lua         (EDIT via tools/translate_all.py)
      └── languages/*.po                       (EDIT via tools/sync_translations.py)
  ```
* **Constants (in `xray_timeline_summary.lua`):**
  * `REQUEST_TIMEOUT = 180` (seconds)
  * `POLL_INTERVAL = 2` (seconds)
  * `OFFER_DELAY = 4` (seconds after reader ready / resume)
  * `DAY_SECONDS = 86400`
  * `LENGTHS = { short = "1 paragraph (about 80-120 words).", detailed = "4-6 paragraphs (about 400-600 words), covering every significant plot thread." }`
* **New plugin state fields:** `self._timeline_summary_job`, `self._timeline_offer_timer`, `self._timeline_prev_read_time`, `self._timeline_read_time_captured`, `self._timeline_suspend_time`.
* **Persisted per book (`book_data`):** `book_data.timeline_summaries = { [story_key] = { short = Summary, detailed = Summary } }` where `story_key = cur_story and cur_story.story_id or "book"`, and `Summary = { text, signature, through_chapter, event_count, generated_at }`.
* **Persisted per book (`doc_settings`):** `xray_last_read_time` (os.time()).
* **Global setting (`ai_helper.settings`):** `timeline_break_days` (number, default 0).
* **Rules to obey:** `.agents/rules/architecture.md` (module ownership, `plugin_path` requires, lazy widget requires, contract spec), `.agents/rules/general.md` (§1 Horizon gating, §2 anthology scoping, §3 store and cancel every pid/result file/timer), `.agents/rules/localization.md`, `.agents/rules/ui_style_guide.md` (D-pad focus for header buttons).

---

### 3. Execution Steps

* **Step 1: Branch**
  * **Objective:** Start clean from `main`.
  * **Target File:** n/a (git)
  * **Worker Prompt:** In `koreader-xray-plugin/`, run `git fetch origin` then `git switch -c feature/timeline-summary origin/main`. Do not carry over changes from other branches.
  * **Verification:** `git status` shows a clean tree on `feature/timeline-summary`.

* **Step 2: Extract timeline visibility into Horizon**
  * **Objective:** Create one shared function deciding whether a timeline event is visible, so the list and the summary can never disagree.
  * **Target File:** `xray.koplugin/xray_horizon.lua`
  * **Worker Prompt:** Open `xray.koplugin/xray_entity_list.lua` and find the `elseif self.mode == "timeline" then` branch inside the item-filtering loop of `prepareItems` (around lines 779–805). It builds a `gate` table `{ chapter_index, page_hint = it.end_page or it.page, chapter_pct, ch_start_page = it.page, ch_end_page = it.end_page }`, calls `p:isPositionGateUnlocked(gate, cur_chap, cur_page, { is_state_update = true })` when `is_spoiler_free`, has a fallback when that method is missing, and then applies an anthology check using `p:getEntityStoryRole(entity, cur_story and cur_story.story_id)` and `p:isStoryAfterCurrent(entity, cur_story)` unless `show_all`. In `xray_horizon.lua`, add `function M:isTimelineEventVisible(ev, cur_chap, cur_page, opts)` where `opts = { is_spoiler_free = bool, is_anthology = bool, cur_story = table|nil, show_all = bool }`. Move that exact logic into it (use `self` where the overlay used `p`) and return a boolean. Behaviour must be identical to the current inline code. Do not edit `xray_entity_list.lua` in this step.
  * **Verification:** `luac -p xray.koplugin/xray_horizon.lua` passes.

* **Step 3: Make the list use the shared function**
  * **Objective:** Replace the inline timeline check with the new function.
  * **Target File:** `xray.koplugin/xray_entity_list.lua`
  * **Worker Prompt:** In `prepareItems`, inside the `elseif self.mode == "timeline" then` branch, replace the whole visibility computation (the gate check and the anthology check that follows it) with `visible = p:isTimelineEventVisible(it, cur_chap, cur_page, { is_spoiler_free = is_spoiler_free, is_anthology = is_anthology, cur_story = cur_story, show_all = show_all })`. Keep the variables `cur_chap`, `cur_page`, `is_spoiler_free`, `is_anthology`, `cur_story`, `show_all` as they are already computed above the loop. Do not change any other mode.
  * **Verification:** Run the full test suite (Step 17's command). All existing tests still pass.

* **Step 4: Regression spec for the refactor**
  * **Objective:** Lock in that timeline visibility didn't change.
  * **Target File:** `spec/xray_horizon_timeline_visibility_spec.lua` (new). Add it to the `specs` list in `tools/spec_runner.lua`.
  * **Worker Prompt:** Using mocks from `spec/spec_helper.lua`, test `isTimelineEventVisible` for: (a) spoiler-free, event chapter before current → visible; (b) spoiler-free, event chapter after current → hidden; (c) spoiler-free, current chapter, `end_page` beyond `cur_page` → follows `isPositionGateUnlocked` with `is_state_update = true`; (d) `is_spoiler_free = false` → visible; (e) anthology, event in a later story, `show_all = false` → hidden; (f) anthology, `show_all = true` → visible; (g) anthology, event in current story → visible. Also add one overlay-level test: build an `EntityListOverlay` in `mode = "timeline"` with 3 events (past, current, future) under spoiler-free and assert `#overlay.items == 2`.
  * **Verification:** New spec passes.

* **Step 5: Prompt**
  * **Objective:** Add the summary prompt.
  * **Target File:** `xray.koplugin/prompts/en.lua`
  * **Worker Prompt:** Add a key `timeline_summary` next to `timeline_event_rebuild`. It is a `string.format` template with exactly 4 `%s` placeholders in this order: book title, author, length guidance, event list. Content: the reader wants a reminder of the story so far; write ONE flowing narrative from the CHAPTER EVENTS below; use only these events, never outside knowledge of the book, its sequels or adaptations; do not hint at anything later; mention key characters by name; end with one or two sentences on where the story stands at the last event; plain prose, paragraphs separated by `\n\n`, no markdown, headings, bullets or chapter numbers; Length: `%s`. Then `CHAPTER EVENTS:\n%s`. Required output: `{"summary": "..."}` JSON. Do not use `%d` anywhere.
  * **Verification:** `string.format(prompts.timeline_summary, "T", "A", "L", "E")` succeeds in a quick spec assertion (added in Step 15).

* **Step 6: Module skeleton and event collection**
  * **Objective:** Create the mixin and its spoiler-safe input.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua` (new)
  * **Worker Prompt:** Header: `local plugin_path = ((...) or ""):match("(.-)[^%.]+$") or ""`, `local UIManager = require("ui/uimanager")`, `local utils = require(plugin_path .. "xray_utils")`, `local M = {}`, the constants from §2, `return M` at the end. Add `function M:getTimelineSummaryEvents()`: returns `events, cur_story`. Compute `cur_page = self:getCurrentDocPage()`, `cur_chap = self:getCurrentChapterIndex(cur_page)`, `is_anthology = self.isAnthologyMode and self:isAnthologyMode()`, `cur_story = is_anthology and self:getCurrentStory(cur_page) or nil` (page number, never a story table: general.md §2). Loop `self.timeline or {}` in order. Skip events where `type(ev) ~= "table"`, the text (`ev.event or ev.description`) is empty or `"---"`, `ev.source == "series_prior"`, or `ev.source_book ~= nil`. Keep an event only if `self:isTimelineEventVisible(ev, cur_chap, cur_page, { is_spoiler_free = true, is_anthology = is_anthology, cur_story = cur_story, show_all = false })`. **Always pass `is_spoiler_free = true`**, whatever the spoiler setting, so the summary stops at the reader's position.
  * **Verification:** `luac -p` passes.

* **Step 7: Signature and saved-summary lookup**
  * **Objective:** Detect exactly when a saved summary is still valid.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua`
  * **Worker Prompt:** Add a local `function signatureOf(events)`: concatenate, for each event, `tostring(ev.chapter_index or "") .. "|" .. tostring(ev.page or "") .. "|" .. (ev.event or ev.description)`, joined by `"\n"`, then return a djb2 hash as a hex string (`h = (h * 33 + byte) % 4294967296`, start 5381). Add `function M:getTimelineSummaryKey(cur_story)` returning `cur_story and cur_story.story_id or "book"`. Add `function M:getSavedTimelineSummary(length, events, cur_story)`: read `self.book_data and self.book_data.timeline_summaries`, then `[key][length]`. Return it **only** if `saved.signature == signatureOf(events)` and `saved.text` is a non-empty string; otherwise return nil. Never return a summary whose signature differs, even if it has fewer or more events. This is what keeps it spoiler-safe when the reader goes back.
  * **Verification:** Covered by Step 15 tests.

* **Step 8: Prompt builder**
  * **Objective:** Turn events into the request prompt.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua`
  * **Worker Prompt:** Add `function M:buildTimelineSummaryPrompt(events, length)`. Lines: for each event, `"- " .. chapter .. ": " .. text` (or `"- " .. text` when `ev.chapter` is empty), whitespace collapsed with `gsub("%s+", " ")`. Load the template the same way `regenerateTimelineEvent` does in `xray_timeline_edit.lua`: `if not helper.prompts and helper.loadLanguage then helper:loadLanguage() end`, then `helper.prompts.timeline_summary or require(plugin_path .. "prompts/en").timeline_summary`. Title and author come from `self.ui.document:getProps()` through `utils:sanitizeMetadata`. `string.format(template, title, author, LENGTHS[length], table.concat(lines, "\n"))`, then append `"\n\n" .. helper:getTargetLanguageMandate()` when available, and run `helper:sanitize_utf8` when available. Return the prompt string.
  * **Verification:** Covered by Step 15 tests.

* **Step 9: Request, cancel and save**
  * **Objective:** Run the AI call following the house async rules.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua`
  * **Worker Prompt:** Copy the structure of `regenerateTimelineEvent` / `cancelTimelineRegeneration` in `xray_timeline_edit.lua`. Add `function M:cancelTimelineSummary()`: takes `self._timeline_summary_job`, sets the field to nil, sets `job.cancelled = true`, `UIManager:unschedule(job.timer)` if set, `self.ai_helper:cancelAsyncChild(job.pid)` if set, `os.remove(job.result_file)` if set, `UIManager:close(job.message)` if set. Add `function M:generateTimelineSummary(length, on_done)`:
    1. If `self._timeline_summary_job` or `self.ai_helper._async_child_pid` is set, or `self._timeline_job` is set (an event rewrite is running), show the `regenerate_busy` InfoMessage and return false.
    2. If no API key (`helper:hasApiKey()`) or `not utils:isSilentNetworkAvailable()`, show `timeline_summary_offline` ("Summaries need a connection and an API key.") and return false.
    3. Call `self:applyLanguageLogic()` in a pcall if it exists.
    4. `events, cur_story = self:getTimelineSummaryEvents()`. If `#events == 0`, show `timeline_summary_no_events` and return false.
    5. Build the prompt (Step 8). Build the request with `helper:buildComprehensiveRequest(nil, nil, nil, prompt)`.
    6. `job.result_file = require("datastorage"):getSettingsDir() .. "/xray/summary_" .. os.time() .. ".json"`, `job.pid = helper:makeRequestAsync(request, job.result_file)`. If there is no pid, show the busy message and return false.
    7. Store the job, and show an InfoMessage (`timeline_summary_generating`, "Writing the summary...") as `job.message`.
    8. Poll every `POLL_INTERVAL`, storing the timer: `job.timer = UIManager:scheduleIn(POLL_INTERVAL, poll) or poll`. In `poll`, return when `job.cancelled or self.destroyed`. Call `helper:checkAsyncResult(job.result_file, job.pid)`. If the result is nil and less than `REQUEST_TIMEOUT` has passed, reschedule.
    9. When done: if data is not nil, set `job.pid, job.result_file = nil, nil`, then call `self:cancelTimelineSummary()` to clean up.
    10. Read `data.summary` (fall back to `data.recap`), replace literal `\\n` with `\n`, and trim. If it's empty, show `timeline_summary_failed` and return.
    11. Otherwise save `{ text, signature = signatureOf(events), through_chapter = events[#events].chapter, event_count = #events, generated_at = os.time() }` into `book_data.timeline_summaries[key][length]` (create the tables as needed, with `self.book_data = self.book_data or {}`), call `self:saveCurrentBookCache(self.book_data)`, then `self:showTimelineSummary(saved, length)` and `on_done` if given.
  * **Verification:** Covered by Step 15 tests (success, timeout, cancel, destroy, busy, offline).

* **Step 10: Summary screens**
  * **Objective:** The length picker and the result viewer.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua`
  * **Worker Prompt:** Add `function M:showTimelineSummaryPicker()`:
    * Get the events. If there are none, show `timeline_summary_no_events` and return.
    * Show a `ButtonDialog` (require it inside the function) titled `timeline_summary_title` ("Summarize the Timeline"), with one row of two buttons: Short and Detailed.
    * If `getSavedTimelineSummary` finds a match for a length, add " ✓" to that button's label (labels `timeline_summary_short` / `timeline_summary_detailed`).
    * Tapping a button closes the dialog. It then calls `showTimelineSummary(saved, length)` if that length has a match, otherwise `generateTimelineSummary(length)`.
    * Set `is_enter_default` on Short for D-pad use.

    Add `function M:showTimelineSummary(saved, length)`:
    * Show a `TextViewer` (lazy require) whose title is `timeline_summary_title`.
    * Its text is `saved.text`, then `"\n\n"`, then `string.format(self.loc:t("timeline_summary_through") or "Summary through: %s", saved.through_chapter or "")`.
    * Buttons: Regenerate (`timeline_summary_regenerate`), which closes the viewer and on the next tick calls `generateTimelineSummary(length)`, and Close.
    * Store the viewer as `self._timeline_summary_viewer` and close any previous one first.
  * **Verification:** Manual check in the WSL KOReader after Step 17. Picker and viewer focus works with keyboard arrows and Enter.

* **Step 11: Summarize button in the Timeline header**
  * **Objective:** Add the entry point.
  * **Target File:** `xray.koplugin/xray_entity_list.lua`
  * **Worker Prompt:** In the header build code, after the Search button (`addHeaderAction("search", ...)`) and only when `self.mode == "timeline"`, add `addHeaderAction("summary", "book-open.svg", function() if p and p.showTimelineSummaryPicker then p:showTimelineSummaryPicker() end end)`. Add it only when `p.getTimelineSummaryEvents` exists and `#p:getTimelineSummaryEvents() > 0`; compute that count once per `buildUI` and reuse it. Don't change the button order for other modes. `addHeaderAction` already handles D-pad focus.
  * **Verification:** Timeline header shows Search, Summary, (Sort in anthologies), Close. Other modes are unchanged.

* **Step 12: Break tracking and the reminder**
  * **Objective:** Offer to open the Timeline after time away.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua`
  * **Worker Prompt:** Add these functions:
    * `getTimelineBreakDays()`: returns `math.max(0, tonumber(settings.timeline_break_days) or 0)`.
    * `captureTimelineReadTime()`: runs once per document open. Reads `self.ui.doc_settings:readSetting("xray_last_read_time")` into `self._timeline_prev_read_time` before anything overwrites it, and sets `self._timeline_read_time_captured = true`.
    * `recordTimelineReadTime()`: calls `captureTimelineReadTime()` first if not yet captured, then `doc_settings:saveSetting("xray_last_read_time", os.time())`.
    * `shouldOfferTimeline(since, now)`: false if days is 0, `since` is nil, or `now - since < days * DAY_SECONDS`. Also false if the plugin is destroyed, there are no visible summary events, or something is active: `self._active_ai_dialog`, `self._active_ai_cancel`, `self._timeline_summary_job`, `self.ai_helper._async_child_pid`, or an open `self.timeline_menu`. True otherwise.
    * `offerTimeline(since)`:
      * Return unless `shouldOfferTimeline(since, os.time())`.
      * Show a `ButtonDialog` titled with `timeline_offer_text` ("You haven't read this book in %d days. Open the timeline?") formatted with the whole number of days.
      * Buttons, as two rows: `timeline_offer_not_now` closes the dialog. `timeline_offer_open` is the enter default; it closes the dialog and calls `self:showTimeline()` on the next tick. `timeline_offer_never`, on its own row, closes the dialog and calls `self.ai_helper:saveSettings({ timeline_break_days = 0 })`.
    * `scheduleTimelineOffer(since)`: calls `cancelTimelineOffer()` first. Then `self._timeline_offer_timer = function() self._timeline_offer_timer = nil; self:offerTimeline(since) end` and `UIManager:scheduleIn(OFFER_DELAY, self._timeline_offer_timer)`.
    * `cancelTimelineOffer()`: `UIManager:unschedule(self._timeline_offer_timer)` if set, then nil it.
    * `onTimelineReaderReady()`: calls `captureTimelineReadTime()`, then `scheduleTimelineOffer(self._timeline_prev_read_time)` when days > 0.
    * `onTimelineSuspend()`: sets `self._timeline_suspend_time = os.time()`, calls `cancelTimelineOffer()`, and calls `cancelTimelineSummary()` (general.md §3).
    * `onTimelineResume()`: takes `self._timeline_suspend_time`, clears it, and calls `scheduleTimelineOffer(that)` when days > 0.
  * **Verification:** Covered by Step 15 tests.

* **Step 13: Settings card and menu entry**
  * **Objective:** Let users turn the reminder on.
  * **Target File:** `xray.koplugin/xray_timeline_summary.lua` and `xray.koplugin/xray_menu_builder.lua`
  * **Worker Prompt:**
    * In the module, add `function M:showTimelineBreakSettings()`, modelled on `showAutoDupeCheckSettings` in `xray_ui.lua`. Require `xray_settings_card` inside the function.
      * Options Off / 3 / 7 / 14 / 30 days (values 0, 3, 7, 14, 30), labelled `timeline_break_off`, and `timeline_break_days_n` ("%d days") formatted for the rest.
      * `get_current_func` returns `getTimelineBreakDays()`. `save_func` calls `self.ai_helper:saveSettings({ timeline_break_days = val })` then `UIManager:setDirty(nil, "ui")`.
      * Title `timeline_break_setting_title` ("Timeline Reminder"). `about_text` uses `timeline_break_setting_desc`, which says: it offers to open the Timeline when you come back after this many days, it makes no AI calls, and it is off by default.
    * In `xray_menu_builder.lua`, in the Settings `sub_item_table` right after the "Spoiler Settings" entry, add `{ text = self.loc:t("timeline_break_setting_title") or "Timeline Reminder", keep_menu_open = true, callback = function() if self.showTimelineBreakSettings then self:showTimelineBreakSettings() end end }`.
  * **Verification:** The menu shows the entry, and the card saves and reads back the value.

* **Step 14: Wire into main.lua**
  * **Objective:** Mixin plus lifecycle calls. Keep `main.lua` under 2,000 lines (it is at 1,898 before this change).
  * **Target File:** `xray.koplugin/main.lua`
  * **Worker Prompt:**
    1. Add `safeRequireMixin("xray_timeline_summary")` after `safeRequireMixin("xray_menu_builder")`.
    2. In `onReaderReady`, after `self:autoLoadCache()` and the existing startup work, add `if self.onTimelineReaderReady then pcall(function() self:onTimelineReaderReady() end) end`.
    3. In `onSuspend`, next to the `cancelTimelineRegeneration` call, add the same pcall pattern for `onTimelineSuspend`.
    4. At the top of `onResume`, add the pcall pattern for `onTimelineResume`.
    5. In `destroy`, next to `cancelTimelineRegeneration`, add pcall calls for `cancelTimelineSummary` and `cancelTimelineOffer`.
    6. Add `function XRayPlugin:onSaveSettings() if self.recordTimelineReadTime then pcall(function() self:recordTimelineReadTime() end) end end`. KOReader broadcasts SaveSettings on autosave and on close, before flushing doc settings, so the timestamp is persisted by KOReader itself.

    First check `onSaveSettings` doesn't already exist; if it does, add the call inside it.
  * **Verification:** `wc -l xray.koplugin/main.lua` is under 2,000.

* **Step 15: Feature spec**
  * **Objective:** Test the module.
  * **Target File:** `spec/xray_timeline_summary_spec.lua` (new). Add it to `tools/spec_runner.lua`.
  * **Worker Prompt:** Use `spec/spec_helper.lua` mocks and the step-by-step `advance_time` pattern from general.md §3. Cover these cases.

    **`getTimelineSummaryEvents`**
    * Past events are included. Current-chapter events are gated like the list.
    * Future events are excluded, **also when `spoiler_setting == "full_book"`**.
    * `series_prior` and `source_book` events are excluded.
    * Empty and `"---"` events are excluded.
    * Anthology: only `cur_story` events.

    **Signature and saved summaries**
    * The signature changes when an event is added, an event's text is edited, an event is deleted, and when the reader moves to an earlier page (fewer events).
    * `getSavedTimelineSummary` returns nil in each of those cases.
    * Short and detailed are stored separately. Story keys are separate.

    **Prompt**
    * `prompts/en.lua` `timeline_summary` formats with 4 strings.
    * The built prompt contains every event text and no text from an excluded event.

    **`generateTimelineSummary`**
    * Success saves to `book_data`, calls `saveCurrentBookCache` and opens the viewer.
    * Empty `summary` shows the failure message.
    * Timeout cancels the child and removes the result file.
    * `cancelTimelineSummary` unschedules the timer, cancels the pid and removes the file.
    * `destroy()` stops polling.
    * Refused while busy (`_timeline_job` or `_async_child_pid`), offline, or with no events.

    **Reminder**
    * `shouldOfferTimeline`: Off; under the threshold; over the threshold; no events; another dialog or job active.
    * `onTimelineReaderReady` uses the time stored *before* this session.
    * `onTimelineSuspend` then `onTimelineResume` after N days offers. A short suspend doesn't.
    * The offer timer is unscheduled on suspend and destroy.
    * "Don't ask again" saves `timeline_break_days = 0`.
  * **Verification:** Spec passes.

* **Step 16: Contract spec**
  * **Objective:** Register the new public methods (architecture.md §2).
  * **Target File:** `spec/xray_architecture_contract_spec.lua`
  * **Worker Prompt:**
    * Require `xray_timeline_summary` in `setup`.
    * Add an `expected_timeline_summary_methods` list asserting each method is a function. The list: `getTimelineSummaryEvents`, `getTimelineSummaryKey`, `getSavedTimelineSummary`, `buildTimelineSummaryPrompt`, `generateTimelineSummary`, `cancelTimelineSummary`, `showTimelineSummaryPicker`, `showTimelineSummary`, `getTimelineBreakDays`, `captureTimelineReadTime`, `recordTimelineReadTime`, `shouldOfferTimeline`, `offerTimeline`, `scheduleTimelineOffer`, `cancelTimelineOffer`, `onTimelineReaderReady`, `onTimelineSuspend`, `onTimelineResume`, `showTimelineBreakSettings`.
    * Add `isTimelineEventVisible` to the horizon method list.
    * Add `onSaveSettings` and `showTimelineSummaryPicker` to the `core_methods` list for the main plugin.
  * **Verification:** Contract spec passes.

* **Step 17: Translations and full verification**
  * **Objective:** Sync strings and prompts, then run everything.
  * **Target File:** `xray.koplugin/languages/*.po`, `xray.koplugin/prompts/*.lua`
  * **Worker Prompt:** From `koreader-xray-plugin/`:
    1. Run `python tools/sync_translations.py`. Confirm `en.po` has every new key with English text matching the code fallbacks.
    2. If `GEMINI_API_KEY` is set, run `python tools/translate_all.py --translate <lang> "<Language>"` for each of the 19 non-English languages, then `python tools/translate_all.py --audit <lang>` for each. If it isn't set, skip translating (the code falls back to English) and report that to the user.
    3. Run `powershell -ExecutionPolicy Bypass -File tools/wsl_test.ps1`.
  * **Verification:** Syntax, translation sync and Luacheck all PASSED, and the test totals show `Failed: 0`.

---

### 4. Integration
* **Review:**
  1. In WSL KOReader, open a book with timeline data.
     * The Summary button appears in the Timeline header. Pick Short, get a summary, and confirm "Summary through" names the last visible chapter.
     * Reopen the picker: Short shows ✓ and opens instantly with no AI call.
     * Go back a few chapters: the ✓ is gone, and generating gives a shorter summary.
  2. Switch to `full_book` spoilers. The list shows future events, but a new summary still stops at the current position.
  3. Anthology book: the summary covers only the current story.
  4. Set Timeline Reminder to 3 days. Edit the book's `.sdr` metadata so `xray_last_read_time` is 4 days earlier, then reopen the book. After about 4 seconds, the offer appears and "Open timeline" opens the Timeline.
     * "Don't ask again" sets the setting back to Off.
     * The reminder never appears on a book with no visible events.
  5. Non-touch check: reach the Summary button with the D-pad, and use the picker and offer dialog with arrows and Enter.
  6. Check on the Kindle PW1: opening the book stays responsive, and no leftover `luajit` child processes remain after cancelling a summary mid-request (`ps`).
  7. Release notes (`.agents/rules/release_notes.md`): credit @Pepe-PL for the idea from PR #181.
