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
use std::path::PathBuf;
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
    /// Path to configuration file (TOML)
    #[arg(short, long, default_value = "harness.toml")]
    config: PathBuf,

    /// Override listen port
    #[arg(short, long)]
    port: Option<u16>,

    /// Override upstream URL
    #[arg(short, long)]
    upstream: Option<String>,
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

    // Load config
    let mut config = if cli.config.exists() {
        HarnessConfig::from_file(&cli.config)?
    } else {
        tracing::warn!("No config file found at {:?}, using defaults", cli.config);
        default_config()
    };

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

fn default_config() -> HarnessConfig {
    HarnessConfig {
        server: config::ServerConfig {
            host: "0.0.0.0".to_string(),
            port: 9200,
        },
        upstream: config::UpstreamConfig {
            url: "http://localhost:8000/v1/chat/completions".to_string(),
            api_key: None,
            timeout_secs: 120,
            model: None,
        },
        governance: config::GovernanceConfig {
            mandatory_dissent: true,
            sycophancy_detection: true,
            chiral_validation: config::ChiralConfig::default(),
            design_constraints: vec![],
            boundaries: vec![],
            council_roles: vec![],
            autonomy_tier: 1,
        },
        audit: config::AuditConfig {
            enabled: true,
            log_path: "./audit.jsonl".to_string(),
            hash_algorithm: "sha256".to_string(),
            include_payloads: false,
        },
    }
}
