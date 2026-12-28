Here is the step-by-step plan for the O(n) entity lookup → hash map index fix.

---

## Plan: Replace `findEntity` linear scans with a name→entity hash index

### Files touched
- `xray.koplugin/xray.koplugin/xray_fetch.lua` — all changes

### 1. Add index storage and rebuild function

Add a new method `M:rebuildEntityIndex()` that builds `self._entity_index`, a table keyed by list type (`characters`, `locations`, `terms`), where each entry maps `norm(name)` → entity and `norm(alias)` → entity.

```lua
-- Called once at the start of each batch merge
function M:rebuildEntityIndex()
    self._entity_index = {
        characters = {},
        locations  = {},
        terms      = {},
    }
    local function indexList(list, key)
        if type(list) ~= "table" then return end
        for _, e in ipairs(list) do
            local nk = norm(e.name)
            if nk ~= "" then self._entity_index[key][nk] = e end
            if type(e.aliases) == "table" then
                for _, a in ipairs(e.aliases) do
                    local ak = norm(a)
                    if ak ~= "" then self._entity_index[key][ak] = e end
                end
            end
        end
    end
    indexList(self.characters, "characters")
    indexList(self.locations,  "locations")
    indexList(self.terms,      "terms")
end
```

### 2. Add a fast lookup helper

Add `M:findEntityFast(list_type, name, aliases)` that:
1. Looks up `self._entity_index[list_type][norm(name)]`
2. If not found and `aliases` provided, checks each alias
3. Returns the entity or `nil`

This replaces only the **Pass 1** (same-story exact/alias match) portion of `findEntity`.

### 3. Replace all 6 `findEntity` calls in `mergeSequentialChapterDelta`

Replace each call site with `self:findEntityFast(...)`. The call sites are:

| Line | List | Call |
|------|------|------|
| 3932 | characters | `findEntity(self.characters, c.name, c.aliases)` |
| 4004 | characters | `findEntity(self.characters, u.name, u.aliases)` |
| 4112 | locations  | `findEntity(self.locations, l.name)` |
| 4164 | locations  | `findEntity(self.locations, u.name)` |
| 4235 | terms      | `findEntity(self.terms, t.name)` |
| 4289 | terms      | `findEntity(self.terms, u.name)` |

### 4. Keep anthology cross-story logic as fallback

`findEntity`'s Pass 2 (anthology cross-story linking at lines 3801-3839) stays in the original `findEntity` function. In `mergeSequentialChapterDelta`, after `findEntityFast` returns `nil`, fall back to `findEntity` **only when `is_anthology` is true**:

```lua
local existing = self:findEntityFast("characters", c.name, c.aliases)
if not existing and is_anthology then
    existing = findEntity(self.characters, c.name, c.aliases) -- original, includes cross-story
end
```

This keeps the index fast for the common case while preserving anthology behavior.

### 5. Incrementally index newly created entities

After each `table.insert(self.characters, new_char)` (and similarly for locations/terms), add the new entity to the live index so subsequent lookups in the same batch find it:

```lua
table.insert(self.characters, new_char)
local nk = norm(new_char.name)
if nk ~= "" then self._entity_index.characters[nk] = new_char end
if new_char.aliases then
    for _, a in ipairs(new_char.aliases) do
        local ak = norm(a)
        if ak ~= "" then self._entity_index.characters[ak] = new_char end
    end
end
```

Do this for all three "new" insertion points (characters, locations, terms).

### 6. Call rebuild at batch boundaries

- **Start of `mergeSequentialChapterDelta`** (line 3595): call `self:rebuildEntityIndex()` right after the local variable setup, so the index reflects all entities merged in previous chapters of the same batch.
- **After each batch completes** in `xray_fetch.lua` (around line 5104, after the `for _, bi in ipairs(batch_items)` merge loop finishes): call `self:rebuildEntityIndex()` once more so the index is fresh for the next batch.

### 7. Initialize the index on plugin load

Ensure `self._entity_index` exists early (e.g. in the plugin constructor or `main.lua` setup) so `rebuildEntityIndex` can clear it safely. Alternatively, `rebuildEntityIndex` creates it from scratch each time, so lazy init is fine.

---

### Summary of complexity change

| Operation | Before | After |
|-----------|--------|-------|
| Entity lookup | O(n) scan of full list | O(1) hash map lookup |
| Per-chapter merge | O(m·n) where m = delta entries, n = total entities | O(m) + O(n) rebuild |
| Full batch merge | O(chapters × m × n) | O(chapters × m) + O(chapters × n) rebuild |

Shall I proceed with implementing this plan?