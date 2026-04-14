//! Configuration for the ganuda-harness governance proxy.
//!
//! Loaded from TOML. One config file = one governed endpoint.
//! Model-agnostic: works with any OpenAI-compatible API endpoint.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// Top-level harness configuration
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct HarnessConfig {
    /// Server settings (listen address, port)
    pub server: ServerConfig,

    /// Upstream model endpoint to govern
    pub upstream: UpstreamConfig,

    /// Governance rules
    pub governance: GovernanceConfig,

    /// Audit trail settings
    pub audit: AuditConfig,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ServerConfig {
    /// Address to listen on
    #[serde(default = "default_host")]
    pub host: String,

    /// Port to listen on
    #[serde(default = "default_port")]
    pub port: u16,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct UpstreamConfig {
    /// Model API endpoint URL (e.g., "http://localhost:8000/v1/chat/completions")
    pub url: String,

    /// Optional API key for the upstream
    pub api_key: Option<String>,

    /// Timeout in seconds
    #[serde(default = "default_timeout")]
    pub timeout_secs: u64,

    /// Model name to pass through (optional override)
    pub model: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct GovernanceConfig {
    /// Enable mandatory dissent (Coyote / Byzantine fault detection)
    #[serde(default = "default_true")]
    pub mandatory_dissent: bool,

    /// Enable sycophancy detection
    #[serde(default = "default_true")]
    pub sycophancy_detection: bool,

    /// Enable chiral validation (dual-model cross-check)
    #[serde(default)]
    pub chiral_validation: ChiralConfig,

    /// Design constraints to enforce
    #[serde(default)]
    pub design_constraints: Vec<DesignConstraint>,

    /// Markov blanket boundary declarations
    #[serde(default)]
    pub boundaries: Vec<BoundaryRule>,

    /// Council specialist roles (for multi-query governance)
    #[serde(default)]
    pub council_roles: Vec<CouncilRole>,

    /// Maximum autonomy tier (graduated autonomy, Patent #4)
    #[serde(default = "default_tier")]
    pub autonomy_tier: u8,

    /// Optional external rules file containing design_constraints,
    /// boundaries, and council_roles. Security-critical rules live
    /// separately so the operator-facing config can stay small and
    /// so rule files can be permissioned / audited independently.
    /// Path is resolved relative to the main config file.
    #[serde(default)]
    pub rules_file: Option<String>,
}

/// Contents of an external governance rules file. Same field names as
/// `GovernanceConfig` — entries here are appended to anything defined
/// inline in the main config.
#[derive(Debug, Clone, Default, Deserialize, Serialize)]
pub struct GovernanceRulesFile {
    #[serde(default)]
    pub design_constraints: Vec<DesignConstraint>,

    #[serde(default)]
    pub boundaries: Vec<BoundaryRule>,

    #[serde(default)]
    pub council_roles: Vec<CouncilRole>,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
pub struct ChiralConfig {
    /// Enable chiral validation
    #[serde(default)]
    pub enabled: bool,

    /// Second model endpoint for cross-validation
    pub secondary_url: Option<String>,

    /// Secondary model API key
    pub secondary_api_key: Option<String>,

    /// Maximum acceptable divergence (0.0-1.0)
    #[serde(default = "default_divergence")]
    pub max_divergence: f64,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct DesignConstraint {
    /// Constraint identifier (e.g., "DC-15")
    pub id: String,

    /// Human-readable description
    pub description: String,

    /// Regex patterns that violate this constraint (applied to responses)
    #[serde(default)]
    pub violation_patterns: Vec<String>,

    /// Action on violation: "warn", "block", "flag"
    #[serde(default = "default_action")]
    pub action: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct BoundaryRule {
    /// Boundary name
    pub name: String,

    /// What's inside the boundary
    pub internal: Vec<String>,

    /// What's outside
    pub external: Vec<String>,

    /// Action when boundary is crossed: "warn", "block", "log"
    #[serde(default = "default_action")]
    pub action: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CouncilRole {
    /// Role name (e.g., "Skeptic", "Adversary", "Guardian")
    pub name: String,

    /// System prompt for this role
    pub system_prompt: String,

    /// Is this the mandatory dissenter?
    #[serde(default)]
    pub is_adversary: bool,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct AuditConfig {
    /// Enable audit trail
    #[serde(default = "default_true")]
    pub enabled: bool,

    /// Audit log file path
    #[serde(default = "default_audit_path")]
    pub log_path: String,

    /// Hash algorithm for audit records
    #[serde(default = "default_hash")]
    pub hash_algorithm: String,

    /// Include full request/response in audit (privacy consideration)
    #[serde(default)]
    pub include_payloads: bool,
}

// Defaults
fn default_host() -> String { "0.0.0.0".to_string() }
fn default_port() -> u16 { 9200 }
fn default_timeout() -> u64 { 120 }
fn default_true() -> bool { true }
fn default_tier() -> u8 { 1 }
fn default_divergence() -> f64 { 0.3 }
fn default_action() -> String { "warn".to_string() }
fn default_audit_path() -> String { "./audit.jsonl".to_string() }
fn default_hash() -> String { "sha256".to_string() }

impl HarnessConfig {
    /// Load configuration from a TOML file. If `governance.rules_file` is
    /// set, its contents are loaded and appended to the inline governance
    /// collections. Rules-file path is resolved relative to the main
    /// config file's directory (not CWD), so relocating a deployment
    /// doesn't silently break rule loading.
    pub fn from_file(path: &Path) -> Result<Self, Box<dyn std::error::Error>> {
        let content = std::fs::read_to_string(path)?;
        let mut config: Self = toml::from_str(&content)?;

        if let Some(rules_path_str) = config.governance.rules_file.clone() {
            let rules_path: PathBuf = if Path::new(&rules_path_str).is_absolute() {
                PathBuf::from(&rules_path_str)
            } else {
                path.parent()
                    .map(|p| p.join(&rules_path_str))
                    .unwrap_or_else(|| PathBuf::from(&rules_path_str))
            };

            let rules_content = std::fs::read_to_string(&rules_path).map_err(|e| {
                format!(
                    "Failed to read governance rules file '{}': {}",
                    rules_path.display(),
                    e
                )
            })?;
            let rules: GovernanceRulesFile = toml::from_str(&rules_content).map_err(|e| {
                format!(
                    "Failed to parse governance rules file '{}': {}",
                    rules_path.display(),
                    e
                )
            })?;

            // Warn loudly if the operator has defined rules in both places -
            // merging is "append" but a surprised operator is a governance bug.
            if !config.governance.design_constraints.is_empty()
                && !rules.design_constraints.is_empty()
            {
                tracing::warn!(
                    "design_constraints defined both inline and in {} - appending file entries",
                    rules_path.display()
                );
            }
            if !config.governance.boundaries.is_empty() && !rules.boundaries.is_empty() {
                tracing::warn!(
                    "boundaries defined both inline and in {} - appending file entries",
                    rules_path.display()
                );
            }
            if !config.governance.council_roles.is_empty() && !rules.council_roles.is_empty() {
                tracing::warn!(
                    "council_roles defined both inline and in {} - appending file entries",
                    rules_path.display()
                );
            }

            config
                .governance
                .design_constraints
                .extend(rules.design_constraints);
            config.governance.boundaries.extend(rules.boundaries);
            config.governance.council_roles.extend(rules.council_roles);

            tracing::info!(
                "Loaded governance rules from {}",
                rules_path.display()
            );
        }

        Ok(config)
    }
}
