# deploy_plugin.ps1 - Push the X-Ray plugin to the BOOX Lumi 2 test tablet.
#
# Usage:
#   ./deploy_plugin.ps1 [SERIAL] [-Restart]
#
# Arguments:
#   SERIAL    Optional adb device serial. If omitted and exactly one device is
#             connected, it is used automatically.
#   -Restart  After pushing, force-stop KOReader (com.onyx.kreader) so it reloads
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

param(
    [string]$Serial,
    [switch]$Restart
)

$PLUGIN_NAME = "xray.koplugin"
$PKG = "org.koreader.launcher.fdroid"
$PLUGIN_PARENT = "/storage/emulated/0/koreader/plugins"
$DEVICE_DIR = "${PLUGIN_PARENT}/${PLUGIN_NAME}"
$SCRIPT_DIR = Split-Path -Parent $PSCommandPath
$PLUGIN_SRC = [Environment]::GetEnvironmentVariable("PLUGIN_SRC")
if ([string]::IsNullOrEmpty($PLUGIN_SRC)) {
    $PLUGIN_SRC = Join-Path $SCRIPT_DIR "..\${PLUGIN_NAME}"
    $PLUGIN_SRC = Resolve-Path $PLUGIN_SRC
}

$ADB = "adb"

Write-Host "==> Checking adb and device"
if (-not (Get-Command $ADB -ErrorAction SilentlyContinue)) {
    Write-Error "ERROR: adb not found in PATH."
    exit 1
}

$state = & $ADB get-state 2>$null
if ($LASTEXITCODE -ne 0) {
    $count = (& $ADB devices | Where-Object { $_ -match "device$" } | Measure-Object).Count
    if ($count -eq 0) {
        Write-Error "ERROR: no device authorized/connected."
        Write-Host "Enable USB debugging on the tablet, connect via USB, and accept the RSA prompt."
        & $ADB devices
        exit 1
    } elseif ($count -gt 1 -and [string]::IsNullOrEmpty($Serial)) {
        Write-Error "ERROR: multiple devices connected. Pass a serial as the first argument:"
        & $ADB devices
        exit 1
    }
}

if ($Serial) { $ADB = "adb -s ${Serial}" }

Write-Host "==> Pushing plugin: ${PLUGIN_SRC}"
Write-Host "    -> ${DEVICE_DIR}"
# Clean any previous/nested copy so a re-deploy never nests xray.koplugin/xray.koplugin.
& $ADB shell "rm -rf `"${DEVICE_DIR}`""
& $ADB shell "mkdir -p `"${PLUGIN_PARENT}`""
& $ADB push $PLUGIN_SRC "${PLUGIN_PARENT}/" >$null
Write-Host "    push complete."

Write-Host "==> Verifying"
$testMain = & $ADB shell "test -f `"${DEVICE_DIR}/main.lua`"" 2>$null
$testMeta = & $ADB shell "test -f `"${DEVICE_DIR}/_meta.lua`"" 2>$null
if ($LASTEXITCODE -ne 0 -or $testMain -or $testMeta) {
    Write-Error "ERROR: plugin files missing on device after push."
    exit 1
}

$FILES = (& $ADB shell "find ${DEVICE_DIR} -type f" 2>$null | Measure-Object).Count
$NESTED = (& $ADB shell "test -d ${DEVICE_DIR}/${PLUGIN_NAME} && echo yes || echo no" 2>$null).Trim()
$VERSION = (& $ADB shell "grep -m1 'version =' ${DEVICE_DIR}/_meta.lua" 2>$null | Select-Object -First 1)
if ($VERSION -match '"([^"]+)"') { $VERSION = $Matches[1] } else { $VERSION = "unknown" }

Write-Host "    files on device: ${FILES}"
Write-Host "    version: ${VERSION}"
if ($NESTED -eq "yes") {
    Write-Warning "WARNING: nested ${PLUGIN_NAME}/${PLUGIN_NAME} detected (redundant, harmless but unclean)."
}
if ([int]$FILES -lt 10) {
    Write-Error "ERROR: suspiciously few files on device (${FILES})."
    exit 1
}

if ($Restart) {
    Write-Host "==> Force-stopping ${PKG} so the plugin reloads on next launch"
    & $ADB shell "am force-stop `"${PKG}`""
    Write-Host "    done. Launch KOReader on the tablet."
} else {
    Write-Host "==> Remember to restart KOReader (or run with -Restart) to load the new plugin."
}

Write-Host "==> Deployment complete."
