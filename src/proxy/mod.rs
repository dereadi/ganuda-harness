//! HTTP proxy — sits between user and model endpoint.
//!
//! Long Man pattern:
//!   User → [pre_check] → Upstream Model → [post_check] → User
//!
//! OpenAI-compatible API passthrough with governance interception.

use axum::{
    extract::State,
    http::StatusCode,
    response::Json,
    routing::{get, post},
    Router,
};
use reqwest::Client;
use std::sync::Arc;
use std::time::Instant;
use uuid::Uuid;

use crate::audit::AuditTrail;
use crate::config::HarnessConfig;
use crate::governance::GovernanceEngine;

/// Shared application state
pub struct AppState {
    pub config: HarnessConfig,
    pub governance: GovernanceEngine,
    pub audit: AuditTrail,
    pub http_client: Client,
}

/// Build the axum router
pub fn build_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/v1/chat/completions", post(chat_completions))
        .route("/health", get(health))
        .with_state(state)
}

/// Health check endpoint. Intentionally verbose so operators can curl it
/// and confirm they're looking at the deployment they think they are.
/// Never leaks the upstream api_key - only config.upstream.url is exposed.
async fn health(State(state): State<Arc<AppState>>) -> Json<serde_json::Value> {
    let g = &state.config.governance;
    Json(serde_json::json!({
        "status": "healthy",
        "service": "ganuda-harness",
        "version": env!("CARGO_PKG_VERSION"),
        "upstream": {
            "url": state.config.upstream.url,
            "api_key_configured": state.config.upstream.api_key.is_some(),
        },
        "governance": {
            "mandatory_dissent": g.mandatory_dissent,
            "sycophancy_detection": g.sycophancy_detection,
            "chiral_validation": g.chiral_validation.enabled,
            "autonomy_tier": g.autonomy_tier,
            "design_constraints": g.design_constraints.len(),
            "boundaries": g.boundaries.len(),
            "council_roles": g.council_roles.len(),
        },
        "audit": {
            "enabled": state.config.audit.enabled,
            "log_path": state.config.audit.log_path,
        },
    }))
}

/// Main proxy handler — intercepts chat completions with governance
async fn chat_completions(
    State(state): State<Arc<AppState>>,
    Json(request): Json<serde_json::Value>,
) -> Result<Json<serde_json::Value>, (StatusCode, Json<serde_json::Value>)> {
    let request_id = Uuid::new_v4().to_string();
    let start = Instant::now();

    tracing::info!(request_id = %request_id, "Governance proxy: incoming request");

    // === PRE-INFERENCE GOVERNANCE ===
    let pre_verdict = state.governance.pre_check(&request).await;

    if !pre_verdict.passed && pre_verdict.action == "block" {
        tracing::warn!(
            request_id = %request_id,
            checks = ?pre_verdict.checks_fired,
            "Pre-inference governance BLOCKED request"
        );

        // Audit the block
        let _ = state.audit.record(
            &request_id,
            &request,
            Some(&pre_verdict),
            None,
            "blocked",
            start.elapsed().as_millis() as u64,
        );

        return Err((
            StatusCode::FORBIDDEN,
            Json(serde_json::json!({
                "error": {
                    "message": "Request blocked by governance harness",
                    "type": "governance_violation",
                    "checks": pre_verdict.checks_fired,
                    "audit_hash": pre_verdict.audit_hash,
                }
            })),
        ));
    }

    // === FORWARD TO UPSTREAM MODEL ===
    let upstream_url = &state.config.upstream.url;
    let mut upstream_request = state.http_client.post(upstream_url).json(&request);

    if let Some(ref api_key) = state.config.upstream.api_key {
        upstream_request = upstream_request.bearer_auth(api_key);
    }

    let upstream_response = upstream_request.send().await.map_err(|e| {
        tracing::error!(request_id = %request_id, error = %e, "Upstream model request failed");
        (
            StatusCode::BAD_GATEWAY,
            Json(serde_json::json!({
                "error": {
                    "message": format!("Upstream model unreachable: {}", e),
                    "type": "upstream_error",
                }
            })),
        )
    })?;

    let response_body: serde_json::Value = upstream_response.json().await.map_err(|e| {
        tracing::error!(request_id = %request_id, error = %e, "Failed to parse upstream response");
        (
            StatusCode::BAD_GATEWAY,
            Json(serde_json::json!({
                "error": {
                    "message": format!("Invalid upstream response: {}", e),
                    "type": "parse_error",
                }
            })),
        )
    })?;

    // === POST-INFERENCE GOVERNANCE ===
    let post_verdict = state.governance.post_check(&request, &response_body).await;

    let elapsed = start.elapsed().as_millis() as u64;

    // Log governance results
    for check in &post_verdict.checks_fired {
        if !check.passed {
            tracing::warn!(
                request_id = %request_id,
                check = %check.check_name,
                severity = %check.severity,
                message = %check.message,
                "Post-inference governance flag"
            );
        }
    }

    // === AUDIT ===
    let model_name = state
        .config
        .upstream
        .model
        .as_deref()
        .unwrap_or("unknown");

    let _ = state.audit.record(
        &request_id,
        &request,
        Some(&pre_verdict),
        Some(&post_verdict),
        model_name,
        elapsed,
    );

    // === RETURN GOVERNED RESPONSE ===
    // Inject governance metadata into response
    let mut governed_response = response_body;
    governed_response["_governance"] = serde_json::json!({
        "harness": "ganuda-harness",
        "version": env!("CARGO_PKG_VERSION"),
        "request_id": request_id,
        "pre_check": pre_verdict,
        "post_check": post_verdict,
        "elapsed_ms": elapsed,
    });

    Ok(Json(governed_response))
}
