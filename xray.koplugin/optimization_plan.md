Now I have full context. Here are concrete, code-level solutions organized by the three problems, plus the UI progress pattern already in place.

---

## 1. O(n) entity lookups → hash map index

`findEntity` (`xray_fetch.lua:3769`) scans `self.characters` linearly for every entity the AI returns. With 500+ characters this is O(n) per lookup, and it's called for every `new_characters` and `character_state_updates` entry.

**Fix:** Maintain a name→entity index table, rebuilt once per batch instead of scanning each time.

Add to the plugin state (e.g. in `mergeSequentialChapterDelta` or a `load` method):
```lua
self._entity_index = self._entity_index or {}
local function rebuildEntityIndex()
    self._entity_index = {}
    for _, e in ipairs(self.characters or {}) do
        local key = norm(e.name)
        if key ~= "" then self._entity_index[key] = e end
        if e.aliases then
            for _, a in ipairs(e.aliases) do
                local ak = norm(a)
                if ak ~= "" then self._entity_index[ak] = e end
            end
        end
    end
end
```

Replace `findEntity(self.characters, c.name, c.aliases)` with:
```lua
local existing = self._entity_index[norm(c.name)]
if not existing and c.aliases then
    for _, a in ipairs(c.aliases) do
        existing = self._entity_index[norm(a)]
        if existing then break end
    end
end
```

Keep the anthology cross-story logic separate (it's already conditional on `is_anthology`), but still use the index for the same-story pass.

Rebuild the index once at the start of `mergeSequentialChapterDelta` and again after each batch completes.

---

## 2. O(n²) merging + repeated `sortStates`

`sortStates` is called after **every** entity state insertion (`xray_fetch.lua:3962, 4052`). Sorting an array that grows to hundreds of entries, dozens of times per chapter, is O(n·k·log n) where k is insertions — effectively quadratic.

**Fix:** Defer sorting. Collect all states into the entity's `states` table without sorting, then sort **once** at the end of the batch merge (after all characters/locations/terms are processed). Or better: keep states insertion-ordered (they're already roughly chronological since chapters are processed sequentially), and only sort on demand when reading/displaying.

Also, `makeId` uses `os.time()` as fallback — call it once per entity, not in a hot loop.

Within `mergeSequentialChapterDelta`:
- Remove `sortStates(existing.states)` from inside the per-entity loops.
- Add a single `sortStates` pass over all entities at the end of the function (still on main thread, but O(n·log n) once instead of O(k·n·log n)).
- For locations and terms, apply the same deferral.

---

## 3. `store:save` synchronous full-graph disk write

`mergeChapterDeltaRelations` calls `store:save(ctx.slug, graph)` at `xray_graph_ui.lua:684`, which serializes the entire character graph (recursive Lua table → string) and writes to disk **synchronously** on the main thread. This is the most likely cause of the ~1-minute freeze at chapter start.

**Fixes (in order of impact):**

### A. Move save off the main thread (best)
Wrap `store:save` in an async subprocess or defer it with a long delay so it doesn't block the page turn:

```lua
-- xray_graph_ui.lua:684
store:save(ctx.slug, graph)
```
Change to:
```lua
UIManager:scheduleIn(0, function()
    pcall(function() store:save(ctx.slug, graph) end)
end)
```
Even `scheduleIn(0)` yields to the UI event loop, so the page turn paints before the save starts. For a truly non-blocking save, fork a subprocess (like `makeRequestAsync` does) or write to disk in a background coroutine.

### B. Incremental / delta saves
Instead of serializing the whole graph each chapter, append only the new relations/states for this chapter to a sidecar file, and compact periodically. This avoids rewriting megabytes of Lua table text on every chapter.

### C. Debounce saves
Only save every N chapters or after a cooldown (e.g. 5 seconds of idle), not on every AI response. `flushSeriesSync` already does deferred syncing — reuse that pattern.

---

## 4. Popup labels / progress UI for long chains

The codebase already has `active_sequential_status` and `notifyProgress()` (`xray_fetch.lua:4638`). You need to surface this as a visible bottom popup so the user knows the app isn't frozen.

**Pattern to add** (reuse `XRayBottomPopup` from `xray_bottom_popup.lua`):

```lua
-- In xray_fetch.lua, add a helper:
function M:showScanPopup(text, dismiss_cb)
    if self._scan_popup then
        UIManager:hide(self._scan_popup)
        self._scan_popup = nil
    end
    local popup = XRayBottomPopup:new{
        plugin = self,
        message = text or "Scanning chapter...",
        -- reuse existing popup constructor; see xray_bottom_popup.lua:940
    }
    UIManager:show(popup)
    self._scan_popup = popup
    return popup
end

function M:hideScanPopup()
    if self._scan_popup then
        UIManager:hide(self._scan_popup)
        self._scan_popup = nil
    end
end
```

Hook it into the sequential scan flow:
- Show when a batch starts: `self.active_sequential_status = "Extracting chapter text..."` → `self:showScanPopup(...)`
- Update when AI is in flight: `"Waiting for AI response..."`
- Update when merging: `"Merging delta results..."` (already set at line 5090)
- Hide when `finishScan` completes or on cancel.

Call `notifyProgress()` (which presumably reads `active_sequential_status`) after each `UIManager:scheduleIn` tick so the label updates as the chain progresses: extract → prompt → AI wait → merge → save → next chapter.

### Concrete placement in `xray_fetch.lua` processNext:

Around line 4848 (text extraction start):
```lua
self.active_sequential_status = "Extracting chapter text: " .. tostring(candidate.title)
self:showScanPopup(self.active_sequential_status)
```

Around line 5002 (AI wait):
```lua
self.active_sequential_status = "Waiting for AI response..."
```

Around line 5090 (merge start):
```lua
self.active_sequential_status = "Merging chapter data..."
```

At `finishScan` (end of chain):
```lua
self:hideScanPopup()
```

---

## Summary of where to edit

| Problem | File:Line | Fix |
|---------|-----------|-----|
| O(n) entity lookup | `xray_fetch.lua:3769` `findEntity` | Add `self._entity_index` hash map; rebuild once per batch |
| Repeated `sortStates` | `xray_fetch.lua:3962, 4052` | Defer to single sort at end of batch |
| Sync `store:save` | `xray_graph_ui.lua:684` | Wrap in `UIManager:scheduleIn(0, ...)` or async subprocess |
| UI freeze visibility | `xray_fetch.lua` processNext | Show/update `XRayBottomPopup` via `active_sequential_status` at each stage |
| Prompt building + sanitize | `xray_aihelper.lua:3529, 3496` | Runs on main thread before AI dispatch; consider chunking or moving to the subprocess too |

The single highest-impact change is moving `store:save` off the main thread — that's almost certainly the ~1-minute freeze you see at each new chapter.