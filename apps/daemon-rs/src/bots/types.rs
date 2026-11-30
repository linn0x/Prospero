use std::collections::{BTreeMap, HashMap, VecDeque};
use std::fmt;
use std::path::PathBuf;

use serde::{Deserialize, Deserializer, Serialize};
use tokio::sync::watch;
use ts_rs::TS;

use crate::protocol::AgentKind;

pub(super) const REGISTRY_VERSION: u32 = 1;
pub(super) const THREADS_VERSION: u32 = 1;
pub(super) const MEMORY_INDEX_VERSION: u32 = 1;
pub(super) const TASKS_VERSION: u32 = 1;
pub(super) const MEMORY_ITEMS_VERSION: u32 = 1;
pub(super) const MAX_BOTS: usize = 64;
pub(super) const MAX_THREADS_PER_BOT: usize = 200;
pub(super) const MAX_TASKS_PER_BOT: usize = 100;
pub(super) const MAX_NOTICES_PER_BOT: usize = 50;
pub(super) const MAX_MEMORY_ITEMS_PER_BOT: usize = 500;
pub(super) const MAX_MEMORY_EVENTS_PER_BOT: usize = 50;
pub(super) const MAX_MEMORY_ENTRIES: usize = 500;
pub(super) const MAX_MEMORY_BYTES: usize = 256 * 1024;
pub(super) const MAX_PROMPT_MEMORY_CHARS: usize = 1_600;
pub(super) const MAX_PROMPT_CHARS: usize = 32_000;
pub(super) const MAX_FEISHU_REPLY_MAP: usize = 500;
pub(super) const MAX_FEISHU_ADMINS: usize = 50;
pub(super) const MAX_RECENT_SENDERS: usize = 30;
pub(super) const MASTER_BOT_ID: &str = "master";
pub(super) const BOT_SECTION_START: &str = "<!-- PROSPERO_BOT:START -->";
pub(super) const BOT_SECTION_END: &str = "<!-- PROSPERO_BOT:END -->";
pub(super) const LEGACY_MASTER_DESC: &str =
    "全局主控 Bot：统筹多个项目工作区与子 Bot 团队，适合跨仓库拆解与结果汇总。";
pub(super) const LEGACY_MASTER_PROMPT: &str = "你是 Prospero 主控 Bot，负责帮助用户在个人工作台、多个代码工作区以及各专业子 Bot 之间统筹调度、拆解任务与综合汇报。";
pub(super) const DEFAULT_MASTER_DESC: &str = "全能个人主控助手：永续主对话、主动长期记忆、后台定时任务与主动提醒，支持自由切换模型与子 Bot 协同。";
pub(super) const DEFAULT_MASTER_PROMPT: &str = "你是用户的全能个人 AI 助手（Prospero Bot），对标 Grok Bot / Muse / 小豆的个人助理体验：负责日常问答、深度思考、长期记忆沉淀、后台巡检与定时提醒，并在需要时统筹各专职子 Bot 协同完成复杂任务。";

/// Deserializes an optional nullable field (`Option<Option<T>>`) so an explicit JSON `null`
/// decodes to `Some(None)` (clear field), while an omitted field decodes to `None` (keep).
pub(super) fn deserialize_double_option<'de, D, T>(
    deserializer: D,
) -> std::result::Result<Option<Option<T>>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    Ok(Some(Option::deserialize(deserializer)?))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotKind {
    Master,
    Sub,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum FeishuDomain {
    #[default]
    Feishu,
    Lark,
}

impl FeishuDomain {
    pub const fn base_url(self) -> &'static str {
        match self {
            Self::Feishu => "https://open.feishu.cn",
            Self::Lark => "https://open.larksuite.com",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum FeishuGroupTrigger {
    #[default]
    Mention,
    All,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum FeishuAccessPolicy {
    Everyone,
    AdminsDmAllGroups,
    #[default]
    AdminsOnly,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotFeishuAdmin {
    pub open_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotFeishuRecentSender {
    pub open_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_chat_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_chat_name: Option<String>,
    #[ts(type = "number")]
    pub last_seen_at: i64,
    #[serde(default)]
    pub denied: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum FeishuConnectionState {
    #[default]
    Disabled,
    Connecting,
    Connected,
    Reconnecting,
    Error,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotThreadChannel {
    Desktop,
    FeishuP2p,
    FeishuGroup,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotSourceBinding {
    pub source_id: String,
    pub route_id: String,
    pub bound_account_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct PublicBotFeishuConfig {
    pub enabled: bool,
    pub domain: FeishuDomain,
    pub app_id: String,
    pub has_app_secret: bool,
    pub group_trigger: FeishuGroupTrigger,
    pub streaming_card: bool,
    #[serde(default)]
    pub access_policy: FeishuAccessPolicy,
    #[serde(default)]
    pub admin_users: Vec<BotFeishuAdmin>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotFeishuRuntimeStatus {
    pub state: FeishuConnectionState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot_open_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub last_connected_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub last_event_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_error: Option<String>,
    #[serde(default)]
    pub recent_senders: Vec<BotFeishuRecentSender>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotThread {
    pub id: String,
    pub bot_id: String,
    pub session_id: String,
    pub title: String,
    pub channel: BotThreadChannel,
    #[serde(default)]
    pub is_primary: bool,
    #[serde(default)]
    pub unread_count: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub last_proactive_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub feishu_chat_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chat_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_sender_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_sender_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_message_preview: Option<String>,
    #[serde(default)]
    pub message_count: u32,
    #[ts(type = "number")]
    pub created_at: i64,
    #[ts(type = "number")]
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotTaskKind {
    #[default]
    Cron,
    Heartbeat,
    OneShot,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotTaskStatus {
    #[default]
    Enabled,
    Paused,
    Completed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotTaskDelivery {
    #[default]
    PrimaryThread,
    NewSideChat,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotTask {
    pub id: String,
    pub bot_id: String,
    pub name: String,
    pub prompt: String,
    #[serde(default)]
    pub kind: BotTaskKind,
    #[serde(default)]
    pub status: BotTaskStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rrule: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub run_at: Option<i64>,
    #[serde(default)]
    pub delivery: BotTaskDelivery,
    #[serde(default = "default_true")]
    pub notify_app: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notify_feishu_chat_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub last_run_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[ts(type = "number | null")]
    pub next_run_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_session_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_summary: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_error: Option<String>,
    #[serde(default)]
    pub run_count: u32,
    #[ts(type = "number")]
    pub created_at: i64,
    #[ts(type = "number")]
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotTaskInput {
    pub name: String,
    pub prompt: String,
    #[serde(default)]
    pub kind: BotTaskKind,
    #[serde(default)]
    pub rrule: Option<String>,
    #[serde(default)]
    #[ts(type = "number | null")]
    pub run_at: Option<i64>,
    #[serde(default)]
    pub delivery: Option<BotTaskDelivery>,
    #[serde(default)]
    pub notify_app: Option<bool>,
    #[serde(default)]
    pub notify_feishu_chat_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotTaskUpdateInput {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub prompt: Option<String>,
    #[serde(default)]
    pub kind: Option<BotTaskKind>,
    #[serde(default, deserialize_with = "deserialize_double_option")]
    pub rrule: Option<Option<String>>,
    #[serde(default, deserialize_with = "deserialize_double_option")]
    #[ts(type = "number | null | undefined")]
    pub run_at: Option<Option<i64>>,
    #[serde(default)]
    pub delivery: Option<BotTaskDelivery>,
    #[serde(default)]
    pub notify_app: Option<bool>,
    #[serde(default, deserialize_with = "deserialize_double_option")]
    pub notify_feishu_chat_id: Option<Option<String>>,
    #[serde(default)]
    pub status: Option<BotTaskStatus>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotProactiveNotice {
    pub id: String,
    pub bot_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_id: Option<String>,
    pub thread_id: String,
    pub title: String,
    pub summary: String,
    #[ts(type = "number")]
    pub created_at: i64,
    #[serde(default)]
    pub read: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotMemoryCategory {
    Profile,
    Preference,
    Habit,
    Project,
    Rule,
    #[default]
    Fact,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotMemorySource {
    #[default]
    Manual,
    Auto,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotMemoryItem {
    pub id: String,
    #[serde(default)]
    pub category: BotMemoryCategory,
    pub content: String,
    #[serde(default = "default_memory_scope_global")]
    pub scope: BotMemoryScope,
    #[serde(default)]
    pub pinned: bool,
    #[serde(default)]
    pub source: BotMemorySource,
    #[serde(default)]
    pub archived: bool,
    #[ts(type = "number")]
    pub created_at: i64,
    #[ts(type = "number")]
    pub updated_at: i64,
}

fn default_memory_scope_global() -> BotMemoryScope {
    BotMemoryScope::Global
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotMemoryEvent {
    pub id: String,
    pub item_id: String,
    pub action: String,
    pub summary: String,
    #[serde(default)]
    pub category: BotMemoryCategory,
    #[ts(type = "number")]
    pub created_at: i64,
    #[serde(default)]
    pub reverted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct PublicBot {
    pub id: String,
    pub kind: BotKind,
    pub name: String,
    pub avatar: String,
    pub description: String,
    pub system_prompt: String,
    pub agent: AgentKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effort: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_binding: Option<BotSourceBinding>,
    pub workspace: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_workspace: Option<String>,
    pub allow_cross_workspace: bool,
    #[serde(default = "default_true")]
    pub auto_memory: bool,
    #[serde(default = "default_true")]
    pub proactive_notifications: bool,
    pub feishu: PublicBotFeishuConfig,
    pub feishu_status: BotFeishuRuntimeStatus,
    pub threads: Vec<BotThread>,
    #[serde(default)]
    pub tasks: Vec<BotTask>,
    #[serde(default)]
    pub memory_items: Vec<BotMemoryItem>,
    #[serde(default)]
    pub recent_memory_events: Vec<BotMemoryEvent>,
    #[serde(default)]
    pub unread_proactive_count: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latest_proactive_notice: Option<BotProactiveNotice>,
    #[serde(default)]
    pub notices: Vec<BotProactiveNotice>,
    #[ts(type = "number")]
    pub created_at: i64,
    #[ts(type = "number")]
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotFeishuInput {
    pub enabled: bool,
    #[serde(default)]
    pub domain: FeishuDomain,
    #[serde(default)]
    pub app_id: String,
    #[serde(default)]
    pub app_secret: Option<String>,
    #[serde(default)]
    pub group_trigger: FeishuGroupTrigger,
    #[serde(default = "default_true")]
    pub streaming_card: bool,
    #[serde(default)]
    pub access_policy: FeishuAccessPolicy,
    #[serde(default)]
    pub admin_users: Vec<BotFeishuAdmin>,
}

pub(super) fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotUpsertInput {
    pub name: String,
    #[serde(default)]
    pub avatar: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub system_prompt: String,
    pub agent: AgentKind,
    #[serde(default)]
    pub account_id: Option<String>,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub effort: Option<String>,
    #[serde(default)]
    pub source_binding: Option<BotSourceBinding>,
    #[serde(default)]
    pub custom_workspace: Option<String>,
    #[serde(default)]
    pub allow_cross_workspace: bool,
    #[serde(default = "default_true")]
    pub auto_memory: bool,
    #[serde(default = "default_true")]
    pub proactive_notifications: bool,
    #[serde(default)]
    pub feishu: Option<BotFeishuInput>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotFeishuProbeResult {
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot_open_id: Option<String>,
    pub ws_ready: bool,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "snake_case")]
pub enum BotMemoryScope {
    Global,
    Chat,
    User,
    Member,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotMemoryEntry {
    pub key: String,
    pub scope: BotMemoryScope,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chat_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chat_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub user_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub user_name: Option<String>,
    pub preview: String,
    pub has_content: bool,
    #[ts(type = "number")]
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotMemoryView {
    pub bot_id: String,
    pub key: String,
    pub scope: BotMemoryScope,
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chat_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chat_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub user_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub user_name: Option<String>,
    pub path: String,
    pub content: String,
    #[ts(type = "number")]
    pub updated_at: i64,
}

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
#[ts(rename_all = "camelCase")]
pub struct BotActionRequest {
    #[serde(rename = "type")]
    pub kind: String,
    pub request_id: String,
    pub action: BotAction,
}

#[derive(Debug, Clone, Deserialize, Serialize, TS)]
#[serde(tag = "kind", rename_all_fields = "camelCase")]
#[ts(tag = "kind", rename_all_fields = "camelCase")]
pub enum BotAction {
    #[serde(rename = "list")]
    List,
    #[serde(rename = "create")]
    Create { input: BotUpsertInput },
    #[serde(rename = "update")]
    Update {
        bot_id: String,
        input: BotUpsertInput,
    },
    #[serde(rename = "delete")]
    Delete { bot_id: String },
    #[serde(rename = "thread.create")]
    ThreadCreate {
        bot_id: String,
        #[serde(default)]
        title: Option<String>,
    },
    #[serde(rename = "thread.adopt")]
    ThreadAdopt { bot_id: String, session_id: String },
    #[serde(rename = "thread.archive")]
    ThreadArchive { bot_id: String, thread_id: String },
    #[serde(rename = "thread.dispatch")]
    ThreadDispatch {
        bot_id: String,
        task: String,
        #[serde(default)]
        thread_id: Option<String>,
        #[serde(default)]
        title: Option<String>,
    },
    #[serde(rename = "feishu.test")]
    FeishuTest {
        #[serde(default)]
        bot_id: Option<String>,
        #[serde(default)]
        domain: FeishuDomain,
        app_id: String,
        #[serde(default)]
        app_secret: Option<String>,
    },
    #[serde(rename = "feishu.reconnect")]
    FeishuReconnect { bot_id: String },
    #[serde(rename = "feishu.access.update")]
    FeishuAccessUpdate {
        bot_id: String,
        access_policy: FeishuAccessPolicy,
        #[serde(default)]
        admin_users: Vec<BotFeishuAdmin>,
    },
    #[serde(rename = "memory.read")]
    MemoryRead { bot_id: String },
    #[serde(rename = "memory.write")]
    MemoryWrite { bot_id: String, content: String },
    #[serde(rename = "memory.list")]
    MemoryList { bot_id: String },
    #[serde(rename = "memory.entry.read")]
    MemoryEntryRead { bot_id: String, key: String },
    #[serde(rename = "memory.entry.write")]
    MemoryEntryWrite {
        bot_id: String,
        key: String,
        content: String,
        #[serde(default)]
        label: Option<String>,
        #[serde(default)]
        chat_id: Option<String>,
        #[serde(default)]
        chat_name: Option<String>,
        #[serde(default)]
        user_id: Option<String>,
        #[serde(default)]
        user_name: Option<String>,
    },
    #[serde(rename = "memory.entry.delete")]
    MemoryEntryDelete { bot_id: String, key: String },
    #[serde(rename = "thread.ensure_primary")]
    ThreadEnsurePrimary { bot_id: String },
    #[serde(rename = "thread.mark_read")]
    ThreadMarkRead { bot_id: String, thread_id: String },
    #[serde(rename = "task.create")]
    TaskCreate { bot_id: String, input: BotTaskInput },
    #[serde(rename = "task.update")]
    TaskUpdate {
        bot_id: String,
        task_id: String,
        input: BotTaskUpdateInput,
    },
    #[serde(rename = "task.pause")]
    TaskPause { bot_id: String, task_id: String },
    #[serde(rename = "task.resume")]
    TaskResume { bot_id: String, task_id: String },
    #[serde(rename = "task.delete")]
    TaskDelete { bot_id: String, task_id: String },
    #[serde(rename = "task.run")]
    TaskRunNow { bot_id: String, task_id: String },
    #[serde(rename = "notices.ack")]
    NoticesAck {
        bot_id: String,
        #[serde(default)]
        notice_id: Option<String>,
    },
    #[serde(rename = "memory.item.add")]
    MemoryItemAdd {
        bot_id: String,
        #[serde(default)]
        category: BotMemoryCategory,
        content: String,
        #[serde(default)]
        scope: Option<BotMemoryScope>,
        #[serde(default)]
        pinned: Option<bool>,
        #[serde(default)]
        source: Option<BotMemorySource>,
    },
    #[serde(rename = "memory.item.update")]
    MemoryItemUpdate {
        bot_id: String,
        item_id: String,
        #[serde(default)]
        category: Option<BotMemoryCategory>,
        #[serde(default)]
        content: Option<String>,
        #[serde(default)]
        pinned: Option<bool>,
    },
    #[serde(rename = "memory.item.delete")]
    MemoryItemDelete { bot_id: String, item_id: String },
    #[serde(rename = "memory.item.restore")]
    MemoryItemRestore { bot_id: String, item_id: String },
}

#[derive(Debug, Clone, Serialize, TS)]
#[serde(rename_all = "camelCase")]
#[ts(rename_all = "camelCase")]
pub struct BotActionResult {
    #[serde(rename = "type")]
    pub kind: String,
    pub request_id: String,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot: Option<PublicBot>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bots: Option<Vec<PublicBot>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thread: Option<BotThread>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub probe: Option<BotFeishuProbeResult>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory: Option<BotMemoryView>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memories: Option<Vec<BotMemoryEntry>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<BotTask>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tasks: Option<Vec<BotTask>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_item: Option<BotMemoryItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory_items: Option<Vec<BotMemoryItem>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<crate::accounts::models::FeatureError>,
}

impl BotActionResult {
    pub fn success(request_id: &str) -> Self {
        Self {
            kind: "bot.result".into(),
            request_id: request_id.chars().take(100).collect(),
            ok: true,
            bot: None,
            bots: None,
            thread: None,
            session_id: None,
            probe: None,
            memory: None,
            memories: None,
            task: None,
            tasks: None,
            memory_item: None,
            memory_items: None,
            error: None,
        }
    }

    pub fn failure(request_id: &str, code: &str, message: impl Into<String>) -> Self {
        let message = message.into();
        Self {
            ok: false,
            error: Some(crate::accounts::models::FeatureError::new(code, &message)),
            ..Self::success(request_id)
        }
    }
}

#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub(super) struct StoredFeishuConfig {
    pub(super) enabled: bool,
    #[serde(default)]
    pub(super) domain: FeishuDomain,
    #[serde(default)]
    pub(super) app_id: String,
    #[serde(default)]
    pub(super) app_secret: String,
    #[serde(default)]
    pub(super) group_trigger: FeishuGroupTrigger,
    #[serde(default = "default_true")]
    pub(super) streaming_card: bool,
    #[serde(default)]
    pub(super) access_policy: FeishuAccessPolicy,
    #[serde(default)]
    pub(super) admin_users: Vec<BotFeishuAdmin>,
}

impl fmt::Debug for StoredFeishuConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("StoredFeishuConfig")
            .field("enabled", &self.enabled)
            .field("domain", &self.domain)
            .field("app_id", &self.app_id)
            .field(
                "app_secret",
                &if self.app_secret.is_empty() {
                    ""
                } else {
                    "[REDACTED]"
                },
            )
            .field("group_trigger", &self.group_trigger)
            .field("streaming_card", &self.streaming_card)
            .field("access_policy", &self.access_policy)
            .field("admin_users", &self.admin_users)
            .finish()
    }
}

impl StoredFeishuConfig {
    pub(super) fn connection_key(&self) -> (bool, FeishuDomain, &str, &str) {
        (
            self.enabled,
            self.domain,
            self.app_id.as_str(),
            self.app_secret.as_str(),
        )
    }
}

impl Default for StoredFeishuConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            domain: FeishuDomain::Feishu,
            app_id: String::new(),
            app_secret: String::new(),
            group_trigger: FeishuGroupTrigger::Mention,
            streaming_card: true,
            access_policy: FeishuAccessPolicy::AdminsOnly,
            admin_users: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct StoredBot {
    pub(super) id: String,
    pub(super) kind: BotKind,
    pub(super) name: String,
    pub(super) avatar: String,
    pub(super) description: String,
    pub(super) system_prompt: String,
    pub(super) agent: AgentKind,
    #[serde(default)]
    pub(super) account_id: Option<String>,
    #[serde(default)]
    pub(super) model: Option<String>,
    #[serde(default)]
    pub(super) effort: Option<String>,
    #[serde(default)]
    pub(super) source_binding: Option<BotSourceBinding>,
    #[serde(default)]
    pub(super) custom_workspace: Option<String>,
    #[serde(default)]
    pub(super) allow_cross_workspace: bool,
    #[serde(default = "default_true")]
    pub(super) auto_memory: bool,
    #[serde(default = "default_true")]
    pub(super) proactive_notifications: bool,
    #[serde(default)]
    pub(super) feishu: StoredFeishuConfig,
    pub(super) created_at: i64,
    pub(super) updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct BotTasksFile {
    pub(super) version: u32,
    #[serde(default)]
    pub(super) tasks: Vec<BotTask>,
    #[serde(default)]
    pub(super) notices: Vec<BotProactiveNotice>,
}

impl Default for BotTasksFile {
    fn default() -> Self {
        Self {
            version: TASKS_VERSION,
            tasks: Vec::new(),
            notices: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct BotMemoryItemsFile {
    pub(super) version: u32,
    #[serde(default)]
    pub(super) items: Vec<BotMemoryItem>,
    #[serde(default)]
    pub(super) events: Vec<BotMemoryEvent>,
}

impl Default for BotMemoryItemsFile {
    fn default() -> Self {
        Self {
            version: MEMORY_ITEMS_VERSION,
            items: Vec::new(),
            events: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct BotRegistryFile {
    pub(super) version: u32,
    pub(super) bots: Vec<StoredBot>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct BotThreadsFile {
    pub(super) version: u32,
    pub(super) threads: Vec<BotThread>,
    #[serde(default)]
    pub(super) feishu_chat_threads: HashMap<String, String>,
    #[serde(default)]
    pub(super) feishu_reply_threads: Vec<(String, String)>,
    #[serde(default)]
    pub(super) recent_senders: Vec<BotFeishuRecentSender>,
}

impl Default for BotThreadsFile {
    fn default() -> Self {
        Self {
            version: THREADS_VERSION,
            threads: Vec::new(),
            feishu_chat_threads: HashMap::new(),
            feishu_reply_threads: Vec::new(),
            recent_senders: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct StoredMemoryMeta {
    pub(super) key: String,
    pub(super) scope: BotMemoryScope,
    #[serde(default)]
    pub(super) custom_label: Option<String>,
    #[serde(default)]
    pub(super) chat_id: Option<String>,
    #[serde(default)]
    pub(super) chat_name: Option<String>,
    #[serde(default)]
    pub(super) user_id: Option<String>,
    #[serde(default)]
    pub(super) user_name: Option<String>,
    #[serde(default)]
    pub(super) created_at: i64,
    #[serde(default)]
    pub(super) updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct BotMemoryIndexFile {
    pub(super) version: u32,
    pub(super) entries: HashMap<String, StoredMemoryMeta>,
}

impl Default for BotMemoryIndexFile {
    fn default() -> Self {
        Self {
            version: MEMORY_INDEX_VERSION,
            entries: HashMap::new(),
        }
    }
}

pub struct FeishuMemoryTurnInput {
    pub bot_id: String,
    pub chat_id: String,
    pub is_group: bool,
    pub chat_name: Option<String>,
    pub sender_open_id: Option<String>,
    pub sender_name: Option<String>,
    pub sender_is_admin: bool,
    pub user_prompt: String,
}

#[derive(Debug, Clone, Default)]
pub struct FeishuThreadMetadata {
    pub chat_name: Option<String>,
    pub sender_id: Option<String>,
    pub sender_name: Option<String>,
    pub message_preview: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FeishuAccessDecision {
    pub allowed: bool,
    pub is_admin: bool,
    pub denial_reason: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FeishuIdentityInfo {
    pub is_admin: bool,
    pub access_policy: FeishuAccessPolicy,
    pub admin_count: usize,
}

pub struct PreparedFeishuTurn {
    pub augmented_prompt: String,
    pub thread_title_hint: String,
}

pub(super) struct WorkerSlot {
    pub(super) generation: u64,
    pub(super) config: StoredFeishuConfig,
    pub(super) stop: watch::Sender<bool>,
}

pub(super) struct BotsState {
    pub(super) registry: BotRegistryFile,
    pub(super) threads: HashMap<String, BotThreadsFile>,
    pub(super) memories: HashMap<String, BotMemoryIndexFile>,
    pub(super) tasks: HashMap<String, BotTasksFile>,
    pub(super) memory_items: HashMap<String, BotMemoryItemsFile>,
    pub(super) statuses: HashMap<String, BotFeishuRuntimeStatus>,
    pub(super) admin_mutation_seq: u64,
    pub(super) admin_mutations: HashMap<String, VecDeque<(u64, Option<PathBuf>)>>,
}

pub struct NonAdminWorkspaceGuard {
    pub(super) bot_id: String,
    pub(super) baseline_seq: u64,
    pub(super) bot: StoredBot,
    pub(super) snapshot: BTreeMap<PathBuf, Vec<u8>>,
}
