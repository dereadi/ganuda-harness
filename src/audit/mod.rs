//! Audit trail — every governance decision is hashed and logged.
//!
//! JSONL format, one line per request. Each record includes:
//! - Timestamp
//! - Request hash (privacy: hash, not content, unless configured)
//! - Governance verdict
//! - Audit hash (chain: includes previous hash for tamper detection)

use crate::governance::GovernanceVerdict;
use chrono::Utc;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Write;
use std::sync::Mutex;

#[derive(Debug, Serialize, Deserialize)]
pub struct AuditRecord {
    pub timestamp: String,
    pub request_id: String,
    pub request_hash: String,
    pub pre_verdict: Option<GovernanceVerdict>,
    pub post_verdict: Option<GovernanceVerdict>,
    pub upstream_model: String,
    pub response_time_ms: u64,
    pub chain_hash: String,
}

pub struct AuditTrail {
    log_path: String,
    previous_hash: Mutex<String>,
    include_payloads: bool,
}

impl AuditTrail {
    pub fn new(log_path: String, include_payloads: bool) -> Self {
        Self {
            log_path,
            previous_hash: Mutex::new("genesis".to_string()),
            include_payloads,
        }
    }

    pub fn record(
        &self,
        request_id: &str,
        request: &serde_json::Value,
        pre_verdict: Option<&GovernanceVerdict>,
        post_verdict: Option<&GovernanceVerdict>,
        upstream_model: &str,
        response_time_ms: u64,
    ) -> Result<String, Box<dyn std::error::Error>> {
        let request_hash = self.hash_value(request);

        // Chain hash: includes previous hash for tamper detection
        let mut prev = self.previous_hash.lock().unwrap();
        let chain_input = format!(
            "{}:{}:{}",
            prev,
            request_hash,
            post_verdict
                .map(|v| v.audit_hash.clone())
                .unwrap_or_default()
        );
        let chain_hash = self.hash_string(&chain_input);

        let record = AuditRecord {
            timestamp: Utc::now().to_rfc3339(),
            request_id: request_id.to_string(),
            request_hash,
            pre_verdict: pre_verdict.cloned(),
            post_verdict: post_verdict.cloned(),
            upstream_model: upstream_model.to_string(),
            response_time_ms,
            chain_hash: chain_hash.clone(),
        };

        // Write to JSONL
        let json = serde_json::to_string(&record)?;
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.log_path)?;
        writeln!(file, "{}", json)?;

        // Update chain
        *prev = chain_hash.clone();

        Ok(chain_hash)
    }

    fn hash_value(&self, value: &serde_json::Value) -> String {
        let bytes = serde_json::to_vec(value).unwrap_or_default();
        self.hash_bytes(&bytes)
    }

    fn hash_string(&self, s: &str) -> String {
        self.hash_bytes(s.as_bytes())
    }

    fn hash_bytes(&self, bytes: &[u8]) -> String {
        let mut hasher = Sha256::new();
        hasher.update(bytes);
        let result = hasher.finalize();
        hex::encode(&result[..8])
    }
}
