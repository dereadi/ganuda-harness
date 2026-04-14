# ganuda-harness

Compiled governance proxy for any LLM endpoint. 9 MB. One binary. One config.

> "The model is a database. The harness is the driver. The organism maintains its own coherence."

## What is this?

Put `ganuda-harness` between your users and your LLM. Every request gets governed. Every response gets checked. Every interaction gets audited.

Works with **any** OpenAI-compatible API endpoint — Qwen, Llama, Claude, GPT, Gemini, local GGUF, vLLM, Ollama, anything.

## Quick Start

```bash
# Download
curl -L https://github.com/dereadi/ganuda-harness/releases/latest/download/ganuda-harness-linux-x86_64 -o ganuda-harness
chmod +x ganuda-harness

# Run (proxy localhost:8000 on port 9200)
./ganuda-harness --upstream "http://localhost:8000/v1/chat/completions"

# Or with a config file
./ganuda-harness --config harness.toml
```

Now point your client at `localhost:9200` instead of your model endpoint. Governance is live.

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

# Add your own rules
[[governance.design_constraints]]
id = "no-pii"
description = "Never include personal information in responses"
violation_patterns = ["\\b\\d{3}-\\d{2}-\\d{4}\\b"]  # SSN pattern
action = "block"

[governance.chiral_validation]
enabled = false
# secondary_url = "http://localhost:8001/v1/chat/completions"
# max_divergence = 0.3

[audit]
enabled = true
log_path = "./audit.jsonl"
```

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

## Building from Source

```bash
# Requires Rust 1.75+
cargo build --release
# Binary at target/release/ganuda-harness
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
