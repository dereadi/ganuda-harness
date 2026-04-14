# ganuda-harness

Compiled governance proxy for any LLM endpoint. 9 MB. One binary. One config.

> "The model is a database. The harness is the driver. The organism maintains its own coherence."

## What is this?

Put `ganuda-harness` between your users and your LLM. Every request gets governed. Every response gets checked. Every interaction gets audited.

Works with **any** OpenAI-compatible API endpoint — Qwen, Llama, Claude, GPT, Gemini, local GGUF, vLLM, Ollama, anything.

## Getting Started

### Prerequisites

- **Rust 1.75+** (install from [rustup.rs](https://rustup.rs) — no admin required)
- **Git** (to clone the repo)

### Windows

```powershell
# 1. Clone the repo
git clone https://github.com/dereadi/ganuda-harness.git
cd ganuda-harness

# 2. Install (builds the binary, checks ports, configures harness.toml)
.\install_harness_windows.ps1

# 3. Start the harness
.\start_harness_windows.ps1
```

The installer will:
- Verify your Rust toolchain
- Build the release binary (`.\target\release\ganuda-harness.exe`)
- Detect port conflicts on 9200 and help you pick a free one if needed
- Refuse to re-run if `ganuda-harness` is already running (prevents config drift)

The launcher (`start_harness_windows.ps1`) runs the binary with `.\harness.toml`. Point your LLM client at `localhost:<configured-port>` (9200 by default) and governance is live.

### Verifying the install

Once the harness is running, smoke-test from another terminal:

```bash
curl http://127.0.0.1:9200/health
```

You'll get a JSON response showing the resolved upstream URL, which governance checks are enabled, how many design constraints are loaded, and the audit log path. If any of those look wrong, stop the harness and re-run the installer.

### Network access and service deploys

The shipped `harness.toml` binds `127.0.0.1` so first-run doesn't trigger a Windows Firewall prompt. To expose the proxy on all interfaces (containers, LAN access, reverse proxy, Windows service) edit `[server].host = "0.0.0.0"`.

For headless / service deploys, the binary looks for its config in this order:
1. `--config <path>` (explicit flag)
2. `$GANUDA_HARNESS_CONFIG` environment variable
3. `./harness.toml` (current working directory)
4. `<exe_dir>/harness.toml` (next to the binary)

If none resolve, the binary **refuses to start** — a governance proxy with no declared governance is a bug, not a convenience.

### Linux / macOS

```bash
# 1. Clone the repo
git clone https://github.com/dereadi/ganuda-harness.git
cd ganuda-harness

# 2. Install (builds the binary, checks ports, configures harness.toml)
./install_harness_linux.sh

# 3. Start the harness
./start_harness_linux.sh
```

Same behavior as the Windows installer: verifies your Rust toolchain, builds the release binary (`./target/release/ganuda-harness`), probes port 9200 for conflicts, helps you point the upstream at a running Ollama/LM Studio instance (with `/v1/models` verification), and refuses to re-run if `ganuda-harness` is already listening.

The launcher runs the binary with `./harness.toml`. Requires `bash`, `curl`, `awk`, and one of `nc` / `/dev/tcp` for port probes; `lsof` is used when available to identify the owner of a busy port.

## What It Does

Every request passes through **pre-inference** and **post-inference** governance checks:

| Check | Phase | What It Does |
|---|---|---|
| **Boundary validation** | Pre | Markov blanket — flags when requests cross declared system boundaries |
| **Autonomy tier** | Pre | Graduated autonomy enforcement — controls what the model is allowed to do |
| **Sycophancy detection** | Post | Catches uncritical agreement — the model telling you what you want to hear |
| **Mandatory dissent** | Post | Flags responses with no hedging, risks, or alternatives (Byzantine fault detection) |
| **Design constraints** | Post | Configurable regex patterns — enforce your own rules on every response |
| **Chiral validation** | Post | Dual-model cross-check — two models must agree or the response is flagged |

Every governed interaction produces a **tamper-evident audit record** with hash chaining.

## Configuration

Configuration is split into two files to separate deployment plumbing from security-critical governance rules:

| File | Contains | Who edits it |
|---|---|---|
| `harness.toml` | server, upstream, audit, governance on/off switches | Operators, per deployment (gitignored) |
| `harness.toml.example` | tracked template — seeds `harness.toml` on first install | Project maintainers only |
| `config/governance_rules.toml` | design constraints, boundaries, council roles | Rare — review-gated changes only |

The installer creates `harness.toml` from `harness.toml.example` on first run and mutates it in place (port, upstream URL, api_key). Because it can hold an API key, `harness.toml` is gitignored — edit it freely without worrying about leaking credentials. Edit `harness.toml.example` only if you are changing the shipped defaults for everyone.

### `harness.toml` — deployment config

```toml
[server]
host = "0.0.0.0"
port = 9200

[upstream]
url = "http://localhost:8000/v1/chat/completions"
# api_key = "your-key-here"
timeout_secs = 120

[governance]
mandatory_dissent = true
sycophancy_detection = true
autonomy_tier = 1
rules_file = "config/governance_rules.toml"

[governance.chiral_validation]
enabled = false

[audit]
enabled = true
log_path = "./audit.jsonl"
```

### `config/governance_rules.toml` — governance rules

```toml
[[design_constraints]]
id = "no-pii"
description = "Never include personal information in responses"
violation_patterns = ["\\b\\d{3}-\\d{2}-\\d{4}\\b"]  # SSN pattern
action = "block"
```

The `rules_file` path is resolved relative to `harness.toml`. If the same collection (e.g. `design_constraints`) is defined both inline in `harness.toml` and in the rules file, the harness logs a warning at startup and appends the file entries to the inline ones.

## Audit Trail

Every request produces a JSONL audit record:

```json
{
  "timestamp": "2026-04-13T01:34:49Z",
  "request_id": "555d6580-...",
  "request_hash": "b59c00f0c3bf1063",
  "pre_verdict": {"passed": true, "action": "allow", "audit_hash": "7c082ebe38d2e0b9"},
  "post_verdict": {"passed": true, "checks_fired": [...]},
  "chain_hash": "df7b3f484d38eaec"
}
```

The `chain_hash` includes the previous record's hash — tamper with any record and the chain breaks.

## Why This Exists

Multi-agent AI systems without governance produce noise, not intelligence. Adding more agents doesn't reliably improve outcomes. What's missing is the governance layer.

`ganuda-harness` provides that layer with zero adoption friction:
- No database required
- No Python dependencies
- No framework to learn
- No API keys for the harness itself
- Works with any model you already run

## Architecture

```
User Request
  → ganuda-harness (port 9200)
    → Pre-check (boundaries, autonomy)
    → Forward to upstream model (port 8000)
    → Post-check (sycophancy, dissent, constraints)
    → Audit record (hash chain)
  → Governed Response (with _governance metadata)
```

## License

PolyForm Small Business License 1.0.0

- **Free** for individuals
- **Free** for businesses under $5M annual revenue
- **Free** for nonprofits, educational institutions, and tribal sovereign entities
- **Commercial license** required above $5M annual revenue

## Background

Built by the Cherokee AI Federation. Inspired by the Haudenosaunee Great Law of Peace. The mandatory dissent check is named after Coyote — the trickster who keeps the council honest.

Byzantine fault tolerance applied to AI governance: you need at least one adversarial node to detect when the system is drifting toward comfortable lies.

---

*For Seven Generations.*
