#!/bin/bash
#
# deploy_plugin.sh - Push the X-Ray plugin to the BOOX Lumi 2 test tablet.
#
# Usage:
#   ./tools/deploy_plugin.sh [SERIAL] [--restart]
#
# Arguments:
#   SERIAL    Optional adb device serial. If omitted and exactly one device is
#             connected, it is used automatically.
#   --restart After pushing, force-stop KOReader (com.onyx.kreader) so it reloads
#             the plugin on next launch. KOReader does not hot-reload plugins.
#
# Environment overrides:
#   PLUGIN_SRC   Source plugin directory (default: <repo>/xray.koplugin/xray.koplugin)
#   DEVICE_DIR   Destination dir on the tablet (default below)
#
# Notes:
#   - The logical install path is /storage/emulated/0/koreader/plugins/xray.koplugin
#     (KOReader's Android plugin dir). Deploying to /storage/emulated/0/.koreader/plugins
#     does not reach the running plugin.
#   - No root is required for shared storage. (run-as is blocked: the app is not
#     debuggable. If the plugin lives in app-private storage instead, this will
#     not reach it and you would need root.)
set -euo pipefail

PLUGIN_NAME="xray.koplugin"
PKG="org.koreader.launcher.fdroid"
PLUGIN_PARENT="/storage/emulated/0/koreader/plugins"
DEVICE_DIR="${PLUGIN_PARENT}/${PLUGIN_NAME}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_SRC="${PLUGIN_SRC:-$(cd "${SCRIPT_DIR}/.." && pwd)/${PLUGIN_NAME}}"

SERIAL=""
RESTART=0
for arg in "$@"; do
  case "$arg" in
    --restart) RESTART=1 ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) SERIAL="$arg" ;;
  esac
done

ADB="adb"
if [ -n "$SERIAL" ]; then ADB="adb -s ${SERIAL}"; fi

echo "==> Checking adb and device"
if ! command -v adb >/dev/null 2>&1; then
  echo "ERROR: adb not found in PATH." >&2
  exit 1
fi

if ! $ADB get-state >/dev/null 2>&1; then
  # get-state fails if no device or not ready; enumerate to give a useful message
  count=$($ADB devices | awk 'NR>1 && $2=="device" {n++} END{print n+0}')
  if [ "$count" -eq 0 ]; then
    echo "ERROR: no device authorized/connected." >&2
    echo "Enable USB debugging on the tablet, connect via USB, and accept the RSA prompt." >&2
    $ADB devices >&2 || true
    exit 1
  elif [ "$count" -gt 1 ] && [ -z "$SERIAL" ]; then
    echo "ERROR: multiple devices connected. Pass a serial as the first argument:" >&2
    $ADB devices >&2
    exit 1
  fi
fi

echo "==> Pushing plugin: ${PLUGIN_SRC}"
echo "    -> ${DEVICE_DIR}"
# Clean any previous/nested copy so a re-deploy never nests xray.koplugin/xray.koplugin.
$ADB shell rm -rf "${DEVICE_DIR}"
$ADB shell mkdir -p "${PLUGIN_PARENT}"
$ADB push "${PLUGIN_SRC}" "${PLUGIN_PARENT}/" >/dev/null
echo "    push complete."

echo "==> Verifying"
if ! $ADB shell test -f "${DEVICE_DIR}/main.lua" || ! $ADB shell test -f "${DEVICE_DIR}/_meta.lua"; then
  echo "ERROR: plugin files missing on device after push." >&2
  exit 1
fi
FILES=$($ADB shell "find ${DEVICE_DIR} -type f" 2>/dev/null | tr -d '\r' | wc -l | tr -d ' ')
NESTED=$($ADB shell "test -d ${DEVICE_DIR}/${PLUGIN_NAME} && echo yes || echo no" 2>/dev/null | tr -d '\r')
VERSION=$($ADB shell "grep -m1 'version =' ${DEVICE_DIR}/_meta.lua" 2>/dev/null | tr -d '\r' | sed 's/.*"\(.*\)".*/\1/')
echo "    files on device: ${FILES}"
echo "    version: ${VERSION:-unknown}"
if [ "$NESTED" = "yes" ]; then
  echo "WARNING: nested ${PLUGIN_NAME}/${PLUGIN_NAME} detected (redundant, harmless but unclean)." >&2
fi
if [ "${FILES:-0}" -lt 10 ]; then
  echo "ERROR: suspiciously few files on device (${FILES})." >&2
  exit 1
fi

if [ "$RESTART" -eq 1 ]; then
  echo "==> Force-stopping ${PKG} so the plugin reloads on next launch"
  $ADB shell am force-stop "${PKG}"
  echo "    done. Launch KOReader on the tablet."
else
  echo "==> Remember to restart KOReader (or run with --restart) to load the new plugin."
fi

echo "==> Deployment complete."
