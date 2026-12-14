# Plan: Find Mentions in Books with Little or No Table of Contents

Status: **awaiting approval** (written 2026-12-14 against `fbbe24b`, 26.12.14-beta).

Origin: found while reviewing [#185](https://github.com/ultimatejimmy/xray.koplugin/pull/185) and [#186](https://github.com/ultimatejimmy/xray.koplugin/pull/186) by @Lactorn. Follows `docs/mention_jumps_plan.md` (#183). Both bugs are in the public 26.12.14-beta.

- **Overview:** the bugs and the fixes, for people.
- **Implementation steps:** the same plan as atomic steps for a worker agent. The steps are the source of truth if the two disagree.

## Overview

Both bugs only affect books with an unusual table of contents (TOC). Books with a normal one are fine.

### Bug 1: wrong pages when a book has no TOC

- **What the reader sees:** the mention list is complete, but many entries open the wrong page.
- **Cause:** without a TOC, the book is cut into 20 sections that each start at the top of a page. `xray_mention_pages.lua` reads a section page by page and checks the pieces against the section's full text. The last piece starts and ends at the same position, so it should be empty, but KOReader returns a stray character. The check fails and the old page estimate is used.
- **Fix:** treat a piece that starts and ends at the same position as empty. One condition.

### Bug 2: very slow scans when one TOC entry covers the book

- **What the reader sees:** "Scanning..." for a very long time. After 5 minutes the background scan is stopped and starts again on the main thread, where it can freeze the reader.
- **Cause:** `extractSentenceSnippet` copies and walks through the whole chapter for every mention. Here the chapter is the whole book.
- **Fix:** only look at the 300 or so characters on each side of the mention. Snippets stay exactly the same.

### Saved results

Mentions saved by 26.12.14-beta can hold wrong pages from bug 1. The layout tag gets a version number, so they are rescanned once, in the background, the next time each list is opened.

### How this was tested

I ran both fixes on a scratch copy against KOReader v2026.03's real text engine, with five EPUBs on a desktop PC. Nothing has been run on a device.

| Book | Wrong pages with no TOC, before | After | One-entry TOC scan, before | After |
| :--- | ---: | ---: | ---: | ---: |
| The Martian (218 mentions) | 58 | 0 | 6 s | under 1 s |
| Lethal White (2,287) | 292 | 0 | over 100 s | about 1 s |
| Iron Gold (114) | 51 | 1 | not measured | about 1 s |
| Alexander Hamilton (6,827) | not measured | 2 | not measured | about 1 s |
| The Hobbit (556) | not measured | 0 | not measured | under 1 s |

- **"Wrong pages"** counts pages where the number of mentions differs from the engine's own search. The 1 and 2 that remain also appear with the normal TOC. They come from the search and the book text counting a name differently.
- **Snippets:** old and new code gave identical results on 20,000 random samples with accents, curly quotes and emoji.

### Not included

- AI text samples that may miss the last chapter, or the last page of a chapter (listed in #186).
- PDFs with a TOC, which get no mentions because their entries have no position string.

These are separate problems and should get their own issue.

### Risks

| Risk | Handling |
| :--- | :--- |
| A snippet changes | Covered by the 20,000-sample comparison, and by new tests for long sentences and multi-byte text. |
| Every saved mention list rescans once | It runs in the background, and only when a list is opened. |

---

## Implementation steps

### 1. Context
* **Goal:** Give mentions real pages in books with no TOC, and keep scans fast when one TOC entry covers the book.
* **Stack:** Lua (KOReader plugin), specs run by `tools/wsl_test.ps1`.

### 2. Globals
* **Structure:**
  ```
  koreader-xray-plugin/
  ├── spec/
  │   ├── xray_mention_pages_spec.lua     (EDIT)
  │   ├── xray_chapteranalyzer_spec.lua   (EDIT)
  │   └── xray_mentions_spec.lua          (EDIT)
  └── xray.koplugin/
      ├── xray_mention_pages.lua          (EDIT: one condition)
      ├── xray_chapteranalyzer.lua        (EDIT: extractSentenceSnippet)
      └── xray_mentions.lua               (EDIT: versioned layout key)
  ```
* **Constants:** `MENTION_SCAN_VERSION = 2` in `xray_mentions.lua`.
* **Branch:** `183-bug-mentions-toc`.
* **Line endings:** all six files use LF. Keep them.
* **No new methods, modules or translation keys**, so the contract spec and architecture table don't change.

### 3. Execution Steps

* **Step 1: Treat a zero-length page piece as empty**
  * **Objective:** Stop the stray character from breaking the page map.
  * **Target File:** `xray.koplugin/xray_mention_pages.lua`, `M:build`
  * **Worker Prompt:** Replace `local ok_t, chunk = pcall(doc.getTextFromXPointers, doc, cur, nx, false)` with:
    ```lua
    -- Between two equal positions the engine returns one character, not an empty string
    local ok_t, chunk = true, ""
    if cur ~= nx then
        ok_t, chunk = pcall(doc.getTextFromXPointers, doc, cur, nx, false)
    end
    ```
    Change nothing else in the function.
  * **Verification:** The existing page-map specs pass.

* **Step 2: Test the zero-length piece**
  * **Objective:** Make the mocks behave like the engine, so this can't come back.
  * **Target Files:** `spec/xray_mention_pages_spec.lua`, `spec/xray_chapteranalyzer_spec.lua`
  * **Worker Prompt:** In both files' mock documents, make `getTextFromXPointers(a, b)` return `"?"` when `a == b`. In the page-map spec, add a test where the end position is exactly the start of a page: `build` must return a map, and `pageAt` must be right on the first and last page. In the chapter analyzer spec, add a test with at least 45 pages of uneven length and no TOC, so `buildMentionToc` makes sections of more than one page. Every mention must be on its real page.
  * **Verification:** Both new tests fail without Step 1 and pass with it.

* **Step 3: Read only the text around each mention**
  * **Objective:** Make the cost of a snippet independent of chapter length.
  * **Target File:** `xray.koplugin/xray_chapteranalyzer.lua`
  * **Worker Prompt:** Replace the whole `extractSentenceSnippet` function with the code below. Do not change `utf8_sub`, which other code uses.
    ```lua
    local function extractSentenceSnippet(text, match_pos, max_len)
        max_len = max_len or 300
        if not text or not match_pos then return "" end

        -- Only look at the text around the match: copying the whole chapter for every mention
        -- takes minutes when one TOC entry covers the book. A sentence that reaches past this
        -- window is longer than max_len and is trimmed below either way.
        local win_start = math.max(1, match_pos - max_len - 1)
        local win_end = math.min(#text, match_pos + max_len + 1)

        local sent_start = win_start
        local b_start = text:sub(win_start, match_pos - 1):find("[.!?\n][^.!?\n]*$")
        if b_start then sent_start = win_start + b_start end

        local sent_end = win_end
        local a_start = text:sub(match_pos, win_end):find("[.!?\n]")
        if a_start then sent_end = match_pos + a_start - 1 end

        -- Trim to max_len if still too long
        if (sent_end - sent_start) > max_len then
            local half = math.floor(max_len / 2)
            sent_start = math.max(sent_start, match_pos - half)
            sent_end = math.min(sent_end, match_pos + half)
        end

        -- utf8_sub reads from the start of its input, so hand it a short slice that begins on a
        -- character boundary
        local first = sent_start
        while first > 1 and text:byte(first) >= 0x80 and text:byte(first) < 0xC0 do first = first - 1 end
        local slice = text:sub(first, sent_end + 3)
        return utf8_sub(slice, sent_start - first + 1, sent_end - first + 1):gsub("^%s+", ""):gsub("%s+$", "")
    end
    ```
  * **Verification:** Existing snippet and mention specs pass unchanged.

* **Step 4: Test the snippets**
  * **Objective:** Prove snippets are unchanged and no longer slow.
  * **Target File:** `spec/xray_chapteranalyzer_spec.lua`
  * **Worker Prompt:** Through `findMentionsInChapter`, add tests for: a mention in the first and in the last sentence of a chapter; a sentence longer than 300 characters on both sides of the mention; a sentence that starts more than 300 characters before the mention and ends right after it; accented letters, curly quotes and emoji at both cut points, with the result being valid UTF-8; and one chapter of about 1 MB with 2,000 mentions that finishes in under 10 seconds of `os.clock()`. Take the expected text for the first four from the current function before changing it.
  * **Verification:** The first four pass before and after Step 3. The last one fails before and passes after.

* **Step 5: Rescan lists saved by the beta**
  * **Objective:** Replace wrong pages that are already saved.
  * **Target Files:** `xray.koplugin/xray_mentions.lua`, `spec/xray_mentions_spec.lua`
  * **Worker Prompt:** Near the top of `xray_mentions.lua`, add `local MENTION_SCAN_VERSION = 2` with the comment "Bump when a scan can give different results, so saved mentions are rescanned". In `M:getMentionLayoutKey`, return `"v" .. MENTION_SCAN_VERSION .. ":"` followed by the existing value. Keep returning nil for fixed-layout documents. In the spec, change the three `"H1:100"` values to `"v2:H1:100"`, and add a test that a list saved with the tag `"H1:100"` is rescanned.
  * **Verification:** The mentions spec passes.

### 4. Integration
* **Review:**
  1. Run `powershell -ExecutionPolicy Bypass -File tools/wsl_test.ps1`. Every stage must pass.
  2. Run the changed code against the real engine on the five books above, with the normal TOC, no TOC and a one-entry TOC. Results must match the "After" columns.
  3. **Paperwhite 1:** scan a main character in a long book that has no TOC or a single entry. It should finish well inside 5 minutes, and jumps should land on the right page.
  4. Open a mention list saved by 26.12.14-beta. It should rescan once, then open straight away the next time.
  5. Add both fixes to the next beta's release notes, then close #185 and #186 with thanks to Lactorn.
