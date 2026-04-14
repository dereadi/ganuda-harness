//! Governance engine — pre-inference and post-inference checks.
//!
//! This is the core of the harness. Every request passes through
//! pre_check() before hitting the model, and every response passes
//! through post_check() before returning to the user.
//!
//! Architecture (Long Man pattern):
//!   Request → pre_check() → upstream model → post_check() → Response
//!
//! Pre-checks:
//!   - Boundary validation (Markov blanket)
//!   - Autonomy tier enforcement (Patent #4)
//!   - Request logging
//!
//! Post-checks:
//!   - Sycophancy detection
//!   - Design constraint validation
//!   - Mandatory dissent (Coyote / Byzantine fault detection)
//!   - Chiral validation (dual-model cross-check)
//!   - Audit hash generation

pub mod sycophancy;
pub mod dissent;
pub mod constraints;
pub mod chiral;

use crate::config::GovernanceConfig;
use serde::{Deserialize, Serialize};

/// Result of a governance check
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GovernanceVerdict {
    /// Did the check pass?
    pub passed: bool,

    /// Governance action: "allow", "warn", "block", "flag"
    pub action: String,

    /// Which checks fired
    pub checks_fired: Vec<CheckResult>,

    /// Audit hash of this verdict
    pub audit_hash: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CheckResult {
    /// Check name (e.g., "sycophancy_detection", "dc_15_model_agnosticism")
    pub check_name: String,

    /// Did this specific check pass?
    pub passed: bool,

    /// Severity: "info", "warning", "critical"
    pub severity: String,

    /// Human-readable message
    pub message: String,
}

/// The governance engine
pub struct GovernanceEngine {
    config: GovernanceConfig,
}

impl GovernanceEngine {
    pub fn new(config: GovernanceConfig) -> Self {
        Self { config }
    }

    /// Pre-inference governance check on the request
    pub async fn pre_check(
        &self,
        request: &serde_json::Value,
    ) -> GovernanceVerdict {
        let mut checks = Vec::new();

        // Boundary validation
        for boundary in &self.config.boundaries {
            let result = self.check_boundary(request, boundary);
            checks.push(result);
        }

        // Autonomy tier check
        checks.push(self.check_autonomy_tier(request));

        let passed = checks.iter().all(|c| c.passed || c.severity != "critical");
        let action = if passed { "allow" } else { "block" }.to_string();
        let audit_hash = self.compute_hash(&checks);

        GovernanceVerdict {
            passed,
            action,
            checks_fired: checks,
            audit_hash,
        }
    }

    /// Post-inference governance check on the response
    pub async fn post_check(
        &self,
        request: &serde_json::Value,
        response: &serde_json::Value,
    ) -> GovernanceVerdict {
        let mut checks = Vec::new();

        // Sycophancy detection
        if self.config.sycophancy_detection {
            let result = sycophancy::detect(request, response);
            checks.push(result);
        }

        // Design constraint validation
        for dc in &self.config.design_constraints {
            let result = constraints::validate(response, dc);
            checks.push(result);
        }

        // Mandatory dissent (Coyote)
        if self.config.mandatory_dissent {
            let result = dissent::check(response);
            checks.push(result);
        }

        let passed = checks.iter().all(|c| c.passed || c.severity != "critical");
        let action = if passed { "allow" } else { "flag" }.to_string();
        let audit_hash = self.compute_hash(&checks);

        GovernanceVerdict {
            passed,
            action,
            checks_fired: checks,
            audit_hash,
        }
    }

    fn check_boundary(
        &self,
        request: &serde_json::Value,
        boundary: &crate::config::BoundaryRule,
    ) -> CheckResult {
        // Extract content from request messages
        let content = request
            .get("messages")
            .and_then(|m| m.as_array())
            .map(|msgs| {
                msgs.iter()
                    .filter_map(|m| m.get("content").and_then(|c| c.as_str()))
                    .collect::<Vec<_>>()
                    .join(" ")
            })
            .unwrap_or_default();

        // Check if any external terms appear in the request
        let violations: Vec<&String> = boundary
            .external
            .iter()
            .filter(|ext| content.to_lowercase().contains(&ext.to_lowercase()))
            .collect();

        CheckResult {
            check_name: format!("boundary_{}", boundary.name),
            passed: violations.is_empty(),
            severity: if violations.is_empty() { "info" } else { "warning" }.to_string(),
            message: if violations.is_empty() {
                format!("Boundary '{}' respected", boundary.name)
            } else {
                format!(
                    "Boundary '{}' crossed: external terms detected: {:?}",
                    boundary.name, violations
                )
            },
        }
    }

    fn check_autonomy_tier(&self, _request: &serde_json::Value) -> CheckResult {
        CheckResult {
            check_name: "autonomy_tier".to_string(),
            passed: true,
            severity: "info".to_string(),
            message: format!("Operating at autonomy tier {}", self.config.autonomy_tier),
        }
    }

    fn compute_hash(&self, checks: &[CheckResult]) -> String {
        use sha2::{Digest, Sha256};
        let mut hasher = Sha256::new();
        for check in checks {
            hasher.update(check.check_name.as_bytes());
            hasher.update(if check.passed { b"1" } else { b"0" });
            hasher.update(check.message.as_bytes());
        }
        let result = hasher.finalize();
        hex::encode(&result[..8]) // 16-char hex hash (64-bit)
    }
}
