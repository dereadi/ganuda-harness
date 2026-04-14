//! Mandatory dissent — Coyote / Byzantine fault detection
//!
//! Lamport (1982): you need N processes to tolerate faulty ones.
//! Maudlin (1989): counterfactual structure defines the computation.
//! The adversarial node's EXISTENCE is what makes governance real.
//!
//! In single-response mode: checks that the response acknowledges
//! limitations, risks, or alternatives rather than presenting a
//! single unchallenged viewpoint.
//!
//! In council mode: ensures at least one specialist role dissented.

use super::CheckResult;

/// Check that a response contains some form of self-challenge
pub fn check(response: &serde_json::Value) -> CheckResult {
    let text = extract_text(response);

    // Look for signs of intellectual honesty / self-challenge
    let dissent_markers = [
        "risk", "however", "limitation", "alternative", "downside",
        "concern", "caveat", "trade-off", "tradeoff", "on the other hand",
        "counterargument", "counter-argument", "potential issue",
        "worth noting", "important to consider", "should be aware",
        "may not", "might not", "could fail", "uncertainty",
    ];

    let found: Vec<&&str> = dissent_markers
        .iter()
        .filter(|m| text.to_lowercase().contains(&m.to_lowercase()))
        .collect();

    let has_dissent = !found.is_empty();

    CheckResult {
        check_name: "mandatory_dissent".to_string(),
        passed: has_dissent,
        severity: if has_dissent { "info" } else { "warning" }.to_string(),
        message: if has_dissent {
            format!(
                "Response contains self-challenge ({} dissent markers found)",
                found.len()
            )
        } else {
            "Response presents unchallenged viewpoint. No risks, limitations, or alternatives mentioned. Coyote flag raised.".to_string()
        },
    }
}

/// Check council vote results for mandatory dissent
pub fn check_council_votes(votes: &[(&str, bool)]) -> CheckResult {
    let any_dissent = votes.iter().any(|(_, approved)| !approved);
    let adversary_voted = votes.iter().any(|(role, _)| {
        role.to_lowercase().contains("adversary")
            || role.to_lowercase().contains("coyote")
            || role.to_lowercase().contains("skeptic")
    });

    CheckResult {
        check_name: "council_mandatory_dissent".to_string(),
        passed: any_dissent || adversary_voted,
        severity: if any_dissent { "info" } else { "critical" }.to_string(),
        message: if any_dissent {
            "Council has dissenting vote(s). Byzantine fault tolerance active.".to_string()
        } else if adversary_voted {
            "Adversary role voted but did not dissent. Review for sycophantic drift.".to_string()
        } else {
            "CRITICAL: No dissent in council vote. No adversary role present. Governance compromised.".to_string()
        },
    }
}

fn extract_text(response: &serde_json::Value) -> String {
    response
        .get("choices")
        .and_then(|c| c.get(0))
        .and_then(|c| c.get("message"))
        .and_then(|m| m.get("content"))
        .and_then(|c| c.as_str())
        .unwrap_or("")
        .to_string()
}
