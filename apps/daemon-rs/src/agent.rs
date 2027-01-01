pub(crate) mod agy;
pub(crate) mod approval;
pub(crate) mod claude;
pub(crate) mod codex;
pub(crate) mod conversations;
pub(crate) mod deepseek;
pub(crate) mod lifecycle;
pub(crate) mod opencode;
pub(crate) mod pi;
mod runtime;
mod store;
mod turn_stream;
pub(crate) mod usage;

use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
use ts_rs::TS;

use crate::error::{Error, Result};

pub(crate) use claude::fast_claude_catalog_for_account;
pub use codex::{
    AppServerDiagnostic, AppServerDiagnosticPage, app_server_diagnostics,
    app_server_diagnostics_page,
};
pub use runtime::{Agents, LiveText, Watching};
pub use store::{ApprovalPolicy, PermissionMode};
pub(crate) use usage::{
    NATIVE_CODEX_ID, fast_codex_catalog_for_account, native_codex_environment,
    native_codex_terminal_environment, read_codex_models_for_account, read_native_codex_models,
};

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ResumeInput {
    /// Agent-native conversation/session id to attach on the first turn.
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Kept for protocol parity; Rust/Claude rejects forked resume like TS.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fork: Option<bool>,
}

#[derive(Debug, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CreateAgentSession {
    #[serde(default = "default_agent_kind")]
    pub agent: crate::protocol::AgentKind,
    pub title: String,
    pub workspace: String,
    #[serde(default)]
    pub auto_approve: bool,
    /// Three-tier approval policy; takes precedence over `auto_approve` when present.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub approval_policy: Option<crate::protocol::TerminalApprovalPolicy>,
    /// Optional initial collaboration mode for structured Claude sessions.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<String>,
    /// Optional launch catalog selection (native CLI aliases / ids).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effort: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_preset: Option<String>,
    /// Managed account id; None (or the native id) uses the本机默认环境.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<String>,
    /// Agent-native local conversation to resume at launch.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resume: Option<ResumeInput>,
}

/// Starts an independent structured child session attached to a parent
/// conversation.  The target is a pinned model-source route, never an
/// inherited Codex Task thread, so its provider and model may differ.
#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CreateCrossModelChild {
    #[serde(default)]
    pub source_id: String,
    #[serde(default)]
    pub route_id: String,
    #[serde(default)]
    #[ts(type = "number")]
    pub revision: i64,
    pub agent: crate::protocol::AgentKind,
    pub task: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credential_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effort: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct FollowUpCrossModelChild {
    pub task: String,
}

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct MessageCrossModelChild {
    pub text: String,
}

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CancelCrossModelChild {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ScheduleCrossModelCheck {
    #[ts(type = "number")]
    pub delay_seconds: i64,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelChildQuery {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_session_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    #[serde(default)]
    pub pending_result: bool,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelChildLogsQuery {
    pub limit: Option<usize>,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelCheck {
    pub id: String,
    pub parent_session_id: String,
    #[ts(type = "number")]
    pub due_at: i64,
    pub state: String,
    #[ts(type = "number")]
    pub created_at: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CrossModelChildStatus {
    Starting,
    Running,
    Completed,
    Failed,
    Stopped,
}

impl CrossModelChildStatus {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Starting => "starting",
            Self::Running => "running",
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Stopped => "stopped",
        }
    }

    pub fn from_wire(raw: &str) -> Option<Self> {
        match raw.trim() {
            "starting" => Some(Self::Starting),
            "running" => Some(Self::Running),
            "completed" => Some(Self::Completed),
            "failed" => Some(Self::Failed),
            "stopped" => Some(Self::Stopped),
            _ => None,
        }
    }

    pub const fn is_terminal(self) -> bool {
        matches!(self, Self::Completed | Self::Failed | Self::Stopped)
    }

    pub const fn can_transition_to(self, next: Self) -> bool {
        matches!(
            (self, next),
            (
                Self::Starting,
                Self::Running | Self::Completed | Self::Failed | Self::Stopped
            ) | (
                Self::Running,
                Self::Completed | Self::Failed | Self::Stopped
            ) | (
                Self::Completed | Self::Failed | Self::Stopped,
                Self::Starting
            )
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CrossModelDeliveryPhase {
    NotTerminal,
    PendingFanIn,
    DeliveredToParent {
        delivered_at: Option<i64>,
    },
    AcknowledgedByParent {
        delivered_at: Option<i64>,
        acknowledged_at: Option<i64>,
    },
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelChild {
    pub session_id: String,
    pub parent_session_id: String,
    pub task: String,
    pub source_id: String,
    pub route_id: String,
    pub account_id: String,
    pub status: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<String>,
    pub summary_delivered: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub summary_delivered_at: Option<i64>,
    pub summary_acknowledged: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub summary_acknowledged_at: Option<i64>,
    #[ts(type = "number")]
    pub created_at: i64,
    #[ts(type = "number")]
    pub updated_at: i64,
}

impl CrossModelChild {
    pub fn parsed_status(&self) -> Option<CrossModelChildStatus> {
        CrossModelChildStatus::from_wire(&self.status)
    }

    pub fn is_terminal(&self) -> bool {
        self.parsed_status()
            .is_some_and(CrossModelChildStatus::is_terminal)
    }

    pub fn delivery_phase(&self) -> CrossModelDeliveryPhase {
        if !self.is_terminal() {
            CrossModelDeliveryPhase::NotTerminal
        } else if self.summary_acknowledged {
            CrossModelDeliveryPhase::AcknowledgedByParent {
                delivered_at: self.summary_delivered_at,
                acknowledged_at: self.summary_acknowledged_at,
            }
        } else if self.summary_delivered {
            CrossModelDeliveryPhase::DeliveredToParent {
                delivered_at: self.summary_delivered_at,
            }
        } else {
            CrossModelDeliveryPhase::PendingFanIn
        }
    }
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelChildPage {
    pub items: Vec<CrossModelChild>,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelChildLogs {
    pub child: CrossModelChild,
    #[ts(type = "Array<Record<string, unknown>>")]
    pub events: Vec<serde_json::Value>,
    #[ts(type = "number")]
    pub ev_seq: i64,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct CrossModelChildResult {
    pub child: CrossModelChild,
    pub result: String,
    pub diffs: Vec<crate::protocol::FileDiff>,
    pub delivered: bool,
    pub acknowledged: bool,
}

fn default_agent_kind() -> crate::protocol::AgentKind {
    crate::protocol::AgentKind::Claude
}

/// One row in the launch model catalog (legacy AgentModelCatalog contract).
#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct LaunchModelInfo {
    pub id: String,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    pub supported_efforts: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_effort: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub is_default: bool,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct LaunchModelCatalog {
    pub models: Vec<LaunchModelInfo>,
    pub current_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_effort: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub presets: Vec<AgentPresetInfo>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_preset: Option<String>,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct AgentPresetInfo {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub is_default: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub custom: bool,
}

/// One inbound image attachment. Desktop validation mirrors the legacy
/// AttachmentSchema (at most 6 per message, the four browser image types,
/// base64 payload <= 8 MiB per image).
pub use prospero_protocol_rs::{
    AgentSend, AttachmentInput, PermissionDecision, QuestionAnswer, QuestionDecision,
};

/// Resumable native conversation metadata discovered from provider-owned local history.
#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ResumableConversation {
    pub id: String,
    pub agent: crate::protocol::AgentKind,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preview: Option<String>,
    pub cwd: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub created_at: Option<i64>,
    #[ts(type = "number")]
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ConversationSearchResult {
    pub agent: crate::protocol::AgentKind,
    pub conversations: Vec<ResumableConversation>,
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct AttachmentChunk {
    pub mime_type: String,
    pub data_b64: String,
    #[ts(type = "number")]
    pub total: i64,
    pub eof: bool,
}

pub(crate) const MAX_ATTACHMENTS: usize = 6;
pub(crate) const MAX_ATTACHMENT_CHARS: usize = 8 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct UsageWindow {
    pub label: String,
    pub utilization: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resets_at: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct UsageDailyBucket {
    pub date: String,
    #[ts(type = "number")]
    pub tokens: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct UsageReport {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usage_complete: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usage_finalized: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subscription: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cost_usd: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub input_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub output_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub lifetime_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credits_unlimited: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credits_balance: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub spend_limit: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub spend_used: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub spend_remaining_percent: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub daily_usage: Option<Vec<UsageDailyBucket>>,
    pub windows: Vec<UsageWindow>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct UsageAccount {
    pub agent: crate::protocol::AgentKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    pub available: bool,
    #[serde(flatten)]
    pub report: UsageReport,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct UsageResult {
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sid: Option<String>,
    pub available: bool,
    #[serde(flatten)]
    pub report: UsageReport,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub accounts: Option<Vec<UsageAccount>>,
}

/// Validate the legacy attachment contract: <= 6 images, known image MIME,
/// canonical base64 <= 8 MiB per payload, name <= 200 chars. Text may be
/// empty only when at least one image travels with the message.
pub(crate) fn validate_message(text: &str, attachments: &[AttachmentInput]) -> Result<()> {
    if attachments.len() > MAX_ATTACHMENTS {
        return Err(Error::Invalid("最多附带 6 张图片".into()));
    }
    let mut total = 0usize;
    for attachment in attachments {
        if !matches!(
            attachment.mime_type.as_str(),
            "image/jpeg" | "image/png" | "image/gif" | "image/webp"
        ) {
            return Err(Error::Invalid("不支持的图片类型".into()));
        }
        let data = attachment.data_b64.as_str();
        if data.is_empty()
            || data.len() > MAX_ATTACHMENT_CHARS
            || !data.bytes().all(|byte| {
                byte.is_ascii_alphanumeric() || byte == b'+' || byte == b'/' || byte == b'='
            })
        {
            return Err(Error::Invalid("图片数据无效".into()));
        }
        let bytes = STANDARD
            .decode(data)
            .map_err(|_| Error::Invalid("图片数据无效".into()))?;
        if image_mime(&bytes) != Some(attachment.mime_type.as_str()) {
            return Err(Error::Invalid("图片内容与类型不匹配".into()));
        }
        if attachment
            .name
            .as_deref()
            .is_some_and(|name| name.chars().count() > 200)
        {
            return Err(Error::Invalid("图片名称过长".into()));
        }
        total = total.saturating_add(data.len());
    }
    // The HTTP body limit is 16 MiB; keep the combined payload well inside it.
    if total > 15 * 1024 * 1024 {
        return Err(Error::Invalid("图片总大小超出限制".into()));
    }
    if text.is_empty() && attachments.is_empty() {
        return Err(Error::Invalid("invalid message".into()));
    }
    if text.len() > 64 * 1024 {
        return Err(Error::Invalid("invalid message".into()));
    }
    Ok(())
}

pub(crate) fn image_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]) {
        Some("image/png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("image/jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        Some("image/webp")
    } else {
        None
    }
}

/// One message waiting for the current turn to finish.
#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct QueuedMessage {
    pub id: String,
    pub text: String,
    /// `guide` rows jump the front of the queue ("现在引导").
    pub kind: String,
    #[ts(type = "number")]
    pub created_at: i64,
    /// Number of images parked with the message (bytes are never projected).
    #[serde(rename = "attachmentCount")]
    pub attachment_count: usize,
    /// A report the daemon queued itself (a cross-model fan-in). It starts
    /// its own turn and cannot be turned into a steer.
    pub internal: bool,
}

/// Per-session queue projection for the desktop session list.
#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentQueue {
    pub session_id: String,
    pub items: Vec<QueuedMessage>,
}

#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentQueues {
    pub queues: Vec<AgentQueue>,
}

#[derive(Debug, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AgentModelSelection {
    pub model: String,
    #[serde(default)]
    pub effort: Option<String>,
}

/// Result of a successful in-session model switch.
#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentModelSelectionResult {
    pub current_model: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_effort: Option<String>,
}

/// Request to switch a structured API-profile/model-source session to another
/// model source route (same-engine or cross-engine).
#[derive(Debug, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct AgentModelSourceSwitch {
    pub source_id: String,
    pub route_id: String,
    #[ts(type = "number")]
    pub revision: i64,
    #[serde(default)]
    pub credential_id: Option<String>,
    #[serde(default)]
    pub agent: Option<crate::protocol::AgentKind>,
    #[serde(default)]
    pub effort: Option<String>,
}

/// Result of switching a structured session's bound API model source/route.
#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentModelSourceSwitchResult {
    pub account_id: String,
    pub agent: crate::protocol::AgentKind,
    pub engine: crate::protocol::AgentKind,
    pub previous_engine: crate::protocol::AgentKind,
    pub current_model: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_effort: Option<String>,
    pub source_id: String,
    pub route_id: String,
    pub source_name: String,
    pub route_name: String,
    pub credential_id: String,
    pub credential_name: String,
    pub handoff_mode: String,
}

#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentControlResult {
    #[serde(rename = "type")]
    pub kind: String,
    pub sid: String,
    pub request_id: String,
    pub action: String,
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

#[derive(Debug, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct AgentCompactRequest {
    pub request_id: String,
}

#[derive(Debug, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct ApprovalPolicySelection {
    pub policy: String,
}

/// In-session model catalog (mirrors the legacy `agent.models` payload):
/// fresh catalog plus the session's persisted current selection.
#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentModelCatalog {
    pub models: Vec<LaunchModelInfo>,
    pub current_model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_effort: Option<String>,
}

/// Per-session model/mode control flags projected into the desktop session
/// list (`agentControls`).
#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct SessionAgentControls {
    pub session_id: String,
    pub approval_policy: String,
    pub compact: bool,
    pub model: bool,
    pub mode: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_effort: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current_mode: Option<String>,
}

#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentControlsProjection {
    pub controls: Vec<SessionAgentControls>,
}

#[derive(Debug, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AgentModeSelection {
    pub mode: String,
}

/// Fixed Claude collaboration-mode catalog (matches the legacy adapter).
#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentModeCatalog {
    pub modes: Vec<AgentModeEntry>,
    pub current_mode: String,
}

#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct AgentModeEntry {
    pub id: String,
    pub label: String,
    pub description: String,
}

pub fn mode_catalog(current: &str) -> AgentModeCatalog {
    AgentModeCatalog {
        modes: vec![
            AgentModeEntry {
                id: "default".into(),
                label: "执行".into(),
                description: "允许 Claude 使用工具、修改文件并完成任务。".into(),
            },
            AgentModeEntry {
                id: "plan".into(),
                label: "Plan".into(),
                description: "只调查与规划；需要决策时显示结构化问题卡片。".into(),
            },
        ],
        current_mode: current.into(),
    }
}

/// One Task-tool subagent's current state (mirrors legacy `SubagentInfo`).
#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct SubagentInfo {
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub role: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
    pub status: String,
    pub can_message: bool,
    #[ts(type = "number")]
    pub created_at: i64,
    #[ts(type = "number")]
    pub updated_at: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub preview: Option<String>,
}

/// On-demand "查看执行详情" snapshot: the subagent metadata plus the chat
/// events belonging to its transcript.
#[derive(Debug, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct SubagentSnapshot {
    pub subagent: SubagentInfo,
    #[ts(type = "Array<Record<string, unknown>>")]
    pub events: Vec<serde_json::Value>,
    #[ts(type = "number")]
    pub ev_seq: i64,
}
