# Plan: Accurate Find Mentions Jumps (#183)

Status: **built** (2026-12-13), not yet tested on a device. Unit tests pass (1,203). Check the Integration list at the end on the Paperwhite 1 before release. Written against `e930c1e`; the scan runs in a background process, the way entity underlines do.

Origin: [#183](https://github.com/ultimatejimmy/xray.koplugin/issues/183) by @Lactorn, who also supplied a working diff. Credit Lactorn in the release notes when this ships.

- **Overview:** the findings and the approach, for people.
- **Implementation steps:** the same plan as atomic steps for a worker agent, in the format from `.agents/rules/planning.md`. The steps are the source of truth if the two disagree.

## Overview

### Verdict

All three reports are correct. Fix all three, but use a different method from the attached diff for #1 and #3. The diff gives accurate pages, but it runs whole-book searches on the main thread, which is what froze Kindles in #180.

| # | Report | Verdict | Plan |
| :--- | :--- | :--- | :--- |
| 1 | Mention pages are estimated | Confirmed: 25–52% were wrong in the books tested | Scan in a background process, splitting each chapter's text at its real page breaks |
| 2 | Jumps don't reach KOReader's Back history | Confirmed. Image jumps have the same bug. | Take the suggested fix, in one shared helper |
| 3 | Highlighting searches the whole book | Confirmed, and it also hides highlights later in the book | Search from the current page only, in a background process |

### How this was tested

I ran KOReader v2026.03's real text engine headless in WSL on five EPUBs from the library (Iron Gold, Lethal White, The Martian, Alexander Hamilton, The Hobbit). The scripts were throwaway. **Times are from a desktop PC. Nothing has been timed on the Paperwhite 1 yet.**

### Running it like the entity underline scan

Find Mentions currently runs on the main thread and pauses between pieces of work. Each piece still blocks the reader while it runs. The underline scan doesn't have that problem, because `_startEntityScanSubprocess` forks a child process to do the work. The mention scan will copy that pattern:

| | Entity underline scan | Mention scan |
| :--- | :--- | :--- |
| Where the work runs | Forked child | Forked child |
| Results | Child writes a file, then sends a short status | Same |
| Main thread | Checks every 0.1 s, then loads the file | Same |
| Time limit | 5 minutes, then the child is killed | Same |
| Scheduling | `conductor.runSlot` | Same |
| If it can't fork | Same scan on the main thread in 30 ms slices | Same |
| Closing the screen or book | Kills the child and cleans up | Same, through the existing `active_mention_scan.cancel_handle` |

One difference: the underline scan waits when another X-Ray child is running, such as an AI fetch. The reader is waiting for Mentions, so it uses the sliced fallback instead of making them wait.

**Tested:** the child found the same number of mentions as the earlier main-thread runs in all five books. The main thread's work was 1–2 ms to fork, under 0.25 ms per check, and 1–10 ms to load the results (10 ms for 6,818 mentions).

**Use a file, not the pipe, for results.** `ffiutil.readFromFD` doesn't exist in KOReader v2026.03, so the main thread can't empty the pipe while the child runs. A large result would fill the pipe and hang the child.

### 1. Page numbers

`findMentionsInChapter` guesses the page from how far into the chapter the text match is.

| Book | Mentions checked | Wrong page today | Wrong page with this plan |
| :--- | ---: | ---: | ---: |
| Iron Gold ("Darrow") | 110 | 28 (25%) | 0 |
| Lethal White ("Strike") | 2,287 | 940 (41%) | 0 |
| The Martian ("Watney") | 219 | 114 (52%) | 0 |
| Alexander Hamilton ("Hamilton") | 6,759 | not measured | 0 |
| The Hobbit ("Bilbo") | 556 | not measured | 0 |

63 more mentions couldn't be checked, because the engine's search and the chapter text disagreed on the count in three chapters.

**Approach:** read the chapter one page at a time and note where each page starts in the text. A match's position then gives its page directly.

A background process would make the diff's `findAllText` search safe too. The page map is still the better choice:

- **No limit.** The diff stops at 5,000 hits per name. "Hamilton" has 6,894.
- **It covers declined forms** (Slovak/Czech), which the diff leaves estimated.
- **The fallback stays usable.** It can pause after every page. A whole-book search can't be interrupted.

**Spoilers:** the spoiler filter uses the same guessed page. A guess that lands too early can show a sentence from a page the reader hasn't reached. Exact pages close that gap.

**Font or margin changes:** saved pages go stale, and so does `last_mention_page`, the marker for how far the scan got. The diff updates the pages but not the marker, so after a change the next scan can add duplicates or skip pages. This plan stores KOReader's layout hash with the mentions and rescans when it differs. Mentions saved by older versions have no hash, so they rescan once too.

### 2. Back history

The suggested fix is right. Its position matters: it must run before `closeAllMenus()`, which clears `return_banner`.

`jumpToImagePage` sends the same bare `GotoPage`, so it gets the same call. The ◀ / ▶ and Back to reading buttons don't add to the history.

### 3. On-page highlight

There is a second bug here. The search stops at 500 hits, counted from the start of the book. "Strike" reaches that on page 117 of 679, so **no later page can ever be highlighted**. The diff keeps that limit.

**Approach:** `findText` can start at the current page, and it stops about one screen after its first hit. If a name isn't there, it would search on to the end of the book, so names missing from the visible text are skipped first.

**It also runs in a child.** One search usually took 1–5 ms on the PC, but the slowest took 43 ms. Scaled by #180's Paperwhite 2 timing, that is roughly a quarter of a second per name and sometimes more than a second. In a child, the page stays responsive and the highlight appears when it's ready.

**Tested:** highlights from a child matched a full search on all 150 pages compared, in page and scroll modes. The main thread was busy for at most 39 ms, nearly all of it the fork. Replies were under 150 bytes, so they can use the pipe.

The diff's page filter would also lose highlights in two layouts:

- **Two-page view:** everything on the right-hand page is dropped.
- **Scroll mode:** it kept 2 of 6, 3 of 3, 0 of 8 and 0 of 2 visible boxes in four samples.

### Related bugs fixed along the way

These are in the same functions and would leave wrong results if skipped.

- **Last chapter:** `getTotalPages` doesn't exist for EPUBs, so every mention in the last chapter gets that chapter's first page. In anthologies this hits the last chapter of every story.
- **First page of an anthology story:** mentions there are dropped, because the start page is treated as already scanned.
- **Failed scans:** a scan that stops with an error is saved as if it had finished, so the missing pages are never scanned.
- **EPUBs with no table of contents:** from reading the code, Find Mentions finds nothing, because the fallback uses PDF-style positions. Not reproduced.

### Not included

- **PDF and DjVu highlighting:** unchanged. It still searches the whole document on the main thread and has the same 500-hit limit. Their mention scan does move to the background, with the same page logic as today.
- **The existing entity and unit scanners:** only their "is another scan running" checks change.
- **The diff's `MentionLocate:` log lines.**

### Risks

| Risk | Handling |
| :--- | :--- |
| A fork runs out of memory on the Paperwhite 1 | When `isLowMemory()` is true, skip the fork and use the sliced fallback. |
| The sliced fallback still blocks briefly | Reading one chapter's text is a single engine call, as it is today. It only applies when a child can't be used. |
| The scan takes long on the Paperwhite 1 | It no longer blocks reading, and only chapters with a match are mapped. Time it on the device before release. |
| A book's page text doesn't line up with its chapter text | The map is checked against the text. On a mismatch, that chapter uses today's estimate. |
| The reader turns the page before a highlight arrives | The result is dropped unless the same page and banner are still showing. |

---

## Implementation steps

### 1. Context
* **Goal:** Make Find Mentions land on the right page, add its jumps to KOReader's Back history, and do its scanning and highlighting in a background process.
* **Stack:** Lua (KOReader plugin), busted-style specs run by `tools/wsl_test.ps1`.

### 2. Globals
* **Structure:**
  ```
  koreader-xray-plugin/
  ├── .agents/rules/architecture.md            (EDIT: two table rows)
  ├── spec/
  │   ├── spec_helper.lua                      (EDIT: disable the mention fork by default)
  │   ├── xray_mention_pages_spec.lua          (NEW)
  │   ├── xray_mention_worker_spec.lua         (NEW)
  │   ├── xray_chapteranalyzer_spec.lua        (EDIT)
  │   ├── xray_mentions_spec.lua               (EDIT)
  │   ├── xray_data_spec.lua                   (EDIT)
  │   └── xray_architecture_contract_spec.lua  (EDIT)
  ├── tools/spec_runner.lua                    (EDIT: add the two new specs)
  └── xray.koplugin/
      ├── xray_mention_pages.lua               (NEW, about 120 lines, no UI)
      ├── xray_mention_worker.lua              (NEW, about 250 lines, child processes)
      ├── xray_chapteranalyzer.lua             (EDIT)
      ├── xray_mentions.lua                    (EDIT)
      ├── xray_entity_list.lua                 (EDIT: one call)
      ├── xray_images_ui.lua                   (EDIT: one call)
      ├── xray_data.lua                        (EDIT: two merge sites)
      ├── xray_entityscanner.lua               (EDIT: one condition)
      ├── xray_unitscanner.lua                 (EDIT: one condition)
      └── xray_temporal_gates.lua              (EDIT: one condition)
  ```
* **Names:**
  * `entity.mention_layout`: string saved with `entity.mentions`. It is the layout the pages belong to.
  * `toc.next_entry`: optional field on a sliced TOC list. It is the real chapter after the slice.
  * `self._mention_scan_pid`: pid of the running mention scan child, or nil.
  * `_G.XRAY_DISABLE_MENTION_SUBPROCESS`: when true, never fork. Used by specs.
* **Constants (in `xray_mention_worker.lua`):** `POLL_INTERVAL = 0.1`, `SCAN_TIMEOUT = 300`, `HIGHLIGHT_TIMEOUT = 20` (seconds).
* **Engine facts (checked against v2026.03):**
  * `compareXPointers(a, b)` returns `1` when `b` is after `a`.
  * `getPageXPointer(page_count + 1)` returns an empty string. There is no `getEndXPointer` or `getTotalPages`.
  * `findText(pattern, origin, direction, case_insensitive, page, regex, max_hits)` with `origin = 0, direction = 0` searches forward from the current page.
  * `ffiutil.readFromFD` does not exist. `ffiutil.getNonBlockingReadSize(fd)` returns how many unread bytes are waiting. `ffiutil.readAllFromFD(fd)` blocks until the child closes its end, then closes the fd.
* **No new translation keys.**

### 3. Execution Steps

* **Step 1: Create the page-map module**
  * **Objective:** Map positions in a chapter's text to page numbers.
  * **Target File:** `xray.koplugin/xray_mention_pages.lua`
  * **Worker Prompt:** Create a module returning table `M` with no UI requires. Add:
    1. `M:isSupported(doc, xpointer)`: true when `xpointer` is a string that does not start with `"page:"` and `doc` has `getPageXPointer`, `getPageFromXPointer`, `getTextFromXPointers` and `getPageCount`.
    2. `M:getDocumentEnd(doc)`: start at `doc:getPageXPointer(doc:getPageCount())`. Call `doc:getNextVisibleWordEnd(cur)` repeatedly until it returns nil or the same value, at most 5000 times. Return the last position. If the method is missing, return the start position.
    3. `M:build(doc, raw_text, start_xp, end_xp, yield_fn)`: let `p0`, `p1` be the pages of `start_xp` and `end_xp`, `cum = 0`, `cur = start_xp`. For each page `p` from `p0` to `p1`, let `nx` be `doc:getPageXPointer(p + 1)` when `p < p1`, otherwise `end_xp`, and let `chunk` be `doc:getTextFromXPointers(cur, nx, false) or ""`. If `chunk` is not empty: while byte `cum + 1` of `raw_text` is `"\n"` and `chunk` does not start with `"\n"`, add 1 to `cum`; then, if `raw_text:sub(cum + 1, cum + #chunk) ~= chunk`, return nil. Append `{ page = p, offset = cum }`, add `#chunk` to `cum`, set `cur = nx`. If `yield_fn` is given, call it after a page when more than 0.03 s of `os.clock()` has passed since the last yield. Return the list.
    4. `M:pageAt(map, pos)`: binary search for the last entry with `offset < pos`, and return its `page`.

    Do not wrap `build` in `pcall`: it yields. Wrap the individual `doc` calls instead, and return nil if one fails.
  * **Verification:** Step 2 passes.

* **Step 2: Test the page-map module**
  * **Objective:** Cover the mapping rules.
  * **Target Files:** `spec/xray_mention_pages_spec.lua`, `tools/spec_runner.lua`
  * **Worker Prompt:** Write a spec with a mock document made of page strings. Cover: matches on the first, middle and last page; a match on the first character of a page; a newline in the full text that is missing between two page chunks; an empty page; a mismatch returning nil; a failing document call returning nil; `isSupported` rejecting `"page:3"`; `getDocumentEnd` stopping when the position repeats; `yield_fn` being called, and being optional. Register the spec in `tools/spec_runner.lua` next to the other specs.
  * **Verification:** The new spec passes.

* **Step 3: Use real pages in the chapter scan**
  * **Objective:** Replace the estimate when a map is available.
  * **Target File:** `xray.koplugin/xray_chapteranalyzer.lua`, `findMentionsInChapter`
  * **Worker Prompt:** Require `xray_mention_pages` with the `plugin_path` idiom.
    1. Near the top, set `local can_map = mention_pages:isSupported(ui.document, toc_entry.xpointer)`.
    2. Set `local chapter_end_xp = next_toc_entry and next_toc_entry.xpointer`. If it is nil and `can_map` is true, use `self._mention_doc_end or mention_pages:getDocumentEnd(ui.document)`. Use `chapter_end_xp` in the existing `getTextFromXPointers` branch instead of the `getEndXPointer` lookup.
    3. In the match loop, build the map once, on the first match only, with `mention_pages:build(ui.document, raw_text, toc_entry.xpointer, chapter_end_xp, yield_fn)`. Remember a nil result so it is not retried.
    4. Set the mention's `page` to `mention_pages:pageAt(map, match_pos)` when there is a map. Otherwise keep the existing estimate.
    5. In the estimate, use `ui.document:getPageCount()` when `getTotalPages` is missing.
    6. Change the loop's yield threshold from `0.1` to `0.03`.
  * **Verification:** Existing `findMentionsInChapter` specs pass unchanged. Their mocks lack `getPageXPointer`, so they use the estimate.

* **Step 4: Split the scan from how it is run**
  * **Objective:** Let the child and the fallback share the same scan code.
  * **Target File:** `xray.koplugin/xray_chapteranalyzer.lua`
  * **Worker Prompt:**
    1. Move the empty-TOC fallback out of `scanMentionsAsync` into `ChapterAnalyzer:buildMentionToc(ui, toc)`, which returns `toc` unchanged when it has entries. In the fallback, set `xpointer` to `ui.document:getPageXPointer(p)` when `ui.rolling` is set and the method exists. Otherwise keep `"page:" .. p`.
    2. Move the chapter loop into `ChapterAnalyzer:collectMentions(ui, entity, scan_toc, min_page, max_page, opts)`, which returns the list of mentions. `opts` has optional `yield_fn`, `on_chapter(mentions, i, total)` and `is_cancelled`. Keep the existing spoiler and `min_page` rules. Use `local next_entry = scan_toc[i + 1] or scan_toc.next_entry`. Set a temporary field `_toc_idx = i` on each mention. The child in Step 5 writes it to the results file.
    3. At the start, set `self._mention_doc_end` from `getDocumentEnd` if the first entry passes `isSupported`, otherwise nil. Set it to nil at the end.
    4. Make `scanMentionsAsync` a coroutine around `collectMentions`, keeping its signature, delays and cancel handle. Call `on_complete(mentions, true)` on success and `on_complete(mentions, false)` on an error. Remove `_toc_idx` before returning mentions to the caller.
  * **Verification:** Existing `scanMentionsAsync` specs pass unchanged.

* **Step 5: Create the worker module**
  * **Objective:** Run mention work in a child process, following `_startEntityScanSubprocess` and `_cancelEntityScanChild` in `xray_entityscanner.lua`.
  * **Target File:** `xray.koplugin/xray_mention_worker.lua`
  * **Worker Prompt:** Create a module returning `M`. Copy the `_getFFIUtil` check from `xray_entityscanner.lua`, also require `getNonBlockingReadSize`, and use `_G.XRAY_DISABLE_MENTION_SUBPROCESS` as the off switch.
    1. `M.canFork(plugin)`: false when ffiutil is unavailable or `xray_utils:isLowMemory()` is true.
    2. `M.startChild(plugin, opts)`: `opts` has `work(write_fd, ffiutil)`, `timeout`, `on_poll(unread_bytes)`, `on_done(output)`, `on_fail(reason)` and `result_file`. Flush `XRayLogger`, then call `ffiutil.runInSubProcess(fn, true)`. In the child: reset the logger buffer, call `document:setCallback()` inside `pcall`, run `work` inside `pcall`, flush the logger, then write `"ok"` or `"err"` with the close flag. Return nil if the fork fails, otherwise a handle with `pid` and `cancel(reason)`.
    3. Poll every `POLL_INTERVAL`. If the plugin is destroyed or `plugin.ui.document` is not the document it started with, cancel without any callback. On timeout, cancel and call `on_fail("timeout")`. Call `on_poll` with the unread size. When the child is done, read the pipe with `readAllFromFD`. If it ends in `"ok"`, call `on_done(output without "ok")`, otherwise `on_fail("child error")`. Remove `result_file` after the callback returns.
    4. `cancel` must be safe to call twice. It unschedules the poll with `UIManager:unschedule`, terminates the child, checks every few seconds until it has exited, then drains the fd and removes `result_file`. Remove `result_file` immediately as well.
    5. `M.startScan(plugin, args)`: `args` has `target`, `toc`, `min_page`, `max_page`, `on_progress`, `on_complete`. Return a handle with `cancel` at once, even if the scan is still queued.
       - Use the fallback `plugin.chapter_analyzer:scanMentionsAsync(...)` when `canFork` is false, or when any of these is active: `plugin._entity_scan_pid`, `plugin._unit_scan_pid`, `plugin._gate_refine_pid`, or a positive `plugin.ai_helper._async_child_pid`.
       - Otherwise call `conductor.runSlot` with `task = "mention_scan"`, `priority = "foreground"`, `lease_s = 120`, `subprocess = true`, `document`, `run`, `cancel` and `on_rejected`. Use the fallback when the slot is rejected.
       - The result file is `DataStorage:getSettingsDir() .. "/xray/mentions_" .. os.time() .. "_" .. counter .. ".tmp"`.
       - The child's work: call `collectMentions` with no `yield_fn`. In `on_chapter`, write exactly one byte, `"."`, to the pipe. Then write one line per mention to the result file: page, TOC index and snippet, separated by tabs, with every run of whitespace in the snippet replaced by one space. Raise an error if the file can't be opened or written.
       - In `on_poll`, the unread size is the number of chapters done. Cap it at the total and pass it to `on_progress({}, done, total)`, only when it has changed.
       - In `on_done`, read the file and rebuild `{ chapter, page, snippet }`, taking the title from the TOC index or `"???"`. Call `on_complete(mentions, true)`.
       - In `on_fail`, run the fallback once. Never retry the child.
       - Set `plugin._mention_scan_pid` while the child runs. Clear it and release the slot on every way out. Call `enableCPUCores(2)` at the start and `enableCPUCores(1)` at the end, each inside `pcall`, as the entity scanner does.
  * **Verification:** Step 6 passes.

* **Step 6: Test the worker**
  * **Objective:** Cover the child's whole life cycle without a real fork.
  * **Target Files:** `spec/xray_mention_worker_spec.lua`, `spec/spec_helper.lua`, `tools/spec_runner.lua`
  * **Worker Prompt:** In `spec_helper.lua`, set `_G.XRAY_DISABLE_MENTION_SUBPROCESS = true` beside the other switches. In the new spec, turn it off and use a fake ffiutil, following `spec/xray_temporal_gates_spec.lua`. **Do not define `readFromFD` in the fake**, because KOReader doesn't have it. Cover: results match the fallback's for the same mock book; progress from unread bytes; snippets with tabs, newlines and UTF-8; an empty result; a failed fork, child error, timeout and rejected slot each using the fallback once; low memory and another active child using the fallback; cancel while queued, while running, and twice; a closed document giving no callback; the result file removed and `_mention_scan_pid` cleared on every way out; the slot released exactly once. Register the spec in `tools/spec_runner.lua`.
  * **Verification:** The new spec passes.

* **Step 7: Make other scans wait for the mention scan**
  * **Objective:** Keep to one heavy child at a time.
  * **Target Files:** `xray.koplugin/xray_entityscanner.lua`, `xray.koplugin/xray_unitscanner.lua`, `xray.koplugin/xray_temporal_gates.lua`
  * **Worker Prompt:** Add `self._mention_scan_pid` to the "another scan is active" condition in `scanBookForEntities` (beside `self._gate_refine_pid`), in `scanBookForUnits` (the condition that checks `self._gate_refine_pid`), and in `_isGateRefinementBlocked`. Change nothing else. Add one test for each.
  * **Verification:** The new tests and the existing scanner specs pass.

* **Step 8: Use the worker and rescan when the layout changes**
  * **Objective:** Run scans in the background, and never show pages from another font, margin or screen size.
  * **Target File:** `xray.koplugin/xray_mentions.lua`
  * **Worker Prompt:**
    1. Add `M:getMentionLayoutKey()`. Return nil unless `self.ui.rolling` is set. Otherwise return `tostring(hash) .. ":" .. tostring(page_count)`, where `hash` comes from a `pcall` of `document:getDocumentRenderingHash(false)` and is `""` if that fails.
    2. In `showMentionsForEntity`, right after the early return for a scan already running on the same entity, get the key. If it is not nil and differs from `entity.mention_layout`, set `entity.mentions` and `entity.last_mention_page` to nil.
    3. Replace the `scanMentionsAsync` call with `mention_worker.startScan`, passing `buildMentionToc`'s result. Keep the progress callback.
    4. In the completion callback, accept `(new_mentions, complete)`. When `complete` is false, discard `new_mentions` and leave the entity's saved fields alone, so the next open scans the same pages again. Otherwise add the mentions, set `last_mention_page` as today, and set `entity.mention_layout` to the key read **before** the scan started. Refresh the open list in both cases.
    5. When slicing the TOC for an anthology story, set `sliced_toc.next_entry = toc[story.end_toc_idx + 1]`.
    6. Where `min_page` is raised to `story.start_page`, use `story.start_page - 1`, because `min_page` means "already scanned".
  * **Verification:** Step 12 passes. The existing cancel calls in `closeAllMenus`, `destroy`, the overlay's close and the refresh button need no change, because they use `cancel_handle`.

* **Step 9: Handle merged entries**
  * **Objective:** Stop a merge from mixing pages from two layouts.
  * **Target Files:** `xray.koplugin/xray_data.lua`, `spec/xray_data_spec.lua`
  * **Worker Prompt:** Both places that append one entity's `mentions` to another's (in `deduplicateByName` under "Merge mentions from incoming duplicate", and in the merge function under "Merge mentions from secondary into primary") must set the surviving entity's `mention_layout` to nil when the two values differ. Do this only when the incoming list is not empty. Add one test for each place.
  * **Verification:** The new tests and the existing merge specs pass.

* **Step 10: Add jumps to KOReader's Back history**
  * **Objective:** Make Back return to the reading position after a jump.
  * **Target Files:** `xray.koplugin/xray_mentions.lua`, `xray.koplugin/xray_entity_list.lua`, `xray.koplugin/xray_images_ui.lua`
  * **Worker Prompt:**
    1. In `xray_mentions.lua`, add `M:rememberJumpOrigin(target_page)`. Return early if `self.return_banner` is set or if `target_page == self.last_pageno`. Otherwise, if `self.ui.link` has `addCurrentLocationToStack`, call it inside `pcall`.
    2. Call it immediately **before** menus are closed in three places: the `buildMentionsMenuItems` item callback (before `self:closeAllMenus()`), the `mentions` branch of `EntityListOverlay:onItemSelect` (before `self:close()`, guarded with `if p.rememberJumpOrigin`), and `jumpToImagePage` (before its `self:closeAllMenus()`, with the same guard).
    3. Do not call it from `_doReturnJump`.
  * **Verification:** Step 12 passes.

* **Step 11: Highlight from the current page, in a child**
  * **Objective:** Remove the whole-book search and the 500-hit gap for EPUBs, without blocking the page.
  * **Target File:** `xray.koplugin/xray_mentions.lua`
  * **Worker Prompt:** Leave the paginated path of `highlightMentionsOnPage` exactly as it is. For rolling documents, after the list of names is built:
    1. Add `M:_filterNamesOnScreen(names)`. Let `first = doc:getCurrentPage()` and `last = first + (doc.getVisiblePageCount and doc:getVisiblePageCount() or 1) + 1`. The extra page covers scroll mode. If `last > doc:getPageCount()`, or reading the text between the two page xpointers fails, return `names` unchanged. Otherwise return only the names found in that text. Compare with `utils:utf8Lower`, after replacing every run of whitespace with one space in both.
    2. Add `M:_findScreenBoxes(name, page)`. Call `doc:findText(name, 0, 0, true, page, false, 500)`, then `getScreenBoxesFromPositions` for each hit, and return the boxes with `y >= 0` and `y` less than the screen height.
    3. If no names are left after the filter, stop.
    4. If `mention_worker.canFork(self)` is true, call `startChild` with `HIGHLIGHT_TIMEOUT`. The child runs `_findScreenBoxes` for each name and writes one `x,y,w,h` line per box, at most 500 boxes. Keep the handle in `self._mention_highlight_job`.
    5. If it can't fork or the child fails, run `_findScreenBoxes` for one name per `UIManager:scheduleIn(0.05, ...)` call. Store the timer in the same job so it can be cancelled. Call `doc:clearSelection()` at the end.
    6. Before drawing, check that the job is still the current one, `self.return_banner` is the banner it started with, and `self.last_pageno == page`. Then call `_mergeBoxes` and `showHighlightOverlay`, and mark the view dirty.
    7. In `clearHighlightOverlay`, cancel `self._mention_highlight_job` and set it to nil. Cancel an old job before starting a new one.
    8. Delete the rolling fallback that selects the first hit when no boxes were found, because that hit may be off screen.
  * **Verification:** Step 12 passes.

* **Step 12: Test jumps, layout and highlighting**
  * **Objective:** Cover Steps 3, 4, 8, 10 and 11.
  * **Target Files:** `spec/xray_chapteranalyzer_spec.lua`, `spec/xray_mentions_spec.lua`
  * **Worker Prompt:** Test:
    - **Scan:** uneven pages where the old estimate is wrong and the result is now right; a Slovak declined form getting the right page; a page-text mismatch using the estimate; the last chapter's mentions spread over its pages; `scan_toc.next_entry` bounding the last chapter of a slice; a mention on the page after `max_page` left out; an EPUB with no TOC returning mentions; `findAllText` never called.
    - **Layout:** a changed key clears the mentions and scan marker; a matching key keeps them; mentions with no key rescan; a PDF never clears; a layout change during a scan leaves a key that no longer matches; a failed scan is scanned again next time; a mention on a story's first page is kept.
    - **Back history:** one push from each of the three call sites, made before the menus close; no push with a banner open, from ◀ / ▶, from Back to reading, or when already on the target page; no error when `ui.link` is missing.
    - **Highlight:** `findAllText` is never called for rolling documents; names not in the visible text are not searched; an accented capital name is found; the right-hand page is included in two-page view; the last page works without a filter; a result that arrives after a page turn or a closed banner is dropped; closing the banner cancels the child; the fallback handles one name per tick; the paginated path still uses `findAllText`.
  * **Verification:** The new tests pass.

* **Step 13: Register the new code**
  * **Objective:** Meet the architecture rules.
  * **Target Files:** `spec/xray_architecture_contract_spec.lua`, `.agents/rules/architecture.md`
  * **Worker Prompt:** Add `getMentionLayoutKey` and `rememberJumpOrigin` to `expected_mentions_methods`. Add contract tests that `xray_mention_pages` exports `isSupported`, `getDocumentEnd`, `build` and `pageAt`, that `xray_mention_worker` exports `canFork`, `startChild` and `startScan`, and that the chapter analyzer has `buildMentionToc` and `collectMentions`. Add two rows to the module table: `xray_mention_pages.lua` ("Maps positions in a chapter's text to page numbers. Never searches the book.") and `xray_mention_worker.lua` ("Runs the mention scan and on-page highlight search in a child process, with a sliced fallback.").
  * **Verification:** The contract spec passes.

### 4. Integration
* **Review:**
  1. From `koreader-xray-plugin`, run `powershell -ExecutionPolicy Bypass -File tools/wsl_test.ps1`. Every stage must pass.
  2. Search the diff for `findAllText`. The only remaining call in `xray_mentions.lua` must be in the paginated path.
  3. **Paperwhite 1:** open a long novel and scan a main character. While it runs, scroll the list and cancel it, and check that both respond at once. Time a full scan. Check the log to confirm it ran in a child and not the fallback.
  4. Jump to a mention late in the book. The page should respond straight away and the highlight should follow.
  5. Start a scan during an AI fetch, and close the book during a scan. No child process or `mentions_*.tmp` file should be left behind.
  6. **Both devices:** change the font size and reopen Mentions. It should rescan, with no duplicates.
  7. Jump to a mention, close the bar with ✕, then use KOReader's Back. It should return to the reading position. Repeat with an image jump.
  8. Check highlights in scroll mode and in two-page landscape view.
