Here's a spec you can hand to the agent working on `xray.koplugin` (the KOReader Lua plugin).

## Phase 3 — Approach A (pull-based sync) plugin changes

**Goal:** The KOReader plugin periodically pulls updated `.ged` + sidecar from the companion server so edits made on the companion website appear on-device.

### Endpoint to consume (already implemented on companion server)
`GET /api/live/sync/updated?series_slug=<slug>&token=<token>`

Response:
```json
{
  "ok": true,
  "series_slug": "series",
  "ged": "<gedcom text>",
  "sidecar": <parsed .xray.json object | null>,
  "version": 7,
  "revision": 42,
  "content_hash": "sha256:...",
  "version_source": "companion" | "plugin" | null,
  "version_at": "2026-12-29T12:00:00Z"
}
```

### Plugin-side tasks

**1. Periodic poll + manual pull button**
- Add a background poll every ~60s (configurable / toggleable) calling `GET /api/live/sync/updated`.
- Add a manual **"Pull updates"** button in the plugin UI that triggers the same fetch on demand.
- Provide a setting to **disable automatic pulling** (opt-in auto-sync off by default per your request).

**2. Content-hash comparison**
- The plugin should store the `content_hash` of its currently loaded `.ged` + sidecar locally (e.g. in a small state file or preference).
- When the poll/pull returns a `content_hash` different from the locally stored one → new updates are available.

**3. Download + replace**
- If hash differs: fetch the `ged` text and `sidecar` JSON from the response and write them over the local `.ged` file (and `.xray.json` sidecar) used by the plugin.
- Update the stored local `content_hash` to the new one.
- Trigger a UI/data refresh so the plugin re-reads the new graph (re-parse `.ged`, re-render).

**4. No-op when in sync**
- If `content_hash` matches, do nothing (don't rewrite files, don't refresh).

**5. Error handling**
- If the companion server is unreachable / token invalid → silently skip (don't spam the user).
- If write fails → surface a non-fatal warning once, keep using the local file.

### What the companion already provides (no plugin change needed)
- `GET /api/live/state` → `{ state: { conflict, version, version_synced, ... } }` for conflict detection (Phase 4).
- `POST /api/live/resolve` with `{ resolution: "companion" | "plugin" }` for conflict resolution.
- `POST /api/live/push-to-device` (Approach B ADB fallback) — you said not needed, so ignore.

### Files likely to touch in `xray.koplugin`
- Network/fetch helper (to call the companion server)
- Settings/prefs (auto-sync toggle, poll interval, stored `content_hash`)
- The `.ged` load/parse entry point (to refresh after pull)
- Plugin UI chrome (add "Pull updates" button + optional auto-sync setting)

None of this touches `xray-companion` — the server endpoints are already live.