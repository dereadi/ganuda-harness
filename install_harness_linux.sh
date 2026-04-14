#!/usr/bin/env bash
# install_harness_linux.sh
# First-pass Linux/macOS installer for ganuda-harness.
# Run from the repo root:  ./install_harness_linux.sh
#
# Deliberately minimal; grows as the review proceeds. Does NOT modify PATH,
# install Rust, write outside the repo, or require sudo. All paths are
# repo-relative.
#
# Dependencies (should be standard on any dev box):
#   cargo/rustc (rustup recommended), curl, nc, lsof, awk

set -euo pipefail

# --- Colors ------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m';  C_DIM=$'\033[2m';    C_OFF=$'\033[0m'
else
    C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''; C_DIM=''; C_OFF=''
fi
step()  { printf '%s==> %s%s\n' "$C_CYAN"  "$1" "$C_OFF"; }
ok()    { printf '%s    %s%s\n' "$C_GREEN" "$1" "$C_OFF"; }
warn()  { printf '%s    %s%s\n' "$C_YELLOW" "$1" "$C_OFF"; }
err()   { printf '%s    %s%s\n' "$C_RED"   "$1" "$C_OFF"; }

# --- Arg parsing -------------------------------------------------------------
SKIP_BUILD=0
DEBUG_BUILD=0
usage() {
    cat <<EOF
Usage: $0 [options]
  --skip-build    Skip 'cargo build' (useful when iterating on this script)
  --debug         Build a debug binary instead of release
  -h, --help      Show this help
EOF
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-build) SKIP_BUILD=1; shift ;;
        --debug)      DEBUG_BUILD=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) err "Unknown arg: $1"; usage; exit 1 ;;
    esac
done

# --- Move into repo root (relative paths only from here on) ------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# --- Helpers -----------------------------------------------------------------

# probe_port HOST PORT  -> exit 0 if something accepts, 1 otherwise
probe_port() {
    local host=$1 port=$2
    if command -v nc >/dev/null 2>&1; then
        nc -z -w 1 "$host" "$port" >/dev/null 2>&1
        return $?
    fi
    # Fallback: raw bash /dev/tcp (may hang on filtered ports; no timeout)
    (exec 3<>"/dev/tcp/$host/$port") >/dev/null 2>&1
    local rc=$?
    exec 3<&- 2>/dev/null || true
    return $rc
}

# port_owner_pid PORT  -> PID holding the LISTEN on that port, or empty
port_owner_pid() {
    local port=$1
    command -v lsof >/dev/null 2>&1 || return 0
    lsof -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null | head -1
}

# port_owner_name PID  -> process name
port_owner_name() {
    local pid=$1
    [[ -z "$pid" ]] && return 0
    ps -o comm= -p "$pid" 2>/dev/null | awk '{print $1}'
}

# find_free_port START  -> first free port >= START (up to START+50)
find_free_port() {
    local start=$1 p
    for ((p=start; p<start+50; p++)); do
        if ! probe_port 127.0.0.1 "$p"; then
            echo "$p"; return 0
        fi
    done
    return 1
}

# --- harness.toml getters/setters (awk-based, portable GNU+BSD) -------------

get_harness_port() {
    awk '
        /^\[server\]/ { s=1; next }
        /^\[/ { s=0 }
        s && /^[[:space:]]*port[[:space:]]*=[[:space:]]*[0-9]+/ {
            match($0, /[0-9]+/); print substr($0, RSTART, RLENGTH); exit
        }
    ' "$1"
}

set_harness_port() {
    local file=$1 newport=$2
    awk -v np="$newport" '
        BEGIN { s=0; done=0 }
        /^\[server\]/ { s=1; print; next }
        /^\[/ && !/^\[server\]/ { s=0 }
        s && !done && /^[[:space:]]*port[[:space:]]*=[[:space:]]*[0-9]+/ {
            sub(/[0-9]+/, np); done=1
        }
        { print }
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}

get_harness_upstream_url() {
    awk '
        /^\[upstream\]/ { s=1; next }
        /^\[/ { s=0 }
        s && /^[[:space:]]*url[[:space:]]*=[[:space:]]*"/ {
            match($0, /"[^"]*"/); v=substr($0, RSTART+1, RLENGTH-2); print v; exit
        }
    ' "$1"
}

set_harness_upstream_url() {
    local file=$1 newurl=$2
    awk -v nu="$newurl" '
        BEGIN { s=0; done=0 }
        /^\[upstream\]/ { s=1; print; next }
        /^\[/ && !/^\[upstream\]/ { s=0 }
        s && !done && /^[[:space:]]*url[[:space:]]*=[[:space:]]*"/ {
            print "url = \"" nu "\""; done=1; next
        }
        { print }
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}

# Rewrites (or re-comments) the api_key line under [upstream].
# Empty newkey restores "# api_key = \"your-key-here\"".
set_harness_api_key() {
    local file=$1 newkey=$2
    awk -v nk="$newkey" '
        BEGIN { s=0; done=0 }
        /^\[upstream\]/ { s=1; print; next }
        /^\[/ && !/^\[upstream\]/ { s=0 }
        s && !done && /^[[:space:]]*#?[[:space:]]*api_key[[:space:]]*=/ {
            if (nk == "") print "# api_key = \"your-key-here\""
            else          print "api_key = \"" nk "\""
            done=1; next
        }
        { print }
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}

# --- Upstream /v1/models verification ---------------------------------------

# test_upstream_models BASE_URL API_KEY
# Prints one of:   ok:<count>   empty   error:<msg>
test_upstream_models() {
    local base=$1 key=$2
    local probe="${base%/}"
    probe="${probe%/chat/completions}"
    local url="${probe}/models"
    local auth=()
    [[ -n "$key" ]] && auth=(-H "Authorization: Bearer $key")
    local resp
    if ! resp=$(curl -fsS --max-time 5 "${auth[@]}" "$url" 2>&1); then
        echo "error:$resp"; return 0
    fi
    # Count entries in .data if jq is available; otherwise best-effort grep.
    local count=0
    if command -v jq >/dev/null 2>&1; then
        count=$(echo "$resp" | jq '.data | length' 2>/dev/null || echo 0)
    else
        count=$(echo "$resp" | grep -oE '"id"[[:space:]]*:' | wc -l | tr -d ' ')
    fi
    if [[ "$count" -gt 0 ]]; then echo "ok:$count"; else echo "empty"; fi
}

# =============================================================================
# 0. Sanity-check repo layout
# =============================================================================
step "Checking repo layout"
if [[ ! -f Cargo.toml ]]; then
    err "Cargo.toml not found next to this script."
    err "install_harness_linux.sh must live in the ganuda-harness repo root."
    exit 1
fi
# Seed harness.toml from template on first run. harness.toml is gitignored
# and mutated in place (port, upstream URL, api_key); the tracked template
# lives at harness.toml.example.
if [[ ! -f harness.toml ]]; then
    if [[ ! -f harness.toml.example ]]; then
        err "Neither harness.toml nor harness.toml.example found."
        err "Cannot seed operator config. Check the repo state and try again."
        exit 1
    fi
    cp harness.toml.example harness.toml
    ok "Created harness.toml from harness.toml.example (first run)."
else
    ok "Found Cargo.toml and harness.toml"
fi

# =============================================================================
# 1. Early abort: is ganuda-harness already running?
# =============================================================================
step "Checking whether ganuda-harness is already running"
early_port=$( { [[ -f harness.toml ]] && get_harness_port harness.toml; } || true )
[[ -z "${early_port:-}" ]] && early_port=9200

if probe_port 127.0.0.1 "$early_port"; then
    pid=$(port_owner_pid "$early_port" || true)
    name=$(port_owner_name "$pid" || true)
    if [[ "$name" == "ganuda-harness" ]]; then
        warn "ganuda-harness is already running on port $early_port (PID $pid)."
        warn "Stop it before re-running the installer:"
        warn "    kill $pid"
        exit 1
    fi
fi
ok "No existing ganuda-harness process detected."

# =============================================================================
# 2. Toolchain check
# =============================================================================
step "Checking for Rust toolchain"
if ! command -v cargo >/dev/null 2>&1; then
    err "cargo not found on PATH."
    err "Install Rust from https://rustup.rs and re-run this script."
    err "(No sudo required; rustup installs per-user.)"
    exit 1
fi
rustc_version=$(rustc --version 2>/dev/null || true)
ok "rustc: $rustc_version"
ok "cargo: $(cargo --version)"

# MSRV warn (Cargo.toml pins rust-version = "1.75")
if [[ "$rustc_version" =~ rustc\ ([0-9]+)\.([0-9]+)\. ]]; then
    major=${BASH_REMATCH[1]}; minor=${BASH_REMATCH[2]}
    if (( major < 1 || (major == 1 && minor < 75) )); then
        warn "Detected rustc $major.$minor - Cargo.toml requires >= 1.75."
        warn "Run: rustup update stable"
    fi
fi

# =============================================================================
# 3. Build
# =============================================================================
if [[ "$SKIP_BUILD" -eq 1 ]]; then
    step "Skipping build (--skip-build)"
else
    if [[ "$DEBUG_BUILD" -eq 1 ]]; then
        step "Building ganuda-harness (debug profile)"
        cargo build
    else
        step "Building ganuda-harness (release profile)"
        cargo build --release
    fi
    ok "Build complete"
fi

# =============================================================================
# 4. Locate binary
# =============================================================================
if [[ "$DEBUG_BUILD" -eq 1 ]]; then
    rel_bin="./target/debug/ganuda-harness"
else
    rel_bin="./target/release/ganuda-harness"
fi
if [[ ! -x "$rel_bin" ]]; then
    err "Expected binary not found (or not executable) at: $rel_bin"
    exit 1
fi
bin_size=$(du -h "$rel_bin" | awk '{print $1}')
step "Binary ready"
ok "Path:  $rel_bin"
ok "Size:  $bin_size"

# =============================================================================
# 5. Port conflict check
# =============================================================================
step "Checking port availability"
config_present=0
[[ -f harness.toml ]] && config_present=1
configured_port=$( { [[ "$config_present" -eq 1 ]] && get_harness_port harness.toml; } || true )
[[ -z "${configured_port:-}" ]] && configured_port=9200

chosen_port=$configured_port
if probe_port 127.0.0.1 "$configured_port"; then
    pid=$(port_owner_pid "$configured_port" || true)
    name=$(port_owner_name "$pid" || true)
    if [[ -n "$name" && -n "$pid" ]]; then
        warn "Port $configured_port is held by $name (PID $pid)."
    else
        warn "Port $configured_port is already in use on this machine."
    fi
    warn "(Heads-up: 9200 is also Elasticsearch's default port.)"
    echo ""
    echo "  How would you like to handle this?"
    echo "    [A] Pick a free port automatically and update harness.toml  (recommended)"
    echo "    [B] I'll enter a port number, update harness.toml for me"
    echo "    [S] Skip - leave harness.toml alone, I'll deal with it later"
    echo ""
    read -rp "  Choice [A/B/S] (default A): " answer
    answer=${answer:-A}
    answer=$(echo "$answer" | tr '[:lower:]' '[:upper:]')

    case "$answer" in
        A)
            new_p=$(find_free_port $((configured_port + 1)) || true)
            if [[ -z "$new_p" ]]; then
                err "Could not find a free port in the range $((configured_port+1))..$((configured_port+50))."
                exit 1
            fi
            chosen_port=$new_p
            if [[ "$config_present" -eq 1 ]]; then
                set_harness_port harness.toml "$chosen_port"
                ok "Selected free port $chosen_port; harness.toml updated."
            else
                warn "Selected free port $chosen_port, but harness.toml is missing - nothing to update."
            fi
            ;;
        B)
            while true; do
                read -rp "  Enter a port number (1024-65535): " entered
                if ! [[ "$entered" =~ ^[0-9]+$ ]]; then warn "Not a number. Try again."; continue; fi
                if (( entered < 1024 || entered > 65535 ));   then warn "Out of range. Use 1024-65535."; continue; fi
                if probe_port 127.0.0.1 "$entered";           then warn "Port $entered is also in use. Pick another."; continue; fi
                chosen_port=$entered
                break
            done
            if [[ "$config_present" -eq 1 ]]; then
                set_harness_port harness.toml "$chosen_port"
                ok "Port $chosen_port is free; harness.toml updated."
            else
                warn "Port $chosen_port is free, but harness.toml is missing - nothing to update."
            fi
            ;;
        *)
            warn "Skipping. harness.toml still says port = $configured_port, which is currently in use."
            warn "Resolve the conflict before starting the harness."
            ;;
    esac
else
    ok "Port $configured_port is available."
fi

# =============================================================================
# 6. Upstream LLM endpoint
# =============================================================================
step "Configuring upstream LLM endpoint"
if [[ ! -f harness.toml ]]; then
    warn "harness.toml not found - skipping upstream configuration."
else
    current_upstream=$(get_harness_upstream_url harness.toml || true)
    ok "Currently set to: $current_upstream"
    echo ""

    read -rp "  Where is your LLM running? (hostname or IP, default: localhost): " llm_host
    llm_host=${llm_host:-localhost}

    echo "  Scanning $llm_host for known OpenAI-compatible endpoints..."
    ollama_port=11434
    lmstudio_port=1234
    ollama_up=0; lmstudio_up=0
    probe_port "$llm_host" "$ollama_port"   && ollama_up=1   || true
    probe_port "$llm_host" "$lmstudio_port" && lmstudio_up=1 || true
    if [[ "$ollama_up"   -eq 1 ]]; then ok   "    Ollama   ($ollama_port): responding";   else warn "    Ollama   ($ollama_port): not responding"; fi
    if [[ "$lmstudio_up" -eq 1 ]]; then ok   "    LMStudio ($lmstudio_port):  responding"; else warn "    LMStudio ($lmstudio_port):  not responding"; fi
    echo ""

    # Build menu dynamically. Arrays: options_key, options_kind, options_port, options_label
    options_key=(); options_kind=(); options_port=(); options_label=()
    next_key=1
    if [[ "$ollama_up" -eq 1 ]]; then
        options_key+=("$next_key"); options_kind+=("detected")
        options_port+=("$ollama_port")
        options_label+=("Use Ollama at http://${llm_host}:${ollama_port}/v1/chat/completions")
        next_key=$((next_key + 1))
    fi
    if [[ "$lmstudio_up" -eq 1 ]]; then
        options_key+=("$next_key"); options_kind+=("detected")
        options_port+=("$lmstudio_port")
        options_label+=("Use LMStudio at http://${llm_host}:${lmstudio_port}/v1/chat/completions")
        next_key=$((next_key + 1))
    fi
    options_key+=("$next_key"); options_kind+=("manual"); options_port+=("0")
    options_label+=("Enter a different port on ${llm_host}")
    options_key+=("S");         options_kind+=("skip");   options_port+=("0")
    options_label+=("Skip - leave harness.toml upstream unchanged")

    for i in "${!options_key[@]}"; do
        echo "    [${options_key[$i]}] ${options_label[$i]}"
    done
    echo ""

    default_key=${options_key[0]}
    read -rp "  Choice (default: $default_key): " answer
    answer=${answer:-$default_key}
    answer=$(echo "$answer" | tr '[:lower:]' '[:upper:]')

    selected_idx=-1
    for i in "${!options_key[@]}"; do
        if [[ "$(echo "${options_key[$i]}" | tr '[:lower:]' '[:upper:]')" == "$answer" ]]; then
            selected_idx=$i; break
        fi
    done

    chosen_url=""
    if [[ "$selected_idx" -lt 0 ]]; then
        warn "Unrecognized choice - skipping upstream configuration."
    else
        kind=${options_kind[$selected_idx]}
        case "$kind" in
            skip)
                warn "Upstream unchanged: $current_upstream"
                ;;
            detected)
                chosen_url="http://${llm_host}:${options_port[$selected_idx]}/v1/chat/completions"
                ;;
            manual)
                while true; do
                    read -rp "  Enter port on ${llm_host} (1024-65535): " entered
                    if ! [[ "$entered" =~ ^[0-9]+$ ]]; then warn "Not a number. Try again."; continue; fi
                    if (( entered < 1024 || entered > 65535 )); then warn "Out of range."; continue; fi
                    if ! probe_port "$llm_host" "$entered"; then
                        read -rp "  Port $entered at $llm_host is not responding. Use anyway? (y/N): " cont
                        cont=$(echo "${cont:-N}" | tr '[:lower:]' '[:upper:]')
                        [[ "$cont" != "Y" ]] && continue
                    fi
                    chosen_url="http://${llm_host}:${entered}/v1/chat/completions"
                    break
                done
                ;;
        esac
    fi

    if [[ -n "$chosen_url" ]]; then
        # --- API key prompt ------------------------------------------------
        echo ""
        read -rp "  Does this endpoint require an API key? (y/N): " needs_key
        needs_key=$(echo "${needs_key:-N}" | tr '[:lower:]' '[:upper:]')
        api_key=""
        if [[ "$needs_key" == "Y" ]]; then
            read -rsp "  Paste API key (input hidden): " api_key
            echo ""
            if [[ -z "$api_key" ]]; then
                warn "Empty key - treating as no key."
            fi
        fi

        # --- Write URL + api_key together ----------------------------------
        set_harness_upstream_url harness.toml "$chosen_url"
        set_harness_api_key      harness.toml "$api_key"
        ok "Upstream set to: $chosen_url"
        if [[ -n "$api_key" ]]; then
            ok "API key recorded in harness.toml."
        else
            ok "No API key set (harness.toml line left commented)."
        fi

        # --- Verify via /v1/models -----------------------------------------
        step "Verifying upstream with GET /v1/models"
        base_url=${chosen_url%/chat/completions}
        result=$(test_upstream_models "$base_url" "$api_key" || true)
        case "$result" in
            ok:*)
                count=${result#ok:}
                ok "OpenAI-compatible endpoint confirmed. Models advertised: $count"
                ;;
            empty)
                warn "Endpoint responded but advertised 0 models - may need a model loaded."
                ;;
            error:*)
                warn "Could not verify via /v1/models: ${result#error:}"
                warn "The harness may still work if the chat endpoint is valid - try a real request."
                ;;
        esac

        # Best-effort: scrub the key from the shell's memory.
        api_key=""
        unset api_key
    fi
fi

# =============================================================================
# 7. Next steps
# =============================================================================
step "Next steps (run from the repo root)"
echo ""
echo "  Start the harness:"
printf '    %s./start_harness_linux.sh%s\n' "$C_DIM" "$C_OFF"
echo ""
echo "  Once running, smoke-test from another terminal:"
printf '    %scurl http://127.0.0.1:%s/health%s\n' "$C_DIM" "$chosen_port" "$C_OFF"
echo ""
echo "  The harness listens on 127.0.0.1 by default. To expose it on"
echo "  all interfaces, set [server].host = \"0.0.0.0\" in harness.toml."
echo ""
