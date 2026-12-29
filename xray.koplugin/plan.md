# Handoff: Fix AI/companion triggers on chapter change

## Problem
Chapter changes trigger freezes. Two causes identified:
1. **Graph rebuild I/O**: `scheduleRebuildSeriesGraphFromCaches` iterates all series books on chapter change (deferred sync flush). Position-gating makes graph "not reusable" → rebuild.
2. **AI child process**: `AIHelper Child` fires even when horizon queues 0 chapters (pre-existing, not from deletion changes).

## What's already done
- Logging added at `series_scan:1160`, `fetch:1118`, `fetch:5252` (`"XRayPlugin: ... makeRequestAsync fired"`). No fires observed in logs → AI process comes from elsewhere.
- `syncSeriesGraphFromBook` now loads from disk before rebuilding (short-circuit).
- Deletion no longer invalidates graph (removes person in-memory + saves).
- Graph rebuild filters deleted characters.

## Key files
- `main.lua`: `checkPrefetchHorizon()` (line 1263), `onPageUpdate()` (line 1502)
- `xray_fetch.lua`: deferred sync flush (~line 1230-1268), `scheduleRebuildSeriesGraphFromCaches` call
- `xray_graph_ui.lua`: `syncSeriesGraphFromBook()` (line 600), `seriesGraphIsReusable()` (line 125), `rebuildSeriesGraphFromCaches()` (line 404), `scheduleRebuildSeriesGraphFromCaches()` (line 414)
- `xray_companion.lua`: `scheduleCompanionSync()` (line 1045)
- `xray_temporal_gates.lua`: preventive background scan

## Remaining tasks

### A. Eliminate graph rebuild on chapter change
- **Root cause**: `scheduleRebuildSeriesGraphFromCaches` runs across all series books when `seriesGraphIsReusable()` returns false (position-gated: `built_chapter != current`).
- **Fix**: Make the graph not position-gated for rebuild purposes. The graph has `visible_from` gates for spoiler protection; rebuilds should only happen when caches change, not on chapter navigation. Options:
  - Make `seriesGraphIsReusable()` ignore `built_chapter` mismatch (only check slug + view key).
  - Or defer rebuilds to idle time / background, not on page turns.
- **Files**: `xray_graph_ui.lua` (`seriesGraphIsReusable`, `loadSeriesGraphForView`)

### B. Prevent AI child process on chapter change
- **Root cause**: `AIHelper Child` fires despite 0 queued chapters. Suspected callers: `xray_companion.lua:scheduleCompanionSync` → `syncCompanionNow`, or `xray_temporal_gates.lua` preventive scan.
- **Fix**: Guard all AI callers to only fire when target chapter is unanalyzed (`chapterNeedsCompanionPass` returns true or `hasStoredRelations` returns false) AND is a future chapter (not past). Never re-query past chapters.
- **Files**: `xray_companion.lua`, `xray_temporal_gates.lua`, `xray_fetch.lua` (lines 1118, 5252), `xray_series_scan.lua` (line 1160)

### C. Guard AI triggers
- In `checkPrefetchHorizon`, the loop already skips via `needs_pass=false`. But the AI child still fires — find the exact trigger by adding logging at `scheduleCompanionSync` and `syncCompanionNow`.
- Add guard: `if chapter_index < current_chapter then return end` (never query past).

## Verification
- Change chapters back and forth; no freezes, no `AIHelper Child` log, no `scheduleRebuildSeriesGraphFromCaches` log.
- GEDCOM export reflects deletions.