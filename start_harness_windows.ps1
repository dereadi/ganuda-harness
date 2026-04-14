# start_harness_windows.ps1
# One-command launcher for ganuda-harness on Windows.
# Run from the repo root:  .\start_harness_windows.ps1
#
# All paths are repo-relative. No admin required.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

function Write-Step($msg)  { Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok($msg)    { Write-Host "    $msg" -ForegroundColor Green }
function Write-Warn2($msg) { Write-Host "    $msg" -ForegroundColor Yellow }
function Write-Err($msg)   { Write-Host "    $msg" -ForegroundColor Red }

# --- Sanity-check: script sits in the repo root -----------------------------
if (-not (Test-Path (Join-Path $PSScriptRoot 'Cargo.toml'))) {
    Write-Err "Cargo.toml not found next to this script."
    Write-Err "start_harness_windows.ps1 must live in the ganuda-harness repo root."
    exit 1
}

Push-Location $PSScriptRoot
try {
    $relBinPath    = '.\target\release\ganuda-harness.exe'
    $relConfigPath = '.\harness.toml'

    # --- Verify the binary exists --------------------------------------------
    if (-not (Test-Path $relBinPath)) {
        Write-Err "Binary not found at $relBinPath"
        Write-Err "Run .\install_harness_windows.ps1 first to build it."
        exit 1
    }

    # --- Verify harness.toml exists ------------------------------------------
    if (-not (Test-Path $relConfigPath)) {
        Write-Err "Config not found at $relConfigPath"
        Write-Err "harness.toml is gitignored and created by the installer."
        Write-Err "Run .\install_harness_windows.ps1 first."
        exit 1
    }

    # --- Read the configured listen host/port for the smoke-test hint -------
    $hostShown = '127.0.0.1'
    $portShown = '9200'
    $confRaw   = Get-Content $relConfigPath -Raw -ErrorAction SilentlyContinue
    if ($confRaw -match '(?ms)\[server\][^\[]*?\bhost\s*=\s*"([^"]+)"') { $hostShown = $Matches[1] }
    if ($confRaw -match '(?ms)\[server\][^\[]*?\bport\s*=\s*(\d+)')     { $portShown = $Matches[1] }
    # If bound to 0.0.0.0, tell the user to curl the loopback.
    $curlHost = if ($hostShown -eq '0.0.0.0') { '127.0.0.1' } else { $hostShown }

    # --- Launch --------------------------------------------------------------
    Write-Step "Starting ganuda-harness"
    Write-Ok "Binary: $relBinPath"
    Write-Ok "Config: $relConfigPath"
    Write-Host ""
    Write-Host "  Smoke-test from another terminal once it's listening:"
    Write-Host "    curl http://${curlHost}:${portShown}/health" -ForegroundColor White
    Write-Host ""

    & $relBinPath --config $relConfigPath
    exit $LASTEXITCODE

} finally {
    Pop-Location
}
