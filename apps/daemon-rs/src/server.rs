use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::convert::Infallible;
use std::path::Path as FsPath;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::extract::{DefaultBodyLimit, Path, Query, Request, State};
use axum::http::{HeaderMap, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{
    IntoResponse, Response, Sse,
    sse::{Event, KeepAlive},
};
use axum::{
    Json, Router,
    routing::{delete, get, post},
};
use base64::Engine;
use base64::prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD};
use futures_util::{Stream, stream};
use reqwest::Client;
use serde::Deserialize;
use serde_json::{Value as JsonValue, json};
use tokio::sync::{Semaphore, watch};

use crate::agent::Agents;
use crate::agent::{
    AgentCompactRequest, AgentModeSelection, AgentModelSelection, AgentSend,
    ApprovalPolicySelection, CancelCrossModelChild, CreateAgentSession, CreateCrossModelChild,
    CrossModelChildLogsQuery, CrossModelChildQuery, FollowUpCrossModelChild,
    MessageCrossModelChild, PermissionDecision, PermissionMode, QuestionDecision,
    ScheduleCrossModelCheck, UsageReport, UsageResult, mode_catalog,
};
use crate::auth::Token;
use crate::bots::{BotActionRequest, BotActionResult, BotsSupervisor, WorkRequest, WorkView};
use crate::database::Store;
use crate::error::{Error, ResourceBackpressure, Result};
use crate::orchestration::{
    self, AbandonDispatch, AbandonRun, ApplyTaskGraph, CancelTask, CleanupWorktree, CompleteRun,
    CreateGate, CreateRun, CreateRunGraph, CreateTask, DeleteRun, DispatchTask, InspectWorktree,
    MarkMessages, PostMessage, ResolveGate, SettleDispatch, StartAutomation, StartWorker,
    StopWorker,
};
use crate::pairing::{self, AuthFailure, DeviceRecord};
use crate::plugins::{
    PluginServiceList, PluginServiceSupervisor, PluginServiceView, PublicPluginDiscoveryResult,
};
use crate::project::{
    FsChunk, FsChunkQuery, FsContent, FsDone, FsListing, FsPathQuery, FsPathRequest, FsPutRequest,
    FsRenameRequest, FsWriteRequest, FsWritten, GitCommitRequest, GitDiffQuery, GitDiffResult,
    GitDone, GitHistoryResult, GitStageRequest, GitStatusResult, ProjectSearchRequest,
    SearchResult, WorkspaceSummaryResult,
};
use crate::protocol::*;
use crate::remote_crypto::{self, SecureChannel};
use crate::schedules::{
    ScheduleCreate, ScheduleRunResult, ScheduleUpdate, ScheduledAgentTask, Schedules,
};
use crate::swarm::{
    SwarmAction, SwarmActionResult, SwarmDetailResponse, SwarmListResponse, SwarmSupervisor,
};
use crate::terminal::{
    CreateTerminal, TerminalEvent, TerminalInput, TerminalPage, TerminalQuery, TerminalSize,
    TerminalSnapshot, runtime::Terminals,
};
use crate::worker::Database;
use prospero_protocol_rs::{
    DeviceList, DeviceRevoked, DeviceView, PairingCreate, PairingCreated, RelayUpdate, RelayView,
};

mod push;

#[derive(Clone)]
pub struct Api {
    pub database: Database,
    pub terminals: Terminals,
    pub agents: Agents,
    pub relay_status: crate::relay::RelayStatusHandle,
    pub schedules: Schedules,
    pub bots: BotsSupervisor,
    pub swarm: SwarmSupervisor,
    pub plugin_services: PluginServiceSupervisor,
    build_id: Arc<str>,
    token: Token,
    projection: Arc<Mutex<ProjectionState>>,
    projection_writer: Arc<tokio::sync::Mutex<()>>,
    changes: watch::Sender<u64>,
    stopping: watch::Sender<bool>,
    requests: Arc<Semaphore>,
    health_requests: Arc<Semaphore>,
    control_requests: Arc<Semaphore>,
    diagnostics_requests: Arc<Semaphore>,
    control_health: Arc<Mutex<ControlPlaneHealth>>,
    streams: Arc<Semaphore>,
    terminal_reads: Arc<Semaphore>,
    terminal_snapshots: Arc<Semaphore>,
    api_tests: Arc<Semaphore>,
    api_testing: Arc<tokio::sync::Mutex<std::collections::HashSet<String>>>,
    api_features: Arc<Semaphore>,
    session_actions: Arc<tokio::sync::Mutex<()>>,
    remote_config: Arc<tokio::sync::Mutex<()>>,
    dev_mode: bool,
    remote_ws_handshake_timeout: Duration,
}

const DEFAULT_DISPATCH_TIMEOUT_MS: i64 = 6 * 60 * 60 * 1000;
/// Idle worker sessions (structured or pty) are returned to the terminal
/// session pool much sooner than a stale dispatch so parked/abandoned workers
/// don't pile up and crowd out new session creation. The pool then maintains
/// itself and users rarely perceive the terminal capacity cap.
const DEFAULT_IDLE_WORKER_TIMEOUT_MS: i64 = 30 * 60 * 1000;
/// Manual Agent PTYs are user-owned, so reclaim them much more conservatively
/// and only after the terminal runtime verifies a recognized idle prompt.
const DEFAULT_IDLE_TERMINAL_TIMEOUT_MS: i64 = 6 * 60 * 60 * 1000;
const TERMINAL_RECLAIM_HIGH_WATER: usize = 48;

fn configured_dispatch_thresholds(value: impl Fn(&str) -> Option<String>) -> (i64, i64, i64) {
    let read = |name: &str, fallback: i64| {
        value(name)
            .and_then(|raw| raw.parse::<i64>().ok())
            .filter(|millis| *millis > 0)
            .unwrap_or(fallback)
    };
    (
        read("PROSPERO_STALE_DISPATCH_MS", DEFAULT_DISPATCH_TIMEOUT_MS),
        read(
            "PROSPERO_IDLE_WORKER_TIMEOUT_MS",
            DEFAULT_IDLE_WORKER_TIMEOUT_MS,
        ),
        read(
            "PROSPERO_IDLE_TERMINAL_TIMEOUT_MS",
            DEFAULT_IDLE_TERMINAL_TIMEOUT_MS,
        ),
    )
}

#[derive(Default)]
struct ProjectionState {
    initialized: bool,
    attention: i64,
    sessions: Option<(SessionSummary, Vec<SessionHead>)>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotifyConfig {
    url: String,
    deep_link: Option<String>,
}

#[derive(Deserialize)]
struct RuntimeConfig {
    notify: Option<NotifyConfig>,
}

impl Api {
    pub fn new(database: Database, token: Token) -> Self {
        Self::with_guard(database, token, None)
    }

    pub fn with_guard(database: Database, token: Token, guard: Option<std::path::PathBuf>) -> Self {
        let build_id: String = guard
            .as_deref()
            .and_then(|path| std::fs::read(path).ok())
            .map(|bytes| {
                use sha2::{Digest, Sha256};
                const HEX: &[u8; 16] = b"0123456789abcdef";
                let digest = Sha256::digest(bytes);
                let mut encoded = String::with_capacity(digest.len() * 2);
                for byte in digest {
                    encoded.push(HEX[(byte >> 4) as usize] as char);
                    encoded.push(HEX[(byte & 15) as usize] as char);
                }
                encoded
            })
            .unwrap_or_else(|| "development".into());
        let relay_status = crate::relay::RelayStatusHandle::new(database.directory());
        let guard_hash = guard.as_ref().map(|_| build_id.clone());
        let terminals = Terminals::with_guard(database.clone(), guard, guard_hash);
        let changes = terminals.changes();
        let agents = Agents::new(database.clone());
        let mut agent_changes = agents.changes().subscribe();
        let schedules = Schedules::new(database.directory(), agents.clone());
        let mut schedule_changes = schedules.changes();
        let bots = BotsSupervisor::new(database.clone(), agents.clone());
        let mut bot_changes = bots.changes();
        let swarm = SwarmSupervisor::new(database.clone(), agents.clone());
        let mut swarm_changes = swarm.changes();
        let plugin_services = PluginServiceSupervisor::new(database.directory());
        let shared_api = Self {
            terminals: terminals.clone(),
            agents: agents.clone(),
            relay_status: relay_status.clone(),
            schedules: schedules.clone(),
            bots: bots.clone(),
            swarm: swarm.clone(),
            plugin_services,
            build_id: build_id.into(),
            database: database.clone(),
            token: token.clone(),
            projection: Arc::new(Mutex::new(ProjectionState::default())),
            projection_writer: Arc::new(tokio::sync::Mutex::new(())),
            changes: changes.clone(),
            stopping: watch::channel(false).0,
            requests: Arc::new(Semaphore::new(128)),
            health_requests: Arc::new(Semaphore::new(4)),
            control_requests: Arc::new(Semaphore::new(16)),
            diagnostics_requests: Arc::new(Semaphore::new(1)),
            control_health: Arc::new(Mutex::new(ControlPlaneHealth::default())),
            streams: Arc::new(Semaphore::new(16)),
            terminal_reads: Arc::new(Semaphore::new(64)),
            terminal_snapshots: Arc::new(Semaphore::new(8)),
            api_tests: Arc::new(Semaphore::new(4)),
            api_testing: Arc::new(tokio::sync::Mutex::new(std::collections::HashSet::new())),
            api_features: Arc::new(Semaphore::new(4)),
            session_actions: Arc::new(tokio::sync::Mutex::new(())),
            remote_config: Arc::new(tokio::sync::Mutex::new(())),
            dev_mode: false,
            remote_ws_handshake_timeout: REMOTE_WS_HANDSHAKE_TIMEOUT,
        };
        let agent_api = shared_api.clone();
        tokio::spawn(async move {
            while agent_changes.changed().await.is_ok() {
                agent_api.publish();
            }
        });
        let schedule_api = shared_api.clone();
        tokio::spawn(async move {
            while schedule_changes.changed().await.is_ok() {
                schedule_api.publish();
            }
        });
        let bot_api = shared_api.clone();
        tokio::spawn(async move {
            while bot_changes.changed().await.is_ok() {
                bot_api.publish();
            }
        });
        // Apart from the Bots themselves: phones get the whole list on each of their changes.
        let mut work_changes = bots.work_changes();
        let work_api = shared_api.clone();
        tokio::spawn(async move {
            while work_changes.changed().await.is_ok() {
                work_api.publish();
            }
        });
        let swarm_api = shared_api.clone();
        tokio::spawn(async move {
            while swarm_changes.changed().await.is_ok() {
                swarm_api.publish();
            }
        });
        let monitor = shared_api.clone();
        tokio::spawn(async move {
            monitor.monitor_control_health().await;
        });
        let event_database = database.clone();
        let event_directory = database.directory().to_path_buf();
        let event_stopping = shared_api.stopping.subscribe();
        let event_agents = agents.clone();
        tokio::spawn(async move {
            if let Err(error) = orchestration::reliability_events::run_host_event_importer(
                event_database,
                event_directory,
                event_agents,
                event_stopping,
            )
            .await
            {
                eprintln!("Host event importer stopped: {error}");
            }
        });
        let operation_database = database.clone();
        let operation_directory = database.directory().to_path_buf();
        let operation_stopping = shared_api.stopping.subscribe();
        tokio::spawn(async move {
            if let Err(error) = orchestration::reliability_operations::run_outbox_dispatcher(
                operation_database,
                operation_directory,
                operation_stopping,
            )
            .await
            {
                eprintln!("execution operation dispatcher stopped: {error}");
            }
        });
        shared_api
    }

    async fn monitor_control_health(&self) {
        let mut stopped = self.stopping.subscribe();
        let mut interval = tokio::time::interval(Duration::from_secs(5));
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let (stale_after, idle_worker_timeout, idle_terminal_timeout) =
            configured_dispatch_thresholds(|name| std::env::var(name).ok());
        loop {
            tokio::select! {
                _ = stopped.changed() => break,
                _ = interval.tick() => {}
            }
            if *stopped.borrow() || !self.database.health().alive {
                break;
            }
            let sample = tokio::time::timeout(
                Duration::from_secs(1),
                self.database
                    .call_control("dispatch.reconcile", move |store| {
                        let report = store.recover_dispatches()?;
                        let activity = store.dispatch_activity_health(
                            crate::database::now().saturating_sub(stale_after),
                        )?;
                        let stale_idle_workers = store.stale_idle_worker_sessions(
                            crate::database::now().saturating_sub(idle_worker_timeout),
                            4,
                        )?;
                        let queued: i64 = store.connection.query_row(
                            "SELECT count(*) FROM orch_worker_starts WHERE phase='queued'",
                            [],
                            |row| row.get(0),
                        )?;
                        let recovered_run_ids = report
                            .settled
                            .iter()
                            .map(|dispatch| dispatch.run_id.clone())
                            .collect::<Vec<_>>();
                        let reliability = store.runtime_reliability_health()?;
                        Ok((
                            activity,
                            queued,
                            recovered_run_ids,
                            stale_idle_workers,
                            reliability,
                        ))
                    }),
            )
            .await
            .unwrap_or(Err(Error::Timeout));
            match sample {
                Ok((activity, queued, recovered_run_ids, stale_idle_workers, reliability)) => {
                    if let Ok(mut health) = self.control_health.lock() {
                        health.reliability = Some(reliability);
                        health.stale_dispatch_count = activity.stale_dispatch_count;
                        health.terminal_misalignment_count = activity.terminal_misalignment_count;
                        health.queued_start_count = queued;
                        health.sampled_at = Some(crate::database::now());
                        health.sampling_error = None;
                    }
                    if !recovered_run_ids.is_empty() {
                        self.publish();
                    }
                    let mut runs_to_kick = recovered_run_ids.into_iter().collect::<HashSet<_>>();
                    for session_id in stale_idle_workers {
                        match self
                            .agents
                            .close_stale_idle_worker(
                                &session_id,
                                crate::database::now().saturating_sub(idle_worker_timeout),
                            )
                            .await
                        {
                            Ok(Some(run_ids)) => runs_to_kick.extend(run_ids),
                            Ok(None) => {}
                            Err(error) => self.database.record_recent_error(
                                "worker.idle_timeout",
                                "agent_sessions",
                                &error.to_string(),
                            ),
                        }
                    }
                    for run_id in runs_to_kick {
                        let api = self.clone();
                        tokio::spawn(async move {
                            orchestration::kick_automation(&api.database, &api.agents, &run_id)
                                .await;
                            api.publish();
                        });
                    }
                    let terminal_count = self.terminals.count();
                    if terminal_count >= TERMINAL_RECLAIM_HIGH_WATER {
                        let target = terminal_count - (TERMINAL_RECLAIM_HIGH_WATER - 1);
                        match self
                            .terminals
                            .reclaim_idle_manual(
                                crate::database::now().saturating_sub(idle_terminal_timeout),
                                target,
                            )
                            .await
                        {
                            Ok(reclaimed) if reclaimed > 0 => self.publish(),
                            Ok(_) => {}
                            Err(error) => self.database.record_recent_error(
                                "terminal.idle_timeout",
                                "terminal_sessions",
                                &error.to_string(),
                            ),
                        }
                    }
                }
                Err(error) => {
                    if let Ok(mut health) = self.control_health.lock() {
                        health.sampling_error = Some(error.to_string());
                    }
                }
            }
            let services =
                tokio::time::timeout(Duration::from_secs(2), self.plugin_services.list()).await;
            if let Ok(Ok(services)) = services
                && let Ok(mut health) = self.control_health.lock()
            {
                health.unhealthy_plugin_services = services
                    .items
                    .iter()
                    .filter(|service| {
                        service.configured
                            && (service.health == crate::plugins::PluginServiceHealth::Unhealthy
                                || service.status == crate::plugins::PluginServiceStatus::Failed)
                    })
                    .count();
            }
        }
    }

    pub fn with_remote_ws_handshake_timeout(mut self, timeout: Duration) -> Self {
        self.remote_ws_handshake_timeout = timeout;
        self
    }

    pub fn with_dev_mode(mut self, dev_mode: bool) -> Self {
        self.dev_mode = dev_mode;
        self
    }

    pub fn remote_router(&self) -> Router {
        Router::new()
            .route("/ws", get(remote_ws))
            .with_state(self.clone())
    }

    pub fn router(&self) -> Router {
        Router::new()
            .route("/v1/health", get(health))
            .route("/v1/diagnostics", get(diagnostics))
            .route("/v1/devices", get(device_list))
            .route("/v1/push/targets/{sid}", get(push::targets))
            .route("/v1/devices/{id}", delete(device_revoke))
            .route("/v1/pairings", post(pairing_create))
            .route("/v1/relay", get(relay_get).patch(relay_update))
            .route("/ws", get(remote_ws))
            .route("/v1/shutdown", post(shutdown))
            .route("/v1/agent-sessions", post(create_agent))
            .route("/v1/agent-sessions/{id}/fork", post(fork_agent_chat))
            .route(
                "/v1/cross-model-children",
                get(list_all_cross_model_children),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children",
                get(list_cross_model_children).post(create_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}",
                get(get_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/logs",
                get(cross_model_child_logs),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/result",
                get(cross_model_child_result),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/message",
                post(message_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/follow-up",
                post(follow_up_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/cancel",
                post(cancel_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/redeliver",
                post(redeliver_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-children/{child}/ack",
                post(ack_cross_model_child),
            )
            .route(
                "/v1/agent-sessions/{id}/cross-model-checks",
                post(schedule_cross_model_check),
            )
            .route("/v1/conversations", get(conversation_search))
            .route("/v1/agent-sessions/queues", get(agent_queues))
            .route("/v1/usage", get(usage_route))
            .route("/v1/agent-sessions/{id}/send", post(agent_send))
            .route(
                "/v1/agent-sessions/{id}/suggestions",
                get(agent_suggestions),
            )
            .route(
                "/v1/agent-sessions/{id}/modes",
                get(agent_modes).post(set_agent_mode),
            )
            .route(
                "/v1/agent-sessions/{id}/models",
                get(agent_models).post(set_agent_model),
            )
            .route(
                "/v1/agent-sessions/{id}/model-source",
                post(switch_agent_model_source),
            )
            .route("/v1/agent-sessions/controls", get(agent_controls))
            .route(
                "/v1/agent-sessions/{id}/subagents/{subagent}/events",
                get(agent_subagent_events),
            )
            .route(
                "/v1/agent-sessions/{id}/subagents/{subagent}/send",
                post(agent_subagent_send),
            )
            .route("/v1/agent-sessions/{id}/interrupt", post(agent_interrupt))
            .route("/v1/agent-sessions/{id}/compact", post(agent_compact))
            .route(
                "/v1/agent-sessions/{id}/tool-output",
                get(agent_tool_output),
            )
            .route("/v1/agent-sessions/{id}/attachment", get(agent_attachment))
            .route(
                "/v1/sessions/{id}/workspace-summary",
                get(workspace_summary),
            )
            .route("/v1/sessions/{id}/fs/list", get(fs_list))
            .route("/v1/sessions/{id}/fs/files", get(fs_files))
            .route("/v1/sessions/{id}/fs/read", get(fs_read))
            .route("/v1/sessions/{id}/fs/write", post(fs_write))
            .route("/v1/sessions/{id}/fs/get", get(fs_get))
            .route("/v1/sessions/{id}/fs/put", post(fs_put))
            .route("/v1/sessions/{id}/fs/mkdir", post(fs_mkdir))
            .route("/v1/sessions/{id}/fs/remove", post(fs_remove))
            .route("/v1/sessions/{id}/fs/rename", post(fs_rename))
            .route("/v1/sessions/{id}/search", post(project_search))
            .route("/v1/sessions/{id}/git/status", get(git_status))
            .route("/v1/sessions/{id}/git/diff", get(git_diff))
            .route("/v1/sessions/{id}/git/patch", get(git_patch))
            .route("/v1/sessions/{id}/git/history", get(git_history))
            .route("/v1/sessions/{id}/git/stage", post(git_stage))
            .route("/v1/sessions/{id}/git/discard", post(git_discard))
            .route("/v1/sessions/{id}/git/commit", post(git_commit))
            .route("/v1/sessions/{id}/git/review", get(git_review))
            .route("/v1/sessions/{id}/git/apply", post(git_apply))
            .route("/v1/sessions/{id}/git/sync", post(git_sync))
            .route("/v1/sessions/{id}/git/branches", get(git_branches))
            .route("/v1/sessions/{id}/git/switch", post(git_switch))
            .route(
                "/v1/agent-sessions/{id}/approval-policy",
                post(agent_approval_policy),
            )
            .route("/v1/agent-sessions/{id}/permission", post(agent_permission))
            .route("/v1/agent-sessions/{id}/question", post(agent_question))
            .route("/v1/agent-sessions/{id}/queue", get(agent_queue))
            .route(
                "/v1/agent-sessions/{id}/queue/{queue_id}/remove",
                post(agent_queue_remove),
            )
            .route(
                "/v1/agent-sessions/{id}/queue/{queue_id}/guide",
                post(agent_queue_guide),
            )
            .route(
                "/v1/agent-sessions/{id}",
                axum::routing::delete(agent_close),
            )
            .route("/v1/terminals", post(create_terminal))
            .route("/v1/terminals/{id}/output", get(terminal_output))
            .route("/v1/terminals/{id}/snapshot", get(terminal_snapshot))
            .route("/v1/terminals/{id}/input", post(terminal_input))
            .route("/v1/terminals/{id}/resize", post(terminal_resize))
            .route("/v1/terminals/{id}/close", post(terminal_close))
            .route("/v1/terminals/{id}/stream", get(terminal_stream))
            .route(
                "/v1/terminals/{id}/stream-capabilities",
                get(terminal_stream_capabilities),
            )
            .route("/v1/sessions/{id}/archive", post(archive_session))
            .route("/v1/sessions/{id}/resume", post(resume_session))
            .route(
                "/v1/sessions/{id}/native-candidates",
                get(native_candidates),
            )
            .route("/v1/sessions", get(sessions))
            .route("/v1/sessions/sidebar", get(sidebar_sessions))
            .route("/v1/sessions/sidebar/lookup", post(sidebar_lookup))
            .route("/v1/skills", get(list_skills_route))
            .route("/v1/plugins", get(plugin_list))
            .route("/v1/plugin-services", get(plugin_service_status))
            .route(
                "/v1/plugin/{plugin}/service/{service}/start",
                post(plugin_service_start),
            )
            .route(
                "/v1/plugin/{plugin}/service/{service}/stop",
                post(plugin_service_stop),
            )
            .route(
                "/v1/plugin/{plugin}/service/{service}/restart",
                post(plugin_service_restart),
            )
            .route(
                "/v1/plugin/{plugin}/service/{service}/health",
                get(plugin_service_health),
            )
            .route("/v1/schedules", get(schedule_list).post(schedule_create))
            .route(
                "/v1/schedules/{id}",
                get(schedule_get)
                    .patch(schedule_update)
                    .delete(schedule_delete),
            )
            .route("/v1/schedules/{id}/pause", post(schedule_pause))
            .route("/v1/schedules/{id}/resume", post(schedule_resume))
            .route("/v1/schedules/{id}/run", post(schedule_run))
            .route("/v1/accounts", post(accounts_route))
            .route("/v1/model-sources", post(model_sources_route))
            .route("/v1/bots", get(bots_list_route).post(bots_action_route))
            .route(
                "/v1/bots/work",
                get(bot_work_route).post(bot_work_command_route),
            )
            .route(
                "/v1/swarms",
                get(swarms_list_route).post(swarms_action_route),
            )
            .route("/v1/swarms/{id}", get(swarms_get_route))
            .route("/v1/launch/models", get(launch_models))
            .route("/v1/sessions/summary", get(summary))
            .route("/v1/sessions/lookup", post(lookup))
            .route("/v1/workspaces", get(workspaces))
            .route(
                "/v1/workspaces/tabs",
                get(workspace_tabs).post(set_workspace_tabs),
            )
            .route("/v1/sessions/{id}", get(session).patch(rename))
            .route("/v1/sessions/{id}/contents", get(contents))
            .route("/v1/sessions/{id}/content/{content}", get(content))
            .route("/v1/sessions/{id}/timeline", get(timeline))
            .route("/v1/sessions/{id}/timeline/lookup", post(timeline_lookup))
            .route(
                "/v1/sessions/{id}/timeline/{record}/body",
                get(timeline_text),
            )
            .route("/v1/events", get(events))
            .route("/v1/events/stream", get(subscribe))
            .route("/v1/runs", get(list_runs).post(create_run))
            .route("/v1/runs/graph", post(create_run_graph))
            .route("/v1/runs/graph/apply", post(apply_task_graph))
            .route("/v1/runs/{id}", get(run_snapshot).delete(delete_run))
            .route("/v1/runs/{id}/ready", get(ready_tasks))
            .route("/v1/runs/{id}/task-activities", post(task_activities))
            .route("/v1/runs/{id}/complete", post(complete_run))
            .route("/v1/runs/{id}/abandon", post(abandon_run))
            .route(
                "/v1/runs/{id}/automation/start",
                post(start_automation_route),
            )
            .route(
                "/v1/runs/{id}/automation/pause",
                post(pause_automation_route),
            )
            .route("/v1/runs/{id}/gates", post(create_gate))
            .route("/v1/tasks", get(list_tasks).post(create_task))
            .route("/v1/tasks/{id}", get(task))
            .route("/v1/tasks/{id}/cancel", post(cancel_task))
            .route("/v1/tasks/{id}/retry", post(retry_task))
            .route("/v1/tasks/{id}/complete", post(complete_task))
            .route("/v1/tasks/{id}/fail", post(fail_task))
            .route("/v1/tasks/{id}/dispatch", post(dispatch_task))
            .route("/v1/operations/{id}", get(reliability_operation))
            .route("/v1/executions/{id}", get(reliability_execution))
            .route("/v1/executions/{id}/stop", post(reliability_stop))
            .route("/v1/executions/{id}/reconcile", post(reliability_reconcile))
            .route("/v1/executions/{id}/messages", post(reliability_message))
            .route("/v1/executions/{id}/results", post(reliability_result))
            .route("/v1/workers/start", post(start_worker_route))
            .route(
                "/v1/workers/start-operations/{id}",
                get(worker_start_operation).delete(cancel_worker_start_operation),
            )
            .route("/v1/workers/stop", post(stop_worker_route))
            .route("/v1/worktrees", get(list_worktrees))
            .route("/v1/worktrees/{id}", get(worktree_asset_route))
            .route("/v1/worktrees/{id}/inspect", post(inspect_worktree_route))
            .route("/v1/worktrees/{id}/cleanup", post(cleanup_worktree_route))
            .route("/v1/dispatches", get(list_dispatches))
            .route("/v1/dispatches/recover", post(recover_dispatches))
            .route("/v1/dispatches/{id}", get(dispatch))
            .route("/v1/dispatches/{id}/running", post(dispatch_running))
            .route("/v1/dispatches/{id}/settle", post(settle_dispatch))
            .route("/v1/dispatches/{id}/abandon", post(abandon_dispatch))
            .route("/v1/gates", get(list_gates))
            .route("/v1/gates/{id}/resolve", post(resolve_gate))
            .route("/v1/messages", get(list_messages).post(post_message))
            .route("/v1/messages/unread", get(unread_messages))
            .route("/v1/messages/read", post(mark_messages_read))
            .route("/v1/messages/{id}/answered", post(mark_message_answered))
            .fallback(|| async { ApiError(Error::NotFound) })
            // Image sends carry up to ~15 MiB of base64 payload (6 images).
            .layer(DefaultBodyLimit::max(16 * 1024 * 1024))
            .layer(middleware::from_fn_with_state(self.clone(), authorize))
            .with_state(self.clone())
    }

    pub fn publish(&self) {
        self.changes
            .send_modify(|version| *version = version.wrapping_add(1));
    }

    pub async fn run_status_projection(
        &self,
        port: u16,
        bind: Option<String>,
        control_token: String,
        mut stopping: watch::Receiver<bool>,
    ) {
        let mut changes = self.changes.subscribe();
        let mut interval = tokio::time::interval_at(
            tokio::time::Instant::now() + Duration::from_secs(1),
            Duration::from_secs(1),
        );
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        if let Err(error) = self
            .write_status_projection(port, bind.clone(), control_token.clone())
            .await
        {
            eprintln!("status projection failed: {error}");
        }
        crate::agent::agy::warm_catalog_in_background();
        let mut next_write = tokio::time::Instant::now() + Duration::from_millis(100);
        loop {
            tokio::select! {
                _ = interval.tick() => {},
                changed = changes.changed() => {
                    if changed.is_err() {
                        return;
                    }
                },
                changed = stopping.changed() => {
                    if changed.is_err() || *stopping.borrow() {
                        return;
                    }
                }
            }
            // Coalesce notifications while keeping the one-second heartbeat.
            tokio::select! {
                _ = tokio::time::sleep_until(next_write) => {},
                changed = stopping.changed() => {
                    if changed.is_err() || *stopping.borrow() { return; }
                    continue;
                },
            }
            changes.borrow_and_update();
            if let Err(error) = self
                .write_status_projection(port, bind.clone(), control_token.clone())
                .await
            {
                eprintln!("status projection failed: {error}");
            }
            next_write = tokio::time::Instant::now() + Duration::from_millis(100);
        }
    }

    pub async fn write_status_projection(
        &self,
        port: u16,
        bind: Option<String>,
        control_token: String,
    ) -> Result<()> {
        let _writer = self.projection_writer.lock().await;
        let cached = self
            .projection
            .lock()
            .map_err(|_| Error::Closed)?
            .sessions
            .clone();
        let (summary, sessions) = self
            .database
            .call(move |store| {
                let summary = store.session_summary(None)?;
                if let Some((previous, sessions)) = cached
                    && previous == summary
                {
                    return Ok((summary, sessions));
                }
                let active = store.sessions(SessionQuery {
                    cursor: None,
                    limit: Some(100),
                    lifecycle: Some(SessionLifecycle::Active),
                    workspace: None,
                    text: None,
                })?;
                let archived = store.sessions(SessionQuery {
                    cursor: None,
                    limit: Some(20),
                    lifecycle: Some(SessionLifecycle::Archived),
                    workspace: None,
                    text: None,
                })?;
                let mut sessions = active.items;
                sessions.extend(archived.items);
                Ok((summary, sessions))
            })
            .await?;
        self.projection.lock().map_err(|_| Error::Closed)?.sessions =
            Some((summary.clone(), sessions.clone()));
        let attention = summary.attention;
        let schedules = self.schedules.status_list_async().await.unwrap_or_default();
        let relay_status = self.relay_status.clone();
        tokio::task::spawn_blocking(move || {
            relay_status.write_minimal_status(crate::relay::RustDaemonStatusInput {
                port,
                bind,
                control_token,
                capabilities: health_capabilities(),
                session_summary: summary,
                sessions,
                schedules,
            })
        })
        .await
        .map_err(|_| Error::Closed)??;
        drop(_writer);
        self.notify_attention(attention).await;
        Ok(())
    }

    async fn notify_attention(&self, attention: i64) {
        let should_notify = {
            let Ok(mut state) = self.projection.lock() else {
                return;
            };
            let notify = state.initialized && attention > state.attention;
            state.initialized = true;
            state.attention = attention;
            notify
        };
        if !should_notify {
            return;
        }
        let Some(config) = load_notify_config(self.database.directory()) else {
            return;
        };
        if config.url.trim().is_empty() {
            return;
        }
        let url = config.deep_link.unwrap_or_else(|| "prospero://".into());
        let body = json!({
            "title": "Prospero 等待你的处理",
            "body": format!("{attention} 个审批或问题需要处理"),
            "message": format!("{attention} 个审批或问题需要处理"),
            "group": "Prospero",
            "tags": ["warning"],
            "level": "timeSensitive",
            "url": url,
            "click": url
        });
        let client = match Client::builder().timeout(Duration::from_secs(10)).build() {
            Ok(client) => client,
            Err(_) => return,
        };
        if !client
            .post(config.url)
            .json(&body)
            .send()
            .await
            .is_ok_and(|response| response.status().is_success())
        {
            eprintln!("notification delivery failed");
        }
    }
    pub fn stop(&self) {
        self.stopping.send_replace(true);
    }

    pub async fn wait_stopped(&self) {
        let mut stopped = self.stopping.subscribe();
        if *stopped.borrow() {
            return;
        }
        let _ = stopped.changed().await;
    }

    async fn call_control<T, F>(&self, name: &'static str, operation: F) -> Result<T>
    where
        T: Send + 'static,
        F: FnOnce(&mut Store) -> Result<T> + Send + 'static,
    {
        self.database.call_control(name, operation).await
    }

    async fn call<T, F>(&self, operation: F) -> Result<T>
    where
        T: Send + 'static,
        F: FnOnce(&mut Store) -> Result<T> + Send + 'static,
    {
        tokio::time::timeout(Duration::from_secs(5), self.database.call(operation))
            .await
            .map_err(|_| Error::Timeout)?
    }
}

pub struct ApiError(pub Error);
impl From<Error> for ApiError {
    fn from(error: Error) -> Self {
        Self(error)
    }
}
impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let status = match &self.0 {
            Error::Unauthorized => StatusCode::UNAUTHORIZED,
            Error::Forbidden => StatusCode::FORBIDDEN,
            Error::Invalid(_) => StatusCode::BAD_REQUEST,
            Error::Feature(code, _) if matches!(code.as_str(), "busy" | "conflict" | "in_use") => {
                StatusCode::CONFLICT
            }
            Error::Feature(code, _) if code == "not_found" => StatusCode::NOT_FOUND,
            Error::Feature(code, _) if code == "unauthorized" => StatusCode::UNAUTHORIZED,
            Error::Feature(_, _) => StatusCode::BAD_REQUEST,
            Error::NotFound => StatusCode::NOT_FOUND,
            Error::Conflict
            | Error::AlreadyRunning
            | Error::InUse
            | Error::ApiTestBusy
            | Error::ApiTestInFlight => StatusCode::CONFLICT,
            Error::Busy
            | Error::Backpressure(_)
            | Error::Closed
            | Error::DatabaseUnavailable(_) => StatusCode::SERVICE_UNAVAILABLE,
            Error::Timeout => StatusCode::GATEWAY_TIMEOUT,
            Error::DatabaseOperationFailed(_) => StatusCode::INTERNAL_SERVER_ERROR,
            _ => StatusCode::INTERNAL_SERVER_ERROR,
        };
        let body = self.0.public();
        let retry_after = body.retry_after_ms;
        let mut response = (status, Json(body)).into_response();
        if let Some(delay) = retry_after
            && let Ok(value) = delay.div_ceil(1000).max(1).to_string().parse()
        {
            response.headers_mut().insert("retry-after", value);
        }
        response
    }
}

async fn authorize(State(api): State<Api>, request: Request, next: Next) -> Response {
    if request.headers().contains_key("origin") {
        return ApiError(Error::Forbidden).into_response();
    }
    let is_remote_ws = request.uri().path() == "/ws";
    if !is_remote_ws
        && (request.headers().get_all("authorization").iter().count() != 1
            || !request
                .headers()
                .get("authorization")
                .and_then(|value| value.to_str().ok())
                .is_some_and(|value| api.token.accepts(value)))
    {
        return ApiError(Error::Unauthorized).into_response();
    }
    let path = request.uri().path();
    let (requests, capacity, resource) = match path {
        "/v1/health" => (&api.health_requests, 4, "health_requests"),
        "/v1/diagnostics" => (&api.diagnostics_requests, 1, "diagnostics_requests"),
        _ if request.method() == axum::http::Method::POST && control_request(path) => {
            (&api.control_requests, 16, "control_requests")
        }
        _ => (&api.requests, 128, "http_requests"),
    };
    let operation = request_operation(request.method().as_str(), path);
    let Ok(_permit) = requests.clone().try_acquire_owned() else {
        api.database.record_rejection(&operation, resource);
        api.database
            .record_recent_error(&operation, resource, "HTTP request capacity exhausted");
        return ApiError(Error::Backpressure(ResourceBackpressure {
            retry_after_ms: 250,
            operation,
            resource: resource.into(),
            queue_depth: capacity,
            queue_capacity: capacity,
            side_effect_committed: Some(false),
        }))
        .into_response();
    };
    let request_timeout = if request.method() == axum::http::Method::POST
        && (matches!(
            path,
            "/v1/terminals" | "/v1/agent-sessions" | "/v1/bots" | "/v1/bots/work" | "/v1/swarms"
        ) || path.starts_with("/v1/agent-sessions/")
            || path.ends_with("/archive")
            || path.ends_with("/resume")
            || path == "/v1/workers/start"
            || (path.starts_with("/v1/schedules/") && path.ends_with("/run")))
    {
        Duration::from_secs(180)
    } else if path == "/v1/accounts" {
        Duration::from_secs(90)
    } else if matches!(path, "/v1/launch/models" | "/v1/events") {
        Duration::from_secs(35)
    } else {
        Duration::from_secs(10)
    };
    let terminal_input = request.method() == axum::http::Method::POST
        && request
            .uri()
            .path()
            .strip_prefix("/v1/terminals/")
            .and_then(|path| path.strip_suffix("/input"))
            .is_some_and(|id| !id.is_empty() && !id.contains('/'));
    let mut response = if terminal_input {
        next.run(request).await
    } else {
        match tokio::time::timeout(request_timeout, next.run(request)).await {
            Ok(response) => response,
            Err(_) => ApiError(Error::Timeout).into_response(),
        }
    };
    response
        .headers_mut()
        .insert("cache-control", "no-store".parse().unwrap());
    response
        .headers_mut()
        .insert("x-content-type-options", "nosniff".parse().unwrap());
    response
}

fn control_request(path: &str) -> bool {
    matches!(path, "/v1/workers/stop" | "/v1/shutdown")
        || (path.starts_with("/v1/executions/")
            && ["/stop", "/results", "/reconcile"]
                .iter()
                .any(|suffix| path.ends_with(suffix)))
        || ((path.starts_with("/v1/tasks/") || path.starts_with("/v1/runs/"))
            && ["/complete", "/fail", "/cancel", "/abandon"]
                .iter()
                .any(|suffix| path.ends_with(suffix)))
        || ((path.starts_with("/v1/terminals/") || path.starts_with("/v1/agent-sessions/"))
            && ["/close", "/interrupt"]
                .iter()
                .any(|suffix| path.ends_with(suffix)))
}

fn request_operation(method: &str, path: &str) -> String {
    match path {
        "/v1/workers/start" => "worker.start".into(),
        "/v1/workers/stop" => "worker.stop".into(),
        _ if method == "POST" && path.starts_with("/v1/tasks/") && path.ends_with("/complete") => {
            "task.complete".into()
        }
        _ if method == "POST" && path.starts_with("/v1/tasks/") && path.ends_with("/fail") => {
            "task.fail".into()
        }
        _ => format!("http.{}", method.to_ascii_lowercase()),
    }
}

const WS_MAX_PAYLOAD: usize = 16 * 1024 * 1024;
const REMOTE_WS_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

async fn remote_ws(State(api): State<Api>, ws: WebSocketUpgrade) -> Response {
    let Ok(permit) = api.streams.clone().try_acquire_owned() else {
        api.database
            .record_rejection("websocket.open", "websocket_streams");
        api.database.record_recent_error(
            "websocket.open",
            "websocket_streams",
            "WebSocket stream capacity exhausted",
        );
        return ApiError(Error::Backpressure(ResourceBackpressure {
            retry_after_ms: 1000,
            operation: "websocket.open".into(),
            resource: "websocket_streams".into(),
            queue_depth: 16,
            queue_capacity: 16,
            side_effect_committed: Some(false),
        }))
        .into_response();
    };
    ws.max_message_size(WS_MAX_PAYLOAD)
        .max_frame_size(WS_MAX_PAYLOAD)
        .on_upgrade(move |socket| handle_remote_ws(api, socket, permit))
}

const CLOSE_AUTH_FAILED: u16 = 4001;
const CLOSE_PROTOCOL: u16 = 4003;
const CLOSE_REVOKED: u16 = 4004;

async fn handle_remote_ws(
    api: Api,
    mut socket: WebSocket,
    _permit: tokio::sync::OwnedSemaphorePermit,
) {
    let first = match tokio::time::timeout(
        api.remote_ws_handshake_timeout,
        recv_text_frame(&mut socket),
    )
    .await
    {
        Ok(Ok(Some(text))) => text,
        Ok(Ok(None)) => return,
        Ok(Err(_)) | Err(_) => {
            close_ws(&mut socket, CLOSE_PROTOCOL, "handshake error").await;
            return;
        }
    };
    let home = api.database.directory().to_path_buf();
    let identity = match pairing::load_identity(&home) {
        Ok(identity) => identity,
        Err(_) => {
            close_ws(&mut socket, CLOSE_REVOKED, "not paired").await;
            return;
        }
    };
    let responded = match remote_crypto::server_handshake_respond(&first, &identity.secret_key) {
        Ok(responded) => responded,
        Err(_) => {
            close_ws(&mut socket, CLOSE_PROTOCOL, "handshake error").await;
            return;
        }
    };
    if socket
        .send(Message::Text(responded.frame.into()))
        .await
        .is_err()
    {
        return;
    }
    let hello_frame = match tokio::time::timeout(
        api.remote_ws_handshake_timeout,
        recv_text_frame(&mut socket),
    )
    .await
    {
        Ok(Ok(Some(text))) => text,
        Ok(Ok(None)) => return,
        Ok(Err(_)) | Err(_) => {
            close_ws(&mut socket, CLOSE_PROTOCOL, "handshake error").await;
            return;
        }
    };
    let accepted = match remote_crypto::server_handshake_accept(responded.state, &hello_frame) {
        Ok(accepted) => accepted,
        Err(_) => {
            close_ws(&mut socket, CLOSE_PROTOCOL, "handshake error").await;
            return;
        }
    };
    let token = accepted
        .hello
        .get("token")
        .and_then(JsonValue::as_str)
        .unwrap_or_default();
    let client_pub_key = accepted
        .hello
        .get("clientPubKey")
        .and_then(JsonValue::as_str)
        .unwrap_or_default();
    let authenticated = {
        let _guard = api.remote_config.lock().await;
        pairing::authenticate(&home, token, client_pub_key)
    };
    let device = match authenticated {
        Ok(Ok(device)) => device,
        Ok(Err(AuthFailure::UnknownToken | AuthFailure::KeyMismatch)) => {
            let mut channel = accepted.channel;
            let _ = send_remote_handshake(
                &mut socket,
                &mut channel,
                &json!({"type":"error","code":"auth_failed","message":"invalid token, or device key changed"}),
            )
            .await;
            close_ws(&mut socket, CLOSE_AUTH_FAILED, "auth failed").await;
            return;
        }
        Err(_) => {
            close_ws(&mut socket, CLOSE_AUTH_FAILED, "auth failed").await;
            return;
        }
    };
    let mut channel = accepted.channel;
    let binary =
        accepted.protocol_version >= 16 && accepted.hello["clientInfo"]["binaryBox"] == true;
    let lanes = binary && accepted.hello["clientInfo"]["boxLanes"] == true;
    let initial_sessions = match send_hello_ok(
        &api,
        &mut socket,
        &mut channel,
        accepted.protocol_version,
        binary,
        lanes,
    )
    .await
    {
        Ok(sessions) => sessions,
        Err(_) => return,
    };
    channel.binary = binary;
    channel.lanes = lanes;
    let (response_tx, mut response_rx) = tokio::sync::mpsc::channel(8);
    let mut state = RemoteWsState {
        terminal_utf8: accepted.protocol_version >= 16
            && accepted.hello["clientInfo"]["terminalUtf8"] == true,
        response_tx: Some(response_tx),
        session_revisions: initial_sessions
            .into_iter()
            .filter_map(|session| {
                Some((
                    session.get("id")?.as_str()?.to_owned(),
                    serde_json::to_string(&session).ok()?,
                ))
            })
            .collect(),
        ..RemoteWsState::default()
    };
    let mut changes = api.changes.subscribe();
    let mut bot_changes = api.bots.changes();
    let mut swarm_changes = api.swarm.changes();
    let mut metadata_tick = tokio::time::interval(REMOTE_METADATA_MIN_INTERVAL);
    metadata_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut revoke_check = tokio::time::interval(Duration::from_millis(500));
    revoke_check.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut socket = RemoteSocket::new(socket);
    loop {
        let writable = socket.writable() && !state.parked;
        if writable {
            state.schedule_terminal_reads(&api.terminals);
        }
        tokio::select! {
            event = socket.next_event() => {
                let frame = match event {
                    Ok(Some(frame)) => frame,
                    Ok(None) => continue,
                    Err(_) => return,
                };
                let opened = match frame {
                    Message::Binary(bytes) if channel.binary => channel.open_box(&bytes),
                    Message::Text(text) if !channel.binary => channel.open(&text),
                    // Older clients may send the JSON envelope with either WS opcode.
                    Message::Binary(bytes) => match std::str::from_utf8(&bytes) {
                        Ok(text) => channel.open(text),
                        Err(_) => Err(Error::Invalid("invalid envelope".into())),
                    },
                    Message::Text(_) => Err(Error::Invalid("expected binary box".into())),
                    // Axum has already queued the Pong.
                    Message::Ping(_) | Message::Pong(_) => continue,
                    Message::Close(_) => return,
                };
                let message = match opened {
                    Ok(message) => message,
                    Err(_) => {
                        close_ws(&mut socket.inner, CLOSE_PROTOCOL, "crypto").await;
                        return;
                    }
                };
                if remote_device_revoked(&home, &device.token) {
                    close_revoked(&mut socket, &mut channel).await;
                    return;
                }
                let context = RemoteRequest::from_message(&message);
                let was_parked = state.parked;
                if let Err(error) = route_remote_ws_message(
                    &api,
                    &mut socket,
                    &mut channel,
                    &mut state,
                    &device,
                    accepted.protocol_version,
                    message,
                )
                .await
                    && send_remote_json(&mut socket, &mut channel, &context.failure(&error))
                        .await
                        .is_err()
                {
                    return;
                }
                if !was_parked && state.parked {
                    let (sender, receiver) = tokio::sync::mpsc::channel(8);
                    response_rx = receiver;
                    state.response_tx = Some(sender);
                }
            }
            Some(response) = response_rx.recv(), if writable => {
                if send_remote_json(&mut socket, &mut channel, &response).await.is_err() {
                    return;
                }
            }
            changed = changes.changed(), if writable => {
                if changed.is_err() {
                    return;
                }
                if flush_remote_ws_changes(&api, &mut socket, &mut channel, &mut state).await.is_err() {
                    return;
                }
            }
            bot_changed = bot_changes.changed(), if writable => {
                if bot_changed.is_ok() {
                    let bots = api.bots.list_public().await;
                    if send_remote_json(&mut socket, &mut channel, &json!({ "type": "bots.changed", "bots": bots })).await.is_err() {
                        return;
                    }
                }
            }
            swarm_changed = swarm_changes.changed(), if writable => {
                if swarm_changed.is_ok()
                    && let Ok(swarms) = api.swarm.list_summaries().await
                    && send_remote_json(&mut socket, &mut channel, &json!({ "type": "swarm.changed", "swarms": swarms })).await.is_err()
                {
                    return;
                }
            }
            Some(done) = state.pty_reads.join_next_with_id(), if writable && !state.pty_reads.is_empty() => {
                let (task, (sid, page)) = match done {
                    Ok(done) => done,
                    Err(error) if error.is_cancelled() => continue,
                    Err(_) => return,
                };
                if !state.finish_terminal_read(&sid, task) { continue; }
                if flush_remote_terminal_page(&api, &mut socket, &mut channel, &mut state, sid, page).await.is_err() { return; }
            }
            _ = metadata_tick.tick(), if writable && state.metadata_dirty => {
                if flush_remote_ws_metadata(&api, &mut socket, &mut channel, &mut state).await.is_err() { return; }
            }
            _ = revoke_check.tick() => {
                if remote_device_revoked(&home, &device.token) {
                    close_revoked(&mut socket, &mut channel).await;
                    return;
                }
            }
        }
    }
}

mod remote_socket;
use remote_socket::RemoteSocket;

const REMOTE_PTY_ACK_WINDOW: i64 = 2048;
const REMOTE_PTY_PAGE_CREDIT: usize = 4;
const REMOTE_PTY_COLLAPSE: i64 = 256;
const REMOTE_PTY_READ_LIMIT: usize = 8;
const REMOTE_PTY_LONG_READS: usize = 4;
const REMOTE_METADATA_MIN_INTERVAL: Duration = Duration::from_millis(120);

// A connection gets a new identity on every take. A delayed release from a
// dead socket can never undo the next connection's claim.
struct PhoneSizing {
    terminals: Terminals,
    sid: String,
    owner: String,
}

impl Drop for PhoneSizing {
    fn drop(&mut self) {
        if self.owner.is_empty() {
            return;
        }
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            let (terminals, sid, owner) =
                (self.terminals.clone(), self.sid.clone(), self.owner.clone());
            runtime.spawn(async move {
                let _ = terminals.phone_size(&sid, &owner, "release", None).await;
            });
        }
    }
}

#[derive(Default)]
struct RemoteWsState {
    parked: bool,
    terminal_utf8: bool,
    sizing: HashMap<String, PhoneSizing>,
    pty_attachments: HashMap<String, RemotePtyAttachment>,
    pty_reads: tokio::task::JoinSet<(String, Result<TerminalPage>)>,
    chat_attachments: HashMap<String, RemoteChatAttachment>,
    /// One for each conversation that a phone has open.
    chat_watches: HashMap<String, crate::agent::Watching>,
    session_revisions: HashMap<String, String>,
    response_tx: Option<tokio::sync::mpsc::Sender<JsonValue>>,
    fork_requests: HashSet<String>,
    orchestration_snapshot: Option<String>,
    orchestration_stamp: Option<(i64, u64)>,
    last_metadata_flush: Option<Instant>,
    metadata_dirty: bool,
}

#[derive(Debug)]
struct RemotePtyAttachment {
    last_sent_seq: i64,
    last_ack_seq: i64,
    pending: bool,
    replay_until: i64,
    compact: bool,
    snapshot_first: bool,
    draining: bool,
    reading: Option<tokio::task::AbortHandle>,
    last_read: Option<Instant>,
    wait_ms: u32,
    interactive: bool,
    fast_lane: bool,
    snapshot_barrier: u64,
    collapse_after: i64,
    outstanding: VecDeque<i64>,
}

impl RemotePtyAttachment {
    fn watching(last: i64, compact: bool) -> Self {
        Self {
            last_ack_seq: last,
            last_sent_seq: last,
            pending: true,
            compact,
            snapshot_first: true,
            draining: false,
            reading: None,
            last_read: None,
            wait_ms: 0,
            interactive: false,
            fast_lane: false,
            snapshot_barrier: 0,
            replay_until: 0,
            collapse_after: 0,
            outstanding: VecDeque::new(),
        }
    }

    fn legacy(last: i64, compact: bool, replay_until: i64) -> Self {
        let mut att = Self::watching(last, compact);
        att.snapshot_first = false;
        att.replay_until = replay_until;
        att
    }

    fn watch_echo(&mut self) {
        self.interactive = true;
        self.pending = true;
    }

    // Never let a small tail overtake a large page on the same terminal.
    // Its next read starts at the same cursor once the old lane drains.
    fn select_lane(&mut self, fast: bool) -> bool {
        if self.fast_lane != fast && !self.outstanding.is_empty() {
            self.draining = true;
            self.pending = true;
            return false;
        }
        self.fast_lane = fast;
        true
    }

    fn empty_page(&mut self, exited: bool) {
        // A zero-wait probe, archived session or old host returning early
        // should sleep until input or a change, never spin on empty pages.
        self.pending |= !exited
            && self.wait_ms > 0
            && self
                .last_read
                .is_some_and(|start| start.elapsed() >= Duration::from_millis(self.wait_ms.into()));
    }

    fn can_send(&self) -> bool {
        !self.draining
            && self.last_sent_seq.saturating_sub(self.last_ack_seq) < REMOTE_PTY_ACK_WINDOW
            && (!self.snapshot_first || self.outstanding.len() < REMOTE_PTY_PAGE_CREDIT)
    }

    fn sent(&mut self, seq: i64, more: bool) {
        self.last_sent_seq = seq;
        self.pending |= more;
        if self.snapshot_first {
            self.outstanding.push_back(seq);
        }
    }

    fn acknowledge_frame(&mut self, seq: i64, bulk_through: u64) {
        // A second viewer can replace an attachment at the same sequence.
        // Its snapshot must arrive before an old fast ACK releases output.
        if bulk_through >= self.snapshot_barrier {
            self.acknowledge(seq);
        }
    }

    fn acknowledge(&mut self, seq: i64) {
        if seq < self.last_ack_seq || seq > self.last_sent_seq {
            return;
        }
        if !self.can_send() {
            self.pending = true;
        }
        self.last_ack_seq = seq;
        while self.outstanding.front().is_some_and(|s| *s <= seq) {
            self.outstanding.pop_front();
        }
        if self.outstanding.is_empty() {
            self.draining = false;
        }
    }

    fn should_collapse(&self, latest: i64) -> bool {
        self.snapshot_first
            && self.last_sent_seq >= self.replay_until.max(self.collapse_after)
            && latest.saturating_sub(self.last_sent_seq) > REMOTE_PTY_COLLAPSE
    }
}

impl Drop for RemotePtyAttachment {
    fn drop(&mut self) {
        if let Some(read) = self.reading.take() {
            read.abort();
        }
    }
}

impl RemoteWsState {
    // Interactive panes first, then round-robin. A busy pane cannot keep
    // claiming every free slot while another waits behind it.
    fn next_terminal_read(
        panes: &mut HashMap<String, RemotePtyAttachment>,
    ) -> Option<(&String, &mut RemotePtyAttachment)> {
        panes
            .iter_mut()
            .filter(|(_, att)| att.pending && att.reading.is_none() && att.can_send())
            .min_by_key(|(_, att)| (!att.interactive, att.last_read))
    }

    // The PTY already wakes readers on output. Wait there instead of polling
    // every 12ms or waiting up to 250ms for the next database checkpoint.
    // One outstanding read per viewer, only while there is credit. Bound
    // concurrent requests to the shared terminal host even with many panes.
    fn schedule_terminal_reads(&mut self, terminals: &Terminals) {
        while self.pty_reads.len() < REMOTE_PTY_READ_LIMIT {
            let active = self.pty_reads.len();
            let Some((sid, att)) = Self::next_terminal_read(&mut self.pty_attachments) else {
                break;
            };
            let wait = if active < REMOTE_PTY_LONG_READS {
                2000
            } else if att.interactive && active + 1 < REMOTE_PTY_READ_LIMIT {
                250
            } else {
                0
            };
            let query = TerminalQuery {
                after_seq: Some(att.last_sent_seq),
                wait_ms: Some(wait),
            };
            att.pending = false;
            att.interactive = false;
            att.last_read = Some(Instant::now());
            att.wait_ms = wait;
            let (sid, terminals) = (sid.clone(), terminals.clone());
            att.reading = Some(self.pty_reads.spawn(async move {
                let page = terminals.read(sid.clone(), query).await;
                (sid, page)
            }));
        }
    }

    // A read may already have completed when detach or resync replaces its
    // attachment. Its result must not advance the new screen's cursor.
    fn finish_terminal_read(&mut self, sid: &str, task: tokio::task::Id) -> bool {
        let Some(att) = self.pty_attachments.get_mut(sid) else {
            return false;
        };
        if att.reading.as_ref().is_none_or(|read| read.id() != task) {
            return false;
        }
        att.reading = None;
        true
    }
}

#[derive(Debug, Clone)]
struct RemoteChatAttachment {
    cursor_updated_seq: i64,
    last_event_seq: i64,
    started_tools: HashSet<String>,
}

async fn recv_text_frame(socket: &mut WebSocket) -> Result<Option<String>> {
    loop {
        match socket.recv().await {
            Some(Ok(Message::Text(text))) => return Ok(Some(text.to_string())),
            Some(Ok(Message::Binary(bytes))) => {
                return String::from_utf8(bytes.to_vec())
                    .map(Some)
                    .map_err(|_| Error::Invalid("binary WebSocket frame is not UTF-8".into()));
            }
            Some(Ok(Message::Ping(bytes))) => {
                if socket.send(Message::Pong(bytes)).await.is_err() {
                    return Ok(None);
                }
            }
            Some(Ok(Message::Pong(_))) => {}
            Some(Ok(Message::Close(_))) | None => return Ok(None),
            Some(Err(_)) => return Err(Error::Closed),
        }
    }
}

async fn close_ws(socket: &mut WebSocket, code: u16, reason: &str) {
    let close = Message::Close(Some(CloseFrame {
        code,
        reason: reason.to_owned().into(),
    }));
    let _ = tokio::time::timeout(Duration::from_secs(1), socket.send(close)).await;
    // The other side answers a close with one of its own. A connection that is
    // dropped before that answer arrives is reset, and the reset can reach the
    // other side before it has read why it was refused.
    let _ = tokio::time::timeout(Duration::from_millis(500), async {
        while let Some(Ok(message)) = socket.recv().await {
            if matches!(message, Message::Close(_)) {
                break;
            }
        }
    })
    .await;
}

// The WS close code cannot reach a QUIC reader. Send the same decision
// inside an authenticated frame when the writer has no outstanding replies.
async fn close_revoked(socket: &mut RemoteSocket, channel: &mut SecureChannel) {
    if channel.lanes
        && socket.writable()
        && let Ok(bytes) = channel.seal_box(
            &json!({"type":"error","code":"auth_failed","revoked":true,"message":"device revoked"}),
        )
    {
        let _ = tokio::time::timeout(
            Duration::from_millis(250),
            socket.inner.send(Message::Binary(bytes.into())),
        )
        .await;
    }
    close_ws(&mut socket.inner, CLOSE_REVOKED, "revoked").await;
}

fn remote_device_revoked(home: &FsPath, token: &str) -> bool {
    pairing::load_devices(home).map_or(true, |devices| {
        !devices.iter().any(|device| device.token == token)
    })
}

async fn send_remote_handshake(
    socket: &mut WebSocket,
    channel: &mut SecureChannel,
    value: &JsonValue,
) -> Result<()> {
    let frame = Message::Text(channel.seal(value)?.into());
    tokio::time::timeout(REMOTE_WS_HANDSHAKE_TIMEOUT, socket.send(frame))
        .await
        .map_err(|_| Error::Timeout)?
        .map_err(|_| Error::Closed)
}

async fn send_remote_json(
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    value: &JsonValue,
) -> Result<()> {
    send_remote_reply(socket, channel, value, false).await
}

async fn send_remote_reply(
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    value: &JsonValue,
    fast: bool,
) -> Result<()> {
    let frame = if channel.binary {
        Message::Binary(channel.seal_reply(value, !fast)?.into())
    } else {
        Message::Text(channel.seal(value)?.into())
    };
    socket.enqueue(frame).await
}

async fn send_hello_ok(
    api: &Api,
    socket: &mut WebSocket,
    channel: &mut SecureChannel,
    protocol_version: u8,
    binary: bool,
    lanes: bool,
) -> Result<Vec<JsonValue>> {
    let sessions = remote_session_infos(api, load_remote_sessions(api).await?).await?;
    let host = negotiated_host(protocol_version, binary, lanes);
    send_remote_handshake(
        socket,
        channel,
        &json!({"type":"hello.ok","host":host,"sessions":sessions}),
    )
    .await?;
    Ok(sessions)
}

fn negotiated_host(protocol_version: u8, binary: bool, lanes: bool) -> JsonValue {
    let mut host = remote_host_info(protocol_version);
    if binary {
        host["capabilities"]
            .as_array_mut()
            .unwrap()
            .push(json!("box.binary.v1"));
    }
    if lanes {
        host["capabilities"]
            .as_array_mut()
            .unwrap()
            .push(json!("box.lanes.v1"));
    }
    if binary && !lanes {
        host["capabilities"]
            .as_array_mut()
            .unwrap()
            .push(json!("relay.park.v1"));
    }
    host
}

fn remote_host_info(protocol_version: u8) -> JsonValue {
    let mut capabilities = vec![
        "session.create-result.v1",
        "session.create-model.v1",
        "session.fork.v1",
        "session.lifecycle.v1",
        "term.phone-size.v1",
        "push.v1",
        "session.codex-fork.v1",
        "session.claude-fork.v1",
        "session.terminal-fork-picker.v1",
        "terminal.remote.v1",
        "terminal.snapshot-base64.v1",
        "terminal.resume.v1",
        "terminal.utf8.v1",
        "terminal.tail-attach.v1",
        "agent.accounts.v1",
        "agent.api-profiles.v1",
        "agent.api-protocols.v1",
        "agent.api-validation.v1",
        "agent.api-engine-validation.v1",
        "agent.account.api.models",
        "agent.account.config",
        "subagent.history.v1",
        "workspace.summary.v1",
        "fs.put-ack.v1",
        "orchestration.snapshot.v1",
        "orchestration.manual.v1",
        "orchestration.graph.v1",
        "orchestration.management.v1",
        "orchestration.lifecycle.v1",
        "orchestration.run-lifecycle.v1",
        "orchestration.worktrees.v1",
        "conversation.search.v1",
        "chat.attachment-previews.v1",
        "agent.deepseek-harness.v1",
        "model.sources.v1",
        "bots.v1",
        "swarm.v1",
        "orchestration.automation.v1",
        "operations.query.v1",
        "executions.query.v1",
        "scheduled-agents.v1",
    ];
    if cfg!(windows) {
        capabilities.push("workspace.roots-mkdir.v1");
    }
    json!({
        "name": std::env::var("HOSTNAME").unwrap_or_else(|_| "localhost".into()),
        "daemonVersion": env!("CARGO_PKG_VERSION"),
        "protocolVersion": remote_crypto::PROTOCOL_VERSION,
        "minimumProtocolVersion": remote_crypto::MIN_PROTOCOL_VERSION,
        "negotiatedProtocolVersion": protocol_version,
        "capabilities": capabilities,
        "platform": std::env::consts::OS,
        "arch": std::env::consts::ARCH,
        "daemonStartedAt": SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_millis() as u64)
            .unwrap_or(0),
        "tmuxManaged": false,
    })
}

fn remote_session_info(head: SessionHead) -> JsonValue {
    let archived = head.lifecycle == SessionLifecycle::Archived
        && head.native_session.as_ref().is_none_or(|native| {
            if head.kind == SessionKind::Structured {
                native.state != "archiving"
            } else {
                !matches!(native.state.as_str(), "archiving" | "failed")
            }
        });
    let mut value = json!({
        "id": head.id,
        "archived": archived,
        "revision": head.revision,
        "agent": head.agent,
        "kind": head.kind,
        "title": head.title,
        "cwd": head.workspace,
        "status": match head.status {
            SessionStatus::WaitingPermission => "waiting_approval",
            SessionStatus::Failed => "died",
            SessionStatus::Completed if head.kind == SessionKind::Pty => "done",
            SessionStatus::Completed => "completed",
            SessionStatus::Idle => "idle",
            SessionStatus::Starting => "starting",
            SessionStatus::Running => "running",
            SessionStatus::WaitingInput => "waiting_input",
        },
        "pendingPermissions": usize::from(head.status == SessionStatus::WaitingPermission),
        "pendingQuestions": usize::from(head.status == SessionStatus::WaitingInput),
        "createdAt": head.created_at,
        "cols": 80,
        "rows": 24,
    });
    for (key, field) in [
        ("accountId", head.account_id),
        ("model", head.model),
        ("effort", head.effort),
    ] {
        if let Some(field) = field {
            value[key] = field.into();
        }
    }
    if let Some(native) = head.native_session {
        value["nativeSession"] = json!(native);
    }
    if let Some(policy) = head.approval_policy {
        value["approvalPolicy"] = json!(policy);
    }
    if let Some(state) = head.agent_state {
        value["agentState"] = state.into();
        value["agentStateAt"] = json!(head.agent_state_at);
    }
    if let Some(busy_since) = head.busy_since {
        value["busySince"] = busy_since.into();
    }
    value
}

async fn load_remote_sessions(api: &Api) -> Result<Vec<SessionHead>> {
    api.call(|store| {
        let mut sessions = store
            .sessions(SessionQuery {
                limit: Some(100),
                lifecycle: Some(SessionLifecycle::Active),
                ..SessionQuery::default()
            })?
            .items;
        sessions.extend(
            store
                .sessions(SessionQuery {
                    limit: Some(20),
                    lifecycle: Some(SessionLifecycle::Archived),
                    ..SessionQuery::default()
                })?
                .items,
        );
        Ok(sessions)
    })
    .await
}

fn remote_approval_policy(policy: &str) -> &str {
    match policy {
        "auto" | "yolo" => "yolo",
        "standard" => "standard",
        _ => "strict",
    }
}

async fn remote_session_infos(api: &Api, heads: Vec<SessionHead>) -> Result<Vec<JsonValue>> {
    let controls = api.agents.controls().await?.controls;
    // What waits for a turn to end: the phone lists it above its message
    // field, and takes its own copy of the message out of the conversation.
    let queues = api.agents.queues().await?.queues;
    heads
        .into_iter()
        .map(|head| {
            let control = controls
                .iter()
                .find(|control| control.session_id == head.id);
            let queue = queues.iter().find(|queue| queue.session_id == head.id);
            let mut value = remote_session_info(head);
            if let Some(queue) = queue {
                value["messageQueue"] = serde_json::to_value(&queue.items)?;
            }
            if let Some(control) = control {
                value["agentControls"] = serde_json::to_value(control)?;
                value["approvalPolicy"] = remote_approval_policy(&control.approval_policy).into();
            }
            Ok(value)
        })
        .collect()
}

fn remote_session_fork(
    api: &Api,
    state: &mut RemoteWsState,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let request_id = require_str(&message, "requestId")?.to_owned();
    crate::database::validate_id(&sid)?;
    crate::database::validate_text(&request_id, 100, false)?;
    if state.fork_requests.contains(&request_id) {
        return Ok(());
    }
    if state.fork_requests.len() >= 128 {
        return Err(Error::Busy);
    }
    let sender = state.response_tx.clone().ok_or(Error::Closed)?;
    let permit = api
        .api_features
        .clone()
        .try_acquire_owned()
        .map_err(|_| Error::Busy)?;
    state.fork_requests.insert(request_id.clone());
    let api = api.clone();
    let allow_shell = device.allow_shell;
    tokio::spawn(async move {
        let _permit = permit;
        let result = fork_session(&api, &sid, allow_shell).await;
        let response = match result {
            Ok(head) => {
                json!({"type":"session.fork.result","sid":sid,"requestId":request_id,"ok":true,"session":remote_session_info(head)})
            }
            Err(error) => {
                json!({"type":"session.fork.result","sid":sid,"requestId":request_id,"ok":false,"error":error.to_string(),"code":remote_error_code(&error)})
            }
        };
        let _ = sender.send(response).await;
    });
    Ok(())
}

fn remote_session_lifecycle(
    api: &Api,
    state: &mut RemoteWsState,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let request_id = require_str(&message, "requestId")?.to_owned();
    let kind = require_str(&message, "type")?.to_owned();
    crate::database::validate_id(&sid)?;
    crate::database::validate_text(&request_id, 100, false)?;
    let key = format!("{kind}:{request_id}");
    if state.fork_requests.contains(&key) {
        return Ok(());
    }
    if state.fork_requests.len() >= 128 {
        return Err(Error::Busy);
    }
    let sender = state.response_tx.clone().ok_or(Error::Closed)?;
    let permit = api
        .api_features
        .clone()
        .try_acquire_owned()
        .map_err(|_| Error::Busy)?;
    if kind != "session.native-candidates" {
        state.fork_requests.insert(key);
    }
    let api = api.clone();
    let allow_shell = device.allow_shell;
    tokio::spawn(async move {
        let _permit = permit;
        let result: Result<JsonValue> = async {
            if kind == "session.native-candidates" {
                let rows = api
                    .terminals
                    .native_candidates(&sid, message["query"].as_str().unwrap_or_default().into())
                    .await?;
                Ok(json!({"conversations":rows}))
            } else {
                let native = message["nativeId"].as_str().map(str::to_owned);
                let head =
                    session_lifecycle(&api, &sid, kind == "session.archive", native, allow_shell)
                        .await?;
                Ok(json!({"session":remote_session_info(head)}))
            }
        }
        .await;
        let mut response = json!({"type":"session.lifecycle.result","sid":sid,"requestId":request_id,"ok":result.is_ok()});
        match result {
            Ok(fields) => response
                .as_object_mut()
                .unwrap()
                .extend(fields.as_object().unwrap().clone()),
            Err(error) => {
                response["error"] = error.to_string().into();
                response["code"] = match &error {
                    Error::Feature(code, _) => code.as_str(),
                    _ => remote_error_code(&error),
                }
                .into();
            }
        }
        let _ = sender.send(response).await;
    });
    Ok(())
}

async fn route_remote_ws_message(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    device: &DeviceRecord,
    protocol_version: u8,
    message: JsonValue,
) -> Result<()> {
    let kind = message
        .get("type")
        .and_then(JsonValue::as_str)
        .unwrap_or("");
    if state.parked && !matches!(kind, "connection.resume" | "connection.ping") {
        return Err(Error::Conflict);
    }
    match kind {
        // Keep the already admitted fallback idle after an upgrade. It owns
        // no PTY, sizing lease, chat subscription or pending result channel.
        // The main loop continues to check revocation and authenticate every
        // frame. Neither direction resets its nonce on resume.
        "connection.park" if channel.binary && !channel.lanes => {
            *state = RemoteWsState {
                parked: true,
                terminal_utf8: state.terminal_utf8,
                fork_requests: std::mem::take(&mut state.fork_requests),
                ..RemoteWsState::default()
            };
            send_remote_json(socket, channel, &json!({"type":"connection.parked"})).await
        }
        "connection.resume" if state.parked => {
            let sessions = remote_session_infos(api, load_remote_sessions(api).await?).await?;
            let host = negotiated_host(protocol_version, true, false);
            send_remote_json(socket, channel, &json!({"type":"hello.ok","host":host,"sessions":sessions})).await?;
            state.session_revisions = sessions.into_iter().filter_map(|session| {
                Some((session.get("id")?.as_str()?.to_owned(), serde_json::to_string(&session).ok()?))
            }).collect();
            state.parked = false;
            Ok(())
        }
        "push.register" | "push.respond" => {
            let result = push::remote(api, device, message).await;
            send_remote_json(socket, channel, &result).await
        }
        "connection.ping" => {
            let id = message.get("id").and_then(JsonValue::as_str).unwrap_or("");
            let mut pong = json!({"type":"connection.pong","id":id});
            if channel.lanes {
                pong["bulkThrough"] = channel.bulk_sent().into();
            }
            send_remote_reply(socket, channel, &pong, true).await
        }
        "session.create" => remote_session_create(api, socket, channel, device, message).await,
        "session.history" => {
            let request_id = require_str(&message, "requestId")?;
            let cursor = message["cursor"].as_str().map(str::to_owned);
            let page = api.call(move |store| store.sessions(SessionQuery { cursor, limit: Some(50), lifecycle: Some(SessionLifecycle::Archived), ..SessionQuery::default() })).await?;
            let sessions = remote_session_infos(api, page.items).await?;
            let mut response = json!({"type":"session.history.result","requestId":request_id,"sessions":sessions});
            if let Some(cursor) = page.next_cursor { response["nextCursor"] = cursor.into(); }
            send_remote_json(socket, channel, &response).await
        },
        "session.archive" | "session.resume" | "session.native-candidates" => {
            let sid = require_str(&message, "sid")?.to_owned();
            let request_id = require_str(&message, "requestId")?.to_owned();
            match remote_session_lifecycle(api, state, device, message) {
                Ok(()) => Ok(()),
                Err(error) => send_remote_json(socket, channel, &json!({"type":"session.lifecycle.result","sid":sid,"requestId":request_id,"ok":false,"error":error.to_string(),"code":remote_error_code(&error)})).await,
            }
        },
        "session.fork" => {
            let sid = require_str(&message, "sid")?.to_owned();
            let request_id = require_str(&message, "requestId")?.to_owned();
            match remote_session_fork(api, state, device, message) {
                Ok(()) => Ok(()),
                Err(error) => send_remote_json(socket, channel, &json!({"type":"session.fork.result","sid":sid,"requestId":request_id,"ok":false,"error":error.to_string(),"code":remote_error_code(&error)})).await,
            }
        },
        "session.attach" => remote_session_attach(api, socket, channel, state, message).await,
        "session.detach" => {
            let sid = require_str(&message, "sid")?;
            state.sizing.remove(sid);
            state.pty_attachments.remove(sid);
            state.chat_attachments.remove(sid);
            state.chat_watches.remove(sid);
            Ok(())
        }
        "agent.accounts.list"
        | "agent.account.create"
        | "agent.account.api.create"
        | "agent.account.api.configure"
        | "agent.account.api.test"
        | "agent.account.api.models.get"
        | "agent.account.config.get"
        | "agent.account.config.set"
        | "agent.account.rename"
        | "agent.account.default"
        | "agent.account.login"
        | "agent.account.credential.set"
        | "agent.account.logout"
        | "agent.account.delete" => remote_accounts_control(api, socket, channel, message).await,
        "model.source.action" => remote_model_sources_control(api, socket, channel, message).await,
        "bot.action" => remote_bots_control(api, socket, channel, device, message).await,
        "swarm.action" => remote_swarm_control(api, socket, channel, device, message).await,
        "launch.models.get" => remote_launch_models(api, socket, channel, message).await,
        "agent.models.get" => remote_agent_models(api, socket, channel, message).await,
        "agent.modes.get" => remote_agent_modes(api, socket, channel, message).await,
        "agent.model.set" => remote_agent_model_set(api, socket, channel, message).await,
        "agent.mode.set" => remote_agent_mode_set(api, socket, channel, message).await,
        "agent.compact" => remote_agent_compact(api, socket, channel, message).await,
        "tool.output.get" => remote_tool_output(api, socket, channel, message).await,
        "chat.attachment.get" => remote_chat_attachment(api, socket, channel, message).await,
        "approval.policy.set" => remote_approval_policy_set(api, message).await,
        "session.interrupt" => {
            let sid = require_str(&message, "sid")?;
            signal_session(api, sid, false).await
        }
        "session.kill" => {
            let sid = require_str(&message, "sid")?;
            signal_session(api, sid, true).await
        }
        "permission.respond" => remote_permission_respond(api, message).await,
        "question.respond" => remote_question_respond(api, message).await,
        "subagent.send" => remote_subagent_send(api, message).await,
        "subagent.history.get" => remote_subagent_history(api, socket, channel, message).await,
        "usage.get" => remote_usage(api, socket, channel, message).await,
        "schedule.list"
        | "schedule.get"
        | "schedule.create"
        | "schedule.update"
        | "schedule.pause"
        | "schedule.resume"
        | "schedule.delete"
        | "schedule.run" => {
            remote_schedule_control(api, socket, channel, device, protocol_version, message).await
        }
        "orchestration.operation.get" | "orchestration.execution.get" => {
            remote_execution_query(api, socket, channel, device, message).await
        }
        "orchestration.snapshot" => {
            let stamp = remote_orchestration_stamp(api).await?;
            let snapshot = load_orchestration_snapshot(api).await?;
            state.orchestration_stamp = Some(stamp);
            state.orchestration_snapshot = Some(serde_json::to_string(&snapshot)?);
            send_remote_json(
                socket,
                channel,
                &json!({"type":"orchestration.snapshot","snapshot":snapshot}),
            )
            .await
        }
        "orchestration.gate.resolve"
        | "orchestration.run.create"
        | "orchestration.run.complete"
        | "orchestration.run.abandon"
        | "orchestration.run.delete"
        | "orchestration.task.create"
        | "orchestration.task.cancel"
        | "orchestration.task.retry"
        | "orchestration.graph.create"
        | "orchestration.graph.apply"
        | "orchestration.automation.start"
        | "orchestration.automation.pause"
        | "orchestration.worktree.inspect"
        | "orchestration.worktree.cleanup" => {
            remote_orchestration_control(api, socket, channel, device, message).await
        }
        "orchestration.worker.start" | "orchestration.worker.stop" => {
            remote_orchestration_control(api, socket, channel, device, message).await
        }
        "conversation.search" => remote_conversation_search(api, socket, channel, message).await,
        "workspace.list" => remote_workspace_list(socket, channel, message).await,
        "workspace.summary" => remote_workspace_summary(api, socket, channel, message).await,
        "fs.list" => remote_fs_list(api, socket, channel, message).await,
        "fs.read" => remote_fs_read(api, socket, channel, message).await,
        "fs.get" => remote_fs_get(api, socket, channel, message).await,
        "fs.write" => remote_fs_write(api, socket, channel, message).await,
        "fs.put" => remote_fs_put(api, socket, channel, message).await,
        "fs.mkdir" => remote_fs_mkdir(api, socket, channel, message).await,
        "fs.remove" => remote_fs_remove(api, socket, channel, message).await,
        "fs.rename" => remote_fs_rename(api, socket, channel, message).await,
        "git.status" => remote_git_status(api, socket, channel, message).await,
        "git.diff" => remote_git_diff(api, socket, channel, message).await,
        "git.history" => remote_git_history(api, socket, channel, message).await,
        "git.stage" => remote_git_stage(api, socket, channel, message).await,
        "git.discard" => remote_git_discard(api, socket, channel, message).await,
        "git.commit" => remote_git_commit(api, socket, channel, message).await,
        "chat.send" => {
            let sid = require_str(&message, "sid")?;
            let text = message
                .get("text")
                .and_then(JsonValue::as_str)
                .unwrap_or("")
                .to_owned();
            let delivery = message
                .get("delivery")
                .and_then(JsonValue::as_str)
                .map(str::to_owned);
            let attachments = message
                .get("attachments")
                .cloned()
                .map(serde_json::from_value)
                .transpose()?
                .unwrap_or_default();
            let preview_text = text.clone();
            let effective_text = api.bots.prepare_app_turn(sid, &text).await.unwrap_or(text);
            api.agents.send(sid, effective_text, delivery, attachments).await?;
            api.bots.touch_session_message(sid, &preview_text).await;
            api.publish();
            Ok(())
        }
        "chat.queue.remove" => {
            let sid = require_str(&message, "sid")?;
            let queue_id = require_str(&message, "queueId")?;
            api.agents.remove_queued(sid, queue_id).await?;
            api.publish();
            Ok(())
        }
        "chat.queue.guide" => {
            let sid = require_str(&message, "sid")?;
            let queue_id = require_str(&message, "queueId")?;
            api.agents.guide_queued(sid, queue_id).await?;
            api.publish();
            Ok(())
        }
        "term.input" => {
            if !device.allow_shell {
                return send_remote_json(
                    socket,
                    channel,
                    &json!({"type":"error","code":"shell_not_allowed","message":"shell access is not allowed"}),
                )
                .await;
            }
            let sid = require_str(&message, "sid")?;
            let data_b64 = require_str(&message, "dataB64")?.to_owned();
            api.terminals.remote_input(sid, TerminalInput { data_b64 }).await?;
            if let Some(att) = state.pty_attachments.get_mut(sid) { att.watch_echo(); }
            Ok(())
        }
        "term.size" => {
            let sid = require_str(&message, "sid")?;
            let action = require_str(&message, "action")?;
            let size = if matches!(action, "take" | "fit") && (action == "fit" || message.get("cols").is_some() || message.get("rows").is_some()) {
                Some(crate::terminal::validate_size(TerminalSize {
                    cols: require_u16(&message, "cols")?,
                    rows: require_u16(&message, "rows")?,
                })?)
            } else {
                None
            };
            let result = if !device.allow_shell || !state.pty_attachments.contains_key(sid) {
                Err(Error::Conflict)
            } else if action == "take" {
                let lease = PhoneSizing {
                    terminals: api.terminals.clone(),
                    sid: sid.to_owned(),
                    owner: uuid::Uuid::new_v4().to_string(),
                };
                api.terminals.phone_size(sid, &lease.owner, action, size).await.map(|_| {
                    state.sizing.insert(sid.to_owned(), lease);
                })
            } else if action == "release" {
                // The acknowledgement follows the actual restore. The guard
                // handles an interrupted request or a dropped connection.
                if let Some(mut lease) = state.sizing.remove(sid) {
                    api.terminals.phone_size(sid, &lease.owner, "release", None).await.map(|_| lease.owner.clear())
                } else {
                    Ok(())
                }
            } else if let Some(lease) = state.sizing.get(sid)
                && matches!(action, "fit" | "renew")
            {
                api.terminals.phone_size(sid, &lease.owner, action, size).await
            } else {
                Err(Error::Conflict)
            };
            if result.is_ok() && action != "renew" && let Some(att) = state.pty_attachments.get_mut(sid) {
                att.watch_echo();
            }
            let mut reply = json!({"type":"term.size.state", "action":action, "sid":sid,
                "owned":result.is_ok() && action != "release"});
            if let Err(error) = result {
                state.sizing.remove(sid);
                reply["error"] = json!(error.to_string());
            }
            send_remote_json(socket, channel, &reply).await
        }
        "term.resize" => {
            if !device.allow_shell {
                return send_remote_json(
                    socket,
                    channel,
                    &json!({"type":"error","code":"shell_not_allowed","message":"shell access is not allowed"}),
                )
                .await;
            }
            let sid = require_str(&message, "sid")?;
            let cols = require_u16(&message, "cols")?;
            let rows = require_u16(&message, "rows")?;
            // The desktop pane that holds the controller lease owns the PTY
            // geometry. A phone that cannot resize keeps rendering at that
            // size; reporting it as an error would toast on every layout pass.
            match api
                .terminals
                .resize(sid, crate::terminal::validate_size(TerminalSize { cols, rows })?)
                .await
            {
                Err(Error::Conflict) => Ok(()),
                other => other,
            }
        }
        "term.ack" => {
            let sid = require_str(&message, "sid")?;
            let seq = message.get("seq").and_then(JsonValue::as_i64).unwrap_or(0);
            if let Some(att) = state.pty_attachments.get_mut(sid) {
                att.acknowledge_frame(seq, message["bulkThrough"].as_u64().unwrap_or(0));
            }
            Ok(())
        }
        _ => {
            send_remote_json(
                socket,
                channel,
                &json!({"type":"error","code":"bad_message","message":format!("unsupported message type: {kind}")}),
            )
            .await
        }
    }
}

// Concurrent requests share a connection. Retain only routing fields when the
// handler takes ownership of a message, never a chat body, answer or attachment.
#[derive(Default)]
struct RemoteRequest {
    kind: Option<String>,
    sid: Option<String>,
    request_id: Option<String>,
    path: Option<String>,
}

impl RemoteRequest {
    fn from_message(message: &JsonValue) -> Self {
        let field = |key: &str| message.get(key).and_then(JsonValue::as_str);
        // No response is awaited for cursor acknowledgments.
        if matches!(field("type"), Some("term.ack" | "connection.ping")) {
            return Self::default();
        }
        let copy = |key, max| field(key).filter(|v| v.len() <= max).map(str::to_owned);
        Self {
            kind: copy("type", 128),
            sid: copy("sid", 512),
            request_id: copy("requestId", 512),
            path: copy("path", 4096),
        }
    }

    fn failure(self, error: &Error) -> JsonValue {
        let mut body = json!({
            "type":"error", "code":remote_error_code(error), "message":error.to_string(),
        });
        for (key, value) in [
            ("requestType", self.kind),
            ("sid", self.sid),
            ("requestId", self.request_id),
            ("path", self.path),
        ] {
            if let Some(value) = value {
                body[key] = value.into();
            }
        }
        body
    }
}

async fn send_http_json_response(
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    response: Response,
) -> Result<()> {
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), 16 * 1024 * 1024)
        .await
        .map_err(|_| Error::Closed)?;
    let value: JsonValue = serde_json::from_slice(&bytes)?;
    if status.is_success() || value.get("type").and_then(JsonValue::as_str).is_some() {
        send_remote_json(socket, channel, &value).await
    } else {
        let code = value
            .get("code")
            .and_then(JsonValue::as_str)
            .unwrap_or("bad_message");
        let message = value
            .get("message")
            .and_then(JsonValue::as_str)
            .unwrap_or("request failed");
        send_remote_json(
            socket,
            channel,
            &json!({"type":"error","code":code,"message":message}),
        )
        .await
    }
}

async fn remote_accounts_control(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let response = accounts_route(State(api.clone()), Ok(Json(message))).await;
    send_http_json_response(socket, channel, response).await
}

async fn remote_model_sources_control(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let control: crate::accounts::sources::SourceControl = serde_json::from_value(message)?;
    let response = model_sources_route(State(api.clone()), Ok(Json(control))).await;
    send_http_json_response(socket, channel, response).await
}

async fn remote_bots_control(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    let request: BotActionRequest = serde_json::from_value(message)?;
    if !is_read_only_bot_action(&request.action)
        && (!device.allow_shell || !device.can_orchestrate())
    {
        let failure = BotActionResult::failure(
            &request.request_id,
            "forbidden",
            "这台设备没有 Bot 管理或执行权限",
        );
        let response = Json(failure).into_response();
        return send_http_json_response(socket, channel, response).await;
    }
    let response = execute_bot_action(api, request, None).await;
    send_http_json_response(socket, channel, response).await
}

async fn remote_swarm_control(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    let payload = message.get("action").cloned().unwrap_or(message);
    let action: SwarmAction = serde_json::from_value(payload)?;
    let read_only = matches!(
        action,
        SwarmAction::List
            | SwarmAction::Get { .. }
            | SwarmAction::Read { .. }
            | SwarmAction::Status { .. }
            | SwarmAction::Models { .. }
            | SwarmAction::Channel {
                op: crate::swarm::SwarmChannelOp::List,
                ..
            }
    );
    if !read_only && (!device.allow_shell || !device.can_orchestrate()) {
        let failure = SwarmActionResult::failure("forbidden", "这台设备没有 Swarm 管理或执行权限");
        return send_http_json_response(socket, channel, Json(failure).into_response()).await;
    }
    let result = api.swarm.handle_action(action).await;
    send_http_json_response(socket, channel, Json(result).into_response()).await
}

async fn remote_launch_models(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let request_id = require_str(&message, "requestId")?.to_owned();
    let agent = require_str(&message, "agent")?;
    let account_id = message
        .get("accountId")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let mut out = json!({"type":"launch.models","requestId":request_id,"agent":agent,"models":[]});
    match agent {
        "deepseek" => match crate::agent::Agents::deepseek_launch_catalog().await {
            Ok(catalog) => {
                let catalog = serde_json::to_value(catalog)?;
                out["models"] = catalog["models"].clone();
                out["presets"] = catalog["presets"].clone();
                out["currentModel"] = catalog["currentModel"].clone();
                out["currentEffort"] = catalog["currentEffort"].clone();
                out["currentPreset"] = catalog["currentPreset"].clone();
            }
            Err(error) => out["error"] = json!(error.to_string()),
        },
        "opencode" => {
            let result = match account_id.as_deref() {
                Some(id) => {
                    profile_launch_catalog(
                        api,
                        id,
                        crate::protocol::AgentKind::Opencode,
                        "OpenCode",
                    )
                    .await
                }
                None => crate::agent::Agents::opencode_launch_catalog().await,
            };
            match result {
                Ok(catalog) => {
                    let catalog = serde_json::to_value(catalog)?;
                    out["models"] = catalog["models"].clone();
                    out["currentModel"] = catalog["currentModel"].clone();
                    out["currentEffort"] = catalog["currentEffort"].clone();
                }
                Err(error) => out["error"] = json!(error.to_string()),
            }
        }
        "codex" => match codex_launch_catalog(api, account_id.as_deref()).await {
            Ok(catalog) => {
                let catalog = serde_json::to_value(catalog)?;
                out["models"] = catalog["models"].clone();
                out["currentModel"] = catalog["currentModel"].clone();
                out["currentEffort"] = catalog["currentEffort"].clone();
            }
            Err(error) => out["error"] = json!(error.to_string()),
        },
        "claude" => {
            let account_id = account_id.or_else(|| Some(crate::accounts::NATIVE_CLAUDE_ID.into()));
            match api.agents.launch_catalog_for(account_id.as_deref()).await {
                Ok(catalog) => {
                    let catalog = serde_json::to_value(catalog)?;
                    out["models"] = catalog["models"].clone();
                    out["currentModel"] = catalog["currentModel"].clone();
                    out["currentEffort"] = catalog["currentEffort"].clone();
                }
                Err(error) => out["error"] = json!(error.to_string()),
            }
        }
        "pi" => match api.agents.pi_launch_catalog(account_id.as_deref()).await {
            Ok(catalog) => {
                let catalog = serde_json::to_value(catalog)?;
                out["models"] = catalog["models"].clone();
                out["currentModel"] = catalog["currentModel"].clone();
                out["currentEffort"] = catalog["currentEffort"].clone();
            }
            Err(error) => out["error"] = json!(error.to_string()),
        },
        "agy" => match api.agents.agy_launch_catalog(account_id.as_deref()).await {
            Ok(catalog) => {
                let catalog = serde_json::to_value(catalog)?;
                out["models"] = catalog["models"].clone();
                out["currentModel"] = catalog["currentModel"].clone();
                out["currentEffort"] = catalog["currentEffort"].clone();
            }
            Err(error) => out["error"] = json!(error.to_string()),
        },
        _ => out["error"] = json!("invalid model catalog agent"),
    }
    send_remote_json(socket, channel, &out).await
}

async fn remote_agent_models(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "requestId")?;
    let catalog = api.agents.models(sid).await?;
    let value = serde_json::to_value(catalog)?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"agent.models","sid":sid,"requestId":request_id,"models":value["models"],"currentModel":value["currentModel"],"currentEffort":value["currentEffort"]}),
    )
    .await
}

async fn remote_agent_modes(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "requestId")?;
    let mode = api.agents.mode(sid).await?;
    let catalog = serde_json::to_value(mode_catalog(mode.label()))?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"agent.modes","sid":sid,"requestId":request_id,"modes":catalog["modes"],"currentMode":catalog["currentMode"]}),
    )
    .await
}

async fn remote_agent_model_set(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "requestId")?;
    let model = require_str(&message, "model")?.to_owned();
    let effort = message
        .get("effort")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let result = api.agents.set_model(sid, model, effort).await?;
    let result = serde_json::to_value(result)?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"agent.control.result","sid":sid,"requestId":request_id,"action":"model.set","ok":true,"currentModel":result["currentModel"],"currentEffort":result["currentEffort"]}),
    )
    .await
}

async fn remote_agent_mode_set(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "requestId")?;
    let mode = PermissionMode::from_wire(require_str(&message, "mode")?)?;
    api.agents.set_mode(sid, mode).await?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"agent.control.result","sid":sid,"requestId":request_id,"action":"mode.set","ok":true,"currentMode":mode.label()}),
    )
    .await
}

async fn remote_agent_compact(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "requestId")?;
    let result = api.agents.compact(sid, request_id).await?;
    send_remote_json(socket, channel, &serde_json::to_value(result)?).await
}

async fn remote_tool_output(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let call_id = require_str(&message, "callId")?.to_owned();
    crate::timeline::validate_record_id(&call_id)?;
    let lookup_sid = sid.clone();
    let lookup_call_id = call_id.clone();
    let output = api
        .database
        .call(move |store| {
            let record = store.timeline_record(&lookup_sid, &lookup_call_id)?;
            if !matches!(record.body, TimelineBody::Tool { .. }) {
                return Err(Error::NotFound);
            }
            let page =
                store.timeline_text(&lookup_sid, &lookup_call_id, TimelineTextQuery::default())?;
            Ok(json!({
                "type":"tool.output",
                "sid": sid,
                "callId": call_id,
                "output": page.text,
                "truncated": page.next_part.is_some(),
            }))
        })
        .await?;
    send_remote_json(socket, channel, &output).await
}

async fn remote_chat_attachment(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let msg_id = require_str(&message, "msgId")?;
    let attachment_id = require_str(&message, "attachmentId")?;
    let request_id = require_str(&message, "requestId")?;
    let offset = message
        .get("offset")
        .and_then(JsonValue::as_u64)
        .unwrap_or(0);
    let length = message
        .get("length")
        .and_then(JsonValue::as_u64)
        .unwrap_or(1024 * 1024)
        .try_into()
        .map_err(|_| Error::Invalid("invalid length".into()))?;
    let Some(chunk) = api
        .agents
        .attachment_chunk(sid, msg_id, attachment_id, offset, length)
        .await?
    else {
        return send_remote_json(
            socket,
            channel,
            &json!({"type":"error","code":"fs_error","message":"图片附件已不可用","sid":sid}),
        )
        .await;
    };
    let chunk = serde_json::to_value(chunk)?;
    send_remote_json(
        socket,
        channel,
        &json!({
            "type":"chat.attachment.chunk",
            "sid":sid,
            "msgId":msg_id,
            "attachmentId":attachment_id,
            "mimeType":chunk["mimeType"],
            "dataB64":chunk["dataB64"],
            "total":chunk["total"],
            "eof":chunk["eof"],
            "requestId":request_id,
        }),
    )
    .await
}

async fn remote_approval_policy_set(api: &Api, message: JsonValue) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let policy = crate::agent::ApprovalPolicy::from_wire(require_str(&message, "policy")?)?;
    api.agents.set_approval_policy(sid, policy).await
}

async fn remote_permission_respond(api: &Api, message: JsonValue) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "reqId")?.to_owned();
    let allow = matches!(
        message.get("reply").and_then(JsonValue::as_str),
        Some("once") | Some("always")
    );
    api.agents.respond_permission(sid, &request_id, allow).await
}

async fn remote_question_respond(api: &Api, message: JsonValue) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let request_id = require_str(&message, "reqId")?;
    let answers = message
        .get("answers")
        .cloned()
        .map(serde_json::from_value)
        .transpose()?
        .unwrap_or_default();
    let cancelled = message
        .get("cancelled")
        .and_then(JsonValue::as_bool)
        .unwrap_or(false);
    api.agents
        .respond_question(sid, request_id, answers, cancelled)
        .await
}

async fn remote_subagent_send(api: &Api, message: JsonValue) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let subagent = require_str(&message, "subagentId")?;
    let text = require_str(&message, "text")?.to_owned();
    api.agents.send_to_subagent(sid, subagent, text).await
}

async fn remote_subagent_history(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?;
    let subagent = require_str(&message, "subagentId")?;
    let request_id = require_str(&message, "requestId")?;
    let snapshot = api.agents.subagent_snapshot(sid, subagent).await?;
    let mut value = serde_json::to_value(snapshot)?;
    value["type"] = json!("subagent.history.result");
    value["sid"] = json!(sid);
    value["requestId"] = json!(request_id);
    send_remote_json(socket, channel, &value).await
}

async fn remote_usage(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = message
        .get("sid")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let result = if let Some(sid) = sid {
        if let Some(report) = api.agents.usage(&sid).await? {
            UsageResult {
                kind: "usage.result".into(),
                sid: Some(sid),
                available: true,
                reason: if report.windows.is_empty() {
                    Some("这个后端不提供套餐限流窗口。".into())
                } else {
                    None
                },
                report,
                accounts: None,
            }
        } else {
            empty_usage(
                Some(sid),
                false,
                Some("这个会话还没产生用量，发一条消息后再看。".into()),
            )
        }
    } else {
        let accounts = api.agents.account_usage().await?;
        let lead = accounts.first();
        let mut result = if let Some(lead) = lead {
            UsageResult {
                kind: "usage.result".into(),
                sid: None,
                available: accounts.iter().any(|account| account.available),
                report: lead.report.clone(),
                reason: lead.reason.clone(),
                accounts: None,
            }
        } else {
            empty_usage(None, false, None)
        };
        result.accounts = Some(accounts);
        result
    };
    send_remote_json(socket, channel, &serde_json::to_value(result)?).await
}

async fn load_orchestration_snapshot(api: &Api) -> Result<JsonValue> {
    let schedules = api.schedules.status_list_async().await?;
    api.call(move |store| {
        let runtime = store.runtime_reliability_snapshot()?;
        Ok(json!({
            "runs": store.list_runs()?,
            "tasks": store.list_tasks(None)?,
            "dispatches": store.list_dispatches(None)?,
            "gates": store.list_gates(None, None)?,
            "worktreeAssets": store.list_worktree_assets(None)?,
            "schedules": schedules,
            "executions": runtime["executions"],
            "operations": runtime["operations"],
            "executionsTruncated": runtime["executionsTruncated"],
            "operationsTruncated": runtime["operationsTruncated"],
        }))
    })
    .await
}

async fn send_orchestration_snapshot(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
) -> Result<()> {
    let snapshot = load_orchestration_snapshot(api).await?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"orchestration.snapshot","snapshot":snapshot}),
    )
    .await
}

async fn remote_schedule_control(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    device: &DeviceRecord,
    protocol_version: u8,
    message: JsonValue,
) -> Result<()> {
    let request_id = message
        .get("requestId")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    if protocol_version < 16 || !device.can_orchestrate() || !device.allow_shell {
        let mut body = json!({
            "type":"error",
            "code":"forbidden",
            "message":"这台设备没有定时任务权限，或 daemon 版本过旧",
        });
        add_request_id(&mut body, request_id.as_deref());
        return send_remote_json(socket, channel, &body).await;
    }
    let kind = require_str(&message, "type")?.to_owned();
    let mut result = match kind.as_str() {
        "schedule.list" => {
            let schedules = api.schedules.status_list_async().await?;
            json!({"type":"schedule.result","ok":true,"schedules":schedules})
        }
        "schedule.get" => {
            let task = api.schedules.get(require_str(&message, "id")?)?;
            json!({"type":"schedule.result","ok":true,"task":task})
        }
        "schedule.create" => {
            let input: ScheduleCreate = serde_json::from_value(schedule_payload(message))?;
            let task = api.schedules.create(input).await?;
            api.publish();
            json!({"type":"schedule.result","ok":true,"task":task})
        }
        "schedule.update" => {
            let input: ScheduleUpdate = serde_json::from_value(schedule_payload(message))?;
            let task = api.schedules.update(input)?;
            api.publish();
            json!({"type":"schedule.result","ok":true,"task":task})
        }
        "schedule.pause" => {
            let task = api.schedules.pause(require_str(&message, "id")?)?;
            api.publish();
            json!({"type":"schedule.result","ok":true,"task":task})
        }
        "schedule.resume" => {
            let task = api.schedules.resume(require_str(&message, "id")?)?;
            api.publish();
            json!({"type":"schedule.result","ok":true,"task":task})
        }
        "schedule.delete" => {
            let result = api.schedules.delete(require_str(&message, "id")?)?;
            api.publish();
            json!({"type":"schedule.result","ok":true,"deleted":result["deleted"] == true})
        }
        "schedule.run" => {
            let result = api.schedules.run_now(require_str(&message, "id")?).await?;
            api.publish();
            json!({"type":"schedule.result","ok":true,"task":result.task,"session":remote_session_info(result.session),"queued":result.queued})
        }
        _ => {
            json!({"type":"schedule.result","ok":false,"error":"unknown schedule operation"})
        }
    };
    add_request_id(&mut result, request_id.as_deref());
    send_remote_json(socket, channel, &result).await
}

fn add_request_id(value: &mut JsonValue, request_id: Option<&str>) {
    if let (Some(object), Some(request_id)) = (value.as_object_mut(), request_id) {
        object.insert("requestId".into(), json!(request_id));
    }
}

fn schedule_payload(mut message: JsonValue) -> JsonValue {
    if let Some(object) = message.as_object_mut() {
        object.remove("type");
        object.remove("requestId");
    }
    message
}

async fn remote_execution_query(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    let request_id = require_str(&message, "requestId")?;
    crate::database::validate_id(request_id)?;
    let operation = require_str(&message, "type")? == "orchestration.operation.get";
    let response_type = if operation {
        "orchestration.operation.result"
    } else {
        "orchestration.execution.result"
    };
    let result = if !device.can_orchestrate() {
        Err(Error::Forbidden)
    } else if operation {
        let id = require_str(&message, "operationId")?;
        orchestration::reliability_operations::get_operation(&api.database, id)
            .await
            .and_then(|value| serde_json::to_value(value).map_err(Error::from))
    } else {
        let id = require_str(&message, "attemptId")?.to_owned();
        crate::database::validate_id(&id)?;
        api.database
            .read("execution.get", move |store| {
                store.get_reliability_execution(&id)
            })
            .await
            .and_then(|value| serde_json::to_value(value).map_err(Error::from))
    };
    let response = match result {
        Ok(value) => {
            let mut response = json!({"type":response_type,"requestId":request_id});
            response[if operation { "operation" } else { "execution" }] = value;
            response
        }
        Err(error) => json!({"type":response_type,"requestId":request_id,"error":error.public()}),
    };
    send_remote_json(socket, channel, &response).await
}

async fn remote_orchestration_control(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    if !device.can_orchestrate() {
        return send_remote_json(
            socket,
            channel,
            &json!({"type":"error","code":"forbidden","message":"这台设备没有人工编排权限"}),
        )
        .await;
    }
    let kind = require_str(&message, "type")?.to_owned();
    let result = match kind.as_str() {
        "orchestration.gate.resolve" => {
            let gate_id = require_str(&message, "gateId")?.to_owned();
            let decision = require_str(&message, "decision")?.to_owned();
            api.call(move |store| store.resolve_gate(&gate_id, &decision).map(|_| ()))
                .await
        }
        "orchestration.run.create" => {
            let objective = require_str(&message, "objective")?.to_owned();
            api.call(move |store| {
                store
                    .create_run(CreateRun {
                        objective,
                        coordinator_session_id: None,
                    })
                    .map(|_| ())
            })
            .await
        }
        "orchestration.run.complete" => {
            let run_id = require_str(&message, "runId")?.to_owned();
            let allow_failed = message
                .get("allowFailedTasks")
                .and_then(JsonValue::as_bool)
                .unwrap_or(false);
            api.call(move |store| store.complete_run(&run_id, allow_failed).map(|_| ()))
                .await
        }
        "orchestration.run.abandon" => {
            let run_id = require_str(&message, "runId")?.to_owned();
            api.call(move |store| store.abandon_run(&run_id, "Run abandoned").map(|_| ()))
                .await
        }
        "orchestration.run.delete" => {
            let run_id = require_str(&message, "runId")?.to_owned();
            let force = message
                .get("force")
                .and_then(JsonValue::as_bool)
                .unwrap_or(false);
            api.call(move |store| store.delete_run(&run_id, force).map(|_| ()))
                .await
        }
        "orchestration.task.create" => {
            let input = CreateTask {
                run_id: require_str(&message, "runId")?.to_owned(),
                title: require_str(&message, "title")?.to_owned(),
                spec: require_str(&message, "spec")?.to_owned(),
                skills: message
                    .get("skills")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default(),
                deps: message
                    .get("deps")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default(),
                parent_id: message
                    .get("parentId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
            };
            api.call(move |store| store.create_task(input).map(|_| ()))
                .await
        }
        "orchestration.task.cancel" => {
            let task_id = require_str(&message, "taskId")?.to_owned();
            let reason = message
                .get("reason")
                .and_then(JsonValue::as_str)
                .unwrap_or("cancelled by user")
                .to_owned();
            api.call(move |store| store.cancel_task(&task_id, &reason).map(|_| ()))
                .await
        }
        "orchestration.task.retry" => {
            let task_id = require_str(&message, "taskId")?.to_owned();
            api.call(move |store| store.retry_task(&task_id).map(|_| ()))
                .await
        }
        "orchestration.worker.start" => {
            let agent = message
                .get("agent")
                .cloned()
                .map(serde_json::from_value)
                .transpose()?
                .unwrap_or(AgentKind::Claude);
            let input = StartWorker {
                task_id: require_str(&message, "taskId")?.to_owned(),
                agent,
                cwd: require_str(&message, "cwd")?.to_owned(),
                worktree: message
                    .get("worktree")
                    .and_then(JsonValue::as_str)
                    .unwrap_or("new")
                    .to_owned(),
                kind: message
                    .get("kind")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                skills: message
                    .get("skills")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default(),
                approval_policy: message
                    .get("approvalPolicy")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                account_id: message
                    .get("accountId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                plugin_id: message
                    .get("pluginId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                profile_id: message
                    .get("profileId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                operation_id: message
                    .get("operationId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
            };
            orchestration::start_worker(&api.database, &api.agents, input)
                .await
                .map(|_| ())
        }
        "orchestration.worker.stop" => {
            let input = StopWorker {
                operation_id: message
                    .get("operationId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                task_id: require_str(&message, "taskId")?.to_owned(),
                reason: message
                    .get("reason")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                final_status: message
                    .get("finalStatus")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
            };
            orchestration::stop_worker(&api.database, &api.agents, input)
                .await
                .map(|_| ())
        }
        "orchestration.graph.create" => {
            let input = CreateRunGraph {
                objective: require_str(&message, "objective")?.to_owned(),
                nodes: message
                    .get("nodes")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default(),
                coordinator_session_id: None,
                operation_id: require_str(&message, "operationId")?.to_owned(),
            };
            api.call(move |store| store.create_run_graph(input).map(|_| ()))
                .await
        }
        "orchestration.graph.apply" => {
            let input = ApplyTaskGraph {
                run_id: require_str(&message, "runId")?.to_owned(),
                base_revision: message
                    .get("baseRevision")
                    .and_then(JsonValue::as_i64)
                    .ok_or_else(|| Error::Invalid("missing baseRevision".into()))?,
                nodes: message
                    .get("nodes")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default(),
                delete_task_ids: message
                    .get("deleteTaskIds")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default(),
                operation_id: Some(require_str(&message, "operationId")?.to_owned()),
            };
            api.call(move |store| store.apply_task_graph(input).map(|_| ()))
                .await
        }
        "orchestration.automation.start" => {
            let input = StartAutomation {
                run_id: require_str(&message, "runId")?.to_owned(),
                agent: message
                    .get("agent")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or(AgentKind::Claude),
                account_id: message
                    .get("accountId")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                approval_policy: require_str(&message, "approvalPolicy")?.to_owned(),
                workspace: message
                    .get("workspace")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .ok_or_else(|| Error::Invalid("missing workspace".into()))?,
                cwd: require_str(&message, "cwd")?.to_owned(),
            };
            orchestration::start_automation(&api.database, &api.agents, input)
                .await
                .map(|_| ())
        }
        "orchestration.automation.pause" => {
            let run_id = require_str(&message, "runId")?.to_owned();
            orchestration::pause_automation(&api.database, &run_id)
                .await
                .map(|_| ())
        }
        "orchestration.worktree.inspect" => {
            let asset_id = require_str(&message, "assetId")?.to_owned();
            let target_ref = message
                .get("targetRef")
                .and_then(JsonValue::as_str)
                .map(str::to_owned);
            orchestration::inspect_worktree(&api.database, &asset_id, target_ref)
                .await
                .map(|_| ())
        }
        "orchestration.worktree.cleanup" => {
            let asset_id = require_str(&message, "assetId")?.to_owned();
            let request = CleanupWorktree {
                target_ref: message
                    .get("targetRef")
                    .and_then(JsonValue::as_str)
                    .map(str::to_owned),
                confirm: message
                    .get("confirm")
                    .and_then(JsonValue::as_bool)
                    .unwrap_or(false),
                delete_branch: message
                    .get("deleteBranch")
                    .and_then(JsonValue::as_bool)
                    .unwrap_or(false),
            };
            orchestration::cleanup_worktree(&api.database, &asset_id, request)
                .await
                .map(|_| ())
        }
        _ => Ok(()),
    };
    match result {
        Ok(()) => {
            api.publish();
            send_orchestration_snapshot(api, socket, channel).await
        }
        Err(error) => send_remote_json(
            socket,
            channel,
            &json!({"type":"error","code":remote_error_code(&error),"message":error.to_string()}),
        )
        .await,
    }
}

async fn remote_conversation_search(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let request_id = require_str(&message, "requestId")?;
    let agent = require_str(&message, "agent")?;
    let query = message
        .get("query")
        .and_then(JsonValue::as_str)
        .unwrap_or("")
        .to_owned();
    let limit = message
        .get("limit")
        .and_then(JsonValue::as_u64)
        .map(|v| v as usize);
    let account_id = message
        .get("accountId")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let mut out = json!({"type":"conversation.results","requestId":request_id,"agent":agent,"conversations":[]});
    let conversations = match agent {
        "codex" => {
            crate::agent::conversations::search_codex_conversations(
                &api.database,
                account_id,
                query,
                limit,
            )
            .await
        }
        "claude" => {
            crate::agent::conversations::search_claude_conversations(
                &api.database,
                account_id,
                query,
                limit,
            )
            .await
        }
        "deepseek" => {
            crate::agent::conversations::search_deepseek_conversations(account_id, query, limit)
                .await
        }
        "pi" => {
            crate::agent::conversations::search_pi_conversations(
                &api.database,
                account_id,
                query,
                limit,
            )
            .await
        }
        "agy" => {
            crate::agent::conversations::search_agy_conversations(account_id, query, limit).await
        }
        _ => Err(Error::Invalid(
            "Rust daemon 当前仅支持搜索 Claude/Codex/DeepSeek/Pi/Antigravity 本机对话".into(),
        )),
    };
    match conversations {
        Ok(conversations) => out["conversations"] = serde_json::to_value(conversations)?,
        Err(error) => out["error"] = json!(error.to_string()),
    }
    send_remote_json(socket, channel, &out).await
}

fn home_dir() -> Result<std::path::PathBuf> {
    std::env::var_os("HOME")
        .map(std::path::PathBuf::from)
        .filter(|path| path.is_absolute())
        .ok_or_else(|| Error::Invalid("home directory is unavailable".into()))
}

async fn remote_workspace_list(
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let requested_root = message
        .get("root")
        .and_then(JsonValue::as_str)
        .unwrap_or("home")
        .to_owned();
    let path = message
        .get("path")
        .and_then(JsonValue::as_str)
        .unwrap_or("")
        .to_owned();
    let mkdir = message
        .get("mkdir")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let mut out = json!({
        "type":"workspace.listing",
        "root":requested_root,
        "path":path,
        "cwd":"",
        "entries":[],
    });
    let root = match requested_root.as_str() {
        "home" => home_dir()?,
        "computer" if cfg!(windows) => {
            out["entries"] = serde_json::to_value(windows_workspace_drives())?;
            return send_remote_json(socket, channel, &out).await;
        }
        "computer" => {
            out["error"] = json!("computer root is only available on Windows");
            return send_remote_json(socket, channel, &out).await;
        }
        other if cfg!(windows) && other.len() == 2 && other.ends_with(':') => {
            std::path::PathBuf::from(format!("{other}\\"))
        }
        _ => {
            out["error"] = json!("invalid workspace root");
            return send_remote_json(socket, channel, &out).await;
        }
    };
    let cwd = root.join(&path);
    out["cwd"] = json!(cwd.to_string_lossy());
    let result = tokio::task::spawn_blocking(move || {
        if let Some(name) = mkdir {
            let target = if path.is_empty() {
                name
            } else {
                format!("{path}/{name}")
            };
            crate::project::make_dir(&root, &target)?;
        }
        crate::project::list_dir(&root, &path)
    })
    .await
    .map_err(|_| Error::Closed)?;
    match result {
        Ok(entries) => out["entries"] = serde_json::to_value(entries)?,
        Err(error) => out["error"] = json!(error.to_string()),
    }
    send_remote_json(socket, channel, &out).await
}

fn windows_workspace_drives() -> Vec<FsEntry> {
    if !cfg!(windows) {
        return Vec::new();
    }
    (b'A'..=b'Z')
        .map(|letter| format!("{}:", char::from(letter)))
        .filter(|drive| std::path::Path::new(&format!("{drive}\\")).exists())
        .map(|name| FsEntry {
            name,
            kind: "dir".into(),
            size: 0,
            mtime: 0,
        })
        .collect()
}

async fn remote_workspace_summary(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let request_id = require_str(&message, "requestId")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let value = crate::project::workspace_summary(sid, root, request_id).await?;
    send_remote_json(socket, channel, &serde_json::to_value(value)?).await
}

async fn remote_fs_list(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    let entries = tokio::task::spawn_blocking(move || crate::project::list_dir(&root, &path))
        .await
        .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsListing {
            r#type: "fs.listing".into(),
            sid,
            path: response_path,
            entries,
        })?,
    )
    .await
}

async fn remote_fs_read(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    let (content, size, truncated, binary) =
        tokio::task::spawn_blocking(move || crate::project::read_for_edit(&root, &path))
            .await
            .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsContent {
            r#type: "fs.content".into(),
            sid,
            path: response_path,
            content_b64: BASE64_STANDARD.encode(content),
            size,
            truncated,
            binary,
        })?,
    )
    .await
}

async fn remote_fs_get(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let offset = message
        .get("offset")
        .and_then(JsonValue::as_u64)
        .unwrap_or(0);
    let length = message
        .get("length")
        .and_then(JsonValue::as_u64)
        .ok_or_else(|| Error::Invalid("missing length".into()))?;
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    let (data, total, eof) = tokio::task::spawn_blocking(move || {
        crate::project::read_chunk(&root, &path, offset, length)
    })
    .await
    .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsChunk {
            r#type: "fs.chunk".into(),
            sid,
            path: response_path,
            offset,
            data_b64: BASE64_STANDARD.encode(data),
            total,
            eof,
        })?,
    )
    .await
}

async fn remote_fs_write(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let content_b64 = require_str(&message, "contentB64")?;
    let content = BASE64_STANDARD
        .decode(content_b64)
        .map_err(|_| Error::Invalid("invalid base64".into()))?;
    let create_new = message
        .get("createNew")
        .and_then(JsonValue::as_bool)
        .unwrap_or(false);
    let expected_version = message
        .get("expectedVersion")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    let size = tokio::task::spawn_blocking(move || {
        crate::project::write_file_at(&root, &path, content, create_new, expected_version)
    })
    .await
    .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsWritten {
            r#type: "fs.written".into(),
            sid,
            path: response_path,
            size,
        })?,
    )
    .await
}

async fn remote_fs_put(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let offset = message
        .get("offset")
        .and_then(JsonValue::as_u64)
        .unwrap_or(0);
    let data = BASE64_STANDARD
        .decode(require_str(&message, "dataB64")?)
        .map_err(|_| Error::Invalid("invalid base64".into()))?;
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    let size = tokio::task::spawn_blocking(move || {
        crate::project::write_chunk(&root, &path, offset, data)
    })
    .await
    .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsWritten {
            r#type: "fs.written".into(),
            sid,
            path: response_path,
            size,
        })?,
    )
    .await
}

async fn remote_fs_mkdir(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    tokio::task::spawn_blocking(move || crate::project::make_dir(&root, &path))
        .await
        .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsDone {
            r#type: "fs.done".into(),
            sid,
            path: response_path,
            op: "mkdir".into(),
        })?,
    )
    .await
}

async fn remote_fs_remove(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    tokio::task::spawn_blocking(move || crate::project::remove_entry(&root, &path))
        .await
        .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsDone {
            r#type: "fs.done".into(),
            sid,
            path: response_path,
            op: "remove".into(),
        })?,
    )
    .await
}

async fn remote_fs_rename(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let to = require_str(&message, "to")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let response_path = path.clone();
    tokio::task::spawn_blocking(move || crate::project::rename_entry(&root, &path, &to))
        .await
        .map_err(|_| Error::Closed)??;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(FsDone {
            r#type: "fs.done".into(),
            sid,
            path: response_path,
            op: "rename".into(),
        })?,
    )
    .await
}

async fn remote_git_status(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let value = crate::project::git_status(sid, root).await?;
    send_remote_json(socket, channel, &serde_json::to_value(value)?).await
}

async fn remote_git_diff(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let staged = message
        .get("staged")
        .and_then(JsonValue::as_bool)
        .unwrap_or(false);
    let root = session_workspace(api, &sid).await?;
    let value = crate::project::git_diff(sid, root, path, staged).await?;
    send_remote_json(socket, channel, &serde_json::to_value(value)?).await
}

async fn remote_git_history(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let value = crate::project::git_history(sid, root).await?;
    send_remote_json(socket, channel, &serde_json::to_value(value)?).await
}

async fn remote_git_stage(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let paths: Vec<String> = serde_json::from_value(
        message
            .get("paths")
            .cloned()
            .ok_or_else(|| Error::Invalid("missing paths".into()))?,
    )?;
    let unstage = message
        .get("unstage")
        .and_then(JsonValue::as_bool)
        .unwrap_or(false);
    let root = session_workspace(api, &sid).await?;
    crate::project::git_stage(root, paths, unstage).await?;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(GitDone {
            r#type: "git.done".into(),
            sid,
            op: if unstage { "unstage" } else { "stage" }.into(),
            detail: None,
        })?,
    )
    .await
}

async fn remote_git_discard(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let path = require_str(&message, "path")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    crate::project::git_discard(root, path).await?;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(GitDone {
            r#type: "git.done".into(),
            sid,
            op: "discard".into(),
            detail: None,
        })?,
    )
    .await
}

async fn remote_git_commit(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let commit_message = require_str(&message, "message")?.to_owned();
    let root = session_workspace(api, &sid).await?;
    let detail = crate::project::git_commit(root, commit_message).await?;
    send_remote_json(
        socket,
        channel,
        &serde_json::to_value(GitDone {
            r#type: "git.done".into(),
            sid,
            op: "commit".into(),
            detail: Some(detail),
        })?,
    )
    .await
}

async fn remote_session_create(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    device: &DeviceRecord,
    message: JsonValue,
) -> Result<()> {
    let request_id = message
        .get("requestId")
        .and_then(JsonValue::as_str)
        .map(str::to_owned);
    let created = async {
        let agent: AgentKind = serde_json::from_value(
            message
                .get("agent")
                .cloned()
                .ok_or_else(|| Error::Invalid("missing agent".into()))?,
        )?;
        let kind = message
            .get("kind")
            .cloned()
            .map(serde_json::from_value::<SessionKind>)
            .transpose()?;
        let cwd = message
            .get("cwd")
            .and_then(JsonValue::as_str)
            .unwrap_or(".")
            .to_owned();
        let title = std::path::Path::new(&cwd)
            .file_name()
            .and_then(|name| name.to_str())
            .filter(|name| !name.is_empty())
            .unwrap_or("Prospero")
            .to_owned();
        if kind == Some(SessionKind::Pty) || matches!(agent, AgentKind::Shell | AgentKind::Custom) {
            if !device.allow_shell {
                return Err(Error::Feature(
                    "shell_not_allowed".into(),
                    "shell access is not allowed".into(),
                ));
            }
            let cols = message
                .get("cols")
                .and_then(JsonValue::as_u64)
                .unwrap_or(80) as u16;
            let rows = message
                .get("rows")
                .and_then(JsonValue::as_u64)
                .unwrap_or(24) as u16;
            let head = api
                .terminals
                .create(CreateTerminal {
                    title,
                    workspace: cwd,
                    size: crate::terminal::validate_size(TerminalSize { cols, rows })?,
                    agent: Some(agent),
                    command: message
                        .get("command")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    account_id: message
                        .get("accountId")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    model: message
                        .get("model")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    effort: message
                        .get("effort")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    approval_policy: message
                        .get("approvalPolicy")
                        .cloned()
                        .map(serde_json::from_value)
                        .transpose()?,
                })
                .await?;
            Ok(head)
        } else {
            api.agents
                .create(CreateAgentSession {
                    agent,
                    title,
                    workspace: cwd,
                    auto_approve: matches!(
                        message.get("approvalPolicy").and_then(JsonValue::as_str),
                        Some("always" | "yolo" | "auto")
                    ),
                    approval_policy: match message.get("approvalPolicy").and_then(JsonValue::as_str)
                    {
                        Some("strict") => Some(TerminalApprovalPolicy::Strict),
                        Some("standard") => Some(TerminalApprovalPolicy::Standard),
                        Some("always" | "yolo" | "auto") => Some(TerminalApprovalPolicy::Yolo),
                        _ => None,
                    },
                    mode: message
                        .get("mode")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    model: message
                        .get("model")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    effort: message
                        .get("effort")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    agent_preset: message
                        .get("agentPreset")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    account_id: message
                        .get("accountId")
                        .and_then(JsonValue::as_str)
                        .map(str::to_owned),
                    resume: message
                        .get("resume")
                        .cloned()
                        .map(serde_json::from_value)
                        .transpose()?,
                })
                .await
        }
    }
    .await;
    match (request_id, created) {
        (Some(request_id), Ok(head)) => {
            let session = remote_session_info(head);
            send_remote_json(
                socket,
                channel,
                &json!({"type":"session.create.result","requestId":request_id,"ok":true,"session":session}),
            )
            .await
        }
        (Some(request_id), Err(error)) => {
            send_remote_json(
                socket,
                channel,
                &json!({"type":"session.create.result","requestId":request_id,"ok":false,"error":error.to_string(),"code":remote_error_code(&error)}),
            )
            .await
        }
        (None, Ok(head)) => {
            send_remote_json(
                socket,
                channel,
                &json!({"type":"session.state","session":remote_session_info(head)}),
            )
            .await
        }
        (None, Err(error)) => Err(error),
    }
}

async fn remote_session_attach(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let last_seq = message.get("lastSeq").and_then(JsonValue::as_i64);
    let tail_events = message
        .get("tailEvents")
        .and_then(JsonValue::as_u64)
        .map(|value| value.clamp(1, 512) as i64);
    let compact = message
        .get("compact")
        .and_then(JsonValue::as_bool)
        .unwrap_or(false);
    let source = sid.clone();
    let head = api.call(move |store| store.session(&source)).await?;
    let snapshot_first = head.kind == SessionKind::Pty && message["preferSnapshot"] == true;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"session.state","session":remote_session_info(head)}),
    )
    .await?;
    if snapshot_first {
        if message["resume"] == true
            && let Some(last) = last_seq.filter(|seq| *seq > 0)
            && let Ok(page) = api
                .terminals
                .read(
                    sid.clone(),
                    TerminalQuery {
                        after_seq: Some(last),
                        wait_ms: None,
                    },
                )
                .await
            && can_resume_terminal(&page, last)
        {
            let mut att = RemotePtyAttachment::watching(last, compact);
            if !page.events.is_empty() {
                send_terminal_page(
                    socket,
                    channel,
                    &sid,
                    &page,
                    true,
                    compact,
                    state.terminal_utf8,
                    false,
                )
                .await?;
                att.sent(page.next_seq, false);
                att.snapshot_barrier = channel.bulk_sent();
            }
            state.pty_attachments.insert(sid, att);
            return Ok(());
        }
        // A live checkpoint can be valid even when old journal bytes are
        // unreadable. Never require a read from byte zero to reach it.
        state.pty_attachments.insert(
            sid.clone(),
            RemotePtyAttachment::watching(last_seq.unwrap_or(0), compact),
        );
        let result = send_terminal_snapshot(api, socket, channel, state, &sid, true).await;
        if result.is_err() {
            state.pty_attachments.remove(&sid);
            state.sizing.remove(&sid);
        }
        return result.map(|_| ());
    }
    if remote_try_pty_attach(
        api,
        socket,
        channel,
        state,
        &sid,
        last_seq,
        tail_events,
        compact,
    )
    .await?
    {
        return Ok(());
    }
    remote_chat_attach(api, socket, channel, state, message).await
}

// Only a client that kept its emulator can apply a tail. A cursor at the
// start of a new PTY may belong to the previous instance. Large gaps are
// cheaper to reset than to replay. Old hosts without instance IDs reset too.
fn can_resume_terminal(page: &TerminalPage, last: i64) -> bool {
    !page.resync_required
        && page.base_seq == last
        && last >= page.floor_seq
        && page.instance_start_seq.is_some_and(|start| last > start)
        && page.next_seq == page.latest_seq
        && page.next_seq.checked_sub(last) == Some(page.events.len() as i64)
}

#[allow(clippy::too_many_arguments)]
async fn remote_try_pty_attach(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    sid: &str,
    last_seq: Option<i64>,
    tail_events: Option<i64>,
    compact: bool,
) -> Result<bool> {
    let page = match api
        .terminals
        .read(
            sid.to_owned(),
            TerminalQuery {
                after_seq: Some(last_seq.unwrap_or(0)),
                wait_ms: None,
            },
        )
        .await
    {
        Ok(page) => page,
        Err(Error::NotFound) => return Ok(false),
        Err(error) => return Err(error),
    };
    if last_seq.is_none()
        && let Some(tail_events) = tail_events
    {
        send_terminal_tail(
            api,
            socket,
            channel,
            state,
            sid,
            &page,
            tail_events,
            compact,
        )
        .await?;
        return Ok(true);
    }
    state.pty_attachments.insert(
        sid.to_owned(),
        RemotePtyAttachment::legacy(last_seq.unwrap_or(0), compact, page.latest_seq),
    );
    if last_seq.is_some() && !page.resync_required {
        send_terminal_page(
            socket,
            channel,
            sid,
            &page,
            state
                .pty_attachments
                .get(sid)
                .is_some_and(|att| page.base_seq < att.replay_until),
            compact,
            state.terminal_utf8,
            false,
        )
        .await?;
        if let Some(att) = state.pty_attachments.get_mut(sid) {
            att.last_sent_seq = page.next_seq;
            att.pending = !page.exited || page.next_seq < page.latest_seq;
        }
        return Ok(true);
    }
    send_terminal_snapshot(api, socket, channel, state, sid, true).await?;
    Ok(true)
}

#[allow(clippy::too_many_arguments)]
async fn send_terminal_tail(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    sid: &str,
    bounds: &TerminalPage,
    tail_events: i64,
    compact: bool,
) -> Result<()> {
    let latest = bounds.latest_seq;
    let mut base = latest.saturating_sub(tail_events).max(bounds.floor_seq);
    let mut page = api
        .terminals
        .read(
            sid.to_owned(),
            TerminalQuery {
                after_seq: Some(base),
                wait_ms: None,
            },
        )
        .await?;
    if page.resync_required {
        base = page.floor_seq.max(0);
        page = api
            .terminals
            .read(
                sid.to_owned(),
                TerminalQuery {
                    after_seq: Some(base),
                    wait_ms: None,
                },
            )
            .await?;
    }
    let size = api
        .terminals
        .snapshot(sid.to_owned())
        .await?
        .map(|snapshot| snapshot.size)
        .unwrap_or(page.initial_size);
    state.pty_attachments.insert(
        sid.to_owned(),
        RemotePtyAttachment::legacy(base, compact, page.latest_seq),
    );
    send_remote_json(
        socket,
        channel,
        &json!({"type":"term.snapshot","sid":sid,"ansi":"","dataB64":"","seq":base,"cols":size.cols,"rows":size.rows}),
    )
    .await?;
    send_terminal_page(
        socket,
        channel,
        sid,
        &page,
        true,
        compact,
        state.terminal_utf8,
        false,
    )
    .await?;
    if let Some(att) = state.pty_attachments.get_mut(sid) {
        att.last_sent_seq = page.next_seq;
        att.pending = !page.exited || page.next_seq < page.latest_seq;
    }
    Ok(())
}

async fn send_terminal_snapshot(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    sid: &str,
    allow_rebuild: bool,
) -> Result<bool> {
    let compact = state
        .pty_attachments
        .get(sid)
        .is_some_and(|att| att.compact);
    // Check continuity before sending a single byte. A checkpoint before
    // the retained floor cannot be spliced onto a newer tail.
    for _ in 0..2 {
        let Some(snapshot) = api.terminals.snapshot(sid.to_owned()).await? else {
            break;
        };
        if !allow_rebuild
            && state
                .pty_attachments
                .get(sid)
                .is_some_and(|a| snapshot.seq <= a.last_sent_seq)
        {
            return Ok(false);
        }
        let next = api
            .terminals
            .read(
                sid.to_owned(),
                TerminalQuery {
                    after_seq: Some(snapshot.seq),
                    wait_ms: None,
                },
            )
            .await?;
        if next.resync_required || next.base_seq != snapshot.seq {
            continue;
        }
        let ansi = if compact {
            String::new()
        } else {
            String::from_utf8_lossy(
                &BASE64_STANDARD
                    .decode(&snapshot.data_b64)
                    .map_err(|_| Error::Invalid("invalid terminal snapshot".into()))?,
            )
            .into_owned()
        };
        send_remote_json(
            socket,
            channel,
            &json!({
                "type":"term.snapshot",
                "sid":sid,
                "ansi": ansi,
                "dataB64": snapshot.data_b64,
                "seq":snapshot.seq,
                "cols":snapshot.size.cols,
                "rows":snapshot.size.rows,
            }),
        )
        .await?;
        if let Some(att) = state.pty_attachments.get_mut(sid) {
            att.last_ack_seq = snapshot.seq;
            att.snapshot_barrier = channel.bulk_sent();
            att.fast_lane = false;
            att.outstanding.clear();
            att.replay_until = next.latest_seq;
            att.draining = false;
            att.sent(snapshot.seq, !next.exited || next.latest_seq > snapshot.seq);
        }
        return Ok(true);
    }
    if !allow_rebuild {
        return Ok(false);
    }
    // Unsupported emulator state is recoverable only from a contiguous
    // start. Native clients suppress reports while applying these events.
    {
        let page = api
            .terminals
            .read(sid.to_owned(), TerminalQuery::default())
            .await?;
        let base = page.floor_seq;
        if base > 0 && page.instance_start_seq != Some(base) {
            return Err(Error::Feature(
                "terminal_history_gap".into(),
                "终端历史存在缺口，无法完整恢复画面".into(),
            ));
        }
        send_remote_json(socket, channel, &json!({"type":"term.snapshot","sid":sid,"ansi":"","dataB64":"","seq":base,"cols":page.initial_size.cols,"rows":page.initial_size.rows})).await?;
        if let Some(att) = state.pty_attachments.get_mut(sid) {
            att.last_ack_seq = base;
            att.snapshot_barrier = channel.bulk_sent();
            att.fast_lane = false;
            att.outstanding.clear();
            att.replay_until = page.latest_seq;
            att.draining = false;
            att.sent(base, !page.exited || base < page.latest_seq);
        }
    }
    Ok(true)
}

// Compact live output up to about 1 KiB fits in a packet in the usual
// case. Snapshots, resizes, replay and long runs go with the chat pages.
fn fast_output(page: &TerminalPage, replay: bool, compact: bool) -> bool {
    !replay
        && compact
        && page
            .events
            .iter()
            .map(|event| match event {
                TerminalEvent::Output { data_b64 } => data_b64.len(),
                TerminalEvent::Resize { .. } => 1025,
            })
            .sum::<usize>()
            <= 1024
}

#[allow(clippy::too_many_arguments)]
async fn send_terminal_page(
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    sid: &str,
    page: &TerminalPage,
    replay: bool,
    compact: bool,
    utf8: bool,
    fast: bool,
) -> Result<()> {
    if page.events.is_empty() {
        return Ok(());
    }
    if compact {
        let has_resize = page
            .events
            .iter()
            .any(|event| matches!(event, TerminalEvent::Resize { .. }));
        if !replay && !has_resize {
            let mut frame =
                json!({"type":"term.output","sid":sid,"baseSeq":page.base_seq,"seq":page.next_seq});
            let bytes = terminal_page_bytes(page)?;
            if let Some(text) = compact_text(&bytes, utf8) {
                frame["ansi"] = json!(text);
                frame["dataB64"] = json!("");
            } else {
                frame["dataB64"] = json!(BASE64_STANDARD.encode(bytes));
            }
            send_remote_reply(socket, channel, &frame, fast).await?;
        } else {
            send_remote_json(
                socket,
                channel,
                &json!({"type":"term.output","sid":sid,"baseSeq":page.base_seq,"dataB64":"","events":page.events,"seq":page.next_seq,"replay":replay}),
            )
            .await?;
        }
        return Ok(());
    }
    let data_b64 = terminal_page_output_b64(page)?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"term.output","sid":sid,"baseSeq":page.base_seq,"dataB64":data_b64,"events":page.events,"seq":page.next_seq,"replay":replay}),
    )
    .await?;
    Ok(())
}

// A page may split a UTF-8 scalar or consist mostly of control codes.
// Never perform lossy conversion, or spend more bytes on JSON escapes than base64.
fn compact_text(bytes: &[u8], enabled: bool) -> Option<&str> {
    if !enabled || bytes.len() < 48 {
        return None;
    }
    let text = std::str::from_utf8(bytes).ok()?;
    let mut extra = 10; // ,"ansi":""
    for byte in bytes {
        extra += match byte {
            b'\\' | b'"' | b'\n' | b'\r' | b'\t' | 8 | 12 => 1,
            0..=31 => 5,
            _ => 0,
        };
        if extra >= bytes.len() / 3 {
            return None;
        }
    }
    Some(text)
}

fn terminal_page_output_b64(page: &TerminalPage) -> Result<String> {
    Ok(BASE64_STANDARD.encode(terminal_page_bytes(page)?))
}

fn terminal_page_bytes(page: &TerminalPage) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    for event in &page.events {
        if let TerminalEvent::Output { data_b64 } = event {
            bytes.extend(
                BASE64_STANDARD
                    .decode(data_b64)
                    .map_err(|_| Error::Invalid("terminal output encoding is invalid".into()))?,
            );
        }
    }
    Ok(bytes)
}

fn timeline_text_or_preview(store: &Store, sid: &str, record: &TimelineRecord) -> String {
    store
        .timeline_text_for_record(sid, record, 0)
        .map(|page| page.text)
        .unwrap_or_else(|_| record.preview.clone())
}

fn timeline_record_events(store: &Store, sid: &str, record: &TimelineRecord) -> Vec<JsonValue> {
    match &record.body {
        TimelineBody::Message {
            role,
            final_answer,
            attachments,
        } => {
            let text = timeline_text_or_preview(store, sid, record);
            if *role == MessageRole::User {
                vec![json!({
                    "kind":"user.message",
                    "msgId":record.id,
                    "text":text,
                    "attachments":attachments,
                })]
            } else {
                vec![json!({
                    "kind":"text.delta",
                    "msgId":record.id,
                    "textId":record.id,
                    "delta":text,
                    "replace":true,
                    "phase": if *final_answer { "final_answer" } else { "commentary" },
                })]
            }
        }
        TimelineBody::Reasoning => vec![json!({
            "kind":"reasoning.delta",
            "msgId":record.id,
            "delta":timeline_text_or_preview(store, sid, record),
            "replace":true,
        })],
        TimelineBody::Tool {
            name,
            state,
            summary,
            diff,
            has_more,
        } => {
            let state_wire = match state {
                ToolState::Running => "running",
                ToolState::Success => "success",
                ToolState::Failed => "failed",
            };
            let mut events = vec![json!({
                "kind":"tool.start",
                "msgId":record.turn_id,
                "callId":record.id,
                "tool":name,
                "summary":summary,
                "diff":diff,
            })];
            if *state != ToolState::Running {
                events.push(json!({
                    "kind":"tool.end",
                    "callId":record.id,
                    "state":state_wire,
                    // The phone reads this as the result, and the record's summary is the input.
                    "summary":"",
                    "hasMore":has_more,
                    "diff":diff,
                }));
            }
            if diff.is_none() {
                for event in &mut events {
                    if let Some(object) = event.as_object_mut() {
                        object.remove("diff");
                    }
                }
            }
            events
        }
        TimelineBody::PermissionRequest {
            request_id,
            tool,
            resolved,
            allowed,
            ..
        } => {
            if *resolved {
                // A snapshot may start after the original prompt. Preserve its context
                // without inferring an answer for old or interrupted requests.
                let mut event = json!({
                    "kind":"permission.resolved",
                    "reqId":request_id,
                    "action":tool,
                    "summary":record.preview,
                });
                if let Some(allowed) = allowed {
                    event["reply"] = json!(if *allowed { "once" } else { "reject" });
                }
                vec![event]
            } else {
                vec![json!({
                    "kind":"permission.request",
                    "reqId":request_id,
                    "action":tool,
                    "resources":[],
                    "summary":record.preview,
                })]
            }
        }
        TimelineBody::Question {
            request_id,
            questions,
            resolved,
            cancelled,
            ..
        } => {
            if *resolved {
                let mut event = json!({
                    "kind":"question.resolved",
                    "reqId":request_id,
                    "questions":questions,
                    "answers":[],
                });
                if let Some(cancelled) = cancelled {
                    event["cancelled"] = json!(cancelled);
                }
                vec![event]
            } else {
                vec![json!({"kind":"question.request","reqId":request_id,"questions":questions})]
            }
        }
        TimelineBody::TurnEnd { finish, diffs } => vec![json!({
            "kind":"turn.end",
            "msgId":record.id,
            "turnId":record.turn_id,
            "finish":finish,
            "diffs":diffs,
        })],
        TimelineBody::Subagent {
            subagent_id,
            name,
            role,
            task,
            status,
            can_message,
            summary,
            created_at,
            updated_at,
        } => vec![json!({
            "kind":"subagent.started",
            "subagent":{
                "id":subagent_id,
                "name":name,
                "role":role,
                "task":task,
                "status":status,
                "canMessage":can_message,
                "createdAt":created_at,
                "updatedAt":updated_at,
                "preview":summary,
            }
        })],
        TimelineBody::Error { .. } => vec![json!({
            "kind":"agent.error",
            "message":timeline_text_or_preview(store, sid, record),
        })],
    }
}

fn timeline_record_delta_events(
    store: &Store,
    sid: &str,
    record: &TimelineRecord,
    started_tools: &mut HashSet<String>,
) -> Vec<JsonValue> {
    if let TimelineBody::Tool { state, .. } = &record.body {
        let mut events = timeline_record_events(store, sid, record);
        if *state == ToolState::Running {
            started_tools.insert(record.id.clone());
            return events;
        }
        if started_tools.insert(record.id.clone()) {
            return events;
        }
        // `tool.start` was already delivered for this `callId`; emit only `tool.end`.
        events.retain(|ev| ev.get("kind").and_then(JsonValue::as_str) == Some("tool.end"));
        return events;
    }
    timeline_record_events(store, sid, record)
}

async fn load_remote_timeline_snapshot(
    api: &Api,
    sid: &str,
) -> Result<(i64, Vec<JsonValue>, HashSet<String>)> {
    let sid = sid.to_owned();
    api.call(move |store| {
        store.read_snapshot(|| {
            let (latest_seq, items) = store
                .remote_timeline_snapshot(&sid, crate::timeline::REMOTE_SNAPSHOT_RECORD_LIMIT)?;
            let mut started_tools = HashSet::new();
            let mut events = Vec::new();
            for (_, record) in &items {
                if matches!(record.body, TimelineBody::Tool { .. }) {
                    started_tools.insert(record.id.clone());
                }
                events.extend(timeline_record_events(store, &sid, record));
            }
            Ok((latest_seq, events, started_tools))
        })
    })
    .await
}

async fn load_remote_timeline_updates(
    api: &Api,
    sid: &str,
    after_updated_seq: i64,
    mut started_tools: HashSet<String>,
) -> Result<(i64, bool, Vec<(i64, Vec<JsonValue>)>, HashSet<String>)> {
    let sid = sid.to_owned();
    api.call(move |store| {
        store.read_snapshot(|| {
            let (latest_seq, resync, items) = store.remote_timeline_updates_after(
                &sid,
                after_updated_seq,
                crate::timeline::REMOTE_SNAPSHOT_RECORD_LIMIT,
            )?;
            if resync {
                return Ok((latest_seq, true, Vec::new(), started_tools));
            }
            let mut batches = Vec::with_capacity(items.len());
            for (seq, record) in &items {
                let events = timeline_record_delta_events(store, &sid, record, &mut started_tools);
                batches.push((*seq, events));
            }
            Ok((latest_seq, false, batches, started_tools))
        })
    })
    .await
}

fn assign_remote_event_seqs(
    mut last_ev_seq: i64,
    batches: Vec<(i64, Vec<JsonValue>)>,
) -> (i64, Vec<(i64, JsonValue)>) {
    let mut out = Vec::new();
    for (record_seq, events) in batches {
        if events.is_empty() {
            last_ev_seq = last_ev_seq.max(record_seq);
            continue;
        }
        let count = events.len() as i64;
        let mut seq = last_ev_seq.max(record_seq.saturating_sub(count));
        for body in events {
            seq += 1;
            out.push((seq, body));
        }
        last_ev_seq = seq.max(record_seq);
    }
    (last_ev_seq, out)
}

async fn remote_orchestration_stamp(api: &Api) -> Result<(i64, u64)> {
    let schedule_rev = *api.schedules.changes().borrow();
    let db_rev = api.call(|store| store.orchestration_revision()).await?;
    Ok((db_rev, schedule_rev))
}

async fn remote_chat_attach(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    message: JsonValue,
) -> Result<()> {
    let sid = require_str(&message, "sid")?.to_owned();
    let last_seq = message.get("lastSeq").and_then(JsonValue::as_i64);
    if !state.chat_watches.contains_key(&sid) {
        state
            .chat_watches
            .insert(sid.clone(), api.agents.watch(&sid, false));
    }
    if let Some(after) = last_seq {
        let prior_tools = state
            .chat_attachments
            .get(&sid)
            .map(|att| att.started_tools.clone())
            .unwrap_or_default();
        let (latest, resync, batches, started_tools) =
            load_remote_timeline_updates(api, &sid, after, prior_tools).await?;
        if !resync {
            let (ev_seq, framed) = assign_remote_event_seqs(after, batches);
            for (seq, body) in framed {
                send_remote_json(
                    socket,
                    channel,
                    &json!({"type":"agent.event","sid":sid,"evSeq":seq,"body":body}),
                )
                .await?;
            }
            state.chat_attachments.insert(
                sid,
                RemoteChatAttachment {
                    cursor_updated_seq: latest,
                    last_event_seq: ev_seq.max(latest),
                    started_tools,
                },
            );
            return Ok(());
        }
    }
    let (latest, events, started_tools) = load_remote_timeline_snapshot(api, &sid).await?;
    send_remote_json(
        socket,
        channel,
        &json!({"type":"chat.snapshot","sid":sid,"evSeq":latest,"events":events}),
    )
    .await?;
    state.chat_attachments.insert(
        sid,
        RemoteChatAttachment {
            cursor_updated_seq: latest,
            last_event_seq: latest,
            started_tools,
        },
    );
    Ok(())
}

async fn flush_remote_ws_changes(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
) -> Result<()> {
    for att in state.pty_attachments.values_mut() {
        if att.reading.is_none() {
            att.pending = true;
        }
    }
    flush_remote_chat_events(api, socket, channel, state).await?;
    if state
        .last_metadata_flush
        .is_none_or(|last| last.elapsed() >= REMOTE_METADATA_MIN_INTERVAL)
    {
        flush_remote_ws_metadata(api, socket, channel, state).await?;
    } else {
        state.metadata_dirty = true;
    }
    Ok(())
}

async fn flush_remote_ws_metadata(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
) -> Result<()> {
    state.metadata_dirty = false;
    state.last_metadata_flush = Some(Instant::now());
    flush_remote_session_states(api, socket, channel, state).await?;
    flush_remote_orchestration_snapshot(api, socket, channel, state).await
}

async fn flush_remote_session_states(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
) -> Result<()> {
    let sessions = remote_session_infos(api, load_remote_sessions(api).await?).await?;
    let mut seen = HashSet::new();
    for session in sessions {
        let sid = require_str(&session, "id")?.to_owned();
        seen.insert(sid.clone());
        let revision = serde_json::to_string(&session)?;
        if state.session_revisions.get(&sid) != Some(&revision) {
            state.session_revisions.insert(sid, revision);
            send_remote_json(
                socket,
                channel,
                &json!({"type":"session.state","session":session}),
            )
            .await?;
        }
    }
    state.session_revisions.retain(|sid, _| {
        seen.contains(sid)
            || state.pty_attachments.contains_key(sid)
            || state.chat_attachments.contains_key(sid)
    });
    Ok(())
}

async fn flush_remote_orchestration_snapshot(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
) -> Result<()> {
    let Some(previous) = state.orchestration_snapshot.clone() else {
        return Ok(());
    };
    let stamp = remote_orchestration_stamp(api).await?;
    if state.orchestration_stamp == Some(stamp) {
        return Ok(());
    }
    let snapshot = load_orchestration_snapshot(api).await?;
    let serialized = serde_json::to_string(&snapshot)?;
    state.orchestration_stamp = Some(stamp);
    if serialized != previous {
        send_remote_json(
            socket,
            channel,
            &json!({"type":"orchestration.snapshot","snapshot":snapshot}),
        )
        .await?;
        state.orchestration_snapshot = Some(serialized);
    }
    Ok(())
}

async fn flush_remote_chat_events(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
) -> Result<()> {
    let attached: Vec<(String, RemoteChatAttachment)> = state
        .chat_attachments
        .iter()
        .map(|(sid, att)| (sid.clone(), att.clone()))
        .collect();
    state
        .chat_watches
        .retain(|sid, _| state.chat_attachments.contains_key(sid));
    for (sid, att) in attached {
        let updates =
            load_remote_timeline_updates(api, &sid, att.cursor_updated_seq, att.started_tools)
                .await;
        let (latest, resync, batches, started_tools) = match updates {
            Ok(updates) => updates,
            Err(Error::NotFound) => {
                state.chat_attachments.remove(&sid);
                continue;
            }
            Err(error) => return Err(error),
        };
        if resync {
            let (snap_seq, events, snap_tools) =
                match load_remote_timeline_snapshot(api, &sid).await {
                    Ok(snap) => snap,
                    Err(Error::NotFound) => {
                        state.chat_attachments.remove(&sid);
                        continue;
                    }
                    Err(error) => return Err(error),
                };
            send_remote_json(
                socket,
                channel,
                &json!({"type":"chat.snapshot","sid":sid,"evSeq":snap_seq,"events":events}),
            )
            .await?;
            state.chat_attachments.insert(
                sid,
                RemoteChatAttachment {
                    cursor_updated_seq: snap_seq,
                    last_event_seq: snap_seq,
                    started_tools: snap_tools,
                },
            );
            continue;
        }
        if batches.is_empty() {
            state.chat_attachments.insert(
                sid,
                RemoteChatAttachment {
                    cursor_updated_seq: latest,
                    last_event_seq: att.last_event_seq.max(latest),
                    started_tools,
                },
            );
            continue;
        }
        let (ev_seq, framed) = assign_remote_event_seqs(att.last_event_seq, batches);
        for (seq, body) in framed {
            send_remote_json(
                socket,
                channel,
                &json!({"type":"agent.event","sid":sid,"evSeq":seq,"body":body}),
            )
            .await?;
        }
        state.chat_attachments.insert(
            sid,
            RemoteChatAttachment {
                cursor_updated_seq: latest,
                last_event_seq: ev_seq.max(latest),
                started_tools,
            },
        );
    }
    Ok(())
}

// At most one page per select turn, even with several busy terminals.
async fn flush_remote_terminal_page(
    api: &Api,
    socket: &mut RemoteSocket,
    channel: &mut SecureChannel,
    state: &mut RemoteWsState,
    sid: String,
    page: Result<TerminalPage>,
) -> Result<()> {
    let compact = state.pty_attachments[&sid].compact;
    let page = match page {
        Ok(page) => page,
        Err(Error::NotFound) => {
            state.sizing.remove(&sid);
            state.pty_attachments.remove(&sid);
            return Ok(());
        }
        Err(error) => return Err(error),
    };
    if page.resync_required
        || state
            .pty_attachments
            .get(&sid)
            .is_some_and(|att| att.should_collapse(page.latest_seq))
    {
        // Don't enqueue multiple full snapshots behind a stalled client.
        if let Some(att) = state.pty_attachments.get_mut(&sid)
            && !att.outstanding.is_empty()
        {
            att.draining = true;
            att.pending = true;
            return Ok(());
        }
        match send_terminal_snapshot(api, socket, channel, state, &sid, page.resync_required).await
        {
            Ok(true) => return Ok(()),
            Ok(false) => {
                // An unsupported mode is still readable incrementally.
                // Do not keep restarting its replay from the beginning.
                if let Some(att) = state.pty_attachments.get_mut(&sid) {
                    att.collapse_after = page.latest_seq;
                }
            }
            Err(error @ Error::Feature(_, _)) => {
                state.pty_attachments.remove(&sid);
                state.sizing.remove(&sid);
                let request =
                    RemoteRequest::from_message(&json!({"type":"session.attach", "sid":sid}));
                send_remote_json(socket, channel, &request.failure(&error)).await?;
                return Ok(());
            }
            Err(error) => return Err(error),
        }
    }
    if page.events.is_empty() {
        if let Some(att) = state.pty_attachments.get_mut(&sid) {
            att.last_sent_seq = page.next_seq;
            att.empty_page(page.exited);
        }
        return Ok(());
    }
    let replay = state
        .pty_attachments
        .get(&sid)
        .is_some_and(|att| page.base_seq < att.replay_until);
    let fast = state.pty_attachments[&sid].snapshot_first && fast_output(&page, replay, compact);
    if channel.lanes
        && let Some(att) = state.pty_attachments.get_mut(&sid)
        && !att.select_lane(fast)
    {
        return Ok(());
    }
    send_terminal_page(
        socket,
        channel,
        &sid,
        &page,
        replay,
        compact,
        state.terminal_utf8,
        fast,
    )
    .await?;
    let has_more = page.next_seq < page.latest_seq;
    if let Some(att) = state.pty_attachments.get_mut(&sid) {
        att.sent(page.next_seq, has_more || !page.exited);
    }
    Ok(())
}

fn require_str<'a>(value: &'a JsonValue, key: &str) -> Result<&'a str> {
    value
        .get(key)
        .and_then(JsonValue::as_str)
        .ok_or_else(|| Error::Invalid(format!("missing {key}")))
}

fn require_u16(value: &JsonValue, key: &str) -> Result<u16> {
    let raw = value
        .get(key)
        .and_then(JsonValue::as_u64)
        .ok_or_else(|| Error::Invalid(format!("missing {key}")))?;
    u16::try_from(raw).map_err(|_| Error::Invalid(format!("invalid {key}")))
}

fn remote_error_code(error: &Error) -> &'static str {
    match error {
        Error::NotFound => "session_not_found",
        Error::Conflict => "conflict",
        Error::Feature(code, _) if code == "shell_not_allowed" => "shell_not_allowed",
        _ => "bad_message",
    }
}

async fn health(State(api): State<Api>) -> std::result::Result<Json<Health>, ApiError> {
    Ok(Json(runtime_health(&api).await?))
}

async fn runtime_health(api: &Api) -> Result<Health> {
    let database = api.database.health();
    let metrics = api.database.metrics();
    let mut database_health: DatabaseHealth =
        serde_json::from_value(serde_json::to_value(&database)?)?;
    database_health.metrics = serde_json::from_value(serde_json::to_value(&metrics)?)?;
    let mut control = api
        .control_health
        .lock()
        .map_err(|_| Error::Closed)?
        .clone();
    control.http_requests_active = 128 - api.requests.available_permits();
    control.http_requests_capacity = 128;
    control.control_requests_active = 16 - api.control_requests.available_permits();
    control.control_requests_capacity = 16;
    control.agent_sessions_active = api.agents.count();
    control.agent_sessions_capacity = api.agents.capacity();
    control.terminal_sessions_active = api.terminals.count();
    control.terminal_sessions_capacity = api.terminals.capacity();
    control.start_rejections_recent = api.database.recent_rejections("worker.start")
        + api.database.recent_rejections("agent.create");
    let mut reasons = Vec::new();
    if database.degraded {
        reasons.push("db_backlog_sustained".into());
    }
    if !database.readers.alive {
        reasons.push("db_readers_unavailable".into());
    } else if database.readers.degraded {
        reasons.push("db_read_backlog".into());
    }
    if metrics
        .recent_rejected_by_resource
        .iter()
        .any(|(resource, count)| resource.starts_with("database") && *count > 0)
    {
        reasons.push("db_queue_full_recent".into());
    }
    if control.start_rejections_recent > 0 {
        reasons.push("start_rejections_recent".into());
    }
    if metrics
        .recent_rejected_by_resource
        .get("http_requests")
        .copied()
        .unwrap_or(0)
        > 0
    {
        reasons.push("http_capacity_rejections_recent".into());
    }
    if control.stale_dispatch_count > 0 {
        reasons.push("stale_dispatches".into());
    }
    if control.terminal_misalignment_count > 0 {
        reasons.push("terminal_misalignment".into());
    }
    if control.queued_start_count > 0 {
        reasons.push("queued_starts".into());
    }
    if control.unhealthy_plugin_services > 0 {
        reasons.push("plugin_service_unhealthy".into());
    }
    if control.sampling_error.is_some() {
        reasons.push("control_health_sample_failed".into());
    }
    if control
        .sampled_at
        .is_some_and(|sampled| crate::database::now().saturating_sub(sampled) > 30_000)
    {
        reasons.push("control_health_sample_stale".into());
    }
    let terminal_runtime_closed = api.terminals.closed();
    let terminal_runtime_failed = api.terminals.failed();
    let agent_runtime_closed = api.agents.closed();
    let agent_runtime_failed = api.agents.failed();
    if terminal_runtime_closed {
        reasons.push("terminal_runtime_closed".into());
    } else if terminal_runtime_failed {
        reasons.push("terminal_runtime_failed".into());
    }
    if agent_runtime_closed {
        reasons.push("agent_runtime_closed".into());
    } else if agent_runtime_failed {
        reasons.push("agent_runtime_failed".into());
    }
    let status = if !database.alive || terminal_runtime_closed || agent_runtime_closed {
        RuntimeHealthStatus::Unhealthy
    } else if reasons.is_empty() {
        RuntimeHealthStatus::Healthy
    } else {
        RuntimeHealthStatus::Degraded
    };
    let relay = match api
        .relay_status
        .get()
        .filter(|status| status.state != crate::relay::RelayConnectionState::Disabled)
    {
        Some(status) => Some(status),
        None => {
            let home = api.database.directory().to_owned();
            tokio::task::spawn_blocking(move || crate::relay::relay_status_from_home(&home, false))
                .await
                .map_err(|_| Error::Closed)?
        }
    };
    if let Some(reliability) = control.reliability.as_mut() {
        reliability.liveness = if database.alive {
            RuntimeHealthStatus::Healthy
        } else {
            RuntimeHealthStatus::Unhealthy
        };
        if database.degraded
            || control.sampling_error.is_some()
            || crate::database::now().saturating_sub(reliability.observed_at) > 15_000
        {
            reliability.readiness = RuntimeHealthStatus::Degraded;
        }
    }
    let mut capabilities = health_capabilities();
    if api.terminals.detached() {
        capabilities.push("terminal.detached-host.v1".into());
    }
    Ok(Health {
        api_version: API_VERSION,
        backend: "rust".into(),
        daemon_version: env!("CARGO_PKG_VERSION").into(),
        build_id: api.build_id.to_string(),
        active_runtime_sessions: api.terminals.count() + api.agents.count(),
        status,
        degraded_reasons: reasons,
        control,
        database_queue_capacity: database.background_queue_capacity
            + database.control_queue_capacity,
        database: database_health,
        capabilities,
        persistence: HealthPersistence {
            pty: api.terminals.detached(),
            structured: true,
        },
        relay,
    })
}

async fn diagnostics(State(api): State<Api>) -> JsonResult<JsonValue> {
    let health = runtime_health(&api).await?;
    let processes = crate::agent::app_server_diagnostics_page(api.database.directory()).await?;
    Ok(Json(
        json!({"health": health, "appServers": processes.items, "appServersTruncated": processes.truncated}),
    ))
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct PairingPayload {
    v: u8,
    name: String,
    addrs: Vec<String>,
    port: u16,
    token: String,
    #[serde(rename = "pubKey")]
    pub_key: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    relay: Option<PairingRelay>,
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct PairingRelay {
    v: u8,
    url: String,
    route_id: String,
    device_id: String,
    token: String,
}

fn device_view(device: &DeviceRecord) -> DeviceView {
    DeviceView {
        id: pairing::device_id(device),
        name: device.name.clone(),
        allow_shell: device.allow_shell,
        allow_orchestration: device.can_orchestrate(),
        bound: device.client_pub_key.is_some(),
        relay_ready: crate::relay::device_relay_credentials(device).is_some(),
        created_at: device.created_at,
        last_seen_at: device.last_seen_at,
    }
}

async fn device_list(State(api): State<Api>) -> std::result::Result<Json<DeviceList>, ApiError> {
    let _guard = api.remote_config.lock().await;
    let items = pairing::load_devices(api.database.directory())?
        .iter()
        .map(device_view)
        .collect();
    Ok(Json(DeviceList { items }))
}

async fn device_revoke(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<DeviceRevoked>, ApiError> {
    if !valid_remote_id(&id) {
        return Err(ApiError(Error::Invalid("invalid device id".into())));
    }
    let _guard = api.remote_config.lock().await;
    if pairing::revoke_device(api.database.directory(), &id)?.is_none() {
        return Err(ApiError(Error::NotFound));
    }
    api.relay_status.notify();
    api.publish();
    Ok(Json(DeviceRevoked { ok: true, id }))
}

async fn pairing_create(
    State(api): State<Api>,
    Json(input): Json<PairingCreate>,
) -> std::result::Result<Json<PairingCreated>, ApiError> {
    let name = input.name.trim();
    if name.is_empty() || name.chars().count() > 80 || name.chars().any(char::is_control) {
        return Err(ApiError(Error::Invalid("invalid device name".into())));
    }
    if input.allow_orchestration && !input.allow_shell {
        return Err(ApiError(Error::Invalid(
            "orchestration requires shell access".into(),
        )));
    }
    let _guard = api.remote_config.lock().await;
    let home = api.database.directory();
    let identity = pairing::load_or_create_identity(home)?;
    let config = crate::relay::load_daemon_relay_config(home)?;
    let port = config.port.unwrap_or(7423);
    if port == 0 {
        return Err(ApiError(Error::Invalid("daemon port is invalid".into())));
    }
    let relay_enabled = config.relay.as_ref().is_some_and(|relay| relay.enabled);
    if relay_enabled {
        let url = crate::relay::effective_relay_url(&config)
            .ok_or_else(|| ApiError(Error::Invalid("relay configuration incomplete".into())))?;
        let secret = config
            .relay
            .as_ref()
            .and_then(|relay| relay.host_secret.as_deref())
            .filter(|secret| !secret.is_empty())
            .ok_or_else(|| ApiError(Error::Invalid("relay configuration incomplete".into())))?;
        crate::relay::validate_relay_url(&url, api.dev_mode)?;
        crate::relay::derive_relay_route_id(secret)?;
    }
    let addrs = pairing::pairing_addrs(config.bind.as_deref())?;
    let device = pairing::mint_device(
        home,
        name.to_owned(),
        input.allow_shell,
        input.allow_orchestration,
    )?;
    let issued = if relay_enabled {
        pairing::issue_relay_credentials(&device)
    } else {
        device.clone()
    };
    let relay = pairing_relay(&config, &issued, api.dev_mode)?;
    if addrs.is_empty() && relay.is_none() {
        let _ = pairing::revoke_device(home, &pairing::device_id(&device));
        return Err(ApiError(Error::Invalid(
            "at least one direct address or relay is required".into(),
        )));
    }
    let payload = PairingPayload {
        v: 7,
        name: pairing::host_name(),
        addrs,
        port,
        token: issued.token.clone(),
        pub_key: identity.public_key,
        relay,
    };
    let bytes = serde_json::to_vec(&payload).map_err(Error::from)?;
    let uri = format!("prospero://pair?d={}", BASE64_URL_SAFE_NO_PAD.encode(bytes));
    if payload.relay.is_some()
        && let Err(error) = pairing::persist_relay_credentials(home, &issued)
    {
        let _ = pairing::revoke_device(home, &pairing::device_id(&device));
        return Err(ApiError(error));
    }
    api.relay_status.notify();
    api.publish();
    Ok(Json(PairingCreated {
        device: device_view(&issued),
        uri,
    }))
}

fn pairing_relay(
    config: &crate::relay::DaemonRelayConfig,
    device: &DeviceRecord,
    dev_mode: bool,
) -> Result<Option<PairingRelay>> {
    let Some(relay) = config.relay.as_ref().filter(|relay| relay.enabled) else {
        return Ok(None);
    };
    let Some(host_secret) = relay
        .host_secret
        .as_deref()
        .filter(|secret| !secret.is_empty())
    else {
        return Ok(None);
    };
    let Some(url) = crate::relay::effective_relay_url(config) else {
        return Ok(None);
    };
    let (Some(device_id), Some(token)) =
        (device.relay_device_id.clone(), device.relay_token.clone())
    else {
        return Ok(None);
    };
    crate::relay::validate_relay_url(&url, dev_mode)?;
    Ok(Some(PairingRelay {
        v: crate::relay::RELAY_PROTOCOL_VERSION,
        url,
        route_id: crate::relay::derive_relay_route_id(host_secret)?,
        device_id,
        token,
    }))
}

async fn relay_get(State(api): State<Api>) -> std::result::Result<Json<RelayView>, ApiError> {
    let _guard = api.remote_config.lock().await;
    Ok(Json(relay_view(&api)?))
}

async fn relay_update(
    State(api): State<Api>,
    Json(input): Json<RelayUpdate>,
) -> std::result::Result<Json<RelayView>, ApiError> {
    if input.enabled.is_none() && input.url.is_none() && !input.rotate_key {
        return Err(ApiError(Error::Invalid("empty relay update".into())));
    }
    let _guard = api.remote_config.lock().await;
    let home = api.database.directory();
    let config = crate::relay::load_daemon_relay_config(home)?;
    let previous = config.relay.as_ref();
    let enabled = input
        .enabled
        .unwrap_or_else(|| previous.is_some_and(|relay| relay.enabled));
    let configured_url = match input.url.as_deref() {
        Some(url) => {
            let url = url.trim();
            (!url.is_empty()).then(|| url.to_owned())
        }
        None => previous.and_then(|relay| relay.url.clone()),
    };
    let effective_url = configured_url.clone().or_else(|| {
        std::env::var("PROSPERO_DEFAULT_RELAY_URL")
            .ok()
            .filter(|url| !url.is_empty())
    });
    if enabled {
        crate::relay::validate_relay_url(
            effective_url
                .as_deref()
                .ok_or_else(|| Error::Invalid("relay configuration incomplete".into()))?,
            api.dev_mode,
        )?;
    }
    let host_secret = if input.rotate_key {
        pairing::clear_relay_credentials(home)?;
        Some(crate::relay::generate_relay_host_secret())
    } else {
        previous
            .and_then(|relay| relay.host_secret.clone())
            .filter(|secret| !secret.is_empty())
            .or_else(|| enabled.then(crate::relay::generate_relay_host_secret))
    };
    crate::relay::save_relay_config_raw(home, enabled, configured_url, host_secret)?;
    let saved = crate::relay::load_daemon_relay_config(home)?;
    let devices = pairing::load_devices(home)?;
    api.relay_status.set(crate::relay::relay_status_from_config(
        &saved,
        &devices,
        api.dev_mode,
    ));
    api.relay_status.notify();
    api.publish();
    Ok(Json(relay_view(&api)?))
}

fn relay_view(api: &Api) -> Result<RelayView> {
    let home = api.database.directory();
    let config = crate::relay::load_daemon_relay_config(home)?;
    let devices = pairing::load_devices(home)?;
    let mut runtime = api
        .relay_status
        .get()
        .unwrap_or_else(|| crate::relay::relay_status_from_config(&config, &devices, api.dev_mode));
    let credential_ready = devices
        .iter()
        .filter(|device| crate::relay::device_relay_credentials(device).is_some())
        .count();
    runtime.devices.total = devices.len();
    runtime.devices.ready = runtime.devices.ready.min(credential_ready);
    runtime.devices.needs_re_pair = devices.len().saturating_sub(credential_ready);
    Ok(RelayView {
        configured_url: config.relay.as_ref().and_then(|relay| relay.url.clone()),
        effective_url: crate::relay::effective_relay_url(&config),
        re_pair_required: runtime.devices.needs_re_pair > 0,
        runtime,
    })
}

fn valid_remote_id(value: &str) -> bool {
    value.len() == 43
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

fn health_capabilities() -> Vec<String> {
    [
        "session.lifecycle.v1",
        "term.phone-size.v1",
        "push.v1",
        "session.metadata",
        "session.search",
        "session.summary",
        "session.lookup",
        "session.workspace.page",
        "workspace.page",
        "workspace.tabs.v1",
        "session.content",
        "session.timeline",
        "agent.claude",
        "orchestration.dag",
        "orchestration.worker-start-operations.v1",
        "orchestration.task-activities.v1",
        "health.control-pressure.v1",
        "operations.query.v1",
        "database.concurrent-reads.v1",
        "terminal.pty",
        #[cfg(unix)]
        "terminal.unix",
        #[cfg(windows)]
        "terminal.windows.conpty",
        #[cfg(windows)]
        "terminal.windows.direct",
        "terminal.output.page",
        "terminal.snapshot",
        "terminal.stream.v1",
        "terminal.tail-attach.v1",
        "events.replay",
        "events.stream",
        "agent.account.api.models",
        "agent.account.config",
        "agent.api-validation.v1",
        "agent.api-engine-validation.v1",
        "agent.api-protocols.v1",
        "conversation.search.v1",
        "chat.attachment-previews.v1",
        "agent.deepseek-harness.v1",
        "model.sources.v1",
        "bots.v1",
        "bots.work.v1",
        "swarm.v1",
        "session.codex-fork.v1",
        "session.claude-fork.v1",
        "session.terminal-fork-picker.v1",
        "orchestration.automation.v1",
        "scheduled-agents.v1",
        "session.workspace.summary",
        "session.fs",
        "session.git",
        "session.git.review.v1",
        "relay.host.v1",
    ]
    .map(str::to_owned)
    .to_vec()
}

fn load_notify_config(home: &FsPath) -> Option<NotifyConfig> {
    let raw = std::fs::read_to_string(home.join("config.json")).ok()?;
    serde_json::from_str::<RuntimeConfig>(&raw)
        .ok()
        .and_then(|config| config.notify)
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ConversationSearchQuery {
    agent: String,
    #[serde(default)]
    account_id: Option<String>,
    #[serde(default)]
    query: String,
    #[serde(default)]
    limit: Option<usize>,
}

async fn conversation_search(
    State(api): State<Api>,
    Query(query): Query<ConversationSearchQuery>,
) -> std::result::Result<Json<crate::agent::ConversationSearchResult>, ApiError> {
    if query.agent != "claude"
        && query.agent != "codex"
        && query.agent != "deepseek"
        && query.agent != "pi"
        && query.agent != "agy"
    {
        return Err(ApiError(Error::Invalid(
            "Rust daemon 当前仅支持搜索 Claude/Codex/DeepSeek/Pi/Antigravity 本机对话".into(),
        )));
    }
    if query.query.chars().count() > 300 || query.query.chars().any(char::is_control) {
        return Err(ApiError(Error::Invalid("对话搜索词无效".into())));
    }
    if query.limit.is_some_and(|limit| !(1..=50).contains(&limit)) {
        return Err(ApiError(Error::Invalid("对话搜索数量无效".into())));
    }
    let _permit = api.requests.acquire().await.map_err(|_| Error::Closed)?;
    let (agent, conversations) = match query.agent.as_str() {
        "codex" => (
            crate::protocol::AgentKind::Codex,
            crate::agent::conversations::search_codex_conversations(
                &api.database,
                query.account_id,
                query.query,
                query.limit,
            )
            .await?,
        ),
        "deepseek" => (
            crate::protocol::AgentKind::Deepseek,
            crate::agent::conversations::search_deepseek_conversations(
                query.account_id,
                query.query,
                query.limit,
            )
            .await?,
        ),
        "pi" => (
            crate::protocol::AgentKind::Pi,
            crate::agent::conversations::search_pi_conversations(
                &api.database,
                query.account_id,
                query.query,
                query.limit,
            )
            .await?,
        ),
        "agy" => (
            crate::protocol::AgentKind::Agy,
            crate::agent::conversations::search_agy_conversations(
                query.account_id,
                query.query,
                query.limit,
            )
            .await?,
        ),
        _ => (
            crate::protocol::AgentKind::Claude,
            crate::agent::conversations::search_claude_conversations(
                &api.database,
                query.account_id,
                query.query,
                query.limit,
            )
            .await?,
        ),
    };
    Ok(Json(crate::agent::ConversationSearchResult {
        agent,
        conversations,
    }))
}

async fn create_agent(
    State(api): State<Api>,
    body: std::result::Result<Json<CreateAgentSession>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid agent request".into()))?;
    let head = api.agents.create(input).await?;
    api.publish();
    Ok(Json(head))
}

async fn create_cross_model_child(
    State(api): State<Api>,
    Path(parent_session_id): Path<String>,
    body: std::result::Result<Json<CreateCrossModelChild>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    let Json(input) =
        body.map_err(|_| Error::Invalid("invalid cross-model child request".into()))?;
    let child = api
        .agents
        .create_cross_model_child(&parent_session_id, input)
        .await?;
    api.publish();
    Ok(Json(child))
}

async fn list_cross_model_children(
    State(api): State<Api>,
    Path(parent_session_id): Path<String>,
    query: std::result::Result<
        Query<CrossModelChildQuery>,
        axum::extract::rejection::QueryRejection,
    >,
) -> std::result::Result<Json<crate::agent::CrossModelChildPage>, ApiError> {
    let Query(mut query) =
        query.map_err(|_| Error::Invalid("invalid cross-model child query".into()))?;
    query.parent_session_id = Some(parent_session_id);
    Ok(Json(api.agents.list_cross_model_children(query).await?))
}

async fn list_all_cross_model_children(
    State(api): State<Api>,
    query: std::result::Result<
        Query<CrossModelChildQuery>,
        axum::extract::rejection::QueryRejection,
    >,
) -> std::result::Result<Json<crate::agent::CrossModelChildPage>, ApiError> {
    let Query(query) =
        query.map_err(|_| Error::Invalid("invalid cross-model child query".into()))?;
    Ok(Json(api.agents.list_cross_model_children(query).await?))
}

async fn get_cross_model_child(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    Ok(Json(
        api.agents
            .cross_model_child(&parent_session_id, &child_session_id)
            .await?,
    ))
}

async fn cross_model_child_logs(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
    query: std::result::Result<
        Query<CrossModelChildLogsQuery>,
        axum::extract::rejection::QueryRejection,
    >,
) -> std::result::Result<Json<crate::agent::CrossModelChildLogs>, ApiError> {
    let Query(query) =
        query.map_err(|_| Error::Invalid("invalid cross-model child log query".into()))?;
    Ok(Json(
        api.agents
            .cross_model_child_logs(&parent_session_id, &child_session_id, query)
            .await?,
    ))
}

async fn cross_model_child_result(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
) -> std::result::Result<Json<crate::agent::CrossModelChildResult>, ApiError> {
    Ok(Json(
        api.agents
            .cross_model_child_result(&parent_session_id, &child_session_id)
            .await?,
    ))
}

async fn message_cross_model_child(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
    body: std::result::Result<
        Json<MessageCrossModelChild>,
        axum::extract::rejection::JsonRejection,
    >,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    let Json(input) =
        body.map_err(|_| Error::Invalid("invalid cross-model child message".into()))?;
    let child = api
        .agents
        .message_cross_model_child(&parent_session_id, &child_session_id, input)
        .await?;
    api.publish();
    Ok(Json(child))
}

async fn follow_up_cross_model_child(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
    body: std::result::Result<
        Json<FollowUpCrossModelChild>,
        axum::extract::rejection::JsonRejection,
    >,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    let Json(input) =
        body.map_err(|_| Error::Invalid("invalid cross-model child follow-up".into()))?;
    let child = api
        .agents
        .follow_up_cross_model_child(&parent_session_id, &child_session_id, input)
        .await?;
    api.publish();
    Ok(Json(child))
}

async fn cancel_cross_model_child(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
    body: std::result::Result<Json<CancelCrossModelChild>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    let input = match body {
        Ok(Json(input)) => input,
        Err(_) => CancelCrossModelChild { reason: None },
    };
    let child = api
        .agents
        .cancel_cross_model_child(&parent_session_id, &child_session_id, input)
        .await?;
    api.publish();
    Ok(Json(child))
}

async fn redeliver_cross_model_child(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    let child = api
        .agents
        .redeliver_cross_model_child(&parent_session_id, &child_session_id)
        .await?;
    api.publish();
    Ok(Json(child))
}

async fn ack_cross_model_child(
    State(api): State<Api>,
    Path((parent_session_id, child_session_id)): Path<(String, String)>,
) -> std::result::Result<Json<crate::agent::CrossModelChild>, ApiError> {
    let child = api
        .agents
        .acknowledge_cross_model_child(&parent_session_id, &child_session_id)
        .await?;
    api.publish();
    Ok(Json(child))
}

async fn schedule_cross_model_check(
    State(api): State<Api>,
    Path(parent_session_id): Path<String>,
    body: std::result::Result<
        Json<ScheduleCrossModelCheck>,
        axum::extract::rejection::JsonRejection,
    >,
) -> std::result::Result<Json<crate::agent::CrossModelCheck>, ApiError> {
    let Json(input) =
        body.map_err(|_| Error::Invalid("invalid cross-model check request".into()))?;
    let check = api
        .agents
        .schedule_cross_model_check(&parent_session_id, input)
        .await?;
    api.publish();
    Ok(Json(check))
}

async fn agent_send(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<AgentSend>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid agent message".into()))?;
    let preview_text = input.text.clone();
    let effective_text = api
        .bots
        .prepare_app_turn(&id, &input.text)
        .await
        .unwrap_or(input.text);
    api.agents
        .send(&id, effective_text, input.delivery, input.attachments)
        .await?;
    api.bots.touch_session_message(&id, &preview_text).await;
    api.publish();
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn agent_queues(
    State(api): State<Api>,
) -> std::result::Result<Json<crate::agent::AgentQueues>, ApiError> {
    Ok(Json(api.agents.queues().await?))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct UsageQuery {
    sid: Option<String>,
}

fn empty_usage(sid: Option<String>, available: bool, reason: Option<String>) -> UsageResult {
    UsageResult {
        kind: "usage.result".into(),
        sid,
        available,
        report: UsageReport {
            windows: Vec::new(),
            ..Default::default()
        },
        reason,
        accounts: None,
    }
}

async fn usage_route(
    State(api): State<Api>,
    query: std::result::Result<Query<UsageQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<UsageResult>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid usage query".into()))?;
    if let Some(sid) = query.sid {
        crate::database::validate_id(&sid).map_err(ApiError)?;
        let Some(report) = api.agents.usage(&sid).await? else {
            return Ok(Json(empty_usage(
                Some(sid),
                false,
                Some("这个会话还没产生用量，发一条消息后再看。".into()),
            )));
        };
        let reason = if report.windows.is_empty() {
            Some("这个后端不提供套餐限流窗口。".into())
        } else {
            None
        };
        return Ok(Json(UsageResult {
            kind: "usage.result".into(),
            sid: Some(sid),
            available: true,
            report,
            reason,
            accounts: None,
        }));
    }
    let accounts = api.agents.account_usage().await?;
    let lead = accounts.first();
    let mut result = if let Some(lead) = lead {
        UsageResult {
            kind: "usage.result".into(),
            sid: None,
            available: accounts.iter().any(|account| account.available),
            report: lead.report.clone(),
            reason: lead.reason.clone(),
            accounts: None,
        }
    } else {
        empty_usage(None, false, None)
    };
    result.accounts = Some(accounts);
    Ok(Json(result))
}

async fn agent_queue(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<crate::agent::AgentQueue>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    Ok(Json(crate::agent::AgentQueue {
        session_id: id.clone(),
        items: api.agents.queue(&id).await?,
    }))
}

async fn agent_queue_remove(
    State(api): State<Api>,
    Path((id, queue_id)): Path<(String, String)>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    crate::database::validate_id(&queue_id).map_err(ApiError)?;
    api.agents.remove_queued(&id, &queue_id).await?;
    api.publish();
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn agent_queue_guide(
    State(api): State<Api>,
    Path((id, queue_id)): Path<(String, String)>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    crate::database::validate_id(&queue_id).map_err(ApiError)?;
    api.agents.guide_queued(&id, &queue_id).await?;
    api.publish();
    Ok(Json(serde_json::json!({"ok":true})))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct SuggestionsQuery {
    kind: String,
    #[serde(default)]
    query: String,
}

async fn agent_suggestions(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<SuggestionsQuery>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<serde_json::Value> {
    crate::database::validate_id(&id)?;
    let Query(query) = query.map_err(|_| Error::Invalid("invalid suggestion query".into()))?;
    if query.kind != "skill" || query.query.chars().count() > 200 {
        return Err(ApiError(Error::Invalid("invalid suggestion query".into())));
    }
    let workspace = api
        .database
        .read("sessions.workspace", move |store| {
            Ok(store.session(&id)?.workspace)
        })
        .await?;
    let needle = query.query.clone();
    let items =
        tokio::task::spawn_blocking(move || crate::skills::complete_skills(&workspace, &needle))
            .await
            .map_err(|_| Error::Closed)?;
    Ok(Json(serde_json::json!({ "items": items })))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct SkillsQuery {
    cwd: String,
}

async fn list_skills_route(
    State(api): State<Api>,
    query: std::result::Result<Query<SkillsQuery>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<serde_json::Value> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid skills query".into()))?;
    if query.cwd.chars().count() > 4096
        || query.cwd.trim().is_empty()
        || !std::path::Path::new(&query.cwd).is_absolute()
    {
        return Err(ApiError(Error::Invalid("invalid workspace path".into())));
    }
    // Cap concurrent filesystem scans independently of the generic API semaphore.
    let _permit = api.requests.acquire().await.map_err(|_| Error::Closed)?;
    let cwd = query.cwd.clone();
    let items = tokio::task::spawn_blocking(move || crate::skills::list_skills(&cwd))
        .await
        .map_err(|_| Error::Closed)?;
    Ok(Json(serde_json::json!({ "items": items })))
}

// ── Accounts (Stage 8: discovery + managed accounts) ─────────────────────

#[derive(Debug, Clone)]
struct MigrationPlan {
    migration: crate::accounts::sources::SourceMigration,
    entries: Vec<crate::accounts::sources::MigrationEntry>,
}

fn migration_id(entries: &[crate::accounts::sources::MigrationEntry]) -> String {
    use sha2::{Digest, Sha256};
    let key = entries
        .iter()
        .map(|entry| {
            let secret = Sha256::digest(entry.secret.as_bytes())
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect::<String>();
            (
                entry.profile.protocol().to_owned(),
                entry.profile.base_url.clone(),
                entry.profile.headers.clone(),
                entry.account_id.clone(),
                entry.name.clone(),
                entry.profile.model.clone(),
                entry.profile.model_capabilities.clone(),
                secret,
            )
        })
        .collect::<Vec<_>>();
    let digest = Sha256::digest(serde_json::to_vec(&key).unwrap_or_default());
    digest[..16]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

fn migration_name(base_url: &str) -> String {
    url::Url::parse(base_url)
        .ok()
        .and_then(|url| url.host_str().map(str::to_owned))
        .filter(|host| !host.trim().is_empty())
        .unwrap_or_else(|| "Migrated Profiles".into())
        .chars()
        .take(80)
        .collect()
}

fn source_migration_plans(
    store: &Store,
    data: &std::path::Path,
    sources: &crate::accounts::sources::ModelSources,
) -> Result<(Vec<MigrationPlan>, i64)> {
    let mut skipped = 0_i64;
    let mut groups: BTreeMap<String, Vec<crate::accounts::sources::MigrationEntry>> =
        BTreeMap::new();
    for account in store.list_managed_accounts(data)? {
        let Some(profile) = account.api_profile.clone() else {
            continue;
        };
        if sources.is_bound(&account.id) {
            continue;
        }
        let Some(secret) = crate::accounts::managed::profile_secret_for_agent(
            data,
            &account.id,
            account.agent,
            &profile,
        )?
        else {
            skipped += 1;
            continue;
        };
        let key =
            serde_json::to_string(&(profile.protocol(), &profile.base_url, &profile.headers))?;
        groups
            .entry(key)
            .or_default()
            .push(crate::accounts::sources::MigrationEntry {
                account_id: account.id,
                name: account.name,
                profile,
                secret,
                default_effort: None,
            });
    }
    let mut plans = Vec::new();
    for entries in groups.into_values() {
        if entries.len() > 500 || plans.len() >= 100 {
            skipped += entries.len() as i64;
            continue;
        }
        let Some(first) = entries.first() else {
            continue;
        };
        let protocol = first.profile.protocol().to_owned();
        let base_url = first.profile.base_url.clone();
        let id = migration_id(&entries);
        let accounts = entries
            .iter()
            .map(|entry| crate::accounts::sources::SourceMigrationAccount {
                id: entry.account_id.clone(),
                name: entry.name.clone(),
                model: entry.profile.model.clone(),
            })
            .collect();
        let credential_count = entries
            .iter()
            .map(|entry| entry.secret.as_str())
            .collect::<HashSet<_>>()
            .len() as i64;
        plans.push(MigrationPlan {
            migration: crate::accounts::sources::SourceMigration {
                id,
                name: migration_name(&base_url),
                protocol,
                base_url,
                credential_count,
                accounts,
            },
            entries,
        });
    }
    Ok((plans, skipped))
}

async fn model_sources_route(
    State(api): State<Api>,
    body: std::result::Result<
        Json<crate::accounts::sources::SourceControl>,
        axum::extract::rejection::JsonRejection,
    >,
) -> Response {
    use crate::accounts::models::{FeatureError, fetch_models_with_protocol};
    use crate::accounts::sources::{BindOutcome, SourceAction, SourceResult};

    let Json(control) = match body {
        Ok(body) => body,
        Err(_) => {
            return ApiError(Error::Invalid("invalid model source request".into())).into_response();
        }
    };
    if control.kind != "model.source.action"
        || control.request_id.trim().is_empty()
        || control.request_id.len() > 100
    {
        return ApiError(Error::Invalid("invalid model source request".into())).into_response();
    }
    let request_id = control.request_id.clone();
    match control.action {
        SourceAction::List => {
            let data = api.database.directory().to_owned();
            let sources = match tokio::task::spawn_blocking(move || {
                crate::accounts::sources::ModelSources::open(&data).map(|sources| sources.list())
            })
            .await
            .map_err(|_| Error::Closed)
            .and_then(|res| res)
            {
                Ok(sources) => sources,
                Err(error) => return ApiError(error).into_response(),
            };
            let mut result = SourceResult::success(&request_id);
            result.sources = Some(sources);
            Json(result).into_response()
        }
        SourceAction::Models {
            source_id,
            revision,
            protocol,
            credential_id,
            ..
        } => {
            let Ok(_permit) = api.api_features.try_acquire() else {
                return Json(SourceResult::failure(
                    &request_id,
                    FeatureError::new("busy", "账号工具繁忙，请稍后重试"),
                ))
                .into_response();
            };
            let data = api.database.directory().to_owned();
            let target = match tokio::task::spawn_blocking(move || {
                let sources = crate::accounts::sources::ModelSources::open(&data)?;
                sources.models_target(&source_id, revision, &protocol, &credential_id)
            })
            .await
            .map_err(|_| Error::Closed)
            .and_then(|res| res)
            {
                Ok(target) => target,
                Err(error) => {
                    return Json(SourceResult::failure(&request_id, feature_error(error)))
                        .into_response();
                }
            };
            let headers = target.0.headers.clone().unwrap_or_else(BTreeMap::new);
            let models = fetch_models_with_protocol(
                &target.0.protocol,
                &target.0.base_url,
                &target.1,
                &headers,
            )
            .await;
            match models {
                Ok(models) => {
                    let mut result = SourceResult::success(&request_id);
                    result.models = Some(models);
                    Json(result).into_response()
                }
                Err(error) => Json(SourceResult::failure(&request_id, error)).into_response(),
            }
        }
        SourceAction::Bind {
            source_id,
            route_id,
            revision,
            credential_id,
            agent,
        } => {
            let data = api.database.directory().to_owned();
            let outcome = match api
                .database
                .call(move |store| {
                    let accounts = store.list_managed_accounts(&data)?;
                    let known = accounts
                        .iter()
                        .map(|account| account.id.clone())
                        .collect::<HashSet<_>>();
                    let account_agents = accounts
                        .into_iter()
                        .map(|account| (account.id, account.agent))
                        .collect::<HashMap<_, _>>();
                    let mut sources = crate::accounts::sources::ModelSources::open(&data)?;
                    let outcome = sources.bind(
                        &source_id,
                        &route_id,
                        revision,
                        credential_id.as_deref(),
                        agent,
                        &known,
                        &account_agents,
                    )?;
                    if let BindOutcome::Created {
                        account_id,
                        agent,
                        profile,
                        name,
                        secret,
                    } = &outcome
                    {
                        store.insert_api_profile_account_with_id(
                            &data, account_id, name, *agent, profile, secret,
                        )?;
                    }
                    Ok(outcome)
                })
                .await
            {
                Ok(outcome) => outcome,
                Err(error) => return ApiError(error).into_response(),
            };
            let account_id = match outcome {
                BindOutcome::Existing(id) => id,
                BindOutcome::Created { account_id, .. } => account_id,
            };
            api.publish();
            let accounts =
                match crate::accounts::snapshot(&api.database, &request_id, "model_source_bind")
                    .await
                {
                    Ok(result) => result.accounts,
                    Err(error) => return ApiError(error).into_response(),
                };
            let data = api.database.directory().to_owned();
            let sources = match tokio::task::spawn_blocking(move || {
                crate::accounts::sources::ModelSources::open(&data).map(|sources| sources.list())
            })
            .await
            .map_err(|_| Error::Closed)
            .and_then(|res| res)
            {
                Ok(sources) => sources,
                Err(error) => return ApiError(error).into_response(),
            };
            let mut result = SourceResult::success(&request_id);
            result.account_id = Some(account_id);
            result.accounts = Some(accounts);
            result.sources = Some(sources);
            Json(result).into_response()
        }
        action @ (SourceAction::Create { .. }
        | SourceAction::Update { .. }
        | SourceAction::CredentialSet { .. }
        | SourceAction::CredentialRemove { .. }
        | SourceAction::RoutesSet { .. }
        | SourceAction::RouteRemove { .. }
        | SourceAction::Delete { .. }) => {
            let data = api.database.directory().to_owned();
            let sources = match api
                .database
                .call(move |store| {
                    let accounts = store.list_managed_accounts(&data)?;
                    let known = accounts
                        .into_iter()
                        .map(|account| account.id)
                        .collect::<HashSet<_>>();
                    let mut sources = crate::accounts::sources::ModelSources::open(&data)?;
                    match action {
                        SourceAction::Create { .. } => {
                            sources.create(action)?;
                        }
                        _ => {
                            let source = sources.change(action, &known)?;
                            for synced in sources.synced_bindings_for_source(&source.id) {
                                if let Ok(record) = store.managed_account(&synced.account_id) {
                                    let profile_json = serde_json::to_string(&synced.profile)?;
                                    let connection_changed =
                                        record.api_profile.as_ref() != Some(&synced.profile);
                                    let root =
                                        crate::accounts::managed::profile_account_root_for_agent(
                                            &data,
                                            &synced.account_id,
                                            record.agent,
                                        )?;
                                    let secret_changed =
                                        crate::accounts::managed::read_credential(&root)?
                                            .map(|cred| cred.secret != synced.secret)
                                            .unwrap_or(true);
                                    if secret_changed {
                                        crate::accounts::managed::write_credential(
                                            &root,
                                            &crate::accounts::managed::Credential {
                                                kind:
                                                    crate::accounts::managed::CredentialKind::ApiKey,
                                                secret: synced.secret,
                                            },
                                        )?;
                                    }
                                    if connection_changed || secret_changed {
                                        store.connection.execute(
                                            "UPDATE managed_accounts SET name=?1,updated_at=?2,api_profile=?3,api_validation=NULL,api_validation_revision=NULL,api_engine_validation=NULL,api_engine_validation_revision=NULL WHERE id=?4",
                                            rusqlite::params![
                                                synced.account_name,
                                                crate::database::now(),
                                                profile_json,
                                                synced.account_id
                                            ],
                                        )?;
                                    } else if record.name != synced.account_name {
                                        store.connection.execute(
                                            "UPDATE managed_accounts SET name=?1,updated_at=?2,api_profile=?3 WHERE id=?4",
                                            rusqlite::params![
                                                synced.account_name,
                                                crate::database::now(),
                                                profile_json,
                                                synced.account_id
                                            ],
                                        )?;
                                    }
                                }
                            }
                        }
                    }
                    Ok(sources.list())
                })
                .await
            {
                Ok(sources) => sources,
                Err(error) => {
                    return Json(SourceResult::failure(&request_id, feature_error(error)))
                        .into_response();
                }
            };
            api.publish();
            let mut result = SourceResult::success(&request_id);
            result.sources = Some(sources);
            Json(result).into_response()
        }
        SourceAction::MigrationPreview => {
            let data = api.database.directory().to_owned();
            let (migrations, skipped) = match api
                .database
                .call(move |store| {
                    let sources = crate::accounts::sources::ModelSources::open(&data)?;
                    let (plans, skipped) = source_migration_plans(store, &data, &sources)?;
                    Ok((
                        plans
                            .into_iter()
                            .map(|plan| plan.migration)
                            .collect::<Vec<_>>(),
                        skipped,
                    ))
                })
                .await
            {
                Ok(result) => result,
                Err(error) => return ApiError(error).into_response(),
            };
            let mut result = SourceResult::success(&request_id);
            result.migrations = Some(migrations);
            result.skipped_accounts = Some(skipped);
            Json(result).into_response()
        }
        SourceAction::MigrationRollback { account_ids } => {
            let data = api.database.directory().to_owned();
            let sources = match api
                .database
                .call(move |store| {
                    if account_ids.is_empty() || account_ids.len() > 500 {
                        return Err(Error::Invalid("账号列表无效".into()));
                    }
                    let mut sources = crate::accounts::sources::ModelSources::open(&data)?;
                    for id in &account_ids {
                        if store.active_session_count(id)? > 0 {
                            return Err(Error::InUse);
                        }
                        let record = store.managed_snapshot_row(&data, id)?;
                        let Some(profile) = record.api_profile else {
                            return Err(Error::Invalid("只能还原迁移前的独立 Profile".into()));
                        };
                        let Some(secret) = crate::accounts::managed::profile_secret_for_agent(
                            &data,
                            id,
                            record.agent,
                            &profile,
                        )?
                        else {
                            return Err(Error::Conflict);
                        };
                        if sources.binding_secret(id, &profile)? != secret {
                            return Err(Error::Conflict);
                        }
                    }
                    sources.unbind(&account_ids)?;
                    Ok(sources.list())
                })
                .await
            {
                Ok(sources) => sources,
                Err(error) => {
                    return Json(SourceResult::failure(&request_id, feature_error(error)))
                        .into_response();
                }
            };
            api.publish();
            let accounts = match crate::accounts::snapshot(
                &api.database,
                &request_id,
                "model_source_rollback",
            )
            .await
            {
                Ok(result) => result.accounts,
                Err(error) => return ApiError(error).into_response(),
            };
            let mut result = SourceResult::success(&request_id);
            result.sources = Some(sources);
            result.accounts = Some(accounts);
            Json(result).into_response()
        }
        SourceAction::MigrationApply {
            migration_id,
            name,
            target,
        } => {
            let data = api.database.directory().to_owned();
            let sources = match api
                .database
                .call(move |store| {
                    let mut sources = crate::accounts::sources::ModelSources::open(&data)?;
                    let (plans, _skipped) = source_migration_plans(store, &data, &sources)?;
                    let plan = plans
                        .into_iter()
                        .find(|plan| plan.migration.id == migration_id)
                        .ok_or(Error::Conflict)?;
                    for entry in &plan.entries {
                        if store.active_session_count(&entry.account_id)? > 0 {
                            return Err(Error::InUse);
                        }
                    }
                    sources.migrate(&name, plan.entries, target)?;
                    Ok(sources.list())
                })
                .await
            {
                Ok(sources) => sources,
                Err(error) => {
                    return Json(SourceResult::failure(&request_id, feature_error(error)))
                        .into_response();
                }
            };
            api.publish();
            let accounts =
                match crate::accounts::snapshot(&api.database, &request_id, "model_source_migrate")
                    .await
                {
                    Ok(result) => result.accounts,
                    Err(error) => return ApiError(error).into_response(),
                };
            let mut result = SourceResult::success(&request_id);
            result.sources = Some(sources);
            result.accounts = Some(accounts);
            Json(result).into_response()
        }
    }
}

async fn bots_list_route(State(api): State<Api>) -> Response {
    Json(api.bots.list_public().await).into_response()
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct BotWorkQuery {
    parent: Option<String>,
}

async fn bot_work_route(
    State(api): State<Api>,
    query: std::result::Result<Query<BotWorkQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<WorkView>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid Bot work query".into()))?;
    Ok(Json(api.bots.work(query.parent.as_deref()).await?))
}

/// For the user only. An agent must not be able to start or steer other agents here,
/// whatever its Bot may do elsewhere.
async fn bot_work_command_route(
    State(api): State<Api>,
    headers: axum::http::HeaderMap,
    body: std::result::Result<Json<WorkRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<WorkView>, ApiError> {
    if headers.contains_key("x-prospero-session-id") {
        return Err(Error::Forbidden.into());
    }
    let Json(request) =
        body.map_err(|error| Error::Invalid(format!("invalid Bot work request: {error}")))?;
    Ok(Json(api.bots.work_command(request).await?))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SwarmDetailQuery {
    #[serde(default)]
    since_seq: Option<i64>,
}

async fn swarms_list_route(
    State(api): State<Api>,
) -> std::result::Result<Json<SwarmListResponse>, ApiError> {
    let swarms = api.swarm.list_summaries().await.map_err(ApiError)?;
    Ok(Json(SwarmListResponse { swarms }))
}

async fn swarms_get_route(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<SwarmDetailQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<SwarmDetailResponse>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid swarm query".into()))?;
    let swarm = api
        .swarm
        .get_detail(&id, query.since_seq)
        .await
        .map_err(ApiError)?;
    Ok(Json(SwarmDetailResponse { swarm }))
}

async fn swarms_action_route(
    State(api): State<Api>,
    body: std::result::Result<Json<SwarmAction>, axum::extract::rejection::JsonRejection>,
) -> Response {
    let Json(action) = match body {
        Ok(action) => action,
        Err(error) => {
            return Json(SwarmActionResult::failure(
                "invalid_request",
                format!("invalid swarm request: {error}"),
            ))
            .into_response();
        }
    };
    Json(api.swarm.handle_action(action).await).into_response()
}

async fn bots_action_route(
    State(api): State<Api>,
    headers: axum::http::HeaderMap,
    body: std::result::Result<Json<BotActionRequest>, axum::extract::rejection::JsonRejection>,
) -> Response {
    let Json(request) = match body {
        Ok(request) => request,
        Err(error) => {
            return ApiError(Error::Invalid(format!("invalid bot request: {error}")))
                .into_response();
        }
    };
    let caller_session_id = headers
        .get("x-prospero-session-id")
        .and_then(|value| value.to_str().ok())
        .map(str::trim)
        .filter(|value| !value.is_empty());
    execute_bot_action(&api, request, caller_session_id).await
}

async fn execute_bot_action(
    api: &Api,
    request: BotActionRequest,
    caller_session_id: Option<&str>,
) -> Response {
    let request_id = request.request_id.clone();
    if let Some(session_id) = caller_session_id
        && let Some((caller_bot_id, allow_cross_workspace)) =
            api.bots.bot_id_for_session(session_id).await
        && !allow_cross_workspace
        && !caller_bot_action_allowed(&request.action, &caller_bot_id)
    {
        return Json(BotActionResult::failure(
            &request_id,
            "forbidden",
            "当前 Bot 未开启跨工作区协同，无权修改或调度其他 Bot",
        ))
        .into_response();
    }
    match api.bots.handle_action(request).await {
        Ok(result) => Json(result).into_response(),
        Err(error) => {
            let err = bot_error(error);
            Json(BotActionResult::failure(
                &request_id,
                &err.code,
                err.message,
            ))
            .into_response()
        }
    }
}

fn is_read_only_bot_action(action: &crate::bots::BotAction) -> bool {
    use crate::bots::BotAction;
    matches!(
        action,
        BotAction::List
            | BotAction::MemoryRead { .. }
            | BotAction::MemoryList { .. }
            | BotAction::MemoryEntryRead { .. }
    )
}

fn caller_bot_action_allowed(action: &crate::bots::BotAction, caller_bot_id: &str) -> bool {
    use crate::bots::BotAction;
    match action {
        BotAction::List => true,
        BotAction::Create { .. }
        | BotAction::Update { .. }
        | BotAction::Delete { .. }
        | BotAction::ThreadDispatch { .. }
        | BotAction::FeishuAccessUpdate { .. } => false,
        BotAction::ThreadCreate { bot_id, .. }
        | BotAction::ThreadAdopt { bot_id, .. }
        | BotAction::ThreadArchive { bot_id, .. }
        | BotAction::FeishuReconnect { bot_id }
        | BotAction::MemoryRead { bot_id }
        | BotAction::MemoryWrite { bot_id, .. }
        | BotAction::MemoryList { bot_id }
        | BotAction::MemoryEntryRead { bot_id, .. }
        | BotAction::MemoryEntryWrite { bot_id, .. }
        | BotAction::MemoryEntryDelete { bot_id, .. }
        | BotAction::ThreadEnsurePrimary { bot_id }
        | BotAction::ThreadMarkRead { bot_id, .. }
        | BotAction::TaskCreate { bot_id, .. }
        | BotAction::TaskUpdate { bot_id, .. }
        | BotAction::TaskPause { bot_id, .. }
        | BotAction::TaskResume { bot_id, .. }
        | BotAction::TaskDelete { bot_id, .. }
        | BotAction::TaskRunNow { bot_id, .. }
        | BotAction::NoticesAck { bot_id, .. }
        | BotAction::MemoryItemAdd { bot_id, .. }
        | BotAction::MemoryItemUpdate { bot_id, .. }
        | BotAction::MemoryItemDelete { bot_id, .. }
        | BotAction::MemoryItemRestore { bot_id, .. } => bot_id == caller_bot_id,
        BotAction::FeishuTest {
            bot_id: Some(bot_id),
            ..
        } => bot_id == caller_bot_id,
        BotAction::FeishuTest { bot_id: None, .. } => false,
    }
}

fn bot_error(error: Error) -> crate::accounts::models::FeatureError {
    use crate::accounts::models::FeatureError;
    match error {
        Error::NotFound => FeatureError::new("not_found", "Bot 或资源不存在"),
        Error::Conflict => FeatureError::new("conflict", "操作冲突，请刷新后重试"),
        Error::InUse => FeatureError::new("in_use", "资源正在使用中"),
        Error::Busy => FeatureError::new("busy", "服务繁忙，请稍后重试"),
        Error::Forbidden => FeatureError::new("forbidden", "无权执行此 Bot 操作"),
        Error::Feature(code, message) => FeatureError { code, message },
        Error::Invalid(message) => FeatureError::new("invalid_request", &message),
        other => FeatureError::new("internal_error", &other.to_string()),
    }
}

fn feature_error(error: Error) -> crate::accounts::models::FeatureError {
    use crate::accounts::models::FeatureError;
    match error {
        Error::NotFound => FeatureError::new("not_found", "模型源不存在"),
        Error::Conflict => FeatureError::new("conflict", "模型源已变更，请刷新后重试"),
        Error::InUse => FeatureError::new("in_use", "模型源仍被账号或会话使用"),
        Error::Busy => FeatureError::new("busy", "服务繁忙，请稍后重试"),
        Error::Forbidden => FeatureError::new("forbidden", "本机默认账号不支持此操作"),
        Error::Feature(code, message) => FeatureError { code, message },
        Error::Invalid(message) => FeatureError::new("invalid_request", &message),
        other => FeatureError::new("network", &other.to_string()),
    }
}

struct ApiTestLease {
    account: String,
    testing: Arc<tokio::sync::Mutex<std::collections::HashSet<String>>>,
    released: bool,
}
impl ApiTestLease {
    async fn release(mut self) {
        self.testing.lock().await.remove(&self.account);
        self.released = true;
    }
}
impl Drop for ApiTestLease {
    fn drop(&mut self) {
        if self.released {
            return;
        }
        if let Ok(runtime) = tokio::runtime::Handle::try_current() {
            let testing = self.testing.clone();
            let account = self.account.clone();
            runtime.spawn(async move {
                testing.lock().await.remove(&account);
            });
        }
    }
}

/// Tag-dispatched account control. Managed metadata mutations run through the
/// database queue; login spawns an isolated `claude setup-token` PTY; the
/// `api.test`/`api.models.get` profile actions return dedicated envelopes.
async fn signal_session(api: &Api, id: &str, close: bool) -> Result<()> {
    let session_id = id.to_owned();
    let session = api
        .database
        .call(move |store| store.session(&session_id))
        .await?;
    match (session.kind, close) {
        (SessionKind::Pty, true) => api.terminals.close(id).await,
        (SessionKind::Pty, false) => {
            api.terminals
                .input(
                    id,
                    TerminalInput {
                        data_b64: BASE64_STANDARD.encode([3]),
                    },
                )
                .await
        }
        (_, true) => api.agents.close(id).await,
        (_, false) => api.agents.interrupt(id).await,
    }
}

async fn accounts_route(
    State(api): State<Api>,
    body: std::result::Result<Json<serde_json::Value>, axum::extract::rejection::JsonRejection>,
) -> Response {
    let value = match body {
        Ok(Json(value)) => value,
        Err(_) => {
            return ApiError(Error::Invalid("invalid account request".into())).into_response();
        }
    };
    let control = match crate::accounts::parse_control(&value) {
        Ok(control) => control,
        Err(error) => return ApiError(error).into_response(),
    };
    let request_id = control.request_id().to_owned();
    let _permit = match api.requests.try_acquire() {
        Ok(permit) => permit,
        Err(_) => return ApiError(Error::Busy).into_response(),
    };

    // ── Profile connectivity test: revision capture → probe → record ──────
    let crate::accounts::AccountControl::ApiTest {
        account_id, scope, ..
    } = &control
    else {
        return account_control_result(State(api.clone()), control).await;
    };
    if account_id == crate::accounts::NATIVE_CLAUDE_ID {
        return ApiError(Error::Forbidden).into_response();
    }
    let engine_scope = match scope.as_deref() {
        None | Some("protocol") => false,
        Some("engine") => true,
        Some(_) => {
            return ApiError(Error::Invalid("连接测试范围无效".into())).into_response();
        }
    };
    // One in-flight test per profile, at most four across the daemon.
    let _test_permit = match api.api_tests.try_acquire() {
        Ok(permit) => permit,
        Err(_) => return ApiError(Error::ApiTestBusy).into_response(),
    };
    {
        let mut testing = api.api_testing.lock().await;
        if testing.contains(account_id) {
            return ApiError(Error::ApiTestInFlight).into_response();
        }
        testing.insert(account_id.clone());
    }
    let lease = ApiTestLease {
        account: account_id.clone(),
        testing: api.api_testing.clone(),
        released: false,
    };
    let outcome = if engine_scope {
        run_profile_engine_test(&api, &request_id, account_id)
            .await
            .map(EitherValidation::Engine)
    } else {
        run_profile_test(&api, &request_id, account_id)
            .await
            .map(EitherValidation::Protocol)
    };
    lease.release().await;
    let (validation, engine_validation) = match outcome {
        Ok(EitherValidation::Protocol(validation)) => (Some(validation), None),
        Ok(EitherValidation::Engine(validation)) => (None, Some(validation)),
        Err(error) => return ApiError(error).into_response(),
    };
    let result = match crate::accounts::respond(
        &api.database,
        &control,
        Some(account_id.clone()),
        None,
        validation,
        engine_validation,
    )
    .await
    {
        Ok(result) => result,
        Err(error) => return ApiError(error).into_response(),
    };
    match serde_json::to_value(result) {
        Ok(value) => Json(value).into_response(),
        Err(error) => ApiError(error.into()).into_response(),
    }
}

/// Loads the profile + current key, runs the probe, and records the result
/// only when the profile revision still matches the one captured beforehand.
enum EitherValidation {
    Protocol(crate::accounts::ApiValidation),
    Engine(crate::accounts::ApiEngineValidation),
}

async fn run_profile_test(
    api: &Api,
    request_id: &str,
    account_id: &str,
) -> Result<crate::accounts::ApiValidation> {
    let _ = request_id;
    let data = api.database.directory().to_owned();
    let id = account_id.to_owned();
    let (revision, record, secret) = api
        .database
        .call({
            let data = data.clone();
            move |store| {
                let revision = store.api_validation_revision(&data, &id)?;
                let record = store.managed_snapshot_row(&data, &id)?;
                let secret = match record.api_profile.as_ref() {
                    Some(profile) => crate::accounts::managed::profile_secret_for_agent(
                        &data,
                        &id,
                        record.agent,
                        profile,
                    )?,
                    None => None,
                };
                Ok((revision, record, secret))
            }
        })
        .await?;
    let profile = record
        .api_profile
        .ok_or_else(|| Error::Invalid("这个账号不是第三方 API Profile".into()))?;
    let secret = secret.unwrap_or_default();
    let validation = crate::accounts::probe::probe(&profile, &secret).await;
    let data = data.clone();
    let id = account_id.to_owned();
    let expected = revision.clone();
    let recorded = api
        .database
        .call({
            let validation = validation.clone();
            move |store| store.record_api_validation(&data, &id, &expected, &validation)
        })
        .await?;
    if !recorded {
        return Err(Error::Invalid("Profile 已变更，请重新测试连接".into()));
    }
    Ok(validation)
}

/// Loads the profile + current key, runs the Rust engine probe, and records
/// the result only when the profile revision still matches the captured one.
async fn run_profile_engine_test(
    api: &Api,
    request_id: &str,
    account_id: &str,
) -> Result<crate::accounts::ApiEngineValidation> {
    let _ = request_id;
    let data = api.database.directory().to_owned();
    let id = account_id.to_owned();
    let (revision, record, secret) = api
        .database
        .call({
            let data = data.clone();
            move |store| {
                let revision = store.api_validation_revision(&data, &id)?;
                let record = store.managed_snapshot_row(&data, &id)?;
                let secret = match record.api_profile.as_ref() {
                    Some(profile) => crate::accounts::managed::profile_secret_for_agent(
                        &data,
                        &id,
                        record.agent,
                        profile,
                    )?,
                    None => None,
                };
                Ok((revision, record, secret))
            }
        })
        .await?;
    let profile = record
        .api_profile
        .ok_or_else(|| Error::Invalid("这个账号不是第三方 API Profile".into()))?;
    let secret = secret.unwrap_or_default();
    let validation = crate::accounts::probe::probe_engine(&profile, &secret).await;
    let data = data.clone();
    let id = account_id.to_owned();
    let expected = revision.clone();
    let recorded = api
        .database
        .call({
            let validation = validation.clone();
            move |store| store.record_api_engine_validation(&data, &id, &expected, &validation)
        })
        .await?;
    if !recorded {
        return Err(Error::Invalid("Profile 已变更，请重新测试连接".into()));
    }
    Ok(validation)
}

/// Handles every non-`api.test` account control, including the models
/// feature which returns `agent.account.api.models.result`.
async fn account_control_result(
    State(api): State<Api>,
    control: crate::accounts::AccountControl,
) -> Response {
    if let crate::accounts::AccountControl::ConfigGet { .. }
    | crate::accounts::AccountControl::ConfigSet { .. } = &control
    {
        let Ok(_permit) = api.api_features.try_acquire() else {
            let result = crate::accounts::config::AccountConfigResult::failure(
                control.request_id(),
                crate::accounts::models::FeatureError::new("busy", "账号工具繁忙，请稍后重试"),
            );
            return (
                StatusCode::TOO_MANY_REQUESTS,
                Json(serde_json::to_value(result).unwrap_or_else(|_| serde_json::json!({}))),
            )
                .into_response();
        };
        let result = account_config(&api, &control).await;
        api.publish();
        return Json(serde_json::to_value(result).unwrap_or_else(|_| serde_json::json!({})))
            .into_response();
    }

    if let crate::accounts::AccountControl::ApiModelsGet {
        request_id,
        account_id,
        protocol,
        base_url,
        api_key,
        headers,
    } = &control
    {
        // Legacy parity: the 429 busy response still carries the feature
        // envelope so the renderer's result parser handles it uniformly.
        let Ok(_permit) = api.api_features.try_acquire() else {
            let result = crate::accounts::models::ModelsResult::failure(
                request_id,
                crate::accounts::models::FeatureError::new("busy", "账号工具繁忙，请稍后重试"),
            );
            return (
                StatusCode::TOO_MANY_REQUESTS,
                Json(serde_json::to_value(result).unwrap_or_else(|_| serde_json::json!({}))),
            )
                .into_response();
        };
        let result = profile_models(
            &api,
            request_id,
            account_id.as_deref(),
            protocol.as_deref(),
            base_url.as_deref(),
            api_key.as_deref(),
            headers.clone(),
        )
        .await;
        api.publish();
        return Json(serde_json::to_value(result).unwrap_or_else(|_| serde_json::json!({})))
            .into_response();
    }
    let (account_id, session_id) = match &control {
        crate::accounts::AccountControl::List { .. } => (None, None),
        crate::accounts::AccountControl::Login {
            account_id,
            cols,
            rows,
            ..
        } => {
            if account_id == crate::accounts::NATIVE_CLAUDE_ID {
                return ApiError(Error::Forbidden).into_response();
            }
            let size = TerminalSize {
                cols: *cols,
                rows: *rows,
            };
            let size = match crate::terminal::validate_size(size) {
                Ok(size) => size,
                Err(error) => return ApiError(error).into_response(),
            };
            let data = api.database.directory().to_owned();
            let id = account_id.clone();
            let record = match api
                .database
                .call(move |store| store.managed_account(&id))
                .await
            {
                Ok(record) => record,
                Err(error) => return ApiError(error).into_response(),
            };
            let id = account_id.clone();
            let login_agent = record.agent;
            let environment = match tokio::task::spawn_blocking(move || match login_agent {
                crate::protocol::AgentKind::Codex => {
                    crate::accounts::managed::codex_subscription_environment(&data, &id)
                }
                _ => crate::accounts::managed::claude_environment(&data, &id, true),
            })
            .await
            .map_err(|_| ApiError(Error::Closed))
            .and_then(|result| result.map_err(ApiError))
            {
                Ok(environment) => environment,
                Err(error) => return error.into_response(),
            };
            let head = match api
                .terminals
                .create_login_for_agent(
                    account_id,
                    record.agent,
                    format!("{} · 登录", record.name),
                    size,
                    environment,
                )
                .await
            {
                Ok(head) => head,
                Err(error) => return ApiError(error).into_response(),
            };
            api.publish();
            (Some(account_id.clone()), Some(head.id))
        }
        other => {
            if let Some(id) = other.account_id()
                && !(matches!(other, crate::accounts::AccountControl::SetDefault { .. })
                    && matches!(
                        id,
                        crate::accounts::NATIVE_CLAUDE_ID | crate::agent::NATIVE_CODEX_ID
                    ))
                && matches!(
                    id,
                    crate::accounts::NATIVE_CLAUDE_ID
                        | crate::agent::NATIVE_CODEX_ID
                        | crate::accounts::NATIVE_PI_ID
                        | crate::accounts::NATIVE_AGY_ID
                )
            {
                // The native environment can never be renamed, logged out or
                // deleted, matching legacy account_not_managed (403).
                return ApiError(Error::Forbidden).into_response();
            }
            if let crate::accounts::AccountControl::Create { agent, .. } = other
                && !matches!(agent.as_str(), "claude" | "codex")
            {
                return ApiError(Error::Invalid(
                    "当前仅支持 Claude 与 Codex 订阅账号托管".into(),
                ))
                .into_response();
            }
            let account_id = match crate::accounts::execute_control(&api.database, &control).await {
                Ok(account_id) => account_id,
                Err(error) => return ApiError(error).into_response(),
            };
            api.publish();
            (account_id, None)
        }
    };
    let result =
        match crate::accounts::respond(&api.database, &control, account_id, session_id, None, None)
            .await
        {
            Ok(result) => result,
            Err(error) => return ApiError(error).into_response(),
        };
    match serde_json::to_value(result) {
        Ok(value) => Json(value).into_response(),
        Err(error) => ApiError(error.into()).into_response(),
    }
}

async fn account_config(
    api: &Api,
    control: &crate::accounts::AccountControl,
) -> crate::accounts::config::AccountConfigResult {
    use crate::accounts::config::{self, AccountConfigResult, ConfigTarget};
    let request_id = control.request_id().to_owned();
    let account_id = match control.account_id() {
        Some(id) => id.to_owned(),
        None => {
            return AccountConfigResult::failure(
                &request_id,
                crate::accounts::models::FeatureError::new("invalid_request", "账号 ID 无效"),
            );
        }
    };
    let load = async {
        if matches!(
            account_id.as_str(),
            crate::accounts::NATIVE_PI_ID | crate::accounts::NATIVE_AGY_ID
        ) {
            return Err(Error::Forbidden);
        }
        let data = api.database.directory().to_owned();
        let id = account_id.clone();
        let (target, account_agent, source_bound) = api
            .database
            .call(move |store| {
                if id == crate::accounts::NATIVE_CLAUDE_ID {
                    let active_sessions = store
                        .native_account_active_count("claude", crate::accounts::NATIVE_CLAUDE_ID)?;
                    return Ok((
                        ConfigTarget {
                            account_id: id,
                            model: None,
                            model_capabilities: None,
                            active_sessions,
                        },
                        crate::protocol::AgentKind::Claude,
                        false,
                    ));
                }
                if id == crate::agent::NATIVE_CODEX_ID {
                    let active_sessions = store
                        .native_account_active_count("codex", crate::agent::NATIVE_CODEX_ID)?;
                    return Ok((
                        ConfigTarget {
                            account_id: id,
                            model: None,
                            model_capabilities: None,
                            active_sessions,
                        },
                        crate::protocol::AgentKind::Codex,
                        false,
                    ));
                }
                let record = store.managed_snapshot_row(&data, &id)?;
                let active_sessions = store.active_session_count(&id)?;
                let source_bound =
                    crate::accounts::sources::ModelSources::open(&data)?.is_bound(&id);
                Ok((
                    ConfigTarget {
                        account_id: record.id,
                        model: record
                            .api_profile
                            .as_ref()
                            .map(|profile| profile.model.clone()),
                        model_capabilities: record
                            .api_profile
                            .as_ref()
                            .and_then(|profile| profile.model_capabilities.clone()),
                        active_sessions,
                    },
                    record.agent,
                    source_bound,
                ))
            })
            .await?;
        if source_bound && matches!(control, crate::accounts::AccountControl::ConfigSet { .. }) {
            return Err(Error::Feature(
                "forbidden".into(),
                "请在模型源中编辑模型默认参数".into(),
            ));
        }
        let catalog = if target.model.is_none() {
            let data = api.database.directory().to_owned();
            let account_id = target.account_id.clone();
            if account_agent == crate::protocol::AgentKind::Codex {
                if std::env::var_os("PROSPERO_CODEX_BIN").is_some() {
                    codex_launch_catalog(api, Some(&account_id))
                        .await
                        .ok()
                        .or_else(|| {
                            Some(crate::agent::fast_codex_catalog_for_account(
                                &data,
                                &account_id,
                            ))
                        })
                } else {
                    tokio::task::spawn_blocking(move || {
                        crate::agent::fast_codex_catalog_for_account(&data, &account_id)
                    })
                    .await
                    .ok()
                }
            } else if std::env::var_os("PROSPERO_CLAUDE_BIN").is_some() {
                api.agents
                    .launch_catalog_for(Some(&account_id))
                    .await
                    .ok()
                    .or_else(|| {
                        Some(crate::agent::fast_claude_catalog_for_account(
                            &data,
                            &account_id,
                        ))
                    })
            } else {
                tokio::task::spawn_blocking(move || {
                    crate::agent::fast_claude_catalog_for_account(&data, &account_id)
                })
                .await
                .ok()
            }
        } else {
            None
        };
        let data = api.database.directory().to_owned();
        match control {
            crate::accounts::AccountControl::ConfigGet { .. } => {
                tokio::task::spawn_blocking(move || {
                    config::get_config(&data, target, catalog.as_ref())
                })
                .await
                .map_err(|_| Error::Closed)?
            }
            crate::accounts::AccountControl::ConfigSet {
                document_id,
                revision,
                content,
                default_model,
                default_effort,
                proxy_url,
                no_proxy,
                env,
                ..
            } => {
                let document_id = document_id.clone();
                let revision = revision.clone();
                let content = content.clone();
                let default_model = default_model.clone();
                let default_effort = default_effort.clone();
                let proxy_url = proxy_url.clone();
                let no_proxy = no_proxy.clone();
                let env = env.clone();
                let saved = api
                    .database
                    .call(move |_| {
                        config::save_config(
                            &data,
                            target,
                            &document_id,
                            &revision,
                            content.as_deref(),
                            default_model,
                            default_effort,
                            proxy_url,
                            no_proxy,
                            env,
                            catalog.as_ref(),
                        )
                    })
                    .await?;
                api.publish();
                Ok(saved)
            }
            _ => Err(Error::Invalid("unsupported account config action".into())),
        }
    };
    match load.await {
        Ok(config) => AccountConfigResult::success(&request_id, config),
        Err(error) => AccountConfigResult::failure(&request_id, feature_error(error)),
    }
}

/// Loads the profile catalog either from a stored account or from draft
/// connection fields (exactly one of the two must be present, matching the
/// desktop `accountModelsRequest` XOR contract).
async fn profile_models(
    api: &Api,
    request_id: &str,
    account_id: Option<&str>,
    protocol: Option<&str>,
    draft_base_url: Option<&str>,
    draft_key: Option<&str>,
    draft_headers: Option<serde_json::Value>,
) -> crate::accounts::models::ModelsResult {
    use crate::accounts::models::{FeatureError, ModelsResult, fetch_models_with_protocol};
    let load = async {
        match account_id {
            Some(id) => {
                if id == crate::accounts::NATIVE_CLAUDE_ID {
                    return Err(FeatureError::new(
                        "unsupported",
                        "本机默认账号不支持模型目录",
                    ));
                }
                let data = api.database.directory().to_owned();
                let id = id.to_owned();
                let (record, secret) = api
                    .database
                    .call(move |store| {
                        let record = store.managed_snapshot_row(&data, &id)?;
                        let secret = match record.api_profile.as_ref() {
                            Some(profile) => crate::accounts::managed::profile_secret_for_agent(
                                &data,
                                &id,
                                record.agent,
                                profile,
                            )?,
                            None => None,
                        };
                        Ok((record, secret))
                    })
                    .await
                    .map_err(|_| FeatureError::new("storage", "账号读取失败，请稍后重试"))?;
                let profile = record
                    .api_profile
                    .ok_or_else(|| FeatureError::new("unsupported", "这个账号不是 API Profile"))?;
                let headers = profile.headers.clone().unwrap_or_default();
                let secret = secret
                    .ok_or_else(|| FeatureError::new("authentication", "请先配置 API Key"))?;
                fetch_models_with_protocol(profile.protocol(), &profile.base_url, &secret, &headers)
                    .await
            }
            None => {
                let base_url = draft_base_url.unwrap_or("");
                let key = draft_key.unwrap_or("");
                let protocol = protocol.unwrap_or("anthropic");
                if !matches!(
                    protocol,
                    "anthropic" | "openai_responses" | "openai_chat_completions"
                ) {
                    return Err(FeatureError::new("unsupported", "模型协议不支持"));
                }
                let headers = crate::accounts::profile::clean_headers(draft_headers)
                    .map_err(|error| FeatureError::new("invalid_request", &error.to_string()))?;
                fetch_models_with_protocol(protocol, base_url, key, &headers.unwrap_or_default())
                    .await
            }
        }
    };
    match load.await {
        Ok(models) => ModelsResult::success(request_id, models),
        Err(error) => ModelsResult::failure(request_id, error),
    }
}

async fn codex_launch_catalog(
    api: &Api,
    account_id: Option<&str>,
) -> Result<crate::agent::LaunchModelCatalog> {
    match account_id {
        None | Some(crate::agent::NATIVE_CODEX_ID) => {
            crate::agent::read_native_codex_models(api.database.directory()).await
        }
        Some(id) => {
            crate::database::validate_id(id)?;
            let data = api.database.directory().to_owned();
            let id_owned = id.to_owned();
            let record = api
                .database
                .call(move |store| store.managed_snapshot_row(&data, &id_owned))
                .await?;
            if record.api_profile.is_none() && record.agent == crate::protocol::AgentKind::Codex {
                return crate::agent::read_codex_models_for_account(api.database.directory(), id)
                    .await;
            }
            profile_launch_catalog(api, id, crate::protocol::AgentKind::Codex, "Codex").await
        }
    }
}

async fn profile_launch_catalog(
    api: &Api,
    account_id: &str,
    expected_agent: crate::protocol::AgentKind,
    label: &str,
) -> Result<crate::agent::LaunchModelCatalog> {
    crate::database::validate_id(account_id)?;
    let data = api.database.directory().to_owned();
    let account_id = account_id.to_owned();
    let profile = api
        .database
        .call(move |store| Ok(store.managed_snapshot_row(&data, &account_id)?.api_profile))
        .await?
        .ok_or_else(|| Error::Invalid(format!("所选账号不是 {label} API Profile")))?;
    if crate::accounts::profile::agent_kind(&profile) != expected_agent {
        return Err(Error::Invalid(format!("所选账号不是 {label} API Profile")));
    }
    let model = profile.model.clone();
    Ok(crate::agent::LaunchModelCatalog {
        current_model: Some(model.clone()),
        current_effort: None,
        presets: Vec::new(),
        current_preset: None,
        models: vec![crate::agent::LaunchModelInfo {
            id: model,
            label: profile.model,
            description: None,
            supported_efforts: profile
                .model_capabilities
                .as_ref()
                .and_then(|caps| caps.supported_efforts.clone())
                .unwrap_or_default(),
            default_effort: None,
            is_default: true,
        }],
    })
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct LaunchModelsQuery {
    agent: String,
    #[serde(default)]
    account_id: Option<String>,
}

/// Launch model catalog for the desktop new-session dialog. Serves Claude
/// through its headless CLI handshake and native Codex through app-server.
async fn launch_models(
    State(api): State<Api>,
    Query(query): Query<LaunchModelsQuery>,
) -> std::result::Result<Json<crate::agent::LaunchModelCatalog>, ApiError> {
    let _permit = api.requests.acquire().await.map_err(|_| Error::Closed)?;
    if query.agent == "deepseek" {
        return Ok(Json(crate::agent::Agents::deepseek_launch_catalog().await?));
    }
    if query.agent == "opencode" {
        return Ok(Json(match query.account_id.as_deref() {
            Some(id) => {
                profile_launch_catalog(&api, id, crate::protocol::AgentKind::Opencode, "OpenCode")
                    .await?
            }
            None => crate::agent::Agents::opencode_launch_catalog().await?,
        }));
    }
    if query.agent == "codex" {
        return Ok(Json(
            codex_launch_catalog(&api, query.account_id.as_deref()).await?,
        ));
    }
    if query.agent == "pi" {
        return Ok(Json(
            api.agents
                .pi_launch_catalog(query.account_id.as_deref())
                .await?,
        ));
    }
    if query.agent == "agy" {
        return Ok(Json(
            api.agents
                .agy_launch_catalog(query.account_id.as_deref())
                .await?,
        ));
    }
    if query.agent != "claude" {
        return Err(ApiError(Error::Invalid(
            "invalid model catalog agent".into(),
        )));
    }
    // An absent accountId means the native environment; the runtime
    // canonicalizes it the same way.
    let account_id = query
        .account_id
        .or_else(|| Some(crate::accounts::NATIVE_CLAUDE_ID.into()));
    let catalog = api.agents.launch_catalog_for(account_id.as_deref()).await?;
    Ok(Json(catalog))
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SessionLifecycleInput {
    native_id: Option<String>,
}

async fn native_candidates(
    State(api): State<Api>,
    Path(id): Path<String>,
    Query(query): Query<HashMap<String, String>>,
) -> std::result::Result<Json<Vec<crate::agent::ResumableConversation>>, ApiError> {
    Ok(Json(
        api.terminals
            .native_candidates(&id, query.get("query").cloned().unwrap_or_default())
            .await?,
    ))
}

async fn archive_session(
    State(api): State<Api>,
    Path(id): Path<String>,
    Json(input): Json<SessionLifecycleInput>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    Ok(Json(
        session_lifecycle(&api, &id, true, input.native_id, true).await?,
    ))
}

async fn resume_session(
    State(api): State<Api>,
    Path(id): Path<String>,
    Json(input): Json<SessionLifecycleInput>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    Ok(Json(
        session_lifecycle(&api, &id, false, input.native_id, true).await?,
    ))
}

async fn session_lifecycle(
    api: &Api,
    id: &str,
    archived: bool,
    native_id: Option<String>,
    allow_shell: bool,
) -> Result<SessionHead> {
    let api = api.clone();
    let id = id.to_owned();
    tokio::spawn(async move {
        perform_session_lifecycle(&api, &id, archived, native_id, allow_shell).await
    })
    .await
    .map_err(|_| Error::Closed)?
}

async fn perform_session_lifecycle(
    api: &Api,
    id: &str,
    archived: bool,
    native_id: Option<String>,
    allow_shell: bool,
) -> Result<SessionHead> {
    let _guard = api.session_actions.try_lock().map_err(|_| Error::Busy)?;
    let sid = id.to_owned();
    let head = api.database.call(move |store| store.session(&sid)).await?;
    let result = if head.kind == SessionKind::Pty {
        if !allow_shell {
            return Err(Error::Feature(
                "shell_not_allowed".into(),
                "此设备没有终端权限".into(),
            ));
        }
        if archived {
            api.terminals.archive(id, native_id).await
        } else {
            if let Some(native_id) = native_id {
                if head
                    .native_session
                    .as_ref()
                    .is_some_and(|native| native.managed)
                {
                    return Err(Error::Conflict);
                }
                api.terminals.validate_binding(id, &native_id).await?;
                let sid = id.to_owned();
                let runtime_id = head
                    .native_session
                    .as_ref()
                    .map(|n| n.runtime_id.clone())
                    .unwrap_or_else(|| sid.clone());
                let output_start_seq = head
                    .native_session
                    .as_ref()
                    .and_then(|n| n.output_start_seq);
                api.database
                    .call(move |store| {
                        store.set_native_session(
                            &sid,
                            NativeSession {
                                output_start_seq,
                                runtime_id,
                                native_id: Some(native_id),
                                managed: false,
                                state: "archived".into(),
                                error: None,
                            },
                        )
                    })
                    .await?;
            }
            api.terminals.resume(id).await
        }
    } else if archived {
        api.agents.archive(id).await
    } else {
        api.agents.resume(id).await
    };
    api.publish();
    result
}

async fn fork_agent_chat(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    let _permit = api.api_features.try_acquire().map_err(|_| Error::Busy)?;
    Ok(Json(fork_session(&api, &id, true).await?))
}

async fn fork_session(api: &Api, id: &str, allow_shell: bool) -> Result<SessionHead> {
    let source_id = id.to_owned();
    let source = api
        .database
        .call(move |store| store.session(&source_id))
        .await?;
    let head = if source.kind == SessionKind::Pty {
        if !allow_shell {
            return Err(Error::Feature(
                "shell_not_allowed".into(),
                "shell access is not allowed".into(),
            ));
        }
        api.terminals.fork_chat(id).await?
    } else {
        api.agents.fork_chat(id).await?
    };
    api.publish();
    Ok(head)
}

async fn agent_interrupt(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    api.agents.interrupt(&id).await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn agent_modes(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<crate::agent::AgentModeCatalog>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let mode = api.agents.mode(&id).await?;
    Ok(Json(mode_catalog(mode.label())))
}

async fn set_agent_mode(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<AgentModeSelection>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let Json(selection) = body.map_err(|_| Error::Invalid("invalid mode selection".into()))?;
    let mode = PermissionMode::from_wire(&selection.mode).map_err(ApiError)?;
    api.agents.set_mode(&id, mode).await?;
    Ok(Json(serde_json::json!({ "currentMode": selection.mode })))
}

async fn agent_models(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<crate::agent::AgentModelCatalog>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let _permit = api.requests.acquire().await.map_err(|_| Error::Closed)?;
    let catalog = api.agents.models(&id).await.map_err(ApiError)?;
    Ok(Json(catalog))
}

async fn set_agent_model(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<AgentModelSelection>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<crate::agent::AgentModelSelectionResult>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let Json(selection) = body.map_err(|_| Error::Invalid("invalid model selection".into()))?;
    let _permit = api.requests.acquire().await.map_err(|_| Error::Closed)?;
    let result = api
        .agents
        .set_model(&id, selection.model, selection.effort)
        .await
        .map_err(ApiError)?;
    Ok(Json(result))
}

async fn switch_agent_model_source(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<
        Json<crate::agent::AgentModelSourceSwitch>,
        axum::extract::rejection::JsonRejection,
    >,
) -> std::result::Result<Json<crate::agent::AgentModelSourceSwitchResult>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let Json(input) = body.map_err(|_| Error::Invalid("invalid model source switch".into()))?;
    let _permit = api.requests.acquire().await.map_err(|_| Error::Closed)?;
    let sid = id.clone();
    let kind = api
        .database
        .read("session.switch_model_source_kind", move |store| {
            Ok(store.session(&sid)?.kind)
        })
        .await
        .map_err(ApiError)?;
    let result = if kind == crate::protocol::SessionKind::Pty {
        let switched = api
            .terminals
            .switch_model_source(&id, input)
            .await
            .map_err(ApiError)?;
        api.publish();
        switched
    } else {
        api.agents
            .switch_model_source(&id, input)
            .await
            .map_err(ApiError)?
    };
    Ok(Json(result))
}

async fn agent_controls(
    State(api): State<Api>,
) -> std::result::Result<Json<crate::agent::AgentControlsProjection>, ApiError> {
    let controls = api.agents.controls().await.map_err(ApiError)?;
    Ok(Json(controls))
}

async fn agent_subagent_events(
    State(api): State<Api>,
    Path((id, subagent)): Path<(String, String)>,
) -> std::result::Result<Json<crate::agent::SubagentSnapshot>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    crate::database::validate_id(&subagent).map_err(ApiError)?;
    let snapshot = api.agents.subagent_snapshot(&id, &subagent).await?;
    Ok(Json(snapshot))
}

async fn agent_subagent_send(
    State(api): State<Api>,
    Path((id, subagent)): Path<(String, String)>,
    body: std::result::Result<Json<AgentSend>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    crate::database::validate_id(&subagent).map_err(ApiError)?;
    let Json(input) = body.map_err(|_| Error::Invalid("invalid agent message".into()))?;
    if !input.attachments.is_empty() || input.delivery.is_some() {
        return Err(ApiError(Error::Invalid(
            "子 Agent 定向消息暂不支持附件或 delivery".into(),
        )));
    }
    api.agents
        .send_to_subagent(&id, &subagent, input.text)
        .await?;
    api.publish();
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn session_workspace(api: &Api, id: &str) -> Result<std::path::PathBuf> {
    crate::database::validate_id(id)?;
    let id = id.to_owned();
    api.database
        .read("sessions.workspace", move |store| {
            store
                .session(&id)
                .map(|session| std::path::PathBuf::from(session.workspace))
        })
        .await
}

/// The folder a local project route works in: the one of a session, or, as
/// `folder:<base64url path>`, one that has no session yet. No session id holds
/// a colon. Paired devices go through `session_workspace` and cannot use it.
async fn project_root(api: &Api, id: &str) -> Result<std::path::PathBuf> {
    let Some(encoded) = id.strip_prefix("folder:") else {
        return session_workspace(api, id).await;
    };
    let invalid = || Error::Invalid("invalid project folder".into());
    if encoded.len() > 6000 {
        return Err(invalid());
    }
    let bytes = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(encoded)
        .map_err(|_| invalid())?;
    let path = std::path::PathBuf::from(String::from_utf8(bytes).map_err(|_| invalid())?);
    if !path.is_absolute() || !tokio::fs::metadata(&path).await.is_ok_and(|m| m.is_dir()) {
        return Err(invalid());
    }
    Ok(path)
}

async fn workspace_summary(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<RequestIdQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<WorkspaceSummaryResult>, ApiError> {
    let Query(query) =
        query.map_err(|_| Error::Invalid("invalid workspace summary query".into()))?;
    if query.request_id.trim().is_empty() || query.request_id.len() > 100 {
        return Err(ApiError(Error::Invalid("invalid request id".into())));
    }
    let root = project_root(&api, &id).await?;
    Ok(Json(
        crate::project::workspace_summary(id, root, query.request_id).await?,
    ))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct RequestIdQuery {
    request_id: String,
}

async fn fs_list(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<FsPathQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<FsListing>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid fs query".into()))?;
    let root = project_root(&api, &id).await?;
    let path = query.path;
    let response_path = path.clone();
    let entries = tokio::task::spawn_blocking(move || crate::project::list_dir(&root, &path))
        .await
        .map_err(|_| Error::Closed)??;
    Ok(Json(FsListing {
        r#type: "fs.listing".into(),
        sid: id,
        path: response_path,
        entries,
    }))
}

/// Every file of the project by name, for opening one quickly.
async fn fs_files(State(api): State<Api>, Path(id): Path<String>) -> JsonResult<serde_json::Value> {
    let root = project_root(&api, &id).await?;
    let (items, truncated) = crate::project::all_files(root).await?;
    Ok(Json(
        serde_json::json!({ "items": items, "truncated": truncated }),
    ))
}

async fn fs_read(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<FsPathQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<FsContent>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid fs query".into()))?;
    let root = project_root(&api, &id).await?;
    let path = query.path;
    let response_path = path.clone();
    let (content, size, truncated, binary) =
        tokio::task::spawn_blocking(move || crate::project::read_for_edit(&root, &path))
            .await
            .map_err(|_| Error::Closed)??;
    Ok(Json(FsContent {
        r#type: "fs.content".into(),
        sid: id,
        path: response_path,
        content_b64: BASE64_STANDARD.encode(content),
        size,
        truncated,
        binary,
    }))
}

async fn fs_write(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<FsWriteRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<FsWritten>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid fs write".into()))?;
    let root = project_root(&api, &id).await?;
    let content = BASE64_STANDARD
        .decode(&input.content_b64)
        .map_err(|_| Error::Invalid("invalid base64".into()))?;
    let path = input.path;
    let response_path = path.clone();
    let create_new = input.create_new.unwrap_or(false);
    let expected_version = input.expected_version;
    let size = tokio::task::spawn_blocking(move || {
        crate::project::write_file_at(&root, &path, content, create_new, expected_version)
    })
    .await
    .map_err(|_| Error::Closed)??;
    Ok(Json(FsWritten {
        r#type: "fs.written".into(),
        sid: id,
        path: response_path,
        size,
    }))
}

async fn fs_get(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<FsChunkQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<FsChunk>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid fs chunk query".into()))?;
    let root = project_root(&api, &id).await?;
    let path = query.path;
    let response_path = path.clone();
    let offset = query.offset;
    let length = query.length;
    let (data, total, eof) = tokio::task::spawn_blocking(move || {
        crate::project::read_chunk(&root, &path, offset, length)
    })
    .await
    .map_err(|_| Error::Closed)??;
    Ok(Json(FsChunk {
        r#type: "fs.chunk".into(),
        sid: id,
        path: response_path,
        offset,
        data_b64: BASE64_STANDARD.encode(data),
        total,
        eof,
    }))
}

async fn fs_put(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<FsPutRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<FsWritten>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid fs put".into()))?;
    let root = project_root(&api, &id).await?;
    let data = BASE64_STANDARD
        .decode(&input.data_b64)
        .map_err(|_| Error::Invalid("invalid base64".into()))?;
    let path = input.path;
    let response_path = path.clone();
    let offset = input.offset;
    let size = tokio::task::spawn_blocking(move || {
        crate::project::write_chunk(&root, &path, offset, data)
    })
    .await
    .map_err(|_| Error::Closed)??;
    Ok(Json(FsWritten {
        r#type: "fs.written".into(),
        sid: id,
        path: response_path,
        size,
    }))
}

async fn fs_mkdir(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<FsPathRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<FsDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid fs mkdir".into()))?;
    let root = project_root(&api, &id).await?;
    let path = input.path;
    let response_path = path.clone();
    tokio::task::spawn_blocking(move || crate::project::make_dir(&root, &path))
        .await
        .map_err(|_| Error::Closed)??;
    Ok(Json(FsDone {
        r#type: "fs.done".into(),
        sid: id,
        path: response_path,
        op: "mkdir".into(),
    }))
}

async fn fs_remove(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<FsPathRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<FsDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid fs remove".into()))?;
    let root = project_root(&api, &id).await?;
    let path = input.path;
    let response_path = path.clone();
    tokio::task::spawn_blocking(move || crate::project::remove_entry(&root, &path))
        .await
        .map_err(|_| Error::Closed)??;
    Ok(Json(FsDone {
        r#type: "fs.done".into(),
        sid: id,
        path: response_path,
        op: "remove".into(),
    }))
}

async fn fs_rename(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<FsRenameRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<FsDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid fs rename".into()))?;
    let root = project_root(&api, &id).await?;
    let from = input.path;
    let response_path = from.clone();
    let to = input.to;
    tokio::task::spawn_blocking(move || crate::project::rename_entry(&root, &from, &to))
        .await
        .map_err(|_| Error::Closed)??;
    Ok(Json(FsDone {
        r#type: "fs.done".into(),
        sid: id,
        path: response_path,
        op: "rename".into(),
    }))
}

async fn project_search(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<ProjectSearchRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<SearchResult>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid search request".into()))?;
    let root = project_root(&api, &id).await?;
    Ok(Json(crate::project::project_search(root, input).await?))
}

async fn git_status(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<GitStatusResult>, ApiError> {
    let root = project_root(&api, &id).await?;
    Ok(Json(crate::project::git_status(id, root).await?))
}

async fn git_diff(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<GitDiffQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<GitDiffResult>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid git diff query".into()))?;
    let root = project_root(&api, &id).await?;
    Ok(Json(
        crate::project::git_diff(id, root, query.path, query.staged).await?,
    ))
}

/// The diff as git wrote it, with its line numbers.
async fn git_patch(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<GitDiffQuery>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<serde_json::Value> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid git diff query".into()))?;
    let root = project_root(&api, &id).await?;
    let (patch, truncated) = crate::project::git_patch(root, query.path, query.staged).await?;
    Ok(Json(
        serde_json::json!({ "patch": patch, "truncated": truncated }),
    ))
}

async fn git_history(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<GitHistoryResult>, ApiError> {
    let root = project_root(&api, &id).await?;
    Ok(Json(crate::project::git_history(id, root).await?))
}

async fn git_stage(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<GitStageRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<GitDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid git stage".into()))?;
    let root = project_root(&api, &id).await?;
    crate::project::git_stage(root, input.paths, input.unstage).await?;
    Ok(Json(GitDone {
        r#type: "git.done".into(),
        sid: id,
        op: if input.unstage { "unstage" } else { "stage" }.into(),
        detail: None,
    }))
}

async fn git_discard(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<FsPathRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<GitDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid git discard".into()))?;
    let root = project_root(&api, &id).await?;
    crate::project::git_discard(root, input.path).await?;
    Ok(Json(GitDone {
        r#type: "git.done".into(),
        sid: id,
        op: "discard".into(),
        detail: None,
    }))
}

async fn git_commit(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<GitCommitRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<GitDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid git commit".into()))?;
    let root = project_root(&api, &id).await?;
    let detail = crate::project::git_commit(root, input.message).await?;
    Ok(Json(GitDone {
        r#type: "git.done".into(),
        sid: id,
        op: "commit".into(),
        detail: Some(detail),
    }))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GitReviewQuery {
    scope: String,
}

/// Every change of one kind, in one text.
async fn git_review(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<GitReviewQuery>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<serde_json::Value> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid git review query".into()))?;
    let root = project_root(&api, &id).await?;
    let (patch, truncated, base) = crate::project::git_review(root, &query.scope).await?;
    Ok(Json(
        serde_json::json!({ "patch": patch, "truncated": truncated, "base": base }),
    ))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GitApplyRequest {
    patch: String,
    target: String,
}

async fn git_apply(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<GitApplyRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<GitDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid git apply".into()))?;
    let root = project_root(&api, &id).await?;
    crate::project::git_apply(root, input.patch, &input.target).await?;
    Ok(Json(GitDone {
        r#type: "git.done".into(),
        sid: id,
        op: input.target,
        detail: None,
    }))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GitSyncRequest {
    op: String,
}

async fn git_sync(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<GitSyncRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<GitDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid git sync".into()))?;
    let root = project_root(&api, &id).await?;
    let detail = crate::project::git_sync(root, &input.op).await?;
    Ok(Json(GitDone {
        r#type: "git.done".into(),
        sid: id,
        op: input.op,
        detail: Some(detail),
    }))
}

async fn git_branches(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<serde_json::Value> {
    let root = project_root(&api, &id).await?;
    Ok(Json(crate::project::git_branches(root).await?))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GitSwitchRequest {
    branch: String,
    #[serde(default)]
    create: bool,
}

async fn git_switch(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<GitSwitchRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<GitDone>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid git switch".into()))?;
    let root = project_root(&api, &id).await?;
    crate::project::git_switch(root, input.branch, input.create).await?;
    Ok(Json(GitDone {
        r#type: "git.done".into(),
        sid: id,
        op: "switch".into(),
        detail: None,
    }))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AttachmentQuery {
    msg_id: String,
    attachment_id: String,
    offset: u64,
    length: usize,
}

async fn agent_attachment(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<AttachmentQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<crate::agent::AttachmentChunk>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let Query(query) = query.map_err(|_| Error::Invalid("invalid attachment request".into()))?;
    let chunk = api
        .agents
        .attachment_chunk(
            &id,
            &query.msg_id,
            &query.attachment_id,
            query.offset,
            query.length,
        )
        .await?
        .ok_or(Error::NotFound)?;
    Ok(Json(chunk))
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ToolOutputQuery {
    call_id: String,
}

async fn agent_tool_output(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<ToolOutputQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    crate::database::validate_id(&id).map_err(ApiError)?;
    let Query(query) = query.map_err(|_| Error::Invalid("missing callId".into()))?;
    crate::timeline::validate_record_id(&query.call_id).map_err(ApiError)?;
    let output = api
        .database
        .call(move |store| {
            let record = store.timeline_record(&id, &query.call_id)?;
            if !matches!(record.body, TimelineBody::Tool { .. }) {
                return Err(Error::NotFound);
            }
            let page = store.timeline_text(&id, &query.call_id, TimelineTextQuery::default())?;
            Ok(serde_json::json!({
                "output": page.text,
                "truncated": page.next_part.is_some(),
            }))
        })
        .await
        .map_err(ApiError)?;
    Ok(Json(output))
}

async fn agent_compact(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<AgentCompactRequest>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<crate::agent::AgentControlResult>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid compact request".into()))?;
    let result = api
        .agents
        .compact(&id, &input.request_id)
        .await
        .map_err(ApiError)?;
    Ok(Json(result))
}

async fn agent_approval_policy(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<
        Json<ApprovalPolicySelection>,
        axum::extract::rejection::JsonRejection,
    >,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid approval policy".into()))?;
    let policy = crate::agent::ApprovalPolicy::from_wire(&input.policy).map_err(ApiError)?;
    api.agents
        .set_approval_policy(&id, policy)
        .await
        .map_err(ApiError)?;
    Ok(Json(serde_json::json!({"ok": true})))
}

async fn agent_permission(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<PermissionDecision>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    let Json(decision) = body.map_err(|_| Error::Invalid("invalid permission decision".into()))?;
    api.agents
        .respond_permission(&id, &decision.request_id, decision.allow)
        .await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn agent_question(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<QuestionDecision>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    let Json(decision) = body.map_err(|_| Error::Invalid("invalid question decision".into()))?;
    api.agents
        .respond_question(
            &id,
            &decision.request_id,
            decision.answers,
            decision.cancelled,
        )
        .await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn agent_close(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    api.agents.close(&id).await?;
    api.publish();
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn create_terminal(
    State(api): State<Api>,
    body: std::result::Result<Json<CreateTerminal>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid terminal request".into()))?;
    let head = api.terminals.create(input).await?;
    api.publish();
    Ok(Json(head))
}

async fn terminal_output(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<TerminalQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<TerminalPage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid terminal query".into()))?;
    let _permit = api
        .terminal_reads
        .clone()
        .try_acquire_owned()
        .map_err(|_| Error::Busy)?;
    Ok(Json(api.terminals.read(id, query).await?))
}

async fn terminal_input(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<TerminalInput>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid terminal input".into()))?;
    api.terminals.input(&id, input).await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn terminal_snapshot(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<Option<TerminalSnapshot>>, ApiError> {
    let _permit = api
        .terminal_snapshots
        .clone()
        .try_acquire_owned()
        .map_err(|_| Error::Busy)?;
    Ok(Json(api.terminals.snapshot(id).await?))
}

async fn terminal_resize(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<TerminalSize>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    let Json(size) = body.map_err(|_| Error::Invalid("invalid terminal size".into()))?;
    api.terminals.resize(&id, size).await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn terminal_close(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<serde_json::Value>, ApiError> {
    api.terminals.close(&id).await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn terminal_stream_capabilities(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<JsonValue>, ApiError> {
    let supported = api
        .terminals
        .host(&id)?
        .is_none_or(|host| host.supports_stream());
    Ok(Json(json!({"supported": supported})))
}

/// v1 binary terminal stream.  The select loop never awaits PTY input while
/// holding the socket receive side, so Applied/Release/Close remain live under
/// a blocked PTY writer.
async fn terminal_stream(
    State(api): State<Api>,
    Path(id): Path<String>,
    ws: WebSocketUpgrade,
) -> Response {
    ws.max_message_size(crate::terminal::stream::MAX_PAYLOAD + crate::terminal::stream::HEADER)
        .max_frame_size(crate::terminal::stream::MAX_PAYLOAD + crate::terminal::stream::HEADER)
        .on_upgrade(move |socket| async move {
            let result = match api.terminals.host(&id) {
                Ok(Some(host)) => proxy_hosted_terminal_stream(host, socket).await,
                Ok(None) => serve_terminal_stream(api, id, socket).await,
                Err(error) => Err(error),
            };
            let _ = result;
        })
}

async fn proxy_hosted_terminal_stream(
    host: crate::terminal::host::Host,
    socket: WebSocket,
) -> Result<()> {
    use futures_util::{SinkExt, StreamExt};
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    use tokio_tungstenite::tungstenite::{Message as UpMessage, protocol::WebSocketConfig};

    let (mut client_tx, mut client_rx) = socket.split();
    macro_rules! forward {
        ($sink:expr, $message:expr) => {
            tokio::time::timeout(Duration::from_secs(5), $sink.send($message))
                .await
                .map_err(|_| Error::Timeout)?
                .map_err(|_| Error::Closed)?
        };
    }

    let first_binary = loop {
        let next = match tokio::time::timeout(Duration::from_secs(5), client_rx.next()).await {
            Ok(next) => next,
            Err(_) => {
                let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
                return Err(Error::Timeout);
            }
        };
        match next {
            Some(Ok(Message::Binary(bytes))) => break bytes,
            Some(Ok(Message::Ping(bytes))) => {
                if tokio::time::timeout(
                    Duration::from_secs(5),
                    client_tx.send(Message::Pong(bytes)),
                )
                .await
                .is_err()
                {
                    return Err(Error::Closed);
                }
            }
            Some(Ok(Message::Pong(_))) => {}
            Some(Ok(Message::Close(_))) | None => {
                let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
                return Ok(());
            }
            Some(Ok(_)) => {
                let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
                return Err(Error::Invalid(
                    "terminal stream requires binary frames".into(),
                ));
            }
            Some(Err(_)) => return Ok(()),
        }
    };

    let attach_info = crate::terminal::stream_session::inspect_client_attach(&first_binary);
    if attach_info
        .as_ref()
        .and_then(|info| info.epoch.as_deref())
        .is_some_and(|epoch| epoch == host.fallback_epoch())
    {
        return crate::terminal::stream_session::serve_hosted_fallback(
            client_tx,
            client_rx,
            host,
            first_binary,
        )
        .await;
    }
    let is_cold_attach = attach_info
        .as_ref()
        .is_some_and(|info| info.after_seq.is_none() && info.epoch.is_none());

    let mut request = host
        .stream_url()
        .into_client_request()
        .map_err(|_| Error::Closed)?;
    request.headers_mut().insert(
        "authorization",
        format!("Bearer {}", host.token())
            .parse()
            .map_err(|_| Error::Closed)?,
    );
    let mut config = WebSocketConfig::default();
    config.max_message_size =
        Some(crate::terminal::stream::MAX_PAYLOAD + crate::terminal::stream::HEADER);
    config.max_frame_size = config.max_message_size;
    config.max_write_buffer_size =
        2 * (crate::terminal::stream::MAX_PAYLOAD + crate::terminal::stream::HEADER);
    let (upstream, _) = match tokio::time::timeout(
        Duration::from_secs(5),
        tokio_tungstenite::connect_async_with_config(request, Some(config), false),
    )
    .await
    {
        Ok(Ok(pair)) => pair,
        Err(_) => {
            let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
            return Err(Error::Timeout);
        }
        Ok(Err(_)) => {
            let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
            return Err(Error::Closed);
        }
    };
    let (mut host_tx, mut host_rx) = upstream.split();
    if tokio::time::timeout(
        Duration::from_secs(5),
        host_tx.send(UpMessage::Binary(first_binary.clone())),
    )
    .await
    .map_err(|_| Error::Timeout)
    .and_then(|res| res.map_err(|_| Error::Closed))
    .is_err()
    {
        let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
        return Err(Error::Closed);
    }

    let mut upstream_hello_seen = false;
    let mut upstream_hello_size: Option<crate::terminal::TerminalSize> = None;
    let mut proxy_error = None;
    loop {
        tokio::select! {
            client = client_rx.next() => match client {
                Some(Ok(Message::Binary(bytes))) => forward!(host_tx, UpMessage::Binary(bytes)),
                Some(Ok(Message::Ping(bytes))) => forward!(client_tx, Message::Pong(bytes)),
                Some(Ok(Message::Pong(_))) => {},
                Some(Ok(Message::Close(_))) | None => break,
                Some(Ok(_)) => {
                    proxy_error = Some(Error::Invalid("terminal stream requires binary frames".into()));
                    break;
                }
                Some(Err(_)) => break,
            },
            remote = host_rx.next() => match remote {
                Some(Ok(UpMessage::Binary(mut bytes))) => {
                    if !upstream_hello_seen {
                        if crate::terminal::stream_session::is_hello_frame(&bytes) {
                            upstream_hello_seen = true;
                            if is_cold_attach && !host.supports_scrollback()
                                && let Ok(frame) = crate::terminal::stream::decode(&bytes)
                                && let Ok(hello) = serde_json::from_slice::<JsonValue>(&frame.payload)
                                && let (Some(cols), Some(rows)) = (hello["cols"].as_u64(), hello["rows"].as_u64())
                                && let (Ok(cols), Ok(rows)) = (u16::try_from(cols), u16::try_from(rows))
                            {
                                let size = crate::terminal::TerminalSize { cols, rows };
                                if size.is_valid() {
                                    upstream_hello_size = Some(size);
                                }
                            }
                        } else if is_cold_attach
                            && crate::terminal::stream_session::is_history_gap_error(&bytes)
                        {
                            let _ = tokio::time::timeout(Duration::from_secs(1), host_tx.close()).await;
                            return crate::terminal::stream_session::serve_hosted_fallback(
                                client_tx,
                                client_rx,
                                host,
                                first_binary,
                            )
                            .await;
                        }
                    } else if is_cold_attach
                        && !host.supports_scrollback()
                        && let Some(size) = upstream_hello_size.take()
                        && let Ok(frame) = crate::terminal::stream::decode(&bytes)
                        && frame.kind == crate::terminal::stream::Kind::Snapshot
                        && let Ok(seq) = i64::try_from(frame.sequence)
                    {
                        let fallback = crate::terminal::TerminalSnapshot {
                            seq,
                            size,
                            data_b64: BASE64_STANDARD.encode(&frame.payload),
                        };
                        if let Ok(Ok(Some(reconstructed))) =
                            tokio::time::timeout(Duration::from_millis(120), host.reconstruct_scrollback_snapshot(Some(fallback))).await
                            && let Ok(payload) = BASE64_STANDARD.decode(&reconstructed.data_b64)
                            && payload.len() <= crate::terminal::stream::MAX_PAYLOAD
                            && let Ok(encoded) = crate::terminal::stream::encode(
                                &crate::terminal::stream::Frame {
                                    kind: crate::terminal::stream::Kind::Snapshot,
                                    sequence: frame.sequence,
                                    payload,
                                },
                            )
                        {
                            bytes = encoded.into();
                        }
                    }
                    forward!(client_tx, Message::Binary(bytes));
                }
                Some(Ok(UpMessage::Ping(bytes))) => forward!(host_tx, UpMessage::Pong(bytes)),
                Some(Ok(UpMessage::Pong(_))) => {},
                Some(Ok(UpMessage::Close(_))) | None => break,
                Some(Ok(_)) => {
                    proxy_error = Some(Error::Invalid("invalid terminal owner stream".into()));
                    break;
                }
                Some(Err(_)) => {
                    proxy_error = Some(Error::Closed);
                    break;
                }
            },
        }
    }
    let _ = tokio::time::timeout(Duration::from_secs(1), host_tx.close()).await;
    let _ = tokio::time::timeout(Duration::from_secs(1), client_tx.close()).await;
    match proxy_error {
        Some(err) => Err(err),
        None => Ok(()),
    }
}

async fn serve_terminal_stream(api: Api, id: String, mut socket: WebSocket) -> Result<()> {
    use futures_util::SinkExt;
    let Some(terminal) = api.terminals.local(&id)? else {
        let payload = serde_json::to_vec(&json!({
            "code": "closed",
            "message": "Terminal session is no longer active",
            "recoverable": false,
        }))?;
        if let Ok(encoded) = crate::terminal::stream::encode(&crate::terminal::stream::Frame {
            kind: crate::terminal::stream::Kind::Error,
            sequence: 0,
            payload,
        }) {
            let _ = tokio::time::timeout(
                Duration::from_secs(1),
                socket.send(Message::Binary(encoded.into())),
            )
            .await;
        }
        let _ = tokio::time::timeout(Duration::from_secs(1), socket.close()).await;
        return Err(Error::NotFound);
    };
    crate::terminal::stream_session::serve(socket, terminal).await
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ShutdownQuery {
    expected_build_id: Option<String>,
}

async fn shutdown(
    State(api): State<Api>,
    query: std::result::Result<Query<ShutdownQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<impl IntoResponse, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid shutdown query".into()))?;
    if query
        .expected_build_id
        .is_some_and(|expected| expected != api.build_id.as_ref())
    {
        return Err(Error::Conflict.into());
    }
    api.stop();
    Ok((StatusCode::ACCEPTED, Json(serde_json::json!({"ok":true}))))
}

async fn sessions(
    State(api): State<Api>,
    query: std::result::Result<Query<SessionQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<SessionPage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid session query".into()))?;
    Ok(Json(
        api.database
            .read("sessions.list", move |store| store.sessions(query))
            .await?,
    ))
}

async fn sidebar_sessions(
    State(api): State<Api>,
    query: std::result::Result<Query<SessionQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<SessionPage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid session query".into()))?;
    Ok(Json(
        api.database
            .read("sessions.sidebar", move |store| {
                store.sidebar_sessions(query)
            })
            .await?,
    ))
}

async fn sidebar_lookup(
    State(api): State<Api>,
    Json(input): Json<SessionLookup>,
) -> std::result::Result<Json<SessionLookupResult>, ApiError> {
    Ok(Json(
        api.database
            .read("sessions.sidebar.lookup", move |store| {
                store.sidebar_lookup_sessions(input)
            })
            .await?,
    ))
}

async fn session(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    Ok(Json(
        api.database
            .read("sessions.get", move |store| store.session(&id))
            .await?,
    ))
}

async fn timeline(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<TimelineQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<TimelinePage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid timeline query".into()))?;
    Ok(Json(
        api.database
            .read("timeline.page", move |store| store.timeline(&id, query))
            .await?,
    ))
}

async fn timeline_lookup(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<SessionLookup>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<TimelineLookupResult>, ApiError> {
    let Json(body) = body.map_err(|_| Error::Invalid("invalid timeline lookup".into()))?;
    Ok(Json(
        api.database
            .read("timeline.lookup", move |store| {
                store.timeline_lookup(&id, body.ids)
            })
            .await?,
    ))
}

async fn timeline_text(
    State(api): State<Api>,
    Path((id, record)): Path<(String, String)>,
    query: std::result::Result<Query<TimelineTextQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<TimelineTextPage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid body query".into()))?;
    Ok(Json(
        api.database
            .read("timeline.text", move |store| {
                store.timeline_text(&id, &record, query)
            })
            .await?,
    ))
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct SummaryQuery {
    workspace: Option<String>,
}

async fn summary(
    State(api): State<Api>,
    query: std::result::Result<Query<SummaryQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<SessionSummary>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid summary query".into()))?;
    Ok(Json(
        api.database
            .read("sessions.summary", move |store| {
                store.session_summary(query.workspace.as_deref())
            })
            .await?,
    ))
}

async fn workspaces(
    State(api): State<Api>,
    query: std::result::Result<Query<WorkspaceQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<WorkspacePage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid workspace query".into()))?;
    Ok(Json(
        api.database
            .read("workspaces.list", move |store| store.workspaces(query))
            .await?,
    ))
}

async fn workspace_tabs(
    State(api): State<Api>,
) -> std::result::Result<Json<WorkspaceTabsList>, ApiError> {
    Ok(Json(
        api.database
            .read("workspaces.tabs", move |store| store.workspace_tabs())
            .await?,
    ))
}

async fn set_workspace_tabs(
    State(api): State<Api>,
    body: std::result::Result<Json<WorkspaceTabsUpdate>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<WorkspaceTabsEntry>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid workspace tabs request".into()))?;
    let entry = api
        .call(move |store| store.set_workspace_tabs(input))
        .await?;
    api.publish();
    Ok(Json(entry))
}

async fn lookup(
    State(api): State<Api>,
    body: std::result::Result<Json<SessionLookup>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<SessionLookupResult>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid lookup request".into()))?;
    Ok(Json(
        api.database
            .read("sessions.lookup", move |store| store.lookup_sessions(input))
            .await?,
    ))
}

async fn rename(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<RenameSession>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Json<SessionHead>, ApiError> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid rename request".into()))?;
    let session = api
        .call(move |store| {
            store.update_session(
                &id,
                UpdateSession {
                    revision: input.revision,
                    title: Some(input.title),
                    lifecycle: None,
                    status: None,
                },
            )
        })
        .await?;
    api.publish();
    Ok(Json(session))
}

async fn events(
    State(api): State<Api>,
    query: std::result::Result<Query<EventQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<EventPage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid event query".into()))?;
    let wait_ms = query.wait_ms.unwrap_or(0).min(25_000);
    let after_seq = query.after_seq.unwrap_or(0);
    let limit = query.limit.unwrap_or(100);
    if wait_ms == 0 {
        let scope = query.scope;
        return Ok(Json(
            api.database
                .read("events.page", move |store| {
                    store.events(&scope, after_seq, limit)
                })
                .await?,
        ));
    }

    // Subscribe and acknowledge current version BEFORE the initial read so no
    // event published between the read and waiting can be missed.
    let mut changed = api.changes.subscribe();
    let mut stopped = api.stopping.subscribe();
    changed.borrow_and_update();

    let scope = query.scope;
    let initial_scope = scope.clone();
    let mut page = api
        .database
        .read("events.page", move |store| {
            store.events(&initial_scope, after_seq, limit)
        })
        .await?;
    if !page.items.is_empty() || page.resync_required || page.has_more || *stopped.borrow() {
        return Ok(Json(page));
    }

    let deadline = tokio::time::Instant::now() + Duration::from_millis(u64::from(wait_ms));
    loop {
        let woke_on_change = tokio::time::timeout_at(deadline, async {
            tokio::select! {
                result = changed.changed() => result.is_ok(),
                _ = stopped.changed() => false,
            }
        })
        .await;
        match woke_on_change {
            Ok(true) => {
                changed.borrow_and_update();
                let poll_scope = scope.clone();
                page = api
                    .database
                    .read("events.page", move |store| {
                        store.events(&poll_scope, after_seq, limit)
                    })
                    .await?;
                if !page.items.is_empty() || page.resync_required || page.has_more {
                    return Ok(Json(page));
                }
            }
            Ok(false) | Err(_) => return Ok(Json(page)),
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct ContentQuery {
    #[serde(default)]
    offset: i64,
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct ContentsQuery {
    cursor: Option<String>,
    limit: Option<usize>,
}

async fn contents(
    State(api): State<Api>,
    Path(id): Path<String>,
    query: std::result::Result<Query<ContentsQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Json<ContentPage>, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid content list query".into()))?;
    Ok(Json(
        api.database
            .read("contents.list", move |store| {
                store.contents(&id, query.cursor, query.limit.unwrap_or(100))
            })
            .await?,
    ))
}

async fn content(
    State(api): State<Api>,
    Path((id, content)): Path<(String, String)>,
    query: std::result::Result<Query<ContentQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Response, ApiError> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid content query".into()))?;
    let bytes = api
        .database
        .read("contents.read", move |store| {
            store.content(&id, &content, query.offset)
        })
        .await?;
    let next = query.offset + bytes.len() as i64;
    Ok((
        [
            ("content-type", "application/octet-stream".into()),
            ("x-next-offset", next.to_string()),
        ],
        bytes,
    )
        .into_response())
}

struct Subscription {
    api: Api,
    scope: String,
    cursor: i64,
    pending: VecDeque<ChangeEvent>,
    changed: watch::Receiver<u64>,
    stopped: watch::Receiver<bool>,
    ended: bool,
    announced: bool,
    /// The store has to be asked: something changed, or nothing was asked yet.
    asking: bool,
    _permit: tokio::sync::OwnedSemaphorePermit,
    /// A listener to the entries of a session has it on screen.
    _watching: Option<crate::agent::Watching>,
    /// The session whose text this listener takes as it arrives, and that text.
    live: Option<(
        String,
        tokio::sync::broadcast::Receiver<crate::agent::LiveText>,
    )>,
}

/// Text that arrived for the session, when this listener asked for it.
async fn next_live_text(
    live: &mut Option<(
        String,
        tokio::sync::broadcast::Receiver<crate::agent::LiveText>,
    )>,
) -> crate::agent::LiveText {
    let Some((session, texts)) = live else {
        return std::future::pending().await;
    };
    loop {
        match texts.recv().await {
            Ok(text) if *text.session == **session => return text,
            // What was missed is read from the store when it gets there.
            Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                return std::future::pending().await;
            }
        }
    }
}

async fn subscribe(
    State(api): State<Api>,
    headers: HeaderMap,
    query: std::result::Result<Query<EventQuery>, axum::extract::rejection::QueryRejection>,
) -> std::result::Result<Sse<impl Stream<Item = std::result::Result<Event, Infallible>>>, ApiError>
{
    let Query(mut query) = query.map_err(|_| Error::Invalid("invalid event query".into()))?;
    if let Some(value) = headers.get("last-event-id") {
        let cursor = value
            .to_str()
            .ok()
            .and_then(|value| value.parse::<i64>().ok())
            .ok_or_else(|| Error::Invalid("invalid Last-Event-ID".into()))?;
        if query.after_seq.is_some_and(|after| after != cursor) {
            return Err(Error::Invalid("conflicting event cursors".into()).into());
        }
        query.after_seq = Some(cursor);
    }
    let permit = api
        .streams
        .clone()
        .try_acquire_owned()
        .map_err(|_| Error::Busy)?;
    let scope = query.scope.clone();
    let cursor = query.after_seq.unwrap_or(0);
    let changed = api.changes.subscribe();
    let stopped = api.stopping.subscribe();
    api.database
        .read("events.subscribe.init", move |store| {
            store.events(&scope, cursor, 1)
        })
        .await?;
    // A listener that shows text as it arrives says so. The store may then lag
    // behind for this session; one that does not say so reads all of it there.
    let takes_live = headers
        .get("prospero-live")
        .is_some_and(|value| value.as_bytes() == b"1");
    let session = query.scope.strip_prefix("timeline:");
    let live = session
        .filter(|_| takes_live)
        .map(|session| (session.to_owned(), api.agents.live_text()));
    let watching = session.map(|session| api.agents.watch(session, takes_live));
    let state = Subscription {
        api,
        scope: query.scope,
        cursor,
        pending: VecDeque::new(),
        changed,
        stopped,
        ended: false,
        announced: false,
        asking: true,
        _permit: permit,
        _watching: watching,
        live,
    };
    let stream = stream::unfold(state, |mut state| async move {
        loop {
            if state.ended || *state.stopped.borrow() {
                return None;
            }
            if !state.announced {
                state.announced = true;
                return Some((Ok(Event::default().comment("connected")), state));
            }
            if let Some(event) = state.pending.pop_front() {
                state.cursor = event.seq;
                let data = serde_json::to_string(&event).expect("change event is serializable");
                return Some((
                    Ok(Event::default()
                        .event("change")
                        .id(event.seq.to_string())
                        .data(data)),
                    state,
                ));
            }
            if !std::mem::take(&mut state.asking) {
                tokio::select! {
                    result = state.changed.changed() => {
                        if result.is_err() { return None; }
                        state.asking = true;
                    }
                    _ = state.stopped.changed() => return None,
                    text = next_live_text(&mut state.live) => {
                        let data = json!({"id": text.record, "offset": text.offset, "text": text.text});
                        return Some((Ok(Event::default().event("live").data(data.to_string())), state));
                    }
                }
                continue;
            }
            state.changed.borrow_and_update();
            let scope = state.scope.clone();
            let cursor = state.cursor;
            match state
                .api
                .database
                .read("events.subscribe.poll", move |store| {
                    store.events(&scope, cursor, 32)
                })
                .await
            {
                Ok(page) if page.resync_required => {
                    let data = serde_json::to_string(&ResyncRequired {
                        scope: state.scope.clone(),
                        latest_seq: page.latest_seq,
                        floor_seq: page.floor_seq,
                    })
                    .expect("resync event is serializable");
                    state.ended = true;
                    return Some((Ok(Event::default().event("resync").data(data)), state));
                }
                Ok(page) if !page.items.is_empty() => {
                    // A full page may have more behind it.
                    state.asking = true;
                    state.pending = page.items.into();
                    continue;
                }
                Ok(_) => {}
                Err(error) => {
                    state.ended = true;
                    return Some((
                        Ok(Event::default().event("failure").data(
                            serde_json::to_string(&error.public()).expect("error is serializable"),
                        )),
                        state,
                    ));
                }
            }
        }
    });
    Ok(Sse::new(stream).keep_alive(KeepAlive::new().interval(Duration::from_secs(15))))
}

// ── Orchestration (Stage 7) ───────────────────────────────────────────────

type JsonResult<T> = std::result::Result<Json<T>, ApiError>;

async fn list_runs(State(api): State<Api>) -> JsonResult<Vec<orchestration::Run>> {
    Ok(Json(
        api.database
            .read("runs.list", |store| store.list_runs())
            .await?,
    ))
}

async fn schedule_list(State(api): State<Api>) -> JsonResult<Vec<ScheduledAgentTask>> {
    Ok(Json(api.schedules.list_async().await?))
}

async fn schedule_get(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<ScheduledAgentTask> {
    Ok(Json(api.schedules.get(&id)?))
}

async fn schedule_create(
    State(api): State<Api>,
    body: std::result::Result<Json<ScheduleCreate>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<ScheduledAgentTask> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid schedule request".into()))?;
    let task = api.schedules.create(input).await?;
    api.publish();
    Ok(Json(task))
}

async fn schedule_update(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<ScheduleUpdate>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<ScheduledAgentTask> {
    let Json(mut input) = body.map_err(|_| Error::Invalid("invalid schedule update".into()))?;
    if input.id != id {
        return Err(Error::Invalid("schedule id does not match route".into()).into());
    }
    input.id = id;
    let task = api.schedules.update(input)?;
    api.publish();
    Ok(Json(task))
}

async fn schedule_pause(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<ScheduledAgentTask> {
    let task = api.schedules.pause(&id)?;
    api.publish();
    Ok(Json(task))
}

async fn schedule_resume(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<ScheduledAgentTask> {
    let task = api.schedules.resume(&id)?;
    api.publish();
    Ok(Json(task))
}

async fn schedule_delete(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<serde_json::Value> {
    let result = api.schedules.delete(&id)?;
    api.publish();
    Ok(Json(result))
}

async fn schedule_run(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<ScheduleRunResult> {
    let result = api.schedules.run_now(&id).await?;
    api.publish();
    Ok(Json(result))
}

async fn plugin_list(State(api): State<Api>) -> JsonResult<PublicPluginDiscoveryResult> {
    let services = api.plugin_services.clone();
    Ok(Json(
        tokio::task::spawn_blocking(move || services.plugins())
            .await
            .map_err(|_| Error::Closed)?,
    ))
}

async fn plugin_service_status(State(api): State<Api>) -> JsonResult<PluginServiceList> {
    let mut services = api.plugin_services.list().await?;
    let health = runtime_health(&api).await?;
    for service in &mut services.items {
        annotate_service_health(service, &health);
    }
    Ok(Json(services))
}

async fn plugin_service_start(
    State(api): State<Api>,
    Path((plugin, service)): Path<(String, String)>,
) -> JsonResult<PluginServiceView> {
    let mut result = api.plugin_services.start(&plugin, &service).await?;
    annotate_service_health(&mut result, &runtime_health(&api).await?);
    api.publish();
    Ok(Json(result))
}

async fn plugin_service_stop(
    State(api): State<Api>,
    Path((plugin, service)): Path<(String, String)>,
) -> JsonResult<PluginServiceView> {
    let mut result = api.plugin_services.stop(&plugin, &service).await?;
    annotate_service_health(&mut result, &runtime_health(&api).await?);
    api.publish();
    Ok(Json(result))
}

async fn plugin_service_restart(
    State(api): State<Api>,
    Path((plugin, service)): Path<(String, String)>,
) -> JsonResult<PluginServiceView> {
    let mut result = api.plugin_services.restart(&plugin, &service).await?;
    annotate_service_health(&mut result, &runtime_health(&api).await?);
    api.publish();
    Ok(Json(result))
}

async fn plugin_service_health(
    State(api): State<Api>,
    Path((plugin, service)): Path<(String, String)>,
) -> JsonResult<PluginServiceView> {
    let mut result = api.plugin_services.check_health(&plugin, &service).await?;
    annotate_service_health(&mut result, &runtime_health(&api).await?);
    api.publish();
    Ok(Json(result))
}

fn annotate_service_health(service: &mut PluginServiceView, health: &Health) {
    service.degraded_reasons = health
        .degraded_reasons
        .iter()
        .filter(|reason| reason.as_str() != "plugin_service_unhealthy")
        .cloned()
        .collect();
    service.recent_errors = service
        .health_error
        .iter()
        .chain(service.last_error.iter())
        .cloned()
        .collect();
    service.recent_errors.extend(
        health
            .database
            .metrics
            .recent_errors
            .iter()
            .rev()
            .filter(|error| {
                crate::database::now().saturating_sub(error.at_ms.min(i64::MAX as u64) as i64)
                    <= 60_000
            })
            .take(8)
            .map(|error| format!("{}: {}", error.resource, error.message)),
    );
    if service.health == crate::plugins::PluginServiceHealth::Unhealthy
        || service.status == crate::plugins::PluginServiceStatus::Failed
    {
        service.degraded_reasons.push("service_unhealthy".into());
    }
    service.runtime_health = if health.status == RuntimeHealthStatus::Unhealthy {
        RuntimeHealthStatus::Unhealthy
    } else if service.degraded_reasons.is_empty() {
        RuntimeHealthStatus::Healthy
    } else {
        RuntimeHealthStatus::Degraded
    };
}

async fn create_run(
    State(api): State<Api>,
    body: std::result::Result<Json<CreateRun>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Run> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid run request".into()))?;
    let run = api.call(move |store| store.create_run(input)).await?;
    api.publish();
    Ok(Json(run))
}

async fn delete_run(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<DeleteRun>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::RunDeletionResult> {
    let force = match body {
        Ok(Json(request)) => request.force,
        Err(_) => false,
    };
    let result = api.call(move |store| store.delete_run(&id, force)).await?;
    api.publish();
    Ok(Json(result))
}

async fn create_run_graph(
    State(api): State<Api>,
    body: std::result::Result<Json<CreateRunGraph>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::GraphMutationResult> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid graph request".into()))?;
    let result = api.call(move |store| store.create_run_graph(input)).await?;
    api.publish();
    Ok(Json(result))
}

async fn apply_task_graph(
    State(api): State<Api>,
    body: std::result::Result<Json<ApplyTaskGraph>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::GraphMutationResult> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid graph edit".into()))?;
    let result = api.call(move |store| store.apply_task_graph(input)).await?;
    api.publish();
    Ok(Json(result))
}

async fn run_snapshot(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::RunSnapshot> {
    Ok(Json(
        api.database
            .read("runs.snapshot", move |store| store.run_snapshot(&id))
            .await?,
    ))
}

async fn ready_tasks(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<Vec<orchestration::Task>> {
    Ok(Json(
        api.database
            .read("tasks.ready", move |store| store.list_ready_tasks(&id))
            .await?,
    ))
}

async fn complete_run(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<CompleteRun>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Run> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid complete request".into()))?;
    let run = api
        .call(move |store| store.complete_run(&id, request.allow_failed_tasks))
        .await?;
    api.publish();
    Ok(Json(run))
}

async fn abandon_run(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<AbandonRun>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Run> {
    let reason = match body {
        Ok(Json(request)) => request.reason.unwrap_or_else(|| "Run abandoned".into()),
        Err(_) => "Run abandoned".into(),
    };
    let run = api
        .call(move |store| store.abandon_run(&id, &reason))
        .await?;
    api.publish();
    Ok(Json(run))
}

async fn start_automation_route(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<StartAutomation>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Run> {
    let Json(input) =
        body.map_err(|_| Error::Invalid("invalid automation start request".into()))?;
    if input.run_id != id {
        return Err(Error::Invalid("runId does not match route".into()).into());
    }
    let run = orchestration::start_automation(&api.database, &api.agents, input).await?;
    api.publish();
    Ok(Json(run))
}

async fn pause_automation_route(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::Run> {
    let run = orchestration::pause_automation(&api.database, &id).await?;
    api.publish();
    Ok(Json(run))
}

async fn create_gate(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<CreateGate>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Gate> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid gate request".into()))?;
    let gate = api
        .call(move |store| store.create_gate(&id, request))
        .await?;
    api.publish();
    Ok(Json(gate))
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct RunScope {
    run_id: Option<String>,
}

async fn list_tasks(
    State(api): State<Api>,
    query: std::result::Result<Query<RunScope>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<Vec<orchestration::Task>> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid task query".into()))?;
    Ok(Json(
        api.database
            .read("tasks.list", move |store| {
                store.list_tasks(query.run_id.as_deref())
            })
            .await?,
    ))
}

async fn task(State(api): State<Api>, Path(id): Path<String>) -> JsonResult<orchestration::Task> {
    Ok(Json(
        api.database
            .read("tasks.get", move |store| store.task(&id))
            .await?,
    ))
}

async fn create_task(
    State(api): State<Api>,
    body: std::result::Result<Json<CreateTask>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Task> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid task request".into()))?;
    let task = api.call(move |store| store.create_task(input)).await?;
    api.publish();
    Ok(Json(task))
}

async fn cancel_task(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<CancelTask>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Task> {
    let reason = match body {
        Ok(Json(request)) => request.reason.unwrap_or_else(|| "cancelled by user".into()),
        Err(_) => "cancelled by user".into(),
    };
    let task = api
        .call_control("task.cancel", move |store| store.cancel_task(&id, &reason))
        .await?;
    api.publish();
    Ok(Json(task))
}

async fn retry_task(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::Task> {
    let task = api
        .call_control("task.retry", move |store| store.retry_task(&id))
        .await?;
    api.publish();
    Ok(Json(task))
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct TaskDelivery {
    body: String,
    #[serde(default)]
    operation_id: Option<String>,
    #[serde(default)]
    actor_session_id: Option<String>,
}

async fn complete_task(
    State(api): State<Api>,
    Path(id): Path<String>,
    headers: HeaderMap,
    body: std::result::Result<Json<TaskDelivery>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Response, ApiError> {
    let Json(mut input) = body.map_err(|_| Error::Invalid("invalid task delivery".into()))?;
    reconcile_idempotency_key(&headers, &mut input.operation_id)?;
    if let Some(response) = hosted_task_delivery(&api, &id, &input, true).await? {
        return Ok(response);
    }
    let task = settle_task_delivery(&api, &id, input, true).await?;
    api.publish();
    Ok(Json(task).into_response())
}

async fn fail_task(
    State(api): State<Api>,
    Path(id): Path<String>,
    headers: HeaderMap,
    body: std::result::Result<Json<TaskDelivery>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Response, ApiError> {
    let Json(mut input) = body.map_err(|_| Error::Invalid("invalid task delivery".into()))?;
    reconcile_idempotency_key(&headers, &mut input.operation_id)?;
    if let Some(response) = hosted_task_delivery(&api, &id, &input, false).await? {
        return Ok(response);
    }
    let task = settle_task_delivery(&api, &id, input, false).await?;
    api.publish();
    Ok(Json(task).into_response())
}

async fn hosted_task_delivery(
    api: &Api,
    task_id: &str,
    input: &TaskDelivery,
    success: bool,
) -> Result<Option<Response>> {
    use rusqlite::OptionalExtension;
    crate::database::validate_id(task_id)?;
    crate::database::validate_text(&input.body, 8192, false)?;
    let query = task_id.to_owned();
    let actor = input.actor_session_id.clone();
    let execution=api.database.call_control("task.delivery.execution",move |store| {
        let attempt=store.connection.query_row("SELECT attempt_id FROM orch_executions WHERE task_id=?1 AND host_id IS NOT NULL ORDER BY execution_epoch DESC LIMIT 1",[query],|row|row.get::<_,String>(0)).optional()?;
        let Some(attempt)=attempt else {return Ok(None);};
        let execution=store.get_reliability_execution(&attempt)?;
        if let Some(actor)=actor {
            let dispatch=store.dispatch(execution.identity.dispatch_id.as_deref().ok_or(Error::Conflict)?)?;
            if actor!=dispatch.session_id {return Err(Error::Forbidden);}
        }
        Ok(Some(execution))
    }).await?;
    let Some(execution) = execution else {
        return Ok(None);
    };
    let payload = json!({"success":success,"outcome":input.body});
    let operation_id = input.operation_id.clone().unwrap_or_else(|| {
        format!(
            "delivery-{}",
            orchestration::reliability::request_fingerprint(
                orchestration::reliability::OperationKind::Result,
                1,
                &json!({"identity":execution.identity,"payload":payload})
            )
        )
    });
    let operation = orchestration::reliability_operations::submit_execution_operation(
        &api.database,
        &execution.identity.attempt_id,
        &operation_id,
        orchestration::reliability::OperationKind::Result,
        payload,
    )
    .await?;
    let mut response = (StatusCode::ACCEPTED, Json(operation)).into_response();
    response.headers_mut().insert(
        "location",
        format!("/v1/operations/{operation_id}")
            .parse()
            .map_err(|_| Error::Invalid("invalid operation id".into()))?,
    );
    response
        .headers_mut()
        .insert("retry-after", "1".parse().unwrap());
    api.publish();
    Ok(Some(response))
}

fn schedule_dispatch_close(
    database: Database,
    agents: Agents,
    session_id: String,
    kick_run: Option<String>,
) {
    tokio::spawn(async move {
        for attempt in 0..8 {
            match agents.close(&session_id).await {
                Ok(()) | Err(Error::NotFound) => {
                    if let Some(run_id) = kick_run {
                        orchestration::kick_automation(&database, &agents, &run_id).await;
                    }
                    return;
                }
                Err(Error::Backpressure(_) | Error::Busy | Error::Timeout)
                    if database.health().alive && attempt < 7 =>
                {
                    tokio::time::sleep(Duration::from_millis(250)).await;
                }
                Err(error) => {
                    database.record_recent_error(
                        "worker.close",
                        "agent_sessions",
                        &error.to_string(),
                    );
                    return;
                }
            }
        }
    });
}

async fn settle_task_delivery(
    api: &Api,
    task_id: &str,
    input: TaskDelivery,
    success: bool,
) -> Result<orchestration::Task> {
    crate::database::validate_id(task_id)?;
    crate::database::validate_text(&input.body, 8192, false)?;
    if let Some(actor) = input.actor_session_id.as_deref() {
        crate::database::validate_id(actor)?;
    }
    let actor = input.actor_session_id.clone();
    let body = input.body;
    let task_id_owned = task_id.to_owned();
    let (task, session_id, kick_run) = api
        .call_control(
            if success {
                "task.complete"
            } else {
                "task.fail"
            },
            move |store| {
                let current = store.task(&task_id_owned)?;
                let target = if success {
                    orchestration::TaskStatus::Done
                } else {
                    orchestration::TaskStatus::Failed
                };
                if current.status == target {
                    let session_id = store
                        .latest_dispatch_for_task(&task_id_owned)?
                        .map(|dispatch| dispatch.session_id);
                    return Ok((current, session_id, None));
                }
                let dispatch = store
                    .live_dispatch_for_task(&task_id_owned)?
                    .ok_or_else(|| {
                        Error::Feature(
                            "worker_dispatch_not_found".into(),
                            "the task has no live worker dispatch".into(),
                        )
                    })?;
                if actor
                    .as_deref()
                    .is_some_and(|actor| actor != dispatch.session_id)
                {
                    return Err(Error::Forbidden);
                }
                let outcome = store.settle_dispatch(&dispatch.id, success, &body)?;
                if let Some(coordinator) =
                    store.orch_run(&outcome.task.run_id)?.coordinator_session_id
                    && actor.as_deref().is_some_and(|actor| actor != coordinator)
                {
                    let label = if success { "完成" } else { "失败" };
                    let _ = store.post_message(orchestration::PostMessage {
                        run_id: outcome.task.run_id.clone(),
                        from: actor.clone().unwrap_or_default(),
                        to: coordinator,
                        kind: orchestration::MessageType::Report,
                        subject: format!("任务{label}: {}", outcome.task.title),
                        body: outcome.task.result.clone().unwrap_or_default(),
                        thread_id: None,
                        task_id: Some(outcome.task.id.clone()),
                    })?;
                }
                Ok((
                    outcome.task,
                    Some(dispatch.session_id),
                    Some(outcome.dispatch.run_id),
                ))
            },
        )
        .await?;
    if let Some(session_id) = session_id {
        schedule_dispatch_close(
            api.database.clone(),
            api.agents.clone(),
            session_id,
            kick_run,
        );
    } else if let Some(run_id) = kick_run {
        orchestration::kick_automation(&api.database, &api.agents, &run_id).await;
    }
    Ok(task)
}

async fn dispatch_task(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<DispatchTask>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::SettleOutcome> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid dispatch request".into()))?;
    let outcome = api
        .call_control("worker.dispatch", move |store| {
            store.dispatch_task(
                &id,
                &request.session_id,
                request.operation_id.as_deref(),
                request.worktree_path.as_deref(),
            )
        })
        .await?;
    api.publish();
    Ok(Json(outcome))
}

// ── Workers & worktrees (Stage 8) ─────────────────────────────────────────

fn reconcile_idempotency_key(headers: &HeaderMap, operation_id: &mut Option<String>) -> Result<()> {
    let mut values = headers.get_all("idempotency-key").iter();
    if let Some(value) = values.next() {
        if values.next().is_some() {
            return Err(Error::Invalid("multiple idempotency keys".into()));
        }
        let key = value
            .to_str()
            .map_err(|_| Error::Invalid("invalid idempotency key".into()))?;
        crate::database::validate_id(key)?;
        if operation_id.as_deref().is_some_and(|id| id != key) {
            return Err(Error::Conflict);
        }
        *operation_id = Some(key.to_owned());
    }
    Ok(())
}

async fn start_worker_route(
    State(api): State<Api>,
    headers: HeaderMap,
    Query(options): Query<WorkerStartOptions>,
    body: std::result::Result<Json<StartWorker>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Response, ApiError> {
    let Json(mut input) =
        body.map_err(|_| Error::Invalid("invalid worker start request".into()))?;
    reconcile_idempotency_key(&headers, &mut input.operation_id)?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(175);
    let submission = orchestration::submit_worker_start(&api.database, &api.agents, input)
        .await
        .map_err(worker_start_error)?;
    let id = submission.operation.operation_id.clone();
    let respond_async = options.queued
        || headers
            .get("prefer")
            .and_then(|value| value.to_str().ok())
            .is_some_and(|value| {
                value
                    .split(',')
                    .any(|item| item.trim().eq_ignore_ascii_case("respond-async"))
            });
    let mut operation = submission.operation;
    loop {
        match operation.phase {
            orchestration::WorkerStartPhase::Running => {
                api.publish();
                let outcome = operation.outcome.ok_or(Error::Closed)?;
                return Ok(Json(outcome).into_response());
            }
            orchestration::WorkerStartPhase::Failed
            | orchestration::WorkerStartPhase::Cancelled
            | orchestration::WorkerStartPhase::DeliveryUnknown => {
                return Ok((StatusCode::CONFLICT, Json(json!({"code": operation.error_code.as_deref().unwrap_or("worker_start_failed"), "message": operation.error, "retryable": false, "operationId": operation.operation_id, "sideEffectState": operation.side_effect_state, "sideEffectCommitted": operation.side_effect_committed, "operation": operation}))).into_response());
            }
            _ if respond_async => {
                let status = if operation.phase == orchestration::WorkerStartPhase::Queued {
                    "queued"
                } else {
                    "in_progress"
                };
                let mut response = (StatusCode::ACCEPTED, Json(json!({"status": status, "operationId": operation.operation_id, "sideEffectState": operation.side_effect_state, "sideEffectCommitted": operation.side_effect_committed, "operation": operation, "retryAfterMs": 250}))).into_response();
                response
                    .headers_mut()
                    .insert("retry-after", "1".parse().unwrap());
                response.headers_mut().insert(
                    "location",
                    format!("/v1/workers/start-operations/{id}")
                        .parse()
                        .map_err(|_| Error::Invalid("invalid operation id".into()))?,
                );
                return Ok(response);
            }
            _ if tokio::time::Instant::now() >= deadline => {
                return Ok(worker_start_timeout_response(&id, operation));
            }
            _ => tokio::time::sleep(Duration::from_millis(100)).await,
        }
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return Ok(worker_start_timeout_response(&id, operation));
        }
        match tokio::time::timeout(
            remaining,
            orchestration::get_worker_start(&api.database, &id),
        )
        .await
        {
            Err(_) => return Ok(worker_start_timeout_response(&id, operation)),
            Ok(Ok(current)) => operation = current,
            Ok(Err(Error::Backpressure(pressure))) => {
                let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
                if !remaining.is_zero() {
                    tokio::time::sleep(
                        Duration::from_millis(pressure.retry_after_ms.max(1)).min(remaining),
                    )
                    .await;
                }
            }
            Ok(Err(error)) => return Err(error.into()),
        }
    }
}

fn worker_start_timeout_response(
    id: &str,
    operation: orchestration::WorkerStartOperation,
) -> Response {
    let mut response = (StatusCode::GATEWAY_TIMEOUT, Json(json!({"code":"worker_start_timeout", "message":"worker start is still in progress", "retryable":true, "operationId":operation.operation_id, "sideEffectState":"unknown", "sideEffectCommitted":null, "operation":operation, "retryAfterMs":250}))).into_response();
    response
        .headers_mut()
        .insert("retry-after", "1".parse().unwrap());
    if let Ok(location) = format!("/v1/workers/start-operations/{id}").parse() {
        response.headers_mut().insert("location", location);
    }
    response
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct WorkerStartOptions {
    #[serde(default)]
    queued: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ExecutionOperationRequest {
    #[serde(default)]
    operation_id: Option<String>,
    payload: JsonValue,
}

async fn submit_execution_request(
    api: Api,
    attempt_id: String,
    headers: HeaderMap,
    mut input: ExecutionOperationRequest,
    kind: orchestration::reliability::OperationKind,
) -> std::result::Result<Response, ApiError> {
    reconcile_idempotency_key(&headers, &mut input.operation_id)?;
    let operation_id = input
        .operation_id
        .ok_or_else(|| Error::Invalid("operationId or Idempotency-Key is required".into()))?;
    let operation = orchestration::reliability_operations::submit_execution_operation(
        &api.database,
        &attempt_id,
        &operation_id,
        kind,
        input.payload,
    )
    .await?;
    let complete = matches!(
        operation.state,
        orchestration::reliability::OperationState::Succeeded
            | orchestration::reliability::OperationState::Failed
            | orchestration::reliability::OperationState::Cancelled
    );
    let mut response = (
        if complete {
            StatusCode::OK
        } else {
            StatusCode::ACCEPTED
        },
        Json(operation),
    )
        .into_response();
    response.headers_mut().insert(
        "location",
        format!("/v1/operations/{operation_id}")
            .parse()
            .map_err(|_| Error::Invalid("invalid operation id".into()))?,
    );
    response
        .headers_mut()
        .insert("retry-after", "1".parse().unwrap());
    api.publish();
    Ok(response)
}

async fn reliability_reconcile(
    State(api): State<Api>,
    Path(id): Path<String>,
    headers: HeaderMap,
    Json(input): Json<ExecutionOperationRequest>,
) -> std::result::Result<Response, ApiError> {
    submit_execution_request(
        api,
        id,
        headers,
        input,
        orchestration::reliability::OperationKind::Reconcile,
    )
    .await
}

async fn reliability_stop(
    State(api): State<Api>,
    Path(id): Path<String>,
    headers: HeaderMap,
    Json(input): Json<ExecutionOperationRequest>,
) -> std::result::Result<Response, ApiError> {
    submit_execution_request(
        api,
        id,
        headers,
        input,
        orchestration::reliability::OperationKind::Stop,
    )
    .await
}

async fn reliability_message(
    State(api): State<Api>,
    Path(id): Path<String>,
    headers: HeaderMap,
    Json(input): Json<ExecutionOperationRequest>,
) -> std::result::Result<Response, ApiError> {
    submit_execution_request(
        api,
        id,
        headers,
        input,
        orchestration::reliability::OperationKind::Message,
    )
    .await
}

async fn reliability_result(
    State(api): State<Api>,
    Path(id): Path<String>,
    headers: HeaderMap,
    Json(input): Json<ExecutionOperationRequest>,
) -> std::result::Result<Response, ApiError> {
    submit_execution_request(
        api,
        id,
        headers,
        input,
        orchestration::reliability::OperationKind::Result,
    )
    .await
}

async fn reliability_operation(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::reliability::OperationView> {
    let query = id.clone();
    let operation = api
        .database
        .read("operation.get", move |store| {
            store.get_reliability_operation(&query)
        })
        .await;
    match operation {
        Ok(operation) => Ok(Json(operation)),
        Err(Error::NotFound) => {
            let legacy = orchestration::get_worker_start(&api.database, &id).await?;
            Ok(Json(
                orchestration::reliability::worker_start_operation_view(&legacy),
            ))
        }
        Err(error) => Err(error.into()),
    }
}

async fn reliability_execution(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::reliability::ExecutionRecord> {
    Ok(Json(
        api.database
            .read("execution.get", move |store| {
                store.get_reliability_execution(&id)
            })
            .await?,
    ))
}

async fn worker_start_operation(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::WorkerStartOperation> {
    Ok(Json(
        orchestration::get_worker_start(&api.database, &id).await?,
    ))
}

async fn cancel_worker_start_operation(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::WorkerStartOperation> {
    let operation = orchestration::cancel_worker_start(&api.database, &id).await?;
    api.publish();
    Ok(Json(operation))
}

async fn task_activities(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<
        Json<orchestration::TaskActivityQuery>,
        axum::extract::rejection::JsonRejection,
    >,
) -> JsonResult<orchestration::TaskActivities> {
    let Json(query) = body.map_err(|_| Error::Invalid("invalid task activity request".into()))?;
    Ok(Json(
        api.database
            .read("task.activities", move |store| {
                store.task_activities(&id, query)
            })
            .await?,
    ))
}

fn worker_start_error(error: Error) -> Error {
    match error {
        Error::Closed => Error::Feature(
            "worker_runtime_unavailable".into(),
            "worker runtime channel is unavailable".into(),
        ),
        other => other,
    }
}

async fn stop_worker_route(
    State(api): State<Api>,
    headers: HeaderMap,
    body: std::result::Result<Json<StopWorker>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::SettleOutcome> {
    let Json(mut input) = body.map_err(|_| Error::Invalid("invalid worker stop request".into()))?;
    reconcile_idempotency_key(&headers, &mut input.operation_id)?;
    let outcome = orchestration::stop_worker(&api.database, &api.agents, input).await?;
    api.publish();
    Ok(Json(outcome))
}

async fn list_worktrees(
    State(api): State<Api>,
    query: std::result::Result<Query<RunScope>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<Vec<orchestration::WorktreeAsset>> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid worktree query".into()))?;
    Ok(Json(
        api.database
            .read("worktrees.list", move |store| {
                store.list_worktree_assets(query.run_id.as_deref())
            })
            .await?,
    ))
}

async fn worktree_asset_route(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::WorktreeAsset> {
    Ok(Json(
        api.database
            .read("worktrees.get", move |store| store.worktree_asset(&id))
            .await?,
    ))
}

async fn inspect_worktree_route(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<InspectWorktree>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::WorktreeInspection> {
    let request = body
        .map(|Json(value)| value)
        .unwrap_or(InspectWorktree { target_ref: None });
    let inspection =
        orchestration::inspect_worktree(&api.database, &id, request.target_ref).await?;
    api.publish();
    Ok(Json(inspection))
}

async fn cleanup_worktree_route(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<CleanupWorktree>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::WorktreeCleanupResult> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid cleanup request".into()))?;
    let result = orchestration::cleanup_worktree(&api.database, &id, request).await?;
    api.publish();
    Ok(Json(result))
}

async fn list_dispatches(
    State(api): State<Api>,
    query: std::result::Result<Query<RunScope>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<Vec<orchestration::Dispatch>> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid dispatch query".into()))?;
    Ok(Json(
        api.database
            .read("dispatches.list", move |store| {
                store.list_dispatches(query.run_id.as_deref())
            })
            .await?,
    ))
}

async fn dispatch(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::Dispatch> {
    Ok(Json(
        api.database
            .read("dispatches.get", move |store| store.dispatch(&id))
            .await?,
    ))
}

async fn dispatch_running(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::Dispatch> {
    let dispatch = api
        .call(move |store| store.set_dispatch_running(&id))
        .await?;
    api.publish();
    Ok(Json(dispatch))
}

async fn settle_dispatch(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<SettleDispatch>, axum::extract::rejection::JsonRejection>,
) -> std::result::Result<Response, ApiError> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid settle request".into()))?;
    let query = id.clone();
    let task_id = api
        .database
        .call_control("dispatch.delivery.task", move |store| {
            Ok(store.dispatch(&query)?.task_id)
        })
        .await?;
    if let Some(response) = hosted_task_delivery(
        &api,
        &task_id,
        &TaskDelivery {
            body: request.outcome.clone(),
            operation_id: None,
            actor_session_id: None,
        },
        request.success,
    )
    .await?
    {
        return Ok(response);
    }
    let mut outcome = api
        .call_control("dispatch.settle", move |store| {
            store.settle_dispatch(&id, request.success, &request.outcome)
        })
        .await?;
    outcome.execution_pending = Some(true);
    schedule_dispatch_close(
        api.database.clone(),
        api.agents.clone(),
        outcome.dispatch.session_id.clone(),
        Some(outcome.task.run_id.clone()),
    );
    api.publish();
    Ok(Json(outcome).into_response())
}

async fn abandon_dispatch(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<AbandonDispatch>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::SettleOutcome> {
    let request = match body {
        Ok(Json(request)) => request,
        Err(_) => AbandonDispatch {
            reason: None,
            final_status: None,
        },
    };
    let reason = request.reason.unwrap_or_else(|| "worker stopped".into());
    let final_status = match request.final_status.as_deref() {
        Some("cancelled") => orchestration::TaskStatus::Cancelled,
        None | Some("failed") => orchestration::TaskStatus::Failed,
        Some(_) => {
            return Err(Error::Invalid("finalStatus must be failed or cancelled".into()).into());
        }
    };
    let outcome = api
        .call_control("dispatch.abandon", move |store| {
            store.abandon_dispatch(&id, &reason, final_status)
        })
        .await?;
    api.publish();
    Ok(Json(outcome))
}

async fn recover_dispatches(State(api): State<Api>) -> JsonResult<orchestration::RecoveryReport> {
    let report = api.call(|store| store.recover_dispatches()).await?;
    if !report.settled.is_empty() || !report.resumed.is_empty() {
        api.publish();
    }
    Ok(Json(report))
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct GateScope {
    run_id: Option<String>,
    status: Option<String>,
}

async fn list_gates(
    State(api): State<Api>,
    query: std::result::Result<Query<GateScope>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<Vec<orchestration::Gate>> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid gate query".into()))?;
    let status = match query.status.as_deref() {
        None => None,
        Some("pending") => Some(orchestration::GateStatus::Pending),
        Some("resolved") => Some(orchestration::GateStatus::Resolved),
        Some("cancelled") => Some(orchestration::GateStatus::Cancelled),
        Some(_) => return Err(Error::Invalid("invalid gate status".into()).into()),
    };
    Ok(Json(
        api.database
            .read("gates.list", move |store| {
                store.list_gates(query.run_id.as_deref(), status)
            })
            .await?,
    ))
}

async fn resolve_gate(
    State(api): State<Api>,
    Path(id): Path<String>,
    body: std::result::Result<Json<ResolveGate>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::Gate> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid gate decision".into()))?;
    let gate = api
        .call(move |store| store.resolve_gate(&id, &request.decision))
        .await?;
    orchestration::kick_automation(&api.database, &api.agents, &gate.run_id).await;
    api.publish();
    Ok(Json(gate))
}

async fn list_messages(
    State(api): State<Api>,
    query: std::result::Result<Query<RunScope>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<Vec<orchestration::OrchMessage>> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid message query".into()))?;
    Ok(Json(
        api.database
            .read("messages.list", move |store| {
                store.list_messages(query.run_id.as_deref())
            })
            .await?,
    ))
}

async fn post_message(
    State(api): State<Api>,
    body: std::result::Result<Json<PostMessage>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<orchestration::OrchMessage> {
    let Json(input) = body.map_err(|_| Error::Invalid("invalid message".into()))?;
    let message = api.call(move |store| store.post_message(input)).await?;
    api.publish();
    Ok(Json(message))
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct UnreadScope {
    recipient: String,
    run_id: Option<String>,
}

async fn unread_messages(
    State(api): State<Api>,
    query: std::result::Result<Query<UnreadScope>, axum::extract::rejection::QueryRejection>,
) -> JsonResult<Vec<orchestration::OrchMessage>> {
    let Query(query) = query.map_err(|_| Error::Invalid("invalid unread query".into()))?;
    Ok(Json(
        api.database
            .read("messages.unread", move |store| {
                store.unread_messages(&query.recipient, query.run_id.as_deref())
            })
            .await?,
    ))
}

async fn mark_messages_read(
    State(api): State<Api>,
    body: std::result::Result<Json<MarkMessages>, axum::extract::rejection::JsonRejection>,
) -> JsonResult<serde_json::Value> {
    let Json(request) = body.map_err(|_| Error::Invalid("invalid read request".into()))?;
    api.call(move |store| store.mark_messages_read(&request.ids))
        .await?;
    Ok(Json(serde_json::json!({"ok":true})))
}

async fn mark_message_answered(
    State(api): State<Api>,
    Path(id): Path<String>,
) -> JsonResult<orchestration::OrchMessage> {
    let message = api
        .call(move |store| store.mark_message_answered(&id))
        .await?;
    api.publish();
    Ok(Json(message))
}

#[cfg(test)]
mod tests {
    #[test]
    fn mobile_session_states_and_approval_policies_use_the_public_vocabulary() {
        use super::*;
        let head: SessionHead = serde_json::from_value(json!({
            "id":"mobile-state", "agent":"codex", "kind":"structured", "title":"test",
            "workspace":"/test", "lifecycle":"active", "status":"waiting_permission",
            "createdAt":1, "updatedAt":1, "revision":1, "model":"fixture-model", "accountId":"fixture-account"
        })).unwrap();
        let value = remote_session_info(head.clone());
        assert_eq!(value["status"], "waiting_approval");
        assert_eq!(value["pendingPermissions"], 1);
        assert_eq!(value["model"], "fixture-model");
        assert_eq!(value["accountId"], "fixture-account");
        let mut failed = head.clone();
        failed.status = SessionStatus::Failed;
        assert_eq!(remote_session_info(failed)["status"], "died");
        let mut terminal = head;
        terminal.kind = SessionKind::Pty;
        terminal.status = SessionStatus::Completed;
        assert_eq!(remote_session_info(terminal)["status"], "done");
        assert_eq!(remote_approval_policy("manual"), "strict");
        assert_eq!(remote_approval_policy("auto"), "yolo");
        assert_eq!(remote_approval_policy("standard"), "standard");
    }

    #[test]
    fn idle_worker_timeout_is_independent_of_stale_health_threshold() {
        use super::*;
        let (stale, idle, terminal) = configured_dispatch_thresholds(|name| match name {
            "PROSPERO_STALE_DISPATCH_MS" => Some("1000".into()),
            "PROSPERO_IDLE_WORKER_TIMEOUT_MS" => Some("7200000".into()),
            "PROSPERO_IDLE_TERMINAL_TIMEOUT_MS" => Some("10800000".into()),
            _ => None,
        });
        assert_eq!(stale, 1_000);
        assert_eq!(idle, 7_200_000);
        assert_eq!(terminal, 10_800_000);
        assert_eq!(
            configured_dispatch_thresholds(|_| None),
            (
                DEFAULT_DISPATCH_TIMEOUT_MS,
                DEFAULT_IDLE_WORKER_TIMEOUT_MS,
                DEFAULT_IDLE_TERMINAL_TIMEOUT_MS,
            )
        );
    }

    #[tokio::test]
    async fn worker_start_timeout_does_not_restate_a_stale_side_effect_snapshot() {
        use super::*;
        use axum::body::to_bytes;
        let operation = orchestration::WorkerStartOperation {
            operation_id: "timeout-operation".into(),
            phase: orchestration::WorkerStartPhase::Queued,
            task_id: "task-timeout".into(),
            run_id: "run-timeout".into(),
            agent: AgentKind::Claude,
            account_id: None,
            worktree_path: None,
            asset_id: None,
            session_id: None,
            dispatch_id: None,
            outcome: None,
            error: None,
            error_code: None,
            side_effect_state: orchestration::WorkerStartSideEffectState::None,
            side_effect_committed: Some(false),
            retry_after_ms: Some(100),
            created_at: 1,
            updated_at: 1,
        };
        let response = worker_start_timeout_response("timeout-operation", operation);
        assert_eq!(response.status(), StatusCode::GATEWAY_TIMEOUT);
        assert_eq!(
            response.headers()["location"],
            "/v1/workers/start-operations/timeout-operation"
        );
        let body: JsonValue =
            serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap()).unwrap();
        assert_eq!(body["sideEffectState"], "unknown");
        assert!(body["sideEffectCommitted"].is_null());
        assert_eq!(body["operation"]["sideEffectState"], "none");
        assert_eq!(body["operation"]["sideEffectCommitted"], false);
        assert_eq!(body["operation"]["updatedAt"], 1);
    }

    #[tokio::test]
    async fn queued_worker_start_can_be_queried_and_cancelled_without_a_session() {
        use super::*;
        use axum::body::{Body, to_bytes};
        use tower::ServiceExt;
        let root = tempfile::tempdir().unwrap();
        let database = Database::open(root.path().to_path_buf()).await.unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        for index in 0..128 {
            api.agents
                .create(CreateAgentSession {
                    agent: AgentKind::Claude,
                    title: format!("occupied {index}"),
                    workspace: root.path().to_string_lossy().into_owned(),
                    auto_approve: false,
                    approval_policy: None,
                    mode: None,
                    model: None,
                    effort: None,
                    agent_preset: None,
                    account_id: None,
                    resume: None,
                })
                .await
                .unwrap();
        }
        let task_id = database
            .call(|store| {
                let graph = store.create_run_graph(CreateRunGraph {
                    objective: "queued admission".into(),
                    coordinator_session_id: None,
                    operation_id: "queued-test-graph".into(),
                    nodes: ["async", "sync"]
                        .into_iter()
                        .map(|id| orchestration::GraphNodeInput {
                            client_id: id.into(),
                            title: id.into(),
                            spec: "work".into(),
                            skills: Vec::new(),
                            deps: Vec::new(),
                            parent_id: None,
                        })
                        .collect(),
                })?;
                Ok((graph.id_map["async"].clone(), graph.id_map["sync"].clone()))
            })
            .await
            .unwrap();
        let (async_task_id, sync_task_id) = task_id;
        let response = tokio::time::timeout(
            Duration::from_secs(1),
            api.router().oneshot(axum::http::Request::builder().method("POST").uri("/v1/workers/start")
                .header("authorization", format!("Bearer {}", "a".repeat(64))).header("content-type", "application/json").header("prefer", "respond-async")
                .body(Body::from(json!({"taskId":async_task_id,"operationId":"queued-test-start","agent":"claude","cwd":root.path(),"worktree":"none"}).to_string())).unwrap()),
        ).await.unwrap().unwrap();
        assert_eq!(response.status(), StatusCode::ACCEPTED);
        assert_eq!(
            response.headers()["location"],
            "/v1/workers/start-operations/queued-test-start"
        );
        let body: JsonValue =
            serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap()).unwrap();
        assert_eq!(body["operation"]["phase"], "queued");
        assert_eq!(body["sideEffectCommitted"], false);
        let unified = api
            .router()
            .oneshot(
                axum::http::Request::builder()
                    .uri("/v1/operations/queued-test-start")
                    .header("authorization", format!("Bearer {}", "a".repeat(64)))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(unified.status(), StatusCode::OK);
        let unified: JsonValue =
            serde_json::from_slice(&to_bytes(unified.into_body(), 65536).await.unwrap()).unwrap();
        assert_eq!(unified["operationId"], "queued-test-start");
        assert_eq!(unified["state"], "WAITING");
        assert!(unified["attemptId"].is_null());
        for method in ["GET", "DELETE"] {
            let response = api
                .router()
                .oneshot(
                    axum::http::Request::builder()
                        .method(method)
                        .uri("/v1/workers/start-operations/queued-test-start")
                        .header("authorization", format!("Bearer {}", "a".repeat(64)))
                        .body(Body::empty())
                        .unwrap(),
                )
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK);
            let body: JsonValue =
                serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap())
                    .unwrap();
            assert_eq!(
                body["phase"],
                if method == "GET" {
                    "queued"
                } else {
                    "cancelled"
                }
            );
            assert!(body["sessionId"].is_null());
        }
        let request = axum::http::Request::builder()
            .method("POST")
            .uri("/v1/workers/start")
            .header("authorization", format!("Bearer {}", "a".repeat(64)))
            .header("content-type", "application/json")
            .body(Body::from(
                json!({"taskId":sync_task_id,"operationId":"sync-test-start","agent":"claude","cwd":root.path(),"worktree":"none"}).to_string(),
            ))
            .unwrap();
        let router = api.router();
        let waiting = tokio::spawn(async move { router.oneshot(request).await.unwrap() });
        tokio::time::sleep(Duration::from_millis(1200)).await;
        assert!(!waiting.is_finished());
        let cancelled = api
            .router()
            .oneshot(
                axum::http::Request::builder()
                    .method("DELETE")
                    .uri("/v1/workers/start-operations/sync-test-start")
                    .header("authorization", format!("Bearer {}", "a".repeat(64)))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(cancelled.status(), StatusCode::OK);
        let response = waiting.await.unwrap();
        assert_eq!(response.status(), StatusCode::CONFLICT);
        let body: JsonValue =
            serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap()).unwrap();
        assert_eq!(body["code"], "cancelled");
        assert_eq!(body["operationId"], "sync-test-start");
        assert_eq!(api.agents.count(), 128);
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn health_remains_available_when_http_admission_is_full() {
        use super::*;
        use axum::body::{Body, to_bytes};
        use tower::ServiceExt;
        let root = tempfile::tempdir().unwrap();
        let database = Database::open(root.path().to_path_buf()).await.unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        let held = api.requests.clone().acquire_many_owned(128).await.unwrap();
        let diagnostic_held = api
            .diagnostics_requests
            .clone()
            .acquire_owned()
            .await
            .unwrap();
        let request = axum::http::Request::builder()
            .method("POST")
            .uri("/v1/workers/start")
            .header("authorization", format!("Bearer {}", "a".repeat(64)))
            .body(Body::empty())
            .unwrap();
        let response = api.router().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
        assert!(response.headers().contains_key("retry-after"));
        let body: JsonValue =
            serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap()).unwrap();
        assert_eq!(body["code"], "busy");
        assert_eq!(body["resource"], "http_requests");
        assert_eq!(body["operation"], "worker.start");
        assert_eq!(body["sideEffectCommitted"], false);
        assert!(body["retryAfterMs"].as_u64().unwrap() > 0);
        let request = axum::http::Request::builder()
            .uri("/v1/health")
            .header("authorization", format!("Bearer {}", "a".repeat(64)))
            .body(Body::empty())
            .unwrap();
        let response = tokio::time::timeout(Duration::from_secs(1), api.router().oneshot(request))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let body: JsonValue =
            serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap()).unwrap();
        assert_eq!(body["status"], "degraded");
        assert_eq!(body["control"]["startRejectionsRecent"], 1);
        assert!(
            !body["degradedReasons"]
                .as_array()
                .unwrap()
                .contains(&json!("db_queue_full_recent"))
        );
        let request = axum::http::Request::builder()
            .method("POST")
            .uri("/v1/workers/stop")
            .header("authorization", format!("Bearer {}", "a".repeat(64)))
            .header("content-type", "application/json")
            .body(Body::from(json!({"taskId":"missing-task"}).to_string()))
            .unwrap();
        let response = api.router().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        drop(held);
        drop(diagnostic_held);
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn health_distinguishes_read_pool_pressure_from_writer_pressure() {
        use super::*;
        let root = tempfile::tempdir().unwrap();
        let database = Database::open_with_options(
            root.path().to_path_buf(),
            None,
            crate::worker::DatabaseOptions {
                reader_threads: 1,
                read_queue_capacity: 1,
                read_waiter_capacity: 1,
                read_enqueue_timeout: Duration::from_millis(20),
                ..Default::default()
            },
        )
        .await
        .unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        let (release, blocked) = std::sync::mpsc::channel();
        let (entered, ready) = tokio::sync::oneshot::channel();
        let db = database.clone();
        let running = tokio::spawn(async move {
            db.read("test.read.block", move |_| {
                let _ = entered.send(());
                blocked.recv_timeout(Duration::from_secs(5)).unwrap();
                Ok(())
            })
            .await
        });
        ready.await.unwrap();
        let db = database.clone();
        let queued = tokio::spawn(async move { db.read("test.read.queued", |_| Ok(())).await });
        tokio::time::timeout(Duration::from_secs(1), async {
            while database.health().readers.queued == 0 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert!(
            matches!(database.read("test.read.rejected", |_| Ok(())).await, Err(Error::Backpressure(pressure)) if pressure.resource == "database.read_queue")
        );
        let health = tokio::time::timeout(Duration::from_secs(1), runtime_health(&api))
            .await
            .unwrap()
            .unwrap();
        assert!(health.database.alive);
        assert!(!health.database.degraded);
        assert!(health.database.readers.alive);
        assert!(health.database.readers.degraded);
        assert_eq!(health.database.readers.reader_count, 1);
        assert_eq!(health.database.readers.inflight, 1);
        assert_eq!(health.database.readers.queued, 1);
        assert_eq!(health.database.metrics.readers.rejected_total, 1);
        assert_eq!(health.database.metrics.database_rejected_total, 0);
        assert_eq!(
            health
                .database
                .metrics
                .rejected_by_resource
                .get("database.read_queue"),
            Some(&1)
        );
        assert_eq!(health.status, RuntimeHealthStatus::Degraded);
        assert!(health.degraded_reasons.contains(&"db_read_backlog".into()));
        release.send(()).unwrap();
        running.await.unwrap().unwrap();
        queued.await.unwrap().unwrap();
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn health_reports_sustained_database_pressure_without_waiting_for_database() {
        use super::*;
        let root = tempfile::tempdir().unwrap();
        let database = Database::open_with_options(
            root.path().to_path_buf(),
            None,
            crate::worker::DatabaseOptions {
                degraded_queue_depth: 1,
                recovered_queue_depth: 0,
                overload_duration: Duration::from_millis(10),
                ..Default::default()
            },
        )
        .await
        .unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        let (release, wait) = std::sync::mpsc::channel();
        let (started, ready) = tokio::sync::oneshot::channel();
        let db = database.clone();
        let task = tokio::spawn(async move {
            db.call_background("event.append", move |_| {
                let _ = started.send(());
                wait.recv_timeout(Duration::from_secs(3)).unwrap();
                Ok(())
            })
            .await
        });
        ready.await.unwrap();
        tokio::time::sleep(Duration::from_millis(20)).await;
        let sample = tokio::time::timeout(Duration::from_millis(500), runtime_health(&api))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(sample.status, RuntimeHealthStatus::Degraded);
        assert!(
            sample
                .degraded_reasons
                .contains(&"db_backlog_sustained".into())
        );
        assert_eq!(sample.database.inflight, 1);
        release.send(()).unwrap();
        task.await.unwrap().unwrap();
        database.call(|_| Ok(())).await.unwrap();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
        loop {
            let sample = runtime_health(&api).await.unwrap();
            if !sample.database.degraded {
                break;
            }
            assert!(
                tokio::time::Instant::now() < deadline,
                "database degraded flag remained set after backlog drained"
            );
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn health_reports_agent_runtime_failed_as_degraded_reason() {
        use super::*;
        let root = tempfile::tempdir().unwrap();
        let database = Database::open(root.path().to_path_buf()).await.unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());

        api.agents.mark_failed_for_test();
        let health = runtime_health(&api).await.unwrap();

        assert_eq!(health.status, RuntimeHealthStatus::Degraded);
        assert!(
            health
                .degraded_reasons
                .contains(&"agent_runtime_failed".into())
        );
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn healthy_plugin_process_exposes_control_plane_degradation() {
        use super::*;
        let root = tempfile::tempdir().unwrap();
        let database = Database::open(root.path().to_path_buf()).await.unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        database.record_rejection("worker.start", "agent_sessions");
        database.record_recent_error(
            "worker.start",
            "agent_sessions",
            "agent sessions are at capacity",
        );
        let health = runtime_health(&api).await.unwrap();
        let mut service: PluginServiceView = serde_json::from_value(json!({
            "pluginId":"example", "serviceId":"crawler", "mode":"manual", "status":"running", "pid":123,
            "updatedAt":0, "health":"healthy", "restartCount":0, "configKey":"test", "configured":true,
            "logFiles":{"stdout":"/tmp/stdout","stderr":"/tmp/stderr"}
        })).unwrap();
        annotate_service_health(&mut service, &health);
        assert_eq!(service.health, crate::plugins::PluginServiceHealth::Healthy);
        assert_eq!(service.runtime_health, RuntimeHealthStatus::Degraded);
        assert!(
            service
                .degraded_reasons
                .contains(&"start_rejections_recent".into())
        );
        assert!(!service.recent_errors.is_empty());
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn saturated_account_requests_fail_fast_instead_of_waiting_on_the_outer_permit() {
        use super::*;
        let root = tempfile::tempdir().unwrap();
        let database = crate::worker::Database::open(root.path().to_path_buf())
            .await
            .unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        let count = api.requests.available_permits() as u32;
        let held = api
            .requests
            .clone()
            .acquire_many_owned(count)
            .await
            .unwrap();
        let response = tokio::time::timeout(
            Duration::from_millis(100),
            accounts_route(
                State(api.clone()),
                Ok(Json(
                    json!({"type":"agent.accounts.list","requestId":"saturated"}),
                )),
            ),
        )
        .await
        .unwrap();
        assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
        drop(held);
        database.shutdown().await.unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn remote_session_signals_route_pty_interrupt_and_close_to_the_terminal() {
        use super::*;
        let root = tempfile::tempdir().unwrap();
        let database = crate::worker::Database::open(root.path().to_path_buf())
            .await
            .unwrap();
        let api = Api::new(database.clone(), Token::parse("a".repeat(64)).unwrap());
        let input=serde_json::from_value(json!({"title":"remote-control","workspace":root.path(),"size":{"cols":80,"rows":24},"agent":"custom","command":"trap 'printf INTERRUPTED' INT; printf READY; while :; do sleep 0.1; done"})).unwrap();
        let head = api.terminals.create(input).await.unwrap();
        async fn wait_text(api: &Api, id: &str, marker: &str) {
            tokio::time::timeout(Duration::from_secs(5), async {
                let mut cursor = 0;
                let mut bytes = Vec::new();
                loop {
                    let page = api
                        .terminals
                        .read(
                            id.to_owned(),
                            TerminalQuery {
                                after_seq: Some(cursor),
                                wait_ms: Some(100),
                            },
                        )
                        .await
                        .unwrap();
                    cursor = page.next_seq;
                    for event in page.events {
                        if let TerminalEvent::Output { data_b64 } = event {
                            bytes.extend(BASE64_STANDARD.decode(data_b64).unwrap());
                        }
                    }
                    if String::from_utf8_lossy(&bytes).contains(marker) {
                        break;
                    }
                }
            })
            .await
            .unwrap();
        }
        wait_text(&api, &head.id, "READY").await;
        signal_session(&api, &head.id, false).await.unwrap();
        wait_text(&api, &head.id, "INTERRUPTED").await;
        signal_session(&api, &head.id, true).await.unwrap();
        api.terminals.shutdown().await.unwrap();
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn cancelled_account_probe_releases_its_inflight_lease() {
        let testing =
            std::sync::Arc::new(tokio::sync::Mutex::new(std::collections::HashSet::from([
                "probe".to_owned(),
            ])));
        let (ready, started) = tokio::sync::oneshot::channel();
        let entries = testing.clone();
        let task = tokio::spawn(async move {
            let _lease = super::ApiTestLease {
                account: "probe".into(),
                testing: entries,
                released: false,
            };
            ready.send(()).unwrap();
            std::future::pending::<()>().await;
        });
        started.await.unwrap();
        task.abort();
        let _ = task.await;
        tokio::time::timeout(std::time::Duration::from_secs(1), async {
            while testing.lock().await.contains("probe") {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        testing.lock().await.insert("probe".into());
        super::ApiTestLease {
            account: "probe".into(),
            testing: testing.clone(),
            released: false,
        }
        .release()
        .await;
        testing.lock().await.insert("probe".into());
        tokio::task::yield_now().await;
        assert!(
            testing.lock().await.contains("probe"),
            "completed lease must not release a newer probe"
        );
    }

    use super::*;

    #[tokio::test]
    async fn projection_cache_invalidates_on_session_change() {
        let dir = tempfile::TempDir::new().unwrap();
        let database = Database::open(dir.path().into()).await.unwrap();
        let mut api = Api::new(
            database.clone(),
            Token::parse("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef".into())
                .unwrap(),
        );
        api.schedules = Schedules::with_directory(dir.path().join("schedules"), api.agents.clone());
        let head = database
            .call(|store| {
                store.create_session(CreateSession {
                    agent: AgentKind::Claude,
                    kind: SessionKind::Structured,
                    title: "before".into(),
                    workspace: "/synthetic".into(),
                })
            })
            .await
            .unwrap();
        api.write_status_projection(7000, None, "token".into())
            .await
            .unwrap();
        api.write_status_projection(7000, None, "token".into())
            .await
            .unwrap();
        let id = head.id.clone();
        database
            .call(move |store| {
                store.update_session(
                    &id,
                    UpdateSession {
                        revision: head.revision,
                        title: Some("after".into()),
                        lifecycle: None,
                        status: None,
                    },
                )
            })
            .await
            .unwrap();
        api.write_status_projection(7000, None, "token".into())
            .await
            .unwrap();
        let value: serde_json::Value =
            serde_json::from_slice(&std::fs::read(dir.path().join("status.json")).unwrap())
                .unwrap();
        assert_eq!(value["sessions"][0]["title"], "after");
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn projection_writes_what_changed_and_nothing_else() {
        let dir = tempfile::TempDir::new().unwrap();
        let database = Database::open(dir.path().into()).await.unwrap();
        let mut api = Api::new(
            database.clone(),
            Token::parse("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef".into())
                .unwrap(),
        );
        api.schedules = Schedules::with_directory(dir.path().join("schedules"), api.agents.clone());
        let (stop, stopping) = watch::channel(false);
        let worker = api.clone();
        let task = tokio::spawn(async move {
            worker
                .run_status_projection(7000, None, "token".into(), stopping)
                .await;
        });
        let path = dir.path().join("status.json");
        tokio::time::timeout(Duration::from_secs(3), async {
            while !path.exists() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        let mut times = std::collections::HashSet::new();
        let started = tokio::time::Instant::now();
        for _ in 0..40 {
            api.publish();
            tokio::time::sleep(Duration::from_millis(5)).await;
            let status: serde_json::Value =
                serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
            times.insert(status["builtAt"].as_i64().unwrap());
        }
        // Nothing changed, so the file was written once, whatever was announced
        // and however many seconds passed.
        let _ = started;
        tokio::time::sleep(Duration::from_millis(1100)).await;
        let status: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        times.insert(status["builtAt"].as_i64().unwrap());
        assert_eq!(times.len(), 1, "an unchanged status was written again");
        // A change is there within the time that bursts are gathered.
        database
            .call(|store| {
                store.create_session(CreateSession {
                    agent: AgentKind::Claude,
                    kind: SessionKind::Structured,
                    title: "new".into(),
                    workspace: "/synthetic".into(),
                })
            })
            .await
            .unwrap();
        api.publish();
        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                let status: serde_json::Value =
                    serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
                if status["sessions"][0]["title"] == "new" {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        stop.send(true).unwrap();
        task.await.unwrap();
        database.shutdown().await.unwrap();
    }

    #[test]
    fn worker_start_runtime_failures_are_not_mislabeled_as_database_failures() {
        let body = worker_start_error(Error::Closed).public();
        assert_eq!(body.code, "worker_runtime_unavailable");
        assert!(!body.message.contains("database worker"));
    }

    #[test]
    fn terminal_page_output_reencodes_each_event() {
        let page = TerminalPage {
            instance_start_seq: Some(0),
            initial_size: TerminalSize { cols: 80, rows: 24 },
            base_seq: 0,
            next_seq: 2,
            latest_seq: 2,
            floor_seq: 0,
            events: vec![
                TerminalEvent::Output {
                    data_b64: BASE64_STANDARD.encode(b"a"),
                },
                TerminalEvent::Resize {
                    size: TerminalSize {
                        cols: 100,
                        rows: 30,
                    },
                },
                TerminalEvent::Output {
                    data_b64: BASE64_STANDARD.encode(b"bc"),
                },
            ],
            resync_required: false,
            exited: false,
            exit_code: None,
        };
        let encoded = terminal_page_output_b64(&page).unwrap();
        assert_eq!(BASE64_STANDARD.decode(encoded).unwrap(), b"abc");
    }

    #[test]
    fn terminal_page_output_rejects_invalid_event_data() {
        let page = TerminalPage {
            instance_start_seq: Some(0),
            initial_size: TerminalSize { cols: 80, rows: 24 },
            base_seq: 0,
            next_seq: 1,
            latest_seq: 1,
            floor_seq: 0,
            events: vec![TerminalEvent::Output {
                data_b64: "not base64".into(),
            }],
            resync_required: false,
            exited: false,
            exit_code: None,
        };
        assert!(terminal_page_output_b64(&page).is_err());
    }

    #[test]
    fn small_echo_and_bulk_wait_only_for_the_same_pane() {
        let mut pane = RemotePtyAttachment::watching(0, true);
        let mut other = RemotePtyAttachment::watching(0, true);
        pane.sent(1, true);
        assert!(other.select_lane(true));
        assert!(!pane.select_lane(true));
        assert!(!pane.can_send());
        pane.snapshot_barrier = 5;
        pane.acknowledge_frame(1, 4);
        assert!(!pane.can_send());
        pane.acknowledge_frame(1, 5);
        assert!(pane.can_send());
        assert!(pane.select_lane(true));
        pane.sent(2, true);
        assert!(pane.select_lane(true));
        assert!(!pane.select_lane(false));
        pane.acknowledge(2);
        assert!(pane.select_lane(false));
    }

    #[test]
    fn remote_terminal_schedules_input_first_and_sleeps_on_empty_probes() {
        let now = Instant::now();
        let mut panes = (0..2 * REMOTE_PTY_READ_LIMIT)
            .map(|n| (n.to_string(), RemotePtyAttachment::watching(1, true)))
            .collect::<HashMap<_, _>>();
        panes.get_mut("0").unwrap().watch_echo();
        let (sid, next) = RemoteWsState::next_terminal_read(&mut panes).unwrap();
        assert_eq!(sid, "0");
        next.interactive = false;
        next.last_read = Some(now);
        // Even if every single pane always has another page, all get a turn.
        let mut seen = HashSet::new();
        for _ in 1..panes.len() {
            let (sid, next) = RemoteWsState::next_terminal_read(&mut panes).unwrap();
            assert!(seen.insert(sid.clone()) && sid != "0");
            next.last_read = Some(now);
        }
        let att = panes.get_mut("0").unwrap();
        att.pending = false;
        att.empty_page(false);
        assert!(!att.pending);
        att.wait_ms = 2000;
        att.last_read = Some(now - Duration::from_secs(3));
        att.empty_page(true);
        assert!(!att.pending);
        att.empty_page(false);
        assert!(att.pending);
    }

    #[test]
    fn remote_terminal_resume_requires_contiguous_short_tail_in_same_instance() {
        let mut tail = TerminalPage {
            instance_start_seq: Some(5),
            initial_size: TerminalSize { cols: 80, rows: 24 },
            base_seq: 8,
            next_seq: 8,
            latest_seq: 8,
            floor_seq: 7,
            events: vec![],
            resync_required: false,
            exited: false,
            exit_code: None,
        };
        assert!(can_resume_terminal(&tail, 8));
        assert!(!can_resume_terminal(&tail, 7));
        tail.events.push(TerminalEvent::Resize {
            size: TerminalSize { cols: 40, rows: 20 },
        });
        tail.next_seq = 9;
        assert!(!can_resume_terminal(&tail, 8));
        tail.latest_seq = 10;
        assert!(!can_resume_terminal(&tail, 8));
        tail.latest_seq = 9;
        assert!(can_resume_terminal(&tail, 8));
        tail.resync_required = true;
        assert!(!can_resume_terminal(&tail, 8));
        tail.resync_required = false;
        tail.instance_start_seq = Some(8);
        assert!(!can_resume_terminal(&tail, 8));
        tail.instance_start_seq = None;
        assert!(!can_resume_terminal(&tail, 8));
    }

    #[tokio::test]
    async fn remote_terminal_ignores_completed_read_after_reattach() {
        let mut state = RemoteWsState::default();
        let mut prior = RemotePtyAttachment::watching(4, true);
        prior.reading = Some(
            state
                .pty_reads
                .spawn(async { ("pty".into(), Err(Error::Closed)) }),
        );
        state.pty_attachments.insert("pty".into(), prior);
        let (old, _) = state.pty_reads.join_next_with_id().await.unwrap().unwrap();
        let mut fresh = RemotePtyAttachment::watching(6, true);
        fresh.reading = Some(state.pty_reads.spawn(std::future::pending()));
        state.pty_attachments.insert("pty".into(), fresh);
        assert!(!state.finish_terminal_read("pty", old));
        assert_eq!(state.pty_attachments["pty"].last_sent_seq, 6);
        state.pty_attachments.remove("pty");
        assert!(
            state
                .pty_reads
                .join_next()
                .await
                .unwrap()
                .unwrap_err()
                .is_cancelled()
        );
    }

    #[test]
    fn compact_output_only_uses_smaller_lossless_utf8() {
        let line = "中文 e\u{301} 🦀\r\n".repeat(16);
        assert_eq!(compact_text(line.as_bytes(), true), Some(line.as_str()));
        assert!(compact_text(line.as_bytes(), false).is_none());
        assert!(compact_text(&[27; 256], true).is_none());
        assert!(compact_text(&[b'a'; 4], true).is_none());
        let mut split = line.into_bytes();
        split.push(0xe2);
        assert!(compact_text(&split, true).is_none());
    }

    #[test]
    fn remote_terminal_credit_tracks_rendered_pages_and_collapses_lag() {
        let mut a = RemotePtyAttachment::watching(0, true);
        for n in 0..REMOTE_PTY_PAGE_CREDIT {
            assert!(a.can_send());
            a.sent(n as i64, true);
        }
        assert!(!a.can_send());
        a.acknowledge(99);
        assert!(!a.can_send());
        a.acknowledge(1);
        a.acknowledge(0);
        assert_eq!(a.last_ack_seq, 1);
        assert_eq!(a.outstanding.len(), 2);
        assert!(a.can_send() && a.should_collapse(1000));
        a.draining = true;
        a.acknowledge(2);
        assert!(!a.can_send());
        a.acknowledge(3);
        assert!(a.can_send());
        a.collapse_after = 1000;
        assert!(!a.should_collapse(1000));
        a.collapse_after = 0;
        let mut archived = RemotePtyAttachment::watching(0, true);
        archived.replay_until = 900;
        archived.sent(400, true);
        assert!(!archived.should_collapse(900));
        archived.acknowledge(400);
        archived.sent(900, false);
        assert!(archived.should_collapse(1300));
        a.replay_until = 1000;
        assert!(!a.should_collapse(1000));
    }

    #[test]
    fn remote_failure_identifies_only_the_failed_request() {
        let failure = RemoteRequest::from_message(&json!({
            "type":"chat.send","sid":"second","requestId":"r","text":"private","attachments":[1],
        }))
        .failure(&Error::NotFound);
        assert_eq!(failure["requestType"], "chat.send");
        assert_eq!(failure["sid"], "second");
        assert_eq!(failure["requestId"], "r");
        assert!(failure.get("text").is_none() && failure.get("attachments").is_none());
    }

    #[test]
    fn resolved_prompts_replay_decisions_without_answers_or_guesses() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let questions = json!([{"id":"q1","header":"Plan","question":"Continue?",
            "options":[], "multiSelect":false, "allowOther":true}]);
        for decision in [Some(true), Some(false), None] {
            let sid = store
                .create_session(CreateSession {
                    agent: AgentKind::Codex,
                    kind: SessionKind::Structured,
                    title: "Prompts".into(),
                    workspace: "/synthetic".into(),
                })
                .unwrap()
                .id;
            for (id, body, text) in [
                (
                    "p",
                    json!({"kind":"permission_request","requestId":"p","tool":"Bash","resolved":false}),
                    "ls",
                ),
                (
                    "q",
                    json!({"kind":"question","requestId":"q","questions":questions,"resolved":false}),
                    "",
                ),
            ] {
                store
                    .write_timeline(
                        &sid,
                        TimelineWrite {
                            id: id.into(),
                            turn_id: "turn1".into(),
                            expected_revision: 0,
                            body: serde_json::from_value(body).unwrap(),
                            text: text.into(),
                            replace: false,
                            subagent_id: None,
                        },
                    )
                    .unwrap();
            }
            if let Some(allowed) = decision {
                store.resolve_agent_permission(&sid, "p", allowed).unwrap();
                store.resolve_agent_question(&sid, "q", !allowed).unwrap();
            } else {
                assert_eq!(store.resolve_all_agent_requests(&sid).unwrap(), 2);
            }
            let replay = |id| {
                let record = store.timeline_record(&sid, id).unwrap();
                let chat =
                    crate::timeline::timeline_chat_event(&record, &|_| Ok(String::new())).unwrap();
                let remote = timeline_record_events(&store, &sid, &record).pop().unwrap();
                assert_eq!(remote["reqId"], id);
                assert_eq!(chat["resolved"], true);
                (remote, chat)
            };
            let (permission, chat) = replay("p");
            assert_eq!(permission["kind"], "permission.resolved");
            assert_eq!(permission["action"], "Bash");
            assert_eq!(permission["summary"], "ls");
            assert_eq!(
                permission.get("reply").and_then(JsonValue::as_str),
                decision.map(|allowed| if allowed { "once" } else { "reject" })
            );
            assert_eq!(chat.get("allowed"), decision.map(JsonValue::Bool).as_ref());
            let (question, chat) = replay("q");
            assert_eq!(question["kind"], "question.resolved");
            assert_eq!(question["questions"], questions);
            assert_eq!(question["answers"], json!([]));
            let cancelled = decision.map(|allowed| JsonValue::Bool(!allowed));
            assert_eq!(question.get("cancelled"), cancelled.as_ref());
            assert_eq!(chat.get("cancelled"), cancelled.as_ref());
        }
    }

    #[tokio::test]
    async fn remote_timeline_sync_streams_in_place_updates_and_bounds_snapshots() {
        let dir = tempfile::TempDir::new().unwrap();
        let database = Database::open(dir.path().into()).await.unwrap();
        let mut api = Api::new(
            database.clone(),
            Token::parse("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef".into())
                .unwrap(),
        );
        api.schedules = Schedules::with_directory(dir.path().join("schedules"), api.agents.clone());

        let head = database
            .call(|store| {
                store.create_session(CreateSession {
                    agent: AgentKind::Codex,
                    kind: SessionKind::Structured,
                    title: "Mobile WS".into(),
                    workspace: "/synthetic".into(),
                })
            })
            .await
            .unwrap();
        let sid = head.id.clone();

        // Seed 450 records to verify initial snapshot is bounded to REMOTE_SNAPSHOT_RECORD_LIMIT (400).
        let seed_sid = sid.clone();
        database
            .call(move |store| {
                for idx in 0..450 {
                    store.write_timeline(
                        &seed_sid,
                        TimelineWrite {
                            id: format!("hist-{idx:04}"),
                            turn_id: "turn-0".into(),
                            expected_revision: 0,
                            body: TimelineBody::Message {
                                role: MessageRole::User,
                                final_answer: false,
                                attachments: Vec::new(),
                            },
                            text: format!("msg {idx}"),
                            replace: false,
                            subagent_id: None,
                        },
                    )?;
                }
                Ok(())
            })
            .await
            .unwrap();

        let (snap_seq, snap_events, started_tools) =
            load_remote_timeline_snapshot(&api, &sid).await.unwrap();
        assert_eq!(
            snap_events.len(),
            crate::timeline::REMOTE_SNAPSHOT_RECORD_LIMIT
        );
        let orch_stamp_before = remote_orchestration_stamp(&api).await.unwrap();

        // Write a streaming assistant message and a running tool, then update both in-place.
        let write_sid = sid.clone();
        database
            .call(move |store| {
                store.write_timeline(
                    &write_sid,
                    TimelineWrite {
                        id: "stream-msg".into(),
                        turn_id: "turn-1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::Assistant,
                            final_answer: false,
                            attachments: Vec::new(),
                        },
                        text: "Hel".into(),
                        replace: true,
                        subagent_id: None,
                    },
                )?;
                store.write_timeline(
                    &write_sid,
                    TimelineWrite {
                        id: "run-tool".into(),
                        turn_id: "turn-1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Tool {
                            name: "bash".into(),
                            state: ToolState::Running,
                            summary: "ls".into(),
                            diff: None,
                            has_more: false,
                        },
                        text: String::new(),
                        replace: false,
                        subagent_id: None,
                    },
                )?;
                Ok(())
            })
            .await
            .unwrap();

        let (seq_after_start, resync, batches, started_tools) =
            load_remote_timeline_updates(&api, &sid, snap_seq, started_tools)
                .await
                .unwrap();
        assert!(!resync);
        let (ev_seq_1, framed_1) = assign_remote_event_seqs(snap_seq, batches);
        assert_eq!(ev_seq_1, seq_after_start);
        assert_eq!(framed_1.len(), 2);
        assert_eq!(framed_1[0].1["kind"], "text.delta");
        assert_eq!(framed_1[0].1["delta"], "Hel");
        assert_eq!(framed_1[1].1["kind"], "tool.start");

        // Update both records in-place at their existing `position`!
        let update_sid = sid.clone();
        database
            .call(move |store| {
                store.write_timeline(
                    &update_sid,
                    TimelineWrite {
                        id: "stream-msg".into(),
                        turn_id: "turn-1".into(),
                        expected_revision: 1,
                        body: TimelineBody::Message {
                            role: MessageRole::Assistant,
                            final_answer: true,
                            attachments: Vec::new(),
                        },
                        text: "Hello mobile!".into(),
                        replace: true,
                        subagent_id: None,
                    },
                )?;
                store.write_timeline(
                    &update_sid,
                    TimelineWrite {
                        id: "run-tool".into(),
                        turn_id: "turn-1".into(),
                        expected_revision: 1,
                        body: TimelineBody::Tool {
                            name: "bash".into(),
                            state: ToolState::Success,
                            summary: "ls".into(),
                            diff: None,
                            has_more: false,
                        },
                        text: "README.md\n".into(),
                        replace: true,
                        subagent_id: None,
                    },
                )?;
                Ok(())
            })
            .await
            .unwrap();

        let (seq_after_done, resync_2, batches_2, _) =
            load_remote_timeline_updates(&api, &sid, seq_after_start, started_tools)
                .await
                .unwrap();
        assert!(!resync_2);
        let (ev_seq_2, framed_2) = assign_remote_event_seqs(ev_seq_1, batches_2);
        assert_eq!(ev_seq_2, seq_after_done);
        assert_eq!(framed_2.len(), 2);
        assert_eq!(framed_2[0].1["kind"], "text.delta");
        assert_eq!(framed_2[0].1["delta"], "Hello mobile!");
        assert_eq!(framed_2[1].1["kind"], "tool.end");
        assert_eq!(framed_2[1].1["state"], "success");

        // Orchestration stamp must NOT have changed during chat streaming!
        assert_eq!(
            remote_orchestration_stamp(&api).await.unwrap(),
            orch_stamp_before
        );
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn events_long_poll_wakes_immediately_on_matching_scope_and_times_out_when_idle() {
        let dir = tempfile::TempDir::new().unwrap();
        let database = Database::open(dir.path().into()).await.unwrap();
        let raw_token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        let mut api = Api::new(database.clone(), Token::parse(raw_token.into()).unwrap());
        api.schedules = Schedules::with_directory(dir.path().join("schedules"), api.agents.clone());

        let head = database
            .call(|store| {
                store.create_session(CreateSession {
                    agent: AgentKind::Codex,
                    kind: SessionKind::Structured,
                    title: "Initial".into(),
                    workspace: "/synthetic".into(),
                })
            })
            .await
            .unwrap();
        api.publish();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let router = api.router();
        let server = tokio::spawn(async move {
            let _ = axum::serve(listener, router).await;
        });

        let client = reqwest::Client::builder().no_proxy().build().unwrap();

        // 1. Immediate return when events already exist after cursor 0.
        let initial_started = std::time::Instant::now();
        let initial_page: EventPage = client
            .get(format!(
                "http://{addr}/v1/events?scope=sessions&afterSeq=0&waitMs=5000"
            ))
            .bearer_auth(raw_token)
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        assert!(!initial_page.items.is_empty());
        assert!(initial_started.elapsed() < Duration::from_millis(500));
        let cursor = initial_page.latest_seq;

        // 2. Long-poll wakes within milliseconds when a matching scope event arrives
        //    (and ignores unrelated scope publishes beforehand).
        let publish_api = api.clone();
        let publish_db = database.clone();
        let session_id = head.id.clone();
        let publisher = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(40)).await;
            let timeline_sid = session_id.clone();
            publish_db
                .call(move |store| {
                    store.write_timeline(
                        &timeline_sid,
                        TimelineWrite {
                            id: "unrelated-msg".into(),
                            turn_id: "turn-1".into(),
                            expected_revision: 0,
                            body: TimelineBody::Message {
                                role: MessageRole::User,
                                final_answer: false,
                                attachments: Vec::new(),
                            },
                            text: "different scope".into(),
                            replace: false,
                            subagent_id: None,
                        },
                    )?;
                    Ok(())
                })
                .await
                .unwrap();
            publish_api.publish();

            tokio::time::sleep(Duration::from_millis(40)).await;
            publish_db
                .call(|store| {
                    store.create_session(CreateSession {
                        agent: AgentKind::Codex,
                        kind: SessionKind::Structured,
                        title: "Second".into(),
                        workspace: "/synthetic".into(),
                    })
                })
                .await
                .unwrap();
            publish_api.publish();
        });

        let wake_started = std::time::Instant::now();
        let woken_page: EventPage = client
            .get(format!(
                "http://{addr}/v1/events?scope=sessions&afterSeq={cursor}&waitMs=5000"
            ))
            .bearer_auth(raw_token)
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        let wake_elapsed = wake_started.elapsed();
        publisher.await.unwrap();
        assert_eq!(woken_page.items.len(), 1);
        assert!(
            wake_elapsed >= Duration::from_millis(65)
                && wake_elapsed < Duration::from_millis(1_000),
            "expected wakeup right after matching event (~80ms), got {wake_elapsed:?}"
        );

        // 3. Returns empty page cleanly after timeout when idle.
        let idle_cursor = woken_page.latest_seq;
        let idle_started = std::time::Instant::now();
        let idle_page: EventPage = client
            .get(format!(
                "http://{addr}/v1/events?scope=sessions&afterSeq={idle_cursor}&waitMs=120"
            ))
            .bearer_auth(raw_token)
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        let idle_elapsed = idle_started.elapsed();
        assert!(idle_page.items.is_empty());
        assert!(
            idle_elapsed >= Duration::from_millis(100)
                && idle_elapsed < Duration::from_millis(1_500),
            "expected ~120ms idle wait, got {idle_elapsed:?}"
        );

        let _ = api.stopping.send(true);
        server.abort();
        database.shutdown().await.unwrap();
    }
}

#[cfg(test)]
mod reliability_header_tests {
    use super::*;

    #[test]
    fn header_and_body_id_must_agree() {
        let mut headers = HeaderMap::new();
        headers.insert("idempotency-key", "op-one".parse().unwrap());
        let mut operation = Some("op-two".into());
        assert!(matches!(
            reconcile_idempotency_key(&headers, &mut operation),
            Err(Error::Conflict)
        ));
        assert_eq!(operation.as_deref(), Some("op-two"));
        operation = None;
        reconcile_idempotency_key(&headers, &mut operation).unwrap();
        assert_eq!(operation.as_deref(), Some("op-one"));
        reconcile_idempotency_key(&headers, &mut operation).unwrap();
        headers.append("idempotency-key", "op-one".parse().unwrap());
        assert!(reconcile_idempotency_key(&headers, &mut operation).is_err());
    }

    #[test]
    fn caller_bot_action_scoping_enforces_cross_bot_isolation() {
        use crate::bots::BotAction;
        assert!(caller_bot_action_allowed(&BotAction::List, "bot-sub-1"));
        assert!(caller_bot_action_allowed(
            &BotAction::MemoryList {
                bot_id: "bot-sub-1".into()
            },
            "bot-sub-1"
        ));
        assert!(!caller_bot_action_allowed(
            &BotAction::MemoryList {
                bot_id: "bot-other".into()
            },
            "bot-sub-1"
        ));
        assert!(!caller_bot_action_allowed(
            &BotAction::ThreadDispatch {
                bot_id: "bot-other".into(),
                task: "run".into(),
                thread_id: None,
                title: None,
            },
            "bot-sub-1"
        ));
        assert!(!caller_bot_action_allowed(
            &BotAction::FeishuTest {
                bot_id: None,
                domain: crate::bots::FeishuDomain::Feishu,
                app_id: "cli_x".into(),
                app_secret: None,
            },
            "bot-sub-1"
        ));

        assert!(is_read_only_bot_action(&BotAction::List));
        assert!(is_read_only_bot_action(&BotAction::MemoryList {
            bot_id: "bot-sub-1".into()
        }));
        assert!(!is_read_only_bot_action(&BotAction::TaskRunNow {
            bot_id: "bot-sub-1".into(),
            task_id: "t-1".into(),
        }));
    }
}

#[cfg(test)]
mod swarm_http_tests {
    use super::*;
    use axum::body::{Body, to_bytes};
    use axum::http::Request;
    use tower::ServiceExt;

    #[tokio::test]
    async fn swarm_http_routes_and_capability_work_end_to_end() {
        let dir = tempfile::tempdir().unwrap();
        let workspace = dir.path().join("ws");
        std::fs::create_dir_all(&workspace).unwrap();
        let database = Database::open(dir.path().to_path_buf()).await.unwrap();
        let token = Token::generate();
        let api = Api::new(database.clone(), token.clone());
        let app = api.router();
        let auth = format!("Bearer {}", token.value());

        // Capability advertised in /v1/health
        let health_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/health")
                    .header("authorization", &auth)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(health_resp.status(), StatusCode::OK);
        let health_bytes = to_bytes(health_resp.into_body(), 1024 * 1024)
            .await
            .unwrap();
        let health_json: JsonValue = serde_json::from_slice(&health_bytes).unwrap();
        assert!(
            health_json["capabilities"]
                .as_array()
                .unwrap()
                .iter()
                .any(|c| c == "swarm.v1"),
            "expected swarm.v1 capability in {:?}",
            health_json["capabilities"]
        );
        assert!(
            remote_host_info(remote_crypto::PROTOCOL_VERSION)["capabilities"]
                .as_array()
                .unwrap()
                .iter()
                .any(|c| c == "swarm.v1")
        );

        // Create swarm via POST /v1/swarms
        let create_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/v1/swarms")
                    .header("authorization", &auth)
                    .header("content-type", "application/json")
                    .body(Body::from(
                        json!({
                            "kind": "create",
                            "title": "HTTP Swarm",
                            "goal": "Verify HTTP routes",
                            "workspace": workspace.to_string_lossy(),
                            "agent": "codex"
                        })
                        .to_string(),
                    ))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(create_resp.status(), StatusCode::OK);
        let create_bytes = to_bytes(create_resp.into_body(), 1024 * 1024)
            .await
            .unwrap();
        let create_json: JsonValue = serde_json::from_slice(&create_bytes).unwrap();
        assert_eq!(create_json["ok"], true);
        let swarm_id = create_json["swarm"]["swarm"]["id"]
            .as_str()
            .unwrap()
            .to_owned();

        // GET /v1/swarms
        let list_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/swarms")
                    .header("authorization", &auth)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(list_resp.status(), StatusCode::OK);
        let list_bytes = to_bytes(list_resp.into_body(), 1024 * 1024).await.unwrap();
        let list_json: JsonValue = serde_json::from_slice(&list_bytes).unwrap();
        assert_eq!(list_json["swarms"].as_array().unwrap().len(), 1);

        // Post & GET /v1/swarms/{id}?sinceSeq=1
        let post_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/v1/swarms")
                    .header("authorization", &auth)
                    .header("content-type", "application/json")
                    .body(Body::from(
                        json!({
                            "kind": "post",
                            "swarmId": swarm_id,
                            "author": "user",
                            "text": "@coordinator hello\nScreenshot: /tmp/s.png | Shot"
                        })
                        .to_string(),
                    ))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(post_resp.status(), StatusCode::OK);

        let get_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/v1/swarms/{swarm_id}?sinceSeq=1"))
                    .header("authorization", &auth)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(get_resp.status(), StatusCode::OK);
        let get_bytes = to_bytes(get_resp.into_body(), 1024 * 1024).await.unwrap();
        let get_json: JsonValue = serde_json::from_slice(&get_bytes).unwrap();
        assert_eq!(get_json["swarm"]["posts"].as_array().unwrap().len(), 1);
        assert_eq!(
            get_json["swarm"]["screenshots"].as_array().unwrap().len(),
            1
        );

        let _ = api.stopping.send(true);
        let _ = api.agents.shutdown().await;
        database.shutdown().await.unwrap();
    }
}
