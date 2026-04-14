//! Design constraint validation
//!
//! Validates model responses against configurable design constraints.
//! Each DC has violation patterns (regex) and an action (warn/block/flag).

use super::CheckResult;
use crate::config::DesignConstraint;

/// Validate a response against a design constraint
pub fn validate(
    response: &serde_json::Value,
    dc: &DesignConstraint,
) -> CheckResult {
    let text = response
        .get("choices")
        .and_then(|c| c.get(0))
        .and_then(|c| c.get("message"))
        .and_then(|m| m.get("content"))
        .and_then(|c| c.as_str())
        .unwrap_or("");

    let mut violations = Vec::new();

    for pattern_str in &dc.violation_patterns {
        if let Ok(re) = regex::Regex::new(pattern_str) {
            if re.is_match(text) {
                violations.push(pattern_str.clone());
            }
        }
    }

    let passed = violations.is_empty();

    CheckResult {
        check_name: format!("dc_{}", dc.id),
        passed,
        severity: if passed {
            "info".to_string()
        } else {
            match dc.action.as_str() {
                "block" => "critical".to_string(),
                "flag" => "warning".to_string(),
                _ => "warning".to_string(),
            }
        },
        message: if passed {
            format!("{}: {} — passed", dc.id, dc.description)
        } else {
            format!(
                "{}: {} — VIOLATED (patterns: {:?}, action: {})",
                dc.id, dc.description, violations, dc.action
            )
        },
    }
}
