use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::protocol::AgentKind;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SwarmActionError {
    pub code: String,
    pub message: String,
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
    pub coordinator_session_id: String,
    pub member_count: usize,
    pub working_count: usize,
    pub waiting_count: usize,
    pub post_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latest_post_preview: Option<String>,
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
    pub last_seen_seq: i64,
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
    },
    Title {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        title: String,
    },
    OverviewSet {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        overview: SwarmOverview,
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
    },
    Kill {
        #[serde(rename = "swarmId")]
        swarm_id: String,
        name: String,
        #[serde(rename = "forceCleanupWorktree", default)]
        force_cleanup_worktree: Option<bool>,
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
