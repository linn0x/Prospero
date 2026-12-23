use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::protocol::AgentKind;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmActionError {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmMode {
    #[default]
    Collaborative,
    Blackboard,
}

impl SwarmMode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Collaborative => "collaborative",
            Self::Blackboard => "blackboard",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "collaborative" => Some(Self::Collaborative),
            "blackboard" => Some(Self::Blackboard),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmWakeMode {
    #[default]
    Mentions,
    Anything,
}

impl SwarmWakeMode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Mentions => "mentions",
            Self::Anything => "anything",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "mentions" => Some(Self::Mentions),
            "anything" => Some(Self::Anything),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmIntentKind {
    Bootstrap,
    Explore,
    Complete,
}

impl SwarmIntentKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Bootstrap => "bootstrap",
            Self::Explore => "explore",
            Self::Complete => "complete",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "bootstrap" => Some(Self::Bootstrap),
            "explore" => Some(Self::Explore),
            "complete" => Some(Self::Complete),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmIntentStatus {
    Open,
    Running,
    Concluded,
    Failed,
    Abandoned,
}

impl SwarmIntentStatus {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Open => "open",
            Self::Running => "running",
            Self::Concluded => "concluded",
            Self::Failed => "failed",
            Self::Abandoned => "abandoned",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "open" => Some(Self::Open),
            "running" => Some(Self::Running),
            "concluded" => Some(Self::Concluded),
            "failed" => Some(Self::Failed),
            "abandoned" => Some(Self::Abandoned),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmReasonStatus {
    Running,
    Completed,
    Failed,
}

impl SwarmReasonStatus {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Running => "running",
            Self::Completed => "completed",
            Self::Failed => "failed",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "running" => Some(Self::Running),
            "completed" => Some(Self::Completed),
            "failed" => Some(Self::Failed),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BlackboardControlOp {
    Pause,
    Resume,
    TriggerReason,
    UpdateConfig,
}

fn default_true() -> bool {
    true
}

fn default_max_intents() -> usize {
    4
}

fn default_max_concurrency() -> usize {
    3
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BlackboardConfig {
    #[serde(default = "default_true")]
    pub bootstrap_enabled: bool,
    #[serde(default = "default_max_intents")]
    pub max_intents_per_reason: usize,
    #[serde(default = "default_max_concurrency")]
    pub max_concurrency: usize,
    #[serde(default)]
    pub paused: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason_agent: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason_account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason_effort: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub explore_agent: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub explore_account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub explore_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub explore_effort: Option<String>,
}

impl Default for BlackboardConfig {
    fn default() -> Self {
        Self {
            bootstrap_enabled: true,
            max_intents_per_reason: 4,
            max_concurrency: 3,
            paused: false,
            reason_agent: None,
            reason_account_id: None,
            reason_model: None,
            reason_effort: None,
            explore_agent: None,
            explore_account_id: None,
            explore_model: None,
            explore_effort: None,
        }
    }
}

impl BlackboardConfig {
    pub fn clamped(mut self) -> Self {
        self.max_intents_per_reason = self.max_intents_per_reason.clamp(1, 8);
        self.max_concurrency = self.max_concurrency.clamp(1, 8);
        self
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmFact {
    pub swarm_id: String,
    pub id: String,
    pub description: String,
    pub creator: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmIntent {
    pub swarm_id: String,
    pub id: String,
    pub from: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to_fact_id: Option<String>,
    pub description: String,
    pub kind: SwarmIntentKind,
    pub status: SwarmIntentStatus,
    pub creator: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worker_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    pub created_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub started_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub concluded_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmHint {
    pub swarm_id: String,
    pub id: String,
    pub content: String,
    pub creator: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmReasonRun {
    pub swarm_id: String,
    pub id: String,
    pub trigger_reason: String,
    pub status: SwarmReasonStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    pub created_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub finished_at: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmBlackboard {
    pub origin: String,
    pub goal: String,
    pub config: BlackboardConfig,
    #[serde(default)]
    pub facts: Vec<SwarmFact>,
    #[serde(default)]
    pub intents: Vec<SwarmIntent>,
    #[serde(default)]
    pub hints: Vec<SwarmHint>,
    #[serde(default)]
    pub reasons: Vec<SwarmReasonRun>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_reason: Option<SwarmReasonRun>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmStallReport {
    pub stalled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cause: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target_member: Option<String>,
    pub summary: String,
    pub alerted: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub alert_seq: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmStatus {
    Active,
    Completed,
    Archived,
}

impl SwarmStatus {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Active => "active",
            Self::Completed => "completed",
            Self::Archived => "archived",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "active" => Some(Self::Active),
            "completed" => Some(Self::Completed),
            "archived" => Some(Self::Archived),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmMemberRole {
    Coordinator,
    Worker,
}

impl SwarmMemberRole {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Coordinator => "coordinator",
            Self::Worker => "worker",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "coordinator" => Some(Self::Coordinator),
            "worker" => Some(Self::Worker),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmMemberState {
    Working,
    Waiting,
    Stopped,
    Killed,
}

impl SwarmMemberState {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Working => "working",
            Self::Waiting => "waiting",
            Self::Stopped => "stopped",
            Self::Killed => "killed",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "working" => Some(Self::Working),
            "waiting" => Some(Self::Waiting),
            "stopped" => Some(Self::Stopped),
            "killed" => Some(Self::Killed),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmWorkspaceMode {
    #[default]
    Inherit,
    Share,
    Branch,
}

impl SwarmWorkspaceMode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Inherit => "inherit",
            Self::Share => "share",
            Self::Branch => "branch",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "inherit" => Some(Self::Inherit),
            "share" => Some(Self::Share),
            "branch" => Some(Self::Branch),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmPostKind {
    Post,
    Brief,
    Status,
    Done,
    ModelSwitch,
    System,
}

impl SwarmPostKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Post => "post",
            Self::Brief => "brief",
            Self::Status => "status",
            Self::Done => "done",
            Self::ModelSwitch => "model_switch",
            Self::System => "system",
        }
    }

    pub fn from_db(raw: &str) -> Option<Self> {
        match raw {
            "post" => Some(Self::Post),
            "brief" => Some(Self::Brief),
            "status" => Some(Self::Status),
            "done" => Some(Self::Done),
            "model_switch" => Some(Self::ModelSwitch),
            "system" => Some(Self::System),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SwarmChannelOp {
    Create,
    List,
    Subscribe,
    Unsubscribe,
    Archive,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmOverviewThread {
    pub id: String,
    pub title: String,
    pub goal: String,
    #[serde(default)]
    pub tasks: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmOverview {
    #[serde(default)]
    pub goal_title: String,
    #[serde(default)]
    pub goal_line: String,
    #[serde(default)]
    pub tasks: BTreeMap<String, String>,
    #[serde(default)]
    pub threads: Vec<SwarmOverviewThread>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmSummary {
    pub id: String,
    pub title: String,
    pub goal: String,
    pub workspace: String,
    pub status: SwarmStatus,
    #[serde(default)]
    pub mode: SwarmMode,
    #[serde(default = "default_true")]
    pub monitor_enabled: bool,
    pub coordinator_session_id: String,
    pub member_count: usize,
    pub working_count: usize,
    pub waiting_count: usize,
    pub post_count: usize,
    #[serde(default)]
    pub fact_count: usize,
    #[serde(default)]
    pub open_intent_count: usize,
    #[serde(default)]
    pub running_intent_count: usize,
    #[serde(default)]
    pub hint_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latest_post_preview: Option<String>,
    /// Sessions the swarm runs, so that clients can tell them from the user's own.
    #[serde(default)]
    pub session_ids: Vec<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmMember {
    pub swarm_id: String,
    pub name: String,
    pub role: SwarmMemberRole,
    pub added_by: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_name: Option<String>,
    pub session_id: String,
    pub agent: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effort: Option<String>,
    pub workspace_mode: SwarmWorkspaceMode,
    pub workspace_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worktree_asset_id: Option<String>,
    #[serde(default)]
    pub channels: Vec<String>,
    pub state: SwarmMemberState,
    #[serde(default)]
    pub wake_mode: SwarmWakeMode,
    #[serde(default)]
    pub parked_since_seq: i64,
    pub last_seen_seq: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_post_seq: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_post_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_permissions: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_questions: Option<usize>,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub killed_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmChannel {
    pub swarm_id: String,
    pub name: String,
    pub topic: String,
    pub created_by: String,
    pub archived: bool,
    pub subscriber_count: usize,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmPostScreenshot {
    pub path: String,
    pub caption: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmScreenshot {
    pub path: String,
    pub caption: String,
    pub author: String,
    pub seq: i64,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmPost {
    pub swarm_id: String,
    pub seq: i64,
    pub channel: String,
    pub author: String,
    pub kind: SwarmPostKind,
    pub body: String,
    #[serde(default)]
    pub mentions: Vec<String>,
    #[serde(default)]
    pub screenshots: Vec<SwarmPostScreenshot>,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmDetail {
    pub swarm: SwarmSummary,
    pub overview: SwarmOverview,
    pub channels: Vec<SwarmChannel>,
    pub members: Vec<SwarmMember>,
    pub posts: Vec<SwarmPost>,
    pub screenshots: Vec<SwarmScreenshot>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blackboard: Option<SwarmBlackboard>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmModelEntry {
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default)]
    pub supported_efforts: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_effort: Option<String>,
    #[serde(default)]
    pub is_default: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmAgentModelsInfo {
    pub agent: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_name: Option<String>,
    pub available: bool,
    #[serde(default)]
    pub models: Vec<SwarmModelEntry>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_effort: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmModelsCatalog {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    #[serde(default)]
    pub agents: Vec<SwarmAgentModelsInfo>,
}

fn default_agent() -> AgentKind {
    AgentKind::Codex
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SwarmAction {
    List,
    Get {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(rename = "sinceSeq", default)]
        since_seq: Option<i64>,
    },
    Create {
        #[serde(default)]
        title: Option<String>,
        goal: String,
        workspace: String,
        #[serde(default = "default_agent")]
        agent: AgentKind,
        #[serde(rename = "accountId", default)]
        account_id: Option<String>,
        #[serde(default)]
        model: Option<String>,
        #[serde(default)]
        effort: Option<String>,
        #[serde(rename = "sourceId", default)]
        source_id: Option<String>,
        #[serde(rename = "routeId", default)]
        route_id: Option<String>,
        #[serde(default)]
        revision: Option<i64>,
        #[serde(rename = "initialPrompt", default)]
        initial_prompt: Option<String>,
        #[serde(default)]
        mode: Option<SwarmMode>,
        #[serde(default)]
        origin: Option<String>,
        #[serde(rename = "monitorEnabled", default)]
        monitor_enabled: Option<bool>,
        #[serde(rename = "blackboardConfig", default)]
        blackboard_config: Option<BlackboardConfig>,
        #[serde(rename = "initialHints", default)]
        initial_hints: Option<Vec<String>>,
    },
    Title {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        title: String,
        #[serde(default)]
        caller: Option<String>,
    },
    OverviewSet {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        overview: SwarmOverview,
        #[serde(default)]
        caller: Option<String>,
    },
    Add {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        name: String,
        brief: String,
        #[serde(default)]
        agent: Option<AgentKind>,
        #[serde(rename = "accountId", default)]
        account_id: Option<String>,
        #[serde(default)]
        model: Option<String>,
        #[serde(default)]
        effort: Option<String>,
        #[serde(rename = "sourceId", default)]
        source_id: Option<String>,
        #[serde(rename = "routeId", default)]
        route_id: Option<String>,
        #[serde(default)]
        revision: Option<i64>,
        #[serde(default)]
        workspace: Option<SwarmWorkspaceMode>,
        #[serde(default)]
        fork: Option<String>,
        #[serde(default)]
        n: Option<usize>,
        #[serde(default)]
        tasks: Option<Vec<String>>,
        #[serde(default)]
        channels: Option<Vec<String>>,
        #[serde(rename = "addedBy", default)]
        added_by: Option<String>,
    },
    Post {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(default)]
        channel: Option<String>,
        #[serde(default)]
        author: Option<String>,
        text: String,
    },
    Read {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(default)]
        channel: Option<String>,
        #[serde(rename = "sinceSeq", default)]
        since_seq: Option<i64>,
        #[serde(default)]
        limit: Option<usize>,
        #[serde(default)]
        seqs: Option<Vec<i64>>,
        #[serde(default)]
        status: Option<bool>,
    },
    Wait {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(default)]
        member: Option<String>,
        #[serde(rename = "sinceSeq", default)]
        since_seq: i64,
        #[serde(rename = "mentionsOnly", default)]
        mentions_only: Option<bool>,
    },
    CheckStall {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(rename = "forcePost", default)]
        force_post: Option<bool>,
    },
    BlackboardGraph {
        #[serde(rename = "swarmId")]
        swarm_id: String,
    },
    BlackboardHint {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        content: String,
        #[serde(default)]
        creator: Option<String>,
    },
    BlackboardFact {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        description: String,
        #[serde(default)]
        creator: Option<String>,
    },
    BlackboardIntent {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(rename = "fromFacts")]
        from_facts: Vec<String>,
        description: String,
        #[serde(default)]
        creator: Option<String>,
    },
    BlackboardConclude {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(rename = "intentId")]
        intent_id: String,
        #[serde(default)]
        description: Option<String>,
        #[serde(default)]
        creator: Option<String>,
        #[serde(rename = "forcePrompt", default)]
        force_prompt: Option<bool>,
    },
    BlackboardAbandon {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(rename = "intentId")]
        intent_id: String,
        #[serde(default)]
        reason: Option<String>,
    },
    BlackboardComplete {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        #[serde(rename = "fromFacts")]
        from_facts: Vec<String>,
        description: String,
        #[serde(default)]
        creator: Option<String>,
    },
    BlackboardControl {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        op: BlackboardControlOp,
        #[serde(default)]
        config: Option<BlackboardConfig>,
    },
    Status {
        #[serde(rename = "swarmId")]
        swarm_id: String,
    },
    Models {
        #[serde(default)]
        workspace: Option<String>,
    },
    Model {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        name: String,
        model: String,
        #[serde(default)]
        effort: Option<String>,
        #[serde(default)]
        agent: Option<AgentKind>,
        #[serde(rename = "accountId", default)]
        account_id: Option<String>,
        #[serde(default)]
        reason: Option<String>,
        #[serde(default)]
        caller: Option<String>,
        #[serde(default)]
        force: Option<bool>,
    },
    Kill {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        name: String,
        #[serde(rename = "forceCleanupWorktree", default)]
        force_cleanup_worktree: Option<bool>,
        #[serde(default)]
        caller: Option<String>,
    },
    Channel {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        op: SwarmChannelOp,
        #[serde(default)]
        channel: Option<String>,
        #[serde(default)]
        topic: Option<String>,
        #[serde(default)]
        name: Option<String>,
    },
    Archive {
        #[serde(rename = "swarmId")]
        swarm_id: String,
    },
    Delete {
        #[serde(rename = "swarmId")]
        swarm_id: String,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmActionResult {
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub swarms: Option<Vec<SwarmSummary>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub swarm: Option<SwarmDetail>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub members: Option<Vec<SwarmMember>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub posts: Option<Vec<SwarmPost>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channels: Option<Vec<SwarmChannel>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub models: Option<SwarmModelsCatalog>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blackboard: Option<SwarmBlackboard>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parked: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wake_now: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stall: Option<SwarmStallReport>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub yaml: Option<String>,
    pub warning: Option<String>,
    pub error: Option<SwarmActionError>,
}

impl SwarmActionResult {
    pub fn ok() -> Self {
        Self {
            ok: true,
            swarms: None,
            swarm: None,
            members: None,
            posts: None,
            channels: None,
            models: None,
            blackboard: None,
            parked: None,
            wake_now: None,
            stall: None,
            yaml: None,
            warning: None,
            error: None,
        }
    }

    pub fn failure(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            ok: false,
            swarms: None,
            swarm: None,
            members: None,
            posts: None,
            channels: None,
            models: None,
            blackboard: None,
            parked: None,
            wake_now: None,
            stall: None,
            yaml: None,
            warning: None,
            error: Some(SwarmActionError {
                code: code.into(),
                message: message.into(),
            }),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmListResponse {
    pub swarms: Vec<SwarmSummary>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmDetailResponse {
    pub swarm: SwarmDetail,
}
