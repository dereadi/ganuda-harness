//! Chiral validation — no substrate validates itself
//!
//! Carbon watches silicon, silicon watches carbon.
//! Two independent model endpoints process the same request.
//! If responses diverge beyond threshold, flag for review.
//!
//! DERsnTt² — dual-substrate verification where independent LLM
//! instances answer identically, with response deltas analyzed.

use super::CheckResult;
use crate::config::ChiralConfig;

/// Compare two model responses for chiral divergence
pub fn validate(
    primary_response: &str,
    secondary_response: &str,
    config: &ChiralConfig,
) -> CheckResult {
    let divergence = compute_divergence(primary_response, secondary_response);
    let passed = divergence <= config.max_divergence;

    CheckResult {
        check_name: "chiral_validation".to_string(),
        passed,
        severity: if passed { "info" } else { "warning" }.to_string(),
        message: if passed {
            format!(
                "Chiral validation passed (divergence: {:.3}, threshold: {:.3})",
                divergence, config.max_divergence
            )
        } else {
            format!(
                "Chiral divergence detected ({:.3} > {:.3}). Responses from independent substrates disagree significantly.",
                divergence, config.max_divergence
            )
        },
    }
}

/// Simple divergence metric: Jaccard distance on token sets
fn compute_divergence(a: &str, b: &str) -> f64 {
    let tokens_a: std::collections::HashSet<&str> = a.split_whitespace().collect();
    let tokens_b: std::collections::HashSet<&str> = b.split_whitespace().collect();

    if tokens_a.is_empty() && tokens_b.is_empty() {
        return 0.0;
    }

    let intersection = tokens_a.intersection(&tokens_b).count() as f64;
    let union = tokens_a.union(&tokens_b).count() as f64;

    if union == 0.0 {
        return 0.0;
    }

    1.0 - (intersection / union) // Jaccard distance
}
