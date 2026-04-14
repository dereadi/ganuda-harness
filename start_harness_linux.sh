#!/usr/bin/env bash
# start_harness_linux.sh
# One-command launcher for ganuda-harness on Linux / macOS.
# Run from the repo root:  ./start_harness_linux.sh
#
# All paths are repo-relative. No sudo required.

set -euo pipefail

# --- Colors ------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m';  C_DIM=$'\033[2m';    C_OFF=$'\033[0m'
else
    C_CYAN=''; C_GREEN=''; C_YELLOW=''; C_RED=''; C_DIM=''; C_OFF=''
fi
step() { printf '%s==> %s%s\n' "$C_CYAN"  "$1" "$C_OFF"; }
ok()   { printf '%s    %s%s\n' "$C_GREEN" "$1" "$C_OFF"; }
warn() { printf '%s    %s%s\n' "$C_YELLOW" "$1" "$C_OFF"; }
err()  { printf '%s    %s%s\n' "$C_RED"   "$1" "$C_OFF"; }

# --- Move into repo root -----------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# --- Sanity-check repo layout ------------------------------------------------
if [[ ! -f Cargo.toml ]]; then
    err "Cargo.toml not found next to this script."
    err "start_harness_linux.sh must live in the ganuda-harness repo root."
    exit 1
fi

rel_bin="./target/release/ganuda-harness"
rel_config="./harness.toml"

# --- Verify binary exists ----------------------------------------------------
if [[ ! -x "$rel_bin" ]]; then
    err "Binary not found at $rel_bin"
    err "Run ./install_harness_linux.sh first to build it."
    exit 1
fi

# --- Verify harness.toml exists ---------------------------------------------
if [[ ! -f "$rel_config" ]]; then
    err "Config not found at $rel_config"
    err "harness.toml is gitignored and created by the installer."
    err "Run ./install_harness_linux.sh first."
    exit 1
fi

# --- Read host/port for the smoke-test hint ---------------------------------
host_shown=$(awk '
    /^\[server\]/ { s=1; next }
    /^\[/ { s=0 }
    s && /^[[:space:]]*host[[:space:]]*=[[:space:]]*"/ {
        match($0, /"[^"]*"/); print substr($0, RSTART+1, RLENGTH-2); exit
    }' "$rel_config")
port_shown=$(awk '
    /^\[server\]/ { s=1; next }
    /^\[/ { s=0 }
    s && /^[[:space:]]*port[[:space:]]*=[[:space:]]*[0-9]+/ {
        match($0, /[0-9]+/); print substr($0, RSTART, RLENGTH); exit
    }' "$rel_config")
host_shown=${host_shown:-127.0.0.1}
port_shown=${port_shown:-9200}
# If bound to 0.0.0.0, tell the user to curl loopback.
if [[ "$host_shown" == "0.0.0.0" ]]; then curl_host="127.0.0.1"; else curl_host="$host_shown"; fi

# --- Launch ------------------------------------------------------------------
step "Starting ganuda-harness"
ok "Binary: $rel_bin"
ok "Config: $rel_config"
echo ""
echo "  Smoke-test from another terminal once it's listening:"
printf '    %scurl http://%s:%s/health%s\n' "$C_DIM" "$curl_host" "$port_shown" "$C_OFF"
echo ""

exec "$rel_bin" --config "$rel_config"
