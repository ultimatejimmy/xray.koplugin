# Deploying the X-Ray plugin to the test tablet (BOOX Lumi 2)

This doc explains how to push the X-Ray plugin to the single test tablet used
for development/testing, so future agents (or you) can redeploy the same way.

The tablet is a BOOX Lumi 2 running KOReader as the Android app
`com.onyx.kreader`. USB debugging is enabled and the device is usually already
authorized when plugged in.

## Quick start

From the repo root (`xray.koplugin/`):

```bash
./tools/deploy_plugin.sh            # auto-detects the single connected tablet
./tools/deploy_plugin.sh --restart  # push, then force-stop KOReader to reload
```

To target a specific device (only needed if multiple devices show up in
`adb devices`):

```bash
./tools/deploy_plugin.sh <serial> --restart
```

The script:

1. Checks that `adb` exists and that exactly one device is authorized/online.
2. Pushes `xray.koplugin/xray.koplugin/` (the real plugin folder) to the tablet.
3. Verifies `main.lua`, `_meta.lua`, file count, and the version from `_meta.lua`.
4. Optionally force-stops `com.onyx.kreader` with `--restart`.

`--help` prints the usage.

## The one non-obvious thing: `/mnt/sdcard` vs `/storage/emulated/0`

The logical plugin location is:

```
/mnt/sdcard/.koreader/plugins/xray.koplugin/
```

On this BOOX build, `/mnt/sdcard` is a broken symlink **for the adb `shell` user**
(`stat`/`ls`/write fail with "Permission denied"). It maps to the writable
internal storage, which adb can access as:

```
/storage/emulated/0/
```

So the script deploys to the writable equivalent:

```
/storage/emulated/0/.koreader/plugins/xray.koplugin/
```

This is the same place KOReader reads plugins from. Do **not** try to push
directly to `/mnt/sdcard/...` via adb — it will fail with a permission error.

If you need to override the destination (e.g. a device where `/mnt/sdcard` is
writable), set `DEVICE_DIR`:

```bash
DEVICE_DIR="/mnt/sdcard/.koreader/plugins/xray.koplugin" ./tools/deploy_plugin.sh
```

## Prerequisites / troubleshooting

- `adb` must be installed (on this macOS dev machine it is at `/opt/homebrew/bin/adb`).
- On the tablet: Developer options → **USB debugging** enabled; connect via USB;
  accept the RSA "allow USB debugging" prompt if it appears.
- Check connection:
  ```bash
  adb devices
  ```
  The device should show as `device` (not `unauthorized` or `offline`).
- If it shows `unauthorized`, unlock the tablet and accept the prompt.
- If the plugin does **not** appear in KOReader after a restart, the app may be
  storing its data in app-private storage (`/data/data/com.onyx.kreader`) instead
  of shared storage. `run-as` is blocked (the app is not debuggable), and
  overwriting app-private storage generally requires root. In that case, update
  the plugin through KOReader's own update mechanism or provide root access, and
  revisit this doc.

## Version / release notes

- Do **not** bump the version in `_meta.lua` unless the user explicitly asks for
  it (they have preferred not to for routine testing deploys). The current
  version is `26.12.21-beta2`.
- The push includes the repo's `.md` planning files (`optimization_plan.md`,
  `step-1-optimizaion-plan.md`, `todo.md`, etc.) inside the plugin folder. They
  are harmless to KOReader (ignored) but can be removed for a cleaner install if
  desired.

## After deploying

KOReader does not hot-reload plugins. Restart it (close/reopen or swipe from
recents), or run:

```bash
./tools/deploy_plugin.sh --restart
```

which force-stops `com.onyx.kreader` so the new plugin loads on next launch.
