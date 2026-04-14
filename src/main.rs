//! ganuda-harness — Compiled governance proxy for any LLM endpoint.
//!
//! One binary. One config file. Governance for any model.
//!
//! Architecture:
//!   User → ganuda-harness (pre-check) → Model → ganuda-harness (post-check) → User
//!
//! Features:
//!   - Sycophancy detection (Patent #2)
//!   - Mandatory dissent / Byzantine fault detection (Lamport/Coyote)
//!   - Design constraint enforcement
//!   - Chiral validation (dual-model cross-check)
//!   - Markov blanket boundary enforcement
//!   - Graduated autonomy tiers (Patent #4)
//!   - Tamper-evident audit trail (hash chain)
//!
//! Model-agnostic (DC-15): works with any OpenAI-compatible API endpoint.
//! For Seven Generations — Cherokee AI Federation.

mod audit;
mod config;
mod governance;
mod proxy;

use clap::Parser;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use config::HarnessConfig;
use governance::GovernanceEngine;
use audit::AuditTrail;
use proxy::{AppState, build_router};

#[derive(Parser, Debug)]
#[command(name = "ganuda-harness")]
#[command(about = "Compiled governance proxy for any LLM endpoint")]
#[command(version)]
struct Cli {
    /// Path to configuration file (TOML). If omitted, harness.toml is
    /// searched for in: $GANUDA_HARNESS_CONFIG, current directory, then
    /// the directory containing the binary.
    #[arg(short, long)]
    config: Option<PathBuf>,

    /// Override listen port
    #[arg(short, long)]
    port: Option<u16>,

    /// Override upstream URL
    #[arg(short, long)]
    upstream: Option<String>,
}

/// Resolve the configuration file path using a documented discovery chain.
/// Returns the first existing path, or an error listing every path tried.
fn resolve_config_path(cli_config: Option<PathBuf>) -> Result<PathBuf, String> {
    let mut attempts: Vec<PathBuf> = Vec::new();

    // 1. Explicit --config wins. If set but missing, error immediately -
    //    don't silently fall through to discovery.
    if let Some(p) = cli_config {
        if p.exists() {
            return Ok(p);
        }
        return Err(format!(
            "Configuration file not found at --config path: {}",
            p.display()
        ));
    }

    // 2. GANUDA_HARNESS_CONFIG env var. Same rule: if set but missing, error.
    if let Ok(env_path) = std::env::var("GANUDA_HARNESS_CONFIG") {
        let p = PathBuf::from(&env_path);
        if p.exists() {
            return Ok(p);
        }
        return Err(format!(
            "GANUDA_HARNESS_CONFIG points to missing file: {}",
            p.display()
        ));
    }

    // 3. ./harness.toml (CWD)
    let cwd_candidate = PathBuf::from("harness.toml");
    if cwd_candidate.exists() {
        return Ok(cwd_candidate);
    }
    attempts.push(cwd_candidate);

    // 4. <exe_dir>/harness.toml
    if let Ok(exe_path) = std::env::current_exe() {
        if let Some(exe_dir) = exe_path.parent() {
            let exe_candidate = exe_dir.join("harness.toml");
            if exe_candidate.exists() {
                return Ok(exe_candidate);
            }
            attempts.push(exe_candidate);
        }
    }

    Err(format!(
        "No configuration file found. Searched:\n  - $GANUDA_HARNESS_CONFIG (unset)\n{}\nPass --config <path> or set GANUDA_HARNESS_CONFIG.",
        attempts
            .iter()
            .map(|p| format!("  - {}", p.display()))
            .collect::<Vec<_>>()
            .join("\n")
    ))
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Initialize tracing
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .with_target(false)
        .init();

    let cli = Cli::parse();

    // Resolve the config file. No silent fallback: a governance proxy with
    // no declared governance is a bug, not a convenience.
    let config_path = match resolve_config_path(cli.config.clone()) {
        Ok(p) => p,
        Err(msg) => {
            tracing::error!("{}", msg);
            eprintln!("{}", msg);
            std::process::exit(1);
        }
    };

    // Canonicalize so log output shows the absolute path we actually loaded.
    let config_path = config_path
        .canonicalize()
        .unwrap_or_else(|_| config_path.clone());
    tracing::info!("Loading config from {}", config_path.display());

    let mut config = HarnessConfig::from_file(&config_path)?;

    // Resolve audit.log_path relative to the config file's directory unless
    // it's already absolute. Otherwise, service deploys write audit records
    // to whatever CWD the service manager happened to use.
    if !Path::new(&config.audit.log_path).is_absolute() {
        if let Some(config_dir) = config_path.parent() {
            let resolved = config_dir.join(&config.audit.log_path);
            config.audit.log_path = resolved.to_string_lossy().into_owned();
        }
    }

    // Apply CLI overrides
    if let Some(port) = cli.port {
        config.server.port = port;
    }
    if let Some(ref upstream) = cli.upstream {
        config.upstream.url = upstream.clone();
    }

    let listen_addr = format!("{}:{}", config.server.host, config.server.port);

    tracing::info!(
        listen = %listen_addr,
        upstream = %config.upstream.url,
        sycophancy = config.governance.sycophancy_detection,
        dissent = config.governance.mandatory_dissent,
        chiral = config.governance.chiral_validation.enabled,
        audit = config.audit.enabled,
        "Starting ganuda-harness governance proxy"
    );

    // Build application state
    let state = Arc::new(AppState {
        governance: GovernanceEngine::new(config.governance.clone()),
        audit: AuditTrail::new(
            config.audit.log_path.clone(),
            config.audit.include_payloads,
        ),
        http_client: reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(config.upstream.timeout_secs))
            .build()?,
        config,
    });

    let app = build_router(state);

    let listener = tokio::net::TcpListener::bind(&listen_addr).await?;
    tracing::info!("ganuda-harness listening on {}", listen_addr);

    axum::serve(listener, app).await?;

    Ok(())
}

