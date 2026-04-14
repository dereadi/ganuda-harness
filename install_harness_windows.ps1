# install_harness_windows.ps1
# First-pass Windows installer for ganuda-harness.
# Run from the repo root:  .\install_harness_windows.ps1
#
# This script is deliberately minimal and will grow as the review proceeds.
# It does NOT modify PATH, install Rust, write outside the repo, or require admin.
# All paths used and displayed are repo-relative.

[CmdletBinding()]
param(
    [switch]$SkipBuild,   # Skip cargo build (useful when iterating on this script)
    [switch]$Debug        # Build a debug binary instead of release
)

$ErrorActionPreference = 'Stop'

function Write-Step($msg)  { Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok($msg)    { Write-Host "    $msg" -ForegroundColor Green }
function Write-Warn2($msg) { Write-Host "    $msg" -ForegroundColor Yellow }
function Write-Err($msg)   { Write-Host "    $msg" -ForegroundColor Red }

# Port probe, Legion-style: a 300 ms connect to 127.0.0.1:<port>.
# Returns $true if something is accepting connections there.
function Test-PortInUse([int]$port) {
    try {
        $tcp = [System.Net.Sockets.TcpClient]::new()
        $iar = $tcp.BeginConnect("127.0.0.1", $port, $null, $null)
        $ok  = $iar.AsyncWaitHandle.WaitOne(300)
        if ($ok -and $tcp.Connected) { $tcp.Close(); return $true }
        $tcp.Close()
        return $false
    } catch { return $false }
}

# Remote port probe: connect to an arbitrary host (default 800 ms timeout).
function Test-RemotePort([string]$hostname, [int]$port, [int]$timeoutMs = 800) {
    try {
        $tcp = [System.Net.Sockets.TcpClient]::new()
        $iar = $tcp.BeginConnect($hostname, $port, $null, $null)
        $ok  = $iar.AsyncWaitHandle.WaitOne($timeoutMs)
        if ($ok -and $tcp.Connected) { $tcp.Close(); return $true }
        $tcp.Close()
        return $false
    } catch { return $false }
}

# Walk upward from $start looking for the first free port.
function Find-FreePort([int]$start, [int]$maxTries = 50) {
    for ($p = $start; $p -lt ($start + $maxTries); $p++) {
        if (-not (Test-PortInUse $p)) { return $p }
    }
    return 0
}

# Rewrites the first `port = <n>` line beneath `[server]` in harness.toml.
# Intentionally narrow: replaces exactly one line, preserves everything else.
function Set-HarnessPort([string]$configPath, [int]$newPort) {
    $content = Get-Content $configPath -Raw
    # (?ms) = multiline + dotall; capture the [server] block up to the next header.
    $pattern = '(?ms)(\[server\][^\[]*?\bport\s*=\s*)\d+'
    if ($content -notmatch $pattern) {
        throw "Could not locate 'port = N' under [server] in $configPath"
    }
    $updated = [regex]::Replace($content, $pattern, "`${1}$newPort", 1)
    Set-Content -Path $configPath -Value $updated -NoNewline -Encoding UTF8
}

# Reads current port from harness.toml; returns 0 if not found.
function Get-HarnessPort([string]$configPath) {
    $content = Get-Content $configPath -Raw
    if ($content -match '(?ms)\[server\][^\[]*?\bport\s*=\s*(\d+)') {
        return [int]$Matches[1]
    }
    return 0
}

# Reads current [upstream] url from harness.toml; "" if not found.
function Get-HarnessUpstreamUrl([string]$configPath) {
    $content = Get-Content $configPath -Raw
    if ($content -match '(?ms)\[upstream\][^\[]*?\burl\s*=\s*"([^"]+)"') {
        return $Matches[1]
    }
    return ""
}

# Rewrites the first `url = "..."` line beneath `[upstream]` in harness.toml.
function Set-HarnessUpstreamUrl([string]$configPath, [string]$newUrl) {
    $content = Get-Content $configPath -Raw
    $pattern = '(?ms)(\[upstream\][^\[]*?\burl\s*=\s*")[^"]+'
    if ($content -notmatch $pattern) {
        throw "Could not locate 'url = ...' under [upstream] in $configPath"
    }
    $updated = [regex]::Replace($content, $pattern, "`${1}$newUrl", 1)
    Set-Content -Path $configPath -Value $updated -NoNewline -Encoding UTF8
}

# Rewrite (or comment out) the api_key under [upstream]. Accepts either a
# real key, or $null/"" to put the line back to its commented placeholder.
function Set-HarnessApiKey([string]$configPath, [string]$newKey) {
    $content = Get-Content $configPath -Raw
    $pattern = '(?m)^\s*#?\s*api_key\s*=\s*"[^"]*"'
    $replacement = if ([string]::IsNullOrEmpty($newKey)) {
        '# api_key = "your-key-here"'
    } else {
        "api_key = `"$newKey`""
    }
    if ($content -match $pattern) {
        $updated = [regex]::Replace($content, $pattern, $replacement, 1)
    } else {
        # Insert right after the url line under [upstream] if not present.
        $urlPattern = '(?ms)(\[upstream\][^\[]*?\burl\s*=\s*"[^"]+"\r?\n)'
        if ($content -notmatch $urlPattern) {
            throw "Could not locate a place to insert api_key in $configPath"
        }
        $updated = [regex]::Replace($content, $urlPattern, "`$1$replacement`r`n", 1)
    }
    Set-Content -Path $configPath -Value $updated -NoNewline -Encoding UTF8
}

# Convert a SecureString to a plaintext string without leaving it on the
# PowerShell pipeline or in history. Caller should clear the returned string
# ASAP (PowerShell strings are immutable, so best-effort only).
function ConvertFrom-SecureStringPlain([System.Security.SecureString]$secure) {
    if (-not $secure) { return '' }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

# Probe <baseUrl>/models via GET. Returns @{ Ok=$bool; Count=[int]; Error=[string] }.
# baseUrl should be the /v1 root (e.g. http://host:11434/v1); we strip any
# trailing /chat/completions that the caller may have appended.
function Test-UpstreamModels([string]$baseUrl, [string]$apiKey) {
    $probe = $baseUrl.TrimEnd('/')
    if ($probe -match '/chat/completions$') { $probe = $probe -replace '/chat/completions$', '' }
    $modelsUrl = "$probe/models"
    $headers = @{}
    if (-not [string]::IsNullOrEmpty($apiKey)) { $headers['Authorization'] = "Bearer $apiKey" }
    try {
        $resp = Invoke-RestMethod -Uri $modelsUrl -Headers $headers -TimeoutSec 5 -ErrorAction Stop
        $count = 0
        if ($resp.data) { $count = @($resp.data).Count }
        return @{ Ok = $true; Count = $count; Error = '' }
    } catch {
        return @{ Ok = $false; Count = 0; Error = $_.Exception.Message }
    }
}

# Returns the listening process on $port as @{ Pid; Name; Path } or $null.
# Uses Get-NetTCPConnection (Win8+/Server 2012+, no admin needed for local queries).
# Fails silently if the cmdlet isn't available or the lookup errors.
function Get-PortOwner([int]$port) {
    try {
        $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
                Select-Object -First 1
        if (-not $conn) { return $null }
        $proc = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
        if (-not $proc) { return $null }
        return @{
            Pid  = $proc.Id
            Name = $proc.ProcessName
            Path = $proc.Path
        }
    } catch { return $null }
}

# --- 0. Sanity-check: script sits in the repo root ---------------------------
# $PSScriptRoot is used ONLY to verify the script's own neighborhood. After
# this check, we push into that directory and work with relative paths.
Write-Step "Checking repo layout"
if (-not (Test-Path (Join-Path $PSScriptRoot 'Cargo.toml'))) {
    Write-Err "Cargo.toml not found next to this script."
    Write-Err "install_harness_windows.ps1 must live in the ganuda-harness repo root."
    exit 1
}

Push-Location $PSScriptRoot
try {

    # Seed harness.toml from template on first run. harness.toml is gitignored
    # and mutated in place (port, upstream URL, api_key); the tracked template
    # lives at harness.toml.example.
    if (-not (Test-Path '.\harness.toml')) {
        if (-not (Test-Path '.\harness.toml.example')) {
            Write-Err "Neither harness.toml nor harness.toml.example found."
            Write-Err "Cannot seed operator config. Check the repo state and try again."
            exit 1
        }
        Copy-Item '.\harness.toml.example' '.\harness.toml'
        Write-Ok "Created harness.toml from harness.toml.example (first run)."
    } else {
        Write-Ok "Found Cargo.toml and harness.toml"
    }

    # --- Early abort: is ganuda-harness already running? --------------------
    # Check the port harness.toml currently points at (fallback 9200). If the
    # process holding it is our own binary, rebuilding/reconfiguring will just
    # cause drift - bail out before doing any work.
    Write-Step "Checking whether ganuda-harness is already running"
    $earlyPort = if (Test-Path '.\harness.toml') { Get-HarnessPort '.\harness.toml' } else { 0 }
    if ($earlyPort -eq 0) { $earlyPort = 9200 }
    $earlyOwner = Get-PortOwner $earlyPort
    if ($earlyOwner -and $earlyOwner.Name -eq 'ganuda-harness') {
        Write-Warn2 "ganuda-harness is already running on port $earlyPort (PID $($earlyOwner.Pid))."
        if ($earlyOwner.Path) { Write-Warn2 "Image: $($earlyOwner.Path)" }
        Write-Warn2 "Stop it before re-running the installer:"
        Write-Warn2 "    Stop-Process -Id $($earlyOwner.Pid)"
        exit 1
    }
    Write-Ok "No existing ganuda-harness process detected."

    # --- 1. Check for cargo / rustc -----------------------------------------
    Write-Step "Checking for Rust toolchain"
    $cargo = Get-Command cargo -ErrorAction SilentlyContinue
    if (-not $cargo) {
        Write-Err "cargo not found on PATH."
        Write-Err "Install Rust from https://rustup.rs and re-run this script."
        Write-Err "(No admin required; rustup installs per-user.)"
        exit 1
    }
    $rustcVersion = (& rustc --version) 2>$null
    Write-Ok "rustc: $rustcVersion"
    Write-Ok "cargo: $((& cargo --version))"

    # Cargo.toml pins rust-version = "1.75". Warn if clearly below.
    if ($rustcVersion -match 'rustc (\d+)\.(\d+)\.') {
        $major = [int]$Matches[1]; $minor = [int]$Matches[2]
        if ($major -lt 1 -or ($major -eq 1 -and $minor -lt 75)) {
            Write-Warn2 "Detected rustc $major.$minor - Cargo.toml requires >= 1.75."
            Write-Warn2 "Run: rustup update stable"
        }
    }

    # --- 2. Build -----------------------------------------------------------
    if ($SkipBuild) {
        Write-Step "Skipping build (--SkipBuild)"
    } else {
        $profileArg  = if ($Debug) { @() }      else { @('--release') }
        $profileName = if ($Debug) { 'debug' }  else { 'release' }
        Write-Step "Building ganuda-harness ($profileName profile)"
        & cargo build @profileArg
        if ($LASTEXITCODE -ne 0) {
            Write-Err "cargo build failed (exit $LASTEXITCODE)."
            exit $LASTEXITCODE
        }
        Write-Ok "Build complete"
    }

    # --- 3. Locate the binary (relative path) -------------------------------
    $profileDir  = if ($Debug) { 'debug' } else { 'release' }
    $relBinPath  = ".\target\$profileDir\ganuda-harness.exe"
    if (-not (Test-Path $relBinPath)) {
        Write-Err "Expected binary not found at: $relBinPath"
        exit 1
    }
    $binInfo   = Get-Item $relBinPath
    $binSizeMB = [math]::Round($binInfo.Length / 1MB, 2)
    Write-Step "Binary ready"
    Write-Ok "Path:  $relBinPath"
    Write-Ok "Size:  $binSizeMB MB"
    Write-Ok "Built: $($binInfo.LastWriteTime)"

    # --- 4. Port conflict check --------------------------------------------
    # Read the port currently declared in harness.toml (fallback 9200) and
    # make sure nothing else on the box is holding it. If it's taken, offer
    # to pick a free one automatically or let the user type one in. Either
    # way, if the user consents we rewrite harness.toml so the binary just
    # works with no command-line flags.
    Write-Step "Checking port availability"
    $configPresent = Test-Path '.\harness.toml'
    $configuredPort = if ($configPresent) { Get-HarnessPort '.\harness.toml' } else { 0 }
    if ($configuredPort -eq 0) { $configuredPort = 9200 }

    $chosenPort = $configuredPort
    if (Test-PortInUse $configuredPort) {
        $owner = Get-PortOwner $configuredPort
        if ($owner) {
            Write-Warn2 "Port $configuredPort is held by $($owner.Name) (PID $($owner.Pid))."
        } else {
            Write-Warn2 "Port $configuredPort is already in use on this machine."
        }
        Write-Warn2 "(Heads-up: 9200 is also Elasticsearch's default port.)"
        Write-Host ""
        Write-Host "  How would you like to handle this?"
        Write-Host "    [A] Pick a free port automatically and update harness.toml  (recommended)"
        Write-Host "    [B] I'll enter a port number, update harness.toml for me"
        Write-Host "    [S] Skip - leave harness.toml alone, I'll deal with it later"
        Write-Host ""
        $answer = Read-Host "  Choice [A/B/S] (default A)"
        if ([string]::IsNullOrWhiteSpace($answer)) { $answer = 'A' }
        $answer = $answer.ToUpper()

        switch ($answer) {
            'A' {
                $chosenPort = Find-FreePort ($configuredPort + 1)
                if ($chosenPort -eq 0) {
                    Write-Err "Could not find a free port in the range $($configuredPort+1)..$($configuredPort+50)."
                    exit 1
                }
                if ($configPresent) {
                    Set-HarnessPort '.\harness.toml' $chosenPort
                    Write-Ok "Selected free port $chosenPort; harness.toml updated."
                } else {
                    Write-Warn2 "Selected free port $chosenPort, but harness.toml is missing - nothing to update."
                }
            }
            'B' {
                while ($true) {
                    $entered = Read-Host "  Enter a port number (1024-65535)"
                    if ($entered -notmatch '^\d+$') {
                        Write-Warn2 "Not a number. Try again."
                        continue
                    }
                    $candidate = [int]$entered
                    if ($candidate -lt 1024 -or $candidate -gt 65535) {
                        Write-Warn2 "Out of range. Use 1024-65535."
                        continue
                    }
                    if (Test-PortInUse $candidate) {
                        Write-Warn2 "Port $candidate is also in use. Pick another."
                        continue
                    }
                    $chosenPort = $candidate
                    break
                }
                if ($configPresent) {
                    Set-HarnessPort '.\harness.toml' $chosenPort
                    Write-Ok "Port $chosenPort is free; harness.toml updated."
                } else {
                    Write-Warn2 "Port $chosenPort is free, but harness.toml is missing - nothing to update."
                }
            }
            default {
                Write-Warn2 "Skipping. harness.toml still says port = $configuredPort, which is currently in use."
                Write-Warn2 "Resolve the conflict before starting the harness."
            }
        }
    } else {
        Write-Ok "Port $configuredPort is available."
    }

    # --- 5. Upstream LLM endpoint -------------------------------------------
    # Figure out where the operator's LLM is running. We probe the two common
    # local servers (Ollama 11434, LMStudio 1234) against whatever hostname
    # they give us, show what's responding, and let them confirm or override.
    # The `model` field in harness.toml is left commented so the client's
    # request decides which model to use - this is the right default for a
    # transparent governance proxy.
    Write-Step "Configuring upstream LLM endpoint"
    if (-not (Test-Path '.\harness.toml')) {
        Write-Warn2 "harness.toml not found - skipping upstream configuration."
    } else {
        $currentUpstream = Get-HarnessUpstreamUrl '.\harness.toml'
        Write-Ok "Currently set to: $currentUpstream"
        Write-Host ""

        $llmHost = Read-Host "  Where is your LLM running? (hostname or IP, default: localhost)"
        if ([string]::IsNullOrWhiteSpace($llmHost)) { $llmHost = 'localhost' }

        Write-Host "  Scanning $llmHost for known OpenAI-compatible endpoints..."
        $ollamaPort   = 11434
        $lmstudioPort = 1234
        $ollamaUp     = Test-RemotePort $llmHost $ollamaPort
        $lmstudioUp   = Test-RemotePort $llmHost $lmstudioPort
        if ($ollamaUp)   { Write-Ok   "    Ollama   ($ollamaPort): responding" }
        else             { Write-Warn2 "    Ollama   ($ollamaPort): not responding" }
        if ($lmstudioUp) { Write-Ok   "    LMStudio ($lmstudioPort):  responding" }
        else             { Write-Warn2 "    LMStudio ($lmstudioPort):  not responding" }
        Write-Host ""

        # Build the menu.
        $options  = [System.Collections.Generic.List[object]]::new()
        $nextKey  = 1
        if ($ollamaUp) {
            $options.Add([pscustomobject]@{ Key=[string]$nextKey; Kind='detected'; Name='Ollama'; Port=$ollamaPort;
                Label="Use Ollama at http://${llmHost}:${ollamaPort}/v1/chat/completions" })
            $nextKey++
        }
        if ($lmstudioUp) {
            $options.Add([pscustomobject]@{ Key=[string]$nextKey; Kind='detected'; Name='LMStudio'; Port=$lmstudioPort;
                Label="Use LMStudio at http://${llmHost}:${lmstudioPort}/v1/chat/completions" })
            $nextKey++
        }
        $options.Add([pscustomobject]@{ Key=[string]$nextKey; Kind='manual';
            Label="Enter a different port on ${llmHost}" })
        $nextKey++
        $options.Add([pscustomobject]@{ Key='S'; Kind='skip';
            Label="Skip - leave harness.toml upstream unchanged" })

        foreach ($opt in $options) {
            Write-Host "    [$($opt.Key)] $($opt.Label)"
        }
        Write-Host ""

        # Default: first detected option, else manual, else skip.
        $defaultKey = $options[0].Key
        $answer = Read-Host "  Choice (default: $defaultKey)"
        if ([string]::IsNullOrWhiteSpace($answer)) { $answer = $defaultKey }
        $answer = $answer.ToUpper()

        $selected = $options | Where-Object { $_.Key -eq $answer } | Select-Object -First 1
        $chosenUrl = $null
        if (-not $selected) {
            Write-Warn2 "Unrecognized choice - skipping upstream configuration."
        } else {
            switch ($selected.Kind) {
                'skip' {
                    Write-Warn2 "Upstream unchanged: $currentUpstream"
                }
                'detected' {
                    $chosenUrl = "http://${llmHost}:$($selected.Port)/v1/chat/completions"
                }
                'manual' {
                    while ($true) {
                        $entered = Read-Host "  Enter port on ${llmHost} (1024-65535)"
                        if ($entered -notmatch '^\d+$') { Write-Warn2 "Not a number. Try again."; continue }
                        $cp = [int]$entered
                        if ($cp -lt 1024 -or $cp -gt 65535) { Write-Warn2 "Out of range."; continue }
                        if (-not (Test-RemotePort $llmHost $cp)) {
                            $cont = Read-Host "  Port $cp at $llmHost is not responding. Use anyway? (y/N)"
                            if ($cont.ToUpper() -ne 'Y') { continue }
                        }
                        $chosenUrl = "http://${llmHost}:${cp}/v1/chat/completions"
                        break
                    }
                }
            }
        }

        # API key + verification only apply when the user actually picked a URL.
        if ($chosenUrl) {
            # --- API key ----------------------------------------------------
            Write-Host ""
            $apiKeyPlain = ''
            $needsKey = Read-Host "  Does this endpoint require an API key? (y/N)"
            if ($needsKey.ToUpper() -eq 'Y') {
                $apiKeySecure = Read-Host "  Paste API key (input hidden)" -AsSecureString
                $apiKeyPlain  = ConvertFrom-SecureStringPlain $apiKeySecure
                if ([string]::IsNullOrWhiteSpace($apiKeyPlain)) {
                    Write-Warn2 "Empty key - treating as no key."
                    $apiKeyPlain = ''
                }
            }

            # --- Write both URL and api_key together ------------------------
            Set-HarnessUpstreamUrl '.\harness.toml' $chosenUrl
            Set-HarnessApiKey      '.\harness.toml' $apiKeyPlain
            Write-Ok "Upstream set to: $chosenUrl"
            if ($apiKeyPlain) { Write-Ok "API key recorded in harness.toml." }
            else              { Write-Ok "No API key set (harness.toml line left commented)." }

            # --- Verify OpenAI-compatibility via GET /v1/models ------------
            Write-Step "Verifying upstream with GET /v1/models"
            $baseUrl = $chosenUrl -replace '/chat/completions$', ''
            $result  = Test-UpstreamModels $baseUrl $apiKeyPlain
            if ($result.Ok) {
                if ($result.Count -gt 0) {
                    Write-Ok "OpenAI-compatible endpoint confirmed. Models advertised: $($result.Count)"
                } else {
                    Write-Warn2 "Endpoint responded but advertised 0 models - may need a model loaded."
                }
            } else {
                Write-Warn2 "Could not verify via /v1/models: $($result.Error)"
                Write-Warn2 "The harness may still work if the chat endpoint is valid - try a real request."
            }

            # Clear the key from PowerShell's scope (best-effort; strings are immutable).
            $apiKeyPlain = $null
            if ($apiKeySecure) { $apiKeySecure.Dispose() }
        }
    }

    # --- 6. Report next steps (relative paths, no flag clutter) ------------
    Write-Step "Next steps (run from the repo root)"
    Write-Host ""
    Write-Host "  Start the harness:"
    Write-Host "    .\start_harness_windows.ps1" -ForegroundColor White
    Write-Host ""
    Write-Host "  Once running, smoke-test from another terminal:"
    Write-Host "    curl http://127.0.0.1:$chosenPort/health" -ForegroundColor White
    Write-Host ""
    Write-Host "  The harness listens on 127.0.0.1 by default. To expose it on"
    Write-Host "  all interfaces, set [server].host = `"0.0.0.0`" in harness.toml."
    Write-Host ""

} finally {
    Pop-Location
}
