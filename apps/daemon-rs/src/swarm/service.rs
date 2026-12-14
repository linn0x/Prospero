use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::{Mutex, watch};

use crate::accounts::{AccountStatus, NATIVE_AGY_ID, NATIVE_CLAUDE_ID, NATIVE_PI_ID, list_accounts};
use crate::agent::{Agents, CreateAgentSession, NATIVE_CODEX_ID};
use crate::database::{label, now, validate_id, validate_text};
use crate::error::{Error, Result};
use crate::orchestration::{
    WorktreeCreate, create_worktree, inspect_asset, remove_worktree, repo_root,
    worktree_default_path,
};
use crate::protocol::{AgentKind, TerminalApprovalPolicy, WorktreeAssetState, WorktreeCleanup};
use crate::swarm::skill::{coordinator_instructions, format_board_digest, worker_instructions};
use crate::swarm::store::{
    AddSwarmMemberRow, CreateSwarmRow, detect_post_kind, member_matches_post,
    normalize_author_name, normalize_channel_name, normalize_member_name,
};
use crate::swarm::types::*;
use crate::worker::Database;

struct Inner {
    database: Database,
    agents: Agents,
    changes: watch::Sender<u64>,
    stopping: watch::Sender<bool>,
    started: Mutex<bool>,
    swarm_locks: Mutex<HashMap<String, Arc<Mutex<()>>>>,
}

#[derive(Clone)]
pub struct SwarmSupervisor(Arc<Inner>);

impl SwarmSupervisor {
    pub fn new(database: Database, agents: Agents) -> Self {
        let (changes, _) = watch::channel(0u64);
        let (stopping, _) = watch::channel(false);
        Self(Arc::new(Inner {
            database,
            agents,
            changes,
            stopping,
            started: Mutex::new(false),
            swarm_locks: Mutex::new(HashMap::new()),
        }))
    }

    pub fn changes(&self) -> watch::Receiver<u64> {
        self.0.changes.subscribe()
    }

    fn notify(&self) {
        self.0
            .changes
            .send_modify(|version| *version = version.wrapping_add(1));
    }

    async fn swarm_lock(&self, swarm_id: &str) -> Arc<Mutex<()>> {
        let mut locks = self.0.swarm_locks.lock().await;
        Arc::clone(
            locks
                .entry(swarm_id.to_owned())
                .or_insert_with(|| Arc::new(Mutex::new(()))),
        )
    }

    pub async fn start(&self) {
        {
            let mut started = self.0.started.lock().await;
            if *started {
                return;
            }
            *started = true;
        }
        let _ = self.0.stopping.send(false);

        if let Ok(sessions) = self
            .0
            .database
            .read("swarm.startup", |store| store.list_active_swarm_member_sessions())
            .await
        {
            for (session_id, swarm_id, member_name) in sessions {
                self.0
                    .agents
                    .set_swarm_environment(&session_id, &swarm_id, &member_name);
            }
        }

        let supervisor = self.clone();
        let mut agent_changes = self.0.agents.changes().subscribe();
        let mut stop_rx = self.0.stopping.subscribe();
        tokio::spawn(async move {
            type StateKey = (String, String);
            type StateVal = (SwarmMemberState, Option<usize>, Option<usize>);
            let mut last_states: HashMap<StateKey, StateVal> = HashMap::new();
            loop {
                tokio::select! {
                    _ = stop_rx.changed() => {
                        if *stop_rx.borrow() {
                            break;
                        }
                    }
                    changed = agent_changes.changed() => {
                        if changed.is_err() {
                            break;
                        }
                        agent_changes.borrow_and_update();
                    }
                }
                if *stop_rx.borrow() {
                    break;
                }
                let snapshot = supervisor
                    .0
                    .database
                    .read("swarm.watch_states", |store| {
                        let swarms = store.list_swarms()?;
                        let mut map = HashMap::new();
                        for s in swarms {
                            if s.status != SwarmStatus::Active {
                                continue;
                            }
                            if let Ok(members) = store.list_swarm_members(&s.id) {
                                for m in members {
                                    map.insert(
                                        (s.id.clone(), m.name.clone()),
                                        (m.state, m.pending_permissions, m.pending_questions),
                                    );
                                }
                            }
                        }
                        Ok(map)
                    })
                    .await;
                if let Ok(next_states) = snapshot
                    && next_states != last_states
                {
                    last_states = next_states;
                    supervisor.notify();
                }
            }
        });
    }

    pub async fn stop_all(&self) {
        let _ = self.0.stopping.send(true);
    }

    pub async fn list_summaries(&self) -> Result<Vec<SwarmSummary>> {
        self.0
            .database
            .read("swarm.list", |store| store.list_swarms())
            .await
    }

    pub async fn get_detail(&self, swarm_id: &str, since_seq: Option<i64>) -> Result<SwarmDetail> {
        let id = swarm_id.to_owned();
        self.0
            .database
            .read("swarm.get", move |store| store.get_swarm(&id, since_seq))
            .await
    }

    pub async fn handle_action(&self, action: SwarmAction) -> SwarmActionResult {
        match self.execute_action(action).await {
            Ok(result) => result,
            Err(error) => {
                let (code, message) = classify_error(&error);
                SwarmActionResult::failure(code, message)
            }
        }
    }

    async fn execute_action(&self, action: SwarmAction) -> Result<SwarmActionResult> {
        match action {
            SwarmAction::List => {
                let swarms = self.list_summaries().await?;
                Ok(SwarmActionResult {
                    swarms: Some(swarms),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::Get { swarm_id, since_seq } => {
                let detail = self.get_detail(&swarm_id, since_seq).await?;
                Ok(SwarmActionResult {
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::Create {
                title,
                goal,
                workspace,
                agent,
                account_id,
                model,
                effort,
                source_id,
                route_id,
                revision,
                initial_prompt,
            } => {
                self.create_swarm(
                    title,
                    goal,
                    workspace,
                    agent,
                    account_id,
                    model,
                    effort,
                    source_id,
                    route_id,
                    revision,
                    initial_prompt,
                )
                .await
            }
            SwarmAction::Title { swarm_id, title } => {
                let lock = self.swarm_lock(&swarm_id).await;
                let _guard = lock.lock().await;
                let detail = self
                    .0
                    .database
                    .call_control("swarm.title", move |store| {
                        store.set_swarm_title(&swarm_id, &title)
                    })
                    .await?;
                self.notify();
                Ok(SwarmActionResult {
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::OverviewSet { swarm_id, overview } => {
                let lock = self.swarm_lock(&swarm_id).await;
                let _guard = lock.lock().await;
                let detail = self
                    .0
                    .database
                    .call_control("swarm.overview_set", move |store| {
                        store.set_swarm_overview(&swarm_id, &overview)
                    })
                    .await?;
                self.notify();
                Ok(SwarmActionResult {
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::Add {
                swarm_id,
                name,
                brief,
                agent,
                account_id,
                model,
                effort,
                source_id,
                route_id,
                revision,
                workspace,
                fork,
                n,
                tasks,
                channels,
                added_by,
            } => {
                self.add_members(
                    swarm_id,
                    name,
                    brief,
                    agent,
                    account_id,
                    model,
                    effort,
                    source_id,
                    route_id,
                    revision,
                    workspace.unwrap_or_default(),
                    fork,
                    n,
                    tasks,
                    channels,
                    added_by,
                )
                .await
            }
            SwarmAction::Post {
                swarm_id,
                channel,
                author,
                text,
            } => self.post_message(swarm_id, channel, author, text).await,
            SwarmAction::Read {
                swarm_id,
                channel,
                since_seq,
                limit,
            } => {
                let id = swarm_id.clone();
                let (posts, channels) = self
                    .0
                    .database
                    .read("swarm.read", move |store| {
                        let posts = store.read_swarm_posts(
                            &id,
                            channel.as_deref(),
                            since_seq,
                            limit,
                        )?;
                        let channels = store.list_swarm_channels(&id)?;
                        Ok((posts, channels))
                    })
                    .await?;
                Ok(SwarmActionResult {
                    posts: Some(posts),
                    channels: Some(channels),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::Status { swarm_id } => {
                let detail = self.get_detail(&swarm_id, None).await?;
                Ok(SwarmActionResult {
                    members: Some(detail.members.clone()),
                    channels: Some(detail.channels.clone()),
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::Models { workspace } => {
                let models = self.list_models_catalog(workspace).await?;
                Ok(SwarmActionResult {
                    models: Some(models),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmAction::Model {
                swarm_id,
                name,
                model,
                effort,
                agent,
                account_id,
                reason,
            } => {
                self.switch_member_model(swarm_id, name, model, effort, agent, account_id, reason)
                    .await
            }
            SwarmAction::Kill {
                swarm_id,
                name,
                force_cleanup_worktree,
            } => {
                self.kill_member(swarm_id, name, force_cleanup_worktree.unwrap_or(false))
                    .await
            }
            SwarmAction::Channel {
                swarm_id,
                op,
                channel,
                topic,
                name,
            } => self.manage_channel(swarm_id, op, channel, topic, name).await,
            SwarmAction::Archive { swarm_id } => self.archive_swarm(swarm_id).await,
            SwarmAction::Delete { swarm_id } => self.delete_swarm(swarm_id).await,
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn resolve_launch_target(
        &self,
        agent: AgentKind,
        account_id: Option<String>,
        model: Option<String>,
        effort: Option<String>,
        source_id: Option<String>,
        route_id: Option<String>,
        revision: Option<i64>,
    ) -> Result<(Option<String>, Option<String>, Option<String>)> {
        let account_id = account_id
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());
        let model = model.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty());
        let effort = effort
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());
        let source_id = source_id
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty() && !matches!(s.as_str(), "subscription" | "native"));
        let route_id = route_id
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());

        if let (Some(src), Some(route)) = (source_id, route_id) {
            crate::accounts::sources::validate_source_id(&src)?;
            crate::accounts::sources::validate_source_id(&route)?;
            let data = self.0.database.directory().to_owned();
            let rev = revision.unwrap_or(0);
            let resolved = self
                .0
                .database
                .call_control("swarm.resolve_source", move |store| {
                    let accounts = store.list_managed_accounts(&data)?;
                    let known = accounts
                        .iter()
                        .map(|a| a.id.clone())
                        .collect::<HashSet<_>>();
                    let account_agents = accounts
                        .into_iter()
                        .map(|a| (a.id, a.agent))
                        .collect::<HashMap<_, _>>();
                    let mut sources = crate::accounts::sources::ModelSources::open(&data)?;
                    let outcome = sources.bind(
                        &src,
                        &route,
                        rev,
                        None,
                        Some(agent),
                        &known,
                        &account_agents,
                    )?;
                    let (acc_id, profile) = match outcome {
                        crate::accounts::sources::BindOutcome::Existing(acc_id) => {
                            let profile = store
                                .managed_snapshot_row(&data, &acc_id)?
                                .api_profile
                                .ok_or(Error::NotFound)?;
                            (acc_id, profile)
                        }
                        crate::accounts::sources::BindOutcome::Created {
                            account_id,
                            agent,
                            profile,
                            name,
                            secret,
                        } => {
                            store.insert_api_profile_account_with_id(
                                &data,
                                &account_id,
                                &name,
                                agent,
                                &profile,
                                &secret,
                            )?;
                            (account_id, profile)
                        }
                    };
                    let resolved_effort = effort.or_else(|| {
                        profile
                            .model_capabilities
                            .as_ref()
                            .and_then(|c| c.supported_efforts.as_ref())
                            .and_then(|v| v.first())
                            .cloned()
                    });
                    Ok((Some(acc_id), Some(profile.model), resolved_effort))
                })
                .await?;
            return Ok(resolved);
        }

        Ok((account_id, model, effort))
    }

    #[allow(clippy::too_many_arguments)]
    async fn create_swarm(
        &self,
        title: Option<String>,
        goal: String,
        workspace: String,
        agent: AgentKind,
        account_id: Option<String>,
        model: Option<String>,
        effort: Option<String>,
        source_id: Option<String>,
        route_id: Option<String>,
        revision: Option<i64>,
        initial_prompt: Option<String>,
    ) -> Result<SwarmActionResult> {
        let goal_trimmed = goal.trim().to_owned();
        if goal_trimmed.is_empty() || goal_trimmed.len() > 8192 {
            return Err(Error::Invalid("swarm goal must be 1..8192 bytes".into()));
        }
        let ws_raw = workspace.trim().to_owned();
        if ws_raw.is_empty() || !Path::new(&ws_raw).is_absolute() {
            return Err(Error::Invalid("swarm workspace must be an absolute path".into()));
        }
        let canonical_ws = tokio::task::spawn_blocking(move || std::fs::canonicalize(ws_raw))
            .await
            .map_err(|_| Error::Closed)??;
        if !canonical_ws.is_dir() {
            return Err(Error::Invalid("swarm workspace is not a directory".into()));
        }
        let workspace_str = canonical_ws
            .to_str()
            .ok_or_else(|| Error::Invalid("workspace must be valid UTF-8".into()))?
            .to_owned();

        let title_str = title
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| s.chars().take(120).collect::<String>())
            .unwrap_or_else(|| {
                let first_line = goal_trimmed.lines().next().unwrap_or("Swarm").trim();
                let mut out: String = first_line.chars().take(80).collect();
                if out.is_empty() {
                    out = "Swarm".into();
                }
                out
            });
        validate_text(&title_str, 512, false)?;

        let (resolved_account, resolved_model, resolved_effort) = self
            .resolve_launch_target(
                agent, account_id, model, effort, source_id, route_id, revision,
            )
            .await?;

        let swarm_id = format!("swm-{}", &uuid::Uuid::new_v4().simple().to_string()[..12]);
        let session_title = format!("[Swarm] {title_str} · coordinator");
        let coord_session = self
            .0
            .agents
            .create(CreateAgentSession {
                agent,
                title: session_title,
                workspace: workspace_str.clone(),
                auto_approve: true,
                approval_policy: Some(TerminalApprovalPolicy::Yolo),
                mode: None,
                model: resolved_model.clone(),
                effort: resolved_effort.clone(),
                agent_preset: None,
                account_id: resolved_account.clone(),
                resume: None,
            })
            .await?;

        self.0
            .agents
            .set_swarm_environment(&coord_session.id, &swarm_id, "coordinator");

        let detail = match self
            .0
            .database
            .call_control("swarm.create", {
                let swarm_id = swarm_id.clone();
                let title_str = title_str.clone();
                let goal_trimmed = goal_trimmed.clone();
                let workspace_str = workspace_str.clone();
                let coord_id = coord_session.id.clone();
                let resolved_account = resolved_account.clone();
                let resolved_model = resolved_model.clone();
                let resolved_effort = resolved_effort.clone();
                move |store| {
                    store.create_swarm(CreateSwarmRow {
                        id: swarm_id,
                        title: title_str,
                        goal: goal_trimmed,
                        workspace: workspace_str,
                        coordinator_session_id: coord_id,
                        agent,
                        account_id: resolved_account,
                        model: resolved_model,
                        effort: resolved_effort,
                    })
                }
            })
            .await
        {
            Ok(detail) => detail,
            Err(error) => {
                self.0.agents.clear_swarm_environment(&coord_session.id);
                let _ = self.0.agents.close(&coord_session.id).await;
                return Err(error);
            }
        };

        let mut warning = None;
        let prompt = coordinator_instructions(
            &swarm_id,
            &goal_trimmed,
            &workspace_str,
            initial_prompt.as_deref(),
        );
        match self
            .0
            .agents
            .send(&coord_session.id, prompt, None, Vec::new())
            .await
        {
            Ok(()) => {
                let max_seq = detail.posts.last().map_or(1, |p| p.seq);
                let sid = swarm_id.clone();
                let _ = self
                    .0
                    .database
                    .call_control("swarm.coord_seen", move |store| {
                        store.update_swarm_member_last_seen(&sid, "coordinator", max_seq)
                    })
                    .await;
            }
            Err(error) => {
                warning = Some(format!(
                    "Coordinator session created, but initial turn could not start: {error}"
                ));
            }
        }

        let detail = self.get_detail(&swarm_id, None).await?;
        self.notify();
        Ok(SwarmActionResult {
            swarm: Some(detail),
            warning,
            ..SwarmActionResult::ok()
        })
    }

    #[allow(clippy::too_many_arguments)]
    async fn add_members(
        &self,
        swarm_id: String,
        name: String,
        brief: String,
        agent: Option<AgentKind>,
        account_id: Option<String>,
        model: Option<String>,
        effort: Option<String>,
        source_id: Option<String>,
        route_id: Option<String>,
        revision: Option<i64>,
        workspace_mode: SwarmWorkspaceMode,
        fork: Option<String>,
        n: Option<usize>,
        tasks: Option<Vec<String>>,
        channels: Option<Vec<String>>,
        added_by: Option<String>,
    ) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        let brief = brief.trim().to_owned();
        if brief.is_empty() || brief.len() > 60_000 {
            return Err(Error::Invalid("worker brief must be non-empty".into()));
        }
        let base_name = normalize_member_name(&name, false)?;
        let added_by = normalize_author_name(added_by.as_deref().unwrap_or("coordinator"))?;

        let shards: Vec<(String, Option<String>, String)> = match tasks {
            Some(list) if !list.is_empty() => {
                if n.is_some_and(|n_val| n_val != list.len()) {
                    return Err(Error::Invalid(
                        "n must equal tasks.length when both are specified".into(),
                    ));
                }
                if list.len() > 20 {
                    return Err(Error::Invalid(
                        "at most 20 sharded workers can be spawned at once".into(),
                    ));
                }
                let total = list.len();
                list.into_iter()
                    .enumerate()
                    .map(|(i, task_slice)| {
                        let idx = i + 1;
                        let member_name = format!("{base_name}-{idx}");
                        let shard_brief = format!(
                            "{brief}\n\nAssigned shard ({idx}/{total}):\n{}",
                            task_slice.trim()
                        );
                        (member_name, Some(base_name.clone()), shard_brief)
                    })
                    .collect()
            }
            _ => {
                let count = n.unwrap_or(1);
                if count == 0 || count > 20 {
                    return Err(Error::Invalid("n must be between 1 and 20".into()));
                }
                if count == 1 {
                    vec![(base_name.clone(), None, brief.clone())]
                } else {
                    (1..=count)
                        .map(|idx| {
                            let member_name = format!("{base_name}-{idx}");
                            let shard_brief =
                                format!("{brief}\n\nAssigned shard {idx} of {count}.");
                            (member_name, Some(base_name.clone()), shard_brief)
                        })
                        .collect()
                }
            }
        };

        let mut target_channels = vec!["main".to_owned()];
        if let Some(chs) = channels {
            for ch in chs {
                let norm = normalize_channel_name(&ch)?;
                if !target_channels.contains(&norm) {
                    target_channels.push(norm);
                }
            }
        }

        let lock = self.swarm_lock(&swarm_id).await;
        let _guard = lock.lock().await;

        let detail = self.get_detail(&swarm_id, None).await?;
        if detail.swarm.status == SwarmStatus::Archived {
            return Err(Error::Invalid("cannot add members to an archived swarm".into()));
        }
        for (member_name, _, _) in &shards {
            if member_name.len() > 64 {
                return Err(Error::Invalid(format!(
                    "sharded member name exceeds 64 chars: {member_name}"
                )));
            }
            if detail.members.iter().any(|m| m.name == *member_name) {
                return Err(Error::Invalid(format!(
                    "swarm member '{member_name}' already exists"
                )));
            }
        }
        for ch in &target_channels {
            if !detail
                .channels
                .iter()
                .any(|c| c.name == *ch && !c.archived)
            {
                return Err(Error::Invalid(format!(
                    "channel #{ch} does not exist or is archived"
                )));
            }
        }

        let coordinator = detail
            .members
            .iter()
            .find(|m| m.role == SwarmMemberRole::Coordinator)
            .ok_or_else(|| Error::Invalid("swarm has no coordinator".into()))?;
        let coord_agent = parse_agent_kind(&coordinator.agent)?;
        let target_agent = agent.unwrap_or(coord_agent);

        let same_agent_as_coord = target_agent == coord_agent;
        let eff_account = account_id.or_else(|| {
            if same_agent_as_coord && source_id.is_none() {
                coordinator.account_id.clone()
            } else {
                None
            }
        });
        let eff_model = model.or_else(|| {
            if same_agent_as_coord && source_id.is_none() {
                coordinator.model.clone()
            } else {
                None
            }
        });
        let eff_effort = effort.or_else(|| {
            if same_agent_as_coord && source_id.is_none() {
                coordinator.effort.clone()
            } else {
                None
            }
        });
        let (resolved_account, resolved_model, resolved_effort) = self
            .resolve_launch_target(
                target_agent,
                eff_account,
                eff_model,
                eff_effort,
                source_id,
                route_id,
                revision,
            )
            .await?;

        let fork_source: Option<SwarmMember> = match fork.as_deref() {
            Some(raw) if !raw.trim().is_empty() => {
                let fork_name = normalize_author_name(raw)?;
                let member = detail
                    .members
                    .iter()
                    .find(|m| m.name == fork_name)
                    .cloned()
                    .ok_or_else(|| {
                        Error::Invalid(format!("fork source member '{fork_name}' not found"))
                    })?;
                Some(member)
            }
            _ => None,
        };

        let mut warnings = Vec::new();
        let mut added_members = Vec::with_capacity(shards.len());
        let base_workspace = detail.swarm.workspace.clone();
        let swarm_goal = detail.swarm.goal.clone();

        for (member_name, group_name, shard_brief) in shards {
            let (workspace_path, worktree_asset_id, effective_ws_mode) =
                match workspace_mode {
                    SwarmWorkspaceMode::Inherit => {
                        (base_workspace.clone(), None, SwarmWorkspaceMode::Inherit)
                    }
                    SwarmWorkspaceMode::Share | SwarmWorkspaceMode::Branch => {
                        let ws_clone = base_workspace.clone();
                        let mname = member_name.clone();
                        let swm_id = swarm_id.clone();
                        let git_prep = tokio::task::spawn_blocking(move || -> Result<Option<(String, String, String)>> {
                            let Some(repo) = repo_root(Path::new(&ws_clone))? else {
                                return Ok(None);
                            };
                            let suffix = &uuid::Uuid::new_v4().simple().to_string()[..6];
                            let wt_dir_name = format!("{swm_id}-{mname}-{suffix}");
                            let path = worktree_default_path(&repo, &wt_dir_name);
                            let branch = format!("prospero/swarm/{swm_id}/{mname}-{suffix}");
                            create_worktree(
                                &repo,
                                &WorktreeCreate {
                                    path: path.clone(),
                                    branch: branch.clone(),
                                },
                            )?;
                            let canonical_repo = std::fs::canonicalize(&repo)
                                .unwrap_or(repo)
                                .to_string_lossy()
                                .into_owned();
                            let canonical_path = std::fs::canonicalize(&path)
                                .unwrap_or(path)
                                .to_string_lossy()
                                .into_owned();
                            Ok(Some((canonical_repo, canonical_path, branch)))
                        })
                        .await
                        .map_err(|_| Error::Closed)??;

                        if let Some((repo, wt_path, branch)) = git_prep {
                            let swm_id = swarm_id.clone();
                            let mname = member_name.clone();
                            let asset = self
                                .0
                                .database
                                .call_control("swarm.register_worktree", move |store| {
                                    store.register_swarm_worktree_asset(
                                        &swm_id,
                                        &mname,
                                        &repo,
                                        &wt_path,
                                        Some(&branch),
                                    )
                                })
                                .await?;
                            (asset.path, Some(asset.id), workspace_mode)
                        } else {
                            warnings.push(format!(
                                "Workspace '{}' is not a git repository; '{}' fell back to inherited workspace.",
                                base_workspace, member_name
                            ));
                            (base_workspace.clone(), None, SwarmWorkspaceMode::Inherit)
                        }
                    }
                };

            // Create or fork agent session
            let mut handoff_summary: Option<String> = None;
            let mut created_session_id: Option<String> = None;

            if let Some(src) = &fork_source {
                let src_agent = parse_agent_kind(&src.agent)?;
                let can_native_fork = effective_ws_mode == SwarmWorkspaceMode::Inherit
                    && src_agent == target_agent
                    && src.account_id == resolved_account
                    && matches!(
                        target_agent,
                        AgentKind::Codex | AgentKind::Claude | AgentKind::Pi
                    );
                if can_native_fork {
                    if let Ok(forked) = self.0.agents.fork_chat(&src.session_id).await {
                        if let Some(ref m) = resolved_model
                            && (Some(m.as_str()) != src.model.as_deref()
                                || resolved_effort != src.effort)
                        {
                            let _ = self
                                .0
                                .agents
                                .set_model(&forked.id, m.clone(), resolved_effort.clone())
                                .await;
                        }
                        created_session_id = Some(forked.id);
                    }
                }
                if created_session_id.is_none() {
                    let src_sid = src.session_id.clone();
                    let from_eng = src.agent.clone();
                    let from_mod = src.model.clone();
                    let to_eng = label(target_agent)?;
                    let to_mod = resolved_model.clone().unwrap_or_else(|| to_eng.clone());
                    handoff_summary = self
                        .0
                        .database
                        .read("swarm.fork_handoff", move |store| {
                            store.build_timeline_handoff_context(
                                &src_sid,
                                &from_eng,
                                from_mod.as_deref(),
                                &to_eng,
                                &to_mod,
                            )
                        })
                        .await
                        .ok()
                        .flatten();
                }
            }

            let session_id = match created_session_id {
                Some(id) => id,
                None => {
                    let title = format!("[Swarm] {} · {}", detail.swarm.title, member_name);
                    let head = self
                        .0
                        .agents
                        .create(CreateAgentSession {
                            agent: target_agent,
                            title,
                            workspace: workspace_path.clone(),
                            auto_approve: true,
                            approval_policy: Some(TerminalApprovalPolicy::Yolo),
                            mode: None,
                            model: resolved_model.clone(),
                            effort: resolved_effort.clone(),
                            agent_preset: None,
                            account_id: resolved_account.clone(),
                            resume: None,
                        })
                        .await?;
                    head.id
                }
            };

            self.0
                .agents
                .set_swarm_environment(&session_id, &swarm_id, &member_name);

            let current_head_seq = self
                .0
                .database
                .read("swarm.head_seq", {
                    let id = swarm_id.clone();
                    move |store| {
                        let d = store.get_swarm(&id, None)?;
                        Ok(d.posts.last().map_or(0, |p| p.seq))
                    }
                })
                .await
                .unwrap_or(0);

            let member = self
                .0
                .database
                .call_control("swarm.add_member", {
                    let row = AddSwarmMemberRow {
                        swarm_id: swarm_id.clone(),
                        name: member_name.clone(),
                        added_by: added_by.clone(),
                        group_name: group_name.clone(),
                        session_id: session_id.clone(),
                        agent: target_agent,
                        account_id: resolved_account.clone(),
                        model: resolved_model.clone(),
                        effort: resolved_effort.clone(),
                        workspace_mode: effective_ws_mode,
                        workspace_path: workspace_path.clone(),
                        worktree_asset_id,
                        channels: target_channels.clone(),
                        last_seen_seq: current_head_seq,
                    };
                    move |store| store.add_swarm_member(row)
                })
                .await?;

            // Post brief to #main
            let brief_body = format!("@{} {}", member_name, shard_brief);
            let brief_post = self
                .0
                .database
                .call_control("swarm.post_brief", {
                    let swm_id = swarm_id.clone();
                    let author = added_by.clone();
                    let body = brief_body.clone();
                    move |store| {
                        store.insert_swarm_post(&swm_id, "main", &author, SwarmPostKind::Brief, &body)
                    }
                })
                .await?;

            let prompt = worker_instructions(
                &swarm_id,
                &member_name,
                group_name.as_deref(),
                &swarm_goal,
                &workspace_path,
                effective_ws_mode.as_str(),
                &target_channels,
                &shard_brief,
                handoff_summary.as_deref(),
            );
            match self
                .0
                .agents
                .send(&session_id, prompt, None, Vec::new())
                .await
            {
                Ok(()) => {
                    let swm_id = swarm_id.clone();
                    let mname = member_name.clone();
                    let seen_seq = brief_post.seq;
                    let _ = self
                        .0
                        .database
                        .call_control("swarm.member_seen", move |store| {
                            store.update_swarm_member_last_seen(&swm_id, &mname, seen_seq)
                        })
                        .await;
                }
                Err(error) => {
                    warnings.push(format!(
                        "Worker '{}' added, but initial turn could not start: {}",
                        member_name, error
                    ));
                }
            }
            added_members.push(member);
        }

        let updated_detail = self.get_detail(&swarm_id, None).await?;
        self.notify();
        Ok(SwarmActionResult {
            swarm: Some(updated_detail),
            members: Some(added_members),
            warning: (!warnings.is_empty()).then(|| warnings.join("\n")),
            ..SwarmActionResult::ok()
        })
    }

    async fn post_message(
        &self,
        swarm_id: String,
        channel: Option<String>,
        author: Option<String>,
        text: String,
    ) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        let channel_norm = normalize_channel_name(channel.as_deref().unwrap_or("main"))?;
        let author_norm = normalize_author_name(author.as_deref().unwrap_or("user"))?;
        let kind = detect_post_kind(&text);

        let lock = self.swarm_lock(&swarm_id).await;
        let _guard = lock.lock().await;

        let (post, members) = self
            .0
            .database
            .call_control("swarm.post", {
                let swm_id = swarm_id.clone();
                let ch = channel_norm.clone();
                let auth = author_norm.clone();
                let body = text.clone();
                move |store| {
                    let post = store.insert_swarm_post(&swm_id, &ch, &auth, kind, &body)?;
                    let members = store.list_swarm_members(&swm_id)?;
                    Ok((post, members))
                }
            })
            .await?;

        let mut warnings = Vec::new();
        for member in &members {
            if !member_matches_post(member, &post) {
                continue;
            }
            let swm_id = swarm_id.clone();
            let member_clone = member.clone();
            let unread = self
                .0
                .database
                .read("swarm.unread", move |store| {
                    store.unread_swarm_posts_for_member(&swm_id, &member_clone)
                })
                .await?;
            if unread.is_empty() {
                continue;
            }
            let max_seq = unread.last().map_or(post.seq, |p| p.seq);
            let digest = format_board_digest(&swarm_id, &member.name, &unread);
            match self.deliver_to_member(&swarm_id, member, digest).await {
                Ok(()) => {
                    let swm_id = swarm_id.clone();
                    let mname = member.name.clone();
                    let _ = self
                        .0
                        .database
                        .call_control("swarm.seen", move |store| {
                            store.update_swarm_member_last_seen(&swm_id, &mname, max_seq)
                        })
                        .await;
                }
                Err(error) => {
                    warnings.push(format!(
                        "Failed to wake @{}: {}",
                        member.name, error
                    ));
                }
            }
        }

        let detail = self.get_detail(&swarm_id, None).await?;
        self.notify();
        Ok(SwarmActionResult {
            swarm: Some(detail),
            posts: Some(vec![post]),
            warning: (!warnings.is_empty()).then(|| warnings.join("\n")),
            ..SwarmActionResult::ok()
        })
    }

    async fn deliver_to_member(
        &self,
        swarm_id: &str,
        member: &SwarmMember,
        digest: String,
    ) -> Result<()> {
        self.0
            .agents
            .set_swarm_environment(&member.session_id, swarm_id, &member.name);

        match self
            .0
            .agents
            .send(&member.session_id, digest.clone(), None, Vec::new())
            .await
        {
            Ok(()) => Ok(()),
            Err(Error::NotFound | Error::Conflict) => {
                // Member session was archived/stopped (or daemon restarted): attempt revival.
                match self.0.agents.resume(&member.session_id).await {
                    Ok(_) | Err(Error::Conflict) => {
                        self.0.agents.set_swarm_environment(
                            &member.session_id,
                            swarm_id,
                            &member.name,
                        );
                        self.0
                            .agents
                            .send(&member.session_id, digest, None, Vec::new())
                            .await
                    }
                    Err(Error::NotFound) => {
                        // Underlying session head no longer exists: recreate cleanly.
                        let agent = parse_agent_kind(&member.agent)?;
                        let head = self
                            .0
                            .agents
                            .create(CreateAgentSession {
                                agent,
                                title: format!("[Swarm] {} · {}", swarm_id, member.name),
                                workspace: member.workspace_path.clone(),
                                auto_approve: true,
                                approval_policy: Some(TerminalApprovalPolicy::Yolo),
                                mode: None,
                                model: member.model.clone(),
                                effort: member.effort.clone(),
                                agent_preset: None,
                                account_id: member.account_id.clone(),
                                resume: None,
                            })
                            .await?;
                        self.0.agents.set_swarm_environment(
                            &head.id,
                            swarm_id,
                            &member.name,
                        );
                        let swm_id = swarm_id.to_owned();
                        let mname = member.name.clone();
                        let new_sid = head.id.clone();
                        let acc = member.account_id.clone();
                        let mdl = member.model.clone();
                        let eff = member.effort.clone();
                        self.0
                            .database
                            .call_control("swarm.revive_session", move |store| {
                                store.update_swarm_member_session(
                                    &swm_id,
                                    &mname,
                                    &new_sid,
                                    agent,
                                    acc.as_deref(),
                                    mdl.as_deref(),
                                    eff.as_deref(),
                                )
                            })
                            .await?;
                        self.0
                            .agents
                            .send(&head.id, digest, None, Vec::new())
                            .await
                    }
                    Err(error) => Err(error),
                }
            }
            Err(error) => Err(error),
        }
    }

    async fn switch_member_model(
        &self,
        swarm_id: String,
        name: String,
        model: String,
        effort: Option<String>,
        agent: Option<AgentKind>,
        account_id: Option<String>,
        reason: Option<String>,
    ) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        let member_name = normalize_author_name(&name)?;
        let model = model.trim().to_owned();
        if model.is_empty() {
            return Err(Error::Invalid("model must be non-empty".into()));
        }
        let effort = effort
            .map(|e| e.trim().to_owned())
            .filter(|e| !e.is_empty());

        let lock = self.swarm_lock(&swarm_id).await;
        let _guard = lock.lock().await;

        let member = self
            .0
            .database
            .read("swarm.member", {
                let swm_id = swarm_id.clone();
                let mname = member_name.clone();
                move |store| store.swarm_member(&swm_id, &mname)
            })
            .await?;
        if member.killed_at.is_some() {
            return Err(Error::Invalid("cannot switch model on a killed member".into()));
        }

        let current_agent = parse_agent_kind(&member.agent)?;
        let target_agent = agent.unwrap_or(current_agent);
        let eff_account = account_id
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if target_agent == current_agent {
                    member.account_id.clone()
                } else {
                    None
                }
            });

        let same_session = target_agent == current_agent && eff_account == member.account_id;
        let mut warning = None;
        if same_session {
            let selection = self
                .0
                .agents
                .set_model(&member.session_id, model.clone(), effort.clone())
                .await?;
            let swm_id = swarm_id.clone();
            let mname = member_name.clone();
            let sel_model = selection.current_model;
            let sel_effort = selection.current_effort;
            self.0
                .database
                .call_control("swarm.model_update", move |store| {
                    store.update_swarm_member_model(
                        &swm_id,
                        &mname,
                        &sel_model,
                        sel_effort.as_deref(),
                    )
                })
                .await?;
        } else {
            let from_eng = member.agent.clone();
            let from_mod = member.model.clone();
            let to_eng = label(target_agent)?;
            let to_mod = model.clone();
            let sid = member.session_id.clone();
            let handoff = self
                .0
                .database
                .read("swarm.model_handoff", move |store| {
                    store.build_timeline_handoff_context(
                        &sid,
                        &from_eng,
                        from_mod.as_deref(),
                        &to_eng,
                        &to_mod,
                    )
                })
                .await
                .ok()
                .flatten();

            let _ = self.0.agents.close(&member.session_id).await;
            self.0.agents.clear_swarm_environment(&member.session_id);

            let new_head = self
                .0
                .agents
                .create(CreateAgentSession {
                    agent: target_agent,
                    title: format!("[Swarm] {} · {}", swarm_id, member_name),
                    workspace: member.workspace_path.clone(),
                    auto_approve: true,
                    approval_policy: Some(TerminalApprovalPolicy::Yolo),
                    mode: None,
                    model: Some(model.clone()),
                    effort: effort.clone(),
                    agent_preset: None,
                    account_id: eff_account.clone(),
                    resume: None,
                })
                .await?;
            self.0
                .agents
                .set_swarm_environment(&new_head.id, &swarm_id, &member_name);
            let swm_id = swarm_id.clone();
            let mname = member_name.clone();
            let new_sid = new_head.id.clone();
            let acc_clone = eff_account.clone();
            let mdl_clone = model.clone();
            let eff_clone = effort.clone();
            self.0
                .database
                .call_control("swarm.model_session", move |store| {
                    store.update_swarm_member_session(
                        &swm_id,
                        &mname,
                        &new_sid,
                        target_agent,
                        acc_clone.as_deref(),
                        Some(&mdl_clone),
                        eff_clone.as_deref(),
                    )
                })
                .await?;
            if let Some(handoff_text) = handoff {
                let notice = format!(
                    "[swarm:{swarm_id}] Switched model to {model}. Inherited prior context:\n{handoff_text}"
                );
                if let Err(err) = self
                    .0
                    .agents
                    .send(&new_head.id, notice, None, Vec::new())
                    .await
                {
                    warning = Some(format!("Switched session, but handoff turn failed: {err}"));
                }
            }
        }

        let reason_suffix = reason
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| format!(" ({s})"))
            .unwrap_or_default();
        let effort_suffix = effort
            .as_deref()
            .map(|e| format!(" [{e}]"))
            .unwrap_or_default();
        let post_body = format!(
            "@{member_name} switched model to {}{}{} via {}{}",
            model,
            effort_suffix,
            reason_suffix,
            label(target_agent)?,
            ""
        );
        let post = self
            .0
            .database
            .call_control("swarm.post_model_switch", {
                let swm_id = swarm_id.clone();
                move |store| {
                    store.insert_swarm_post(
                        &swm_id,
                        "main",
                        "coordinator",
                        SwarmPostKind::ModelSwitch,
                        &post_body,
                    )
                }
            })
            .await?;

        // Wake the target member with the model_switch notice
        let updated_member = self
            .0
            .database
            .read("swarm.member_after_model", {
                let swm_id = swarm_id.clone();
                let mname = member_name.clone();
                move |store| store.swarm_member(&swm_id, &mname)
            })
            .await?;
        let digest = format_board_digest(&swarm_id, &member_name, &[post.clone()]);
        match self
            .deliver_to_member(&swarm_id, &updated_member, digest)
            .await
        {
            Ok(()) => {
                let swm_id = swarm_id.clone();
                let mname = member_name.clone();
                let _ = self
                    .0
                    .database
                    .call_control("swarm.model_seen", move |store| {
                        store.update_swarm_member_last_seen(&swm_id, &mname, post.seq)
                    })
                    .await;
            }
            Err(err) => {
                let msg = format!("Model updated, but wakeup notice failed: {err}");
                warning = Some(match warning {
                    Some(prev) => format!("{prev}\n{msg}"),
                    None => msg,
                });
            }
        }

        let detail = self.get_detail(&swarm_id, None).await?;
        self.notify();
        Ok(SwarmActionResult {
            swarm: Some(detail),
            members: Some(vec![updated_member]),
            posts: Some(vec![post]),
            warning,
            ..SwarmActionResult::ok()
        })
    }

    async fn kill_member(
        &self,
        swarm_id: String,
        name: String,
        force_cleanup_worktree: bool,
    ) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        let target_name = normalize_author_name(&name)?;
        if target_name == "coordinator" {
            return Err(Error::Invalid(
                "cannot kill the coordinator; archive or delete the swarm instead".into(),
            ));
        }

        let lock = self.swarm_lock(&swarm_id).await;
        let _guard = lock.lock().await;

        let members = self
            .0
            .database
            .read("swarm.kill_lookup", {
                let swm_id = swarm_id.clone();
                move |store| store.list_swarm_members(&swm_id)
            })
            .await?;

        let mut targets: Vec<SwarmMember> = members
            .iter()
            .filter(|m| m.name == target_name && m.role != SwarmMemberRole::Coordinator)
            .cloned()
            .collect();
        if targets.is_empty() {
            targets = members
                .iter()
                .filter(|m| {
                    m.group_name.as_deref() == Some(target_name.as_str())
                        && m.killed_at.is_none()
                        && m.role != SwarmMemberRole::Coordinator
                })
                .cloned()
                .collect();
        }
        if targets.is_empty() {
            return Err(Error::NotFound);
        }

        let mut warnings = Vec::new();
        let mut killed_names = Vec::new();
        for member in targets {
            if member.killed_at.is_none() {
                let _ = self.0.agents.close(&member.session_id).await;
                self.0.agents.clear_swarm_environment(&member.session_id);
                let swm_id = swarm_id.clone();
                let mname = member.name.clone();
                let killed_at = now();
                self.0
                    .database
                    .call_control("swarm.kill_mark", move |store| {
                        store.mark_swarm_member_killed(&swm_id, &mname, killed_at)
                    })
                    .await?;
            }
            killed_names.push(member.name.clone());

            if let Some(asset_id) = &member.worktree_asset_id {
                if let Some(warn) = self
                    .cleanup_member_worktree(asset_id, force_cleanup_worktree)
                    .await?
                {
                    warnings.push(format!("{}: {}", member.name, warn));
                }
            }
        }

        let summary_text = format!("Killed {}", killed_names.join(", "));
        let _ = self
            .0
            .database
            .call_control("swarm.kill_post", {
                let swm_id = swarm_id.clone();
                move |store| {
                    store.insert_swarm_post(
                        &swm_id,
                        "main",
                        "system",
                        SwarmPostKind::System,
                        &summary_text,
                    )
                }
            })
            .await;

        let detail = self.get_detail(&swarm_id, None).await?;
        self.notify();
        Ok(SwarmActionResult {
            swarm: Some(detail),
            warning: (!warnings.is_empty()).then(|| warnings.join("\n")),
            ..SwarmActionResult::ok()
        })
    }

    async fn cleanup_member_worktree(
        &self,
        asset_id: &str,
        force: bool,
    ) -> Result<Option<String>> {
        let aid = asset_id.to_owned();
        let asset = self
            .0
            .database
            .read("swarm.worktree_asset", move |store| store.worktree_asset(&aid))
            .await?;
        if asset.state == WorktreeAssetState::Cleaned || asset.cleanup.is_some() {
            return Ok(None);
        }

        let resolved = {
            let path = asset.path.clone();
            let repo = asset.repo.clone();
            let branch = asset.branch.clone();
            tokio::task::spawn_blocking(move || {
                inspect_asset(
                    Path::new(&path),
                    Path::new(&repo),
                    branch.as_deref(),
                    "HEAD",
                    now(),
                )
            })
            .await
            .map_err(|_| Error::Closed)?
        };
        let inspection = resolved.inspection.clone();
        let aid = asset.id.clone();
        let rec_inspection = inspection.clone();
        let _ = self
            .0
            .database
            .call_control("swarm.worktree_inspect", move |store| {
                store.record_worktree_inspection(&aid, &rec_inspection)
            })
            .await?;

        let is_safe = matches!(
            inspection.state,
            WorktreeAssetState::SafeToClean | WorktreeAssetState::Equivalent
        );
        if !is_safe && !force {
            let msg = format!(
                "worktree preserved at {} (state: {:?}; {})",
                asset.path,
                inspection.state,
                inspection
                    .message
                    .as_deref()
                    .unwrap_or("unmerged or dirty changes present")
            );
            let aid = asset.id.clone();
            let msg_clone = msg.clone();
            let _ = self
                .0
                .database
                .call_control("swarm.worktree_preserve", move |store| {
                    store.preserve_worktree_asset(&aid, Some(&msg_clone))
                })
                .await;
            return Ok(Some(msg));
        }

        if inspection.state == WorktreeAssetState::Missing {
            return Ok(None);
        }

        let repo_path = resolved.repo.unwrap_or_else(|| asset.repo.clone());
        let wt_path = resolved
            .worktree_path
            .unwrap_or_else(|| asset.path.clone());
        let remove_res = tokio::task::spawn_blocking(move || {
            remove_worktree(Path::new(&repo_path), Path::new(&wt_path), force)
        })
        .await
        .map_err(|_| Error::Closed)?;

        match remove_res {
            Ok(()) => {
                let aid = asset.id.clone();
                let cleanup = WorktreeCleanup {
                    removed_at: now(),
                    branch_deleted: false,
                    warning: None,
                };
                let _ = self
                    .0
                    .database
                    .call_control("swarm.worktree_cleaned", move |store| {
                        store.mark_worktree_cleaned(&aid, &cleanup)
                    })
                    .await;
                Ok(None)
            }
            Err(error) => {
                let msg = format!(
                    "worktree preserved at {}: failed to remove ({error})",
                    asset.path
                );
                let aid = asset.id.clone();
                let msg_clone = msg.clone();
                let _ = self
                    .0
                    .database
                    .call_control("swarm.worktree_preserve", move |store| {
                        store.preserve_worktree_asset(&aid, Some(&msg_clone))
                    })
                    .await;
                Ok(Some(msg))
            }
        }
    }

    async fn manage_channel(
        &self,
        swarm_id: String,
        op: SwarmChannelOp,
        channel: Option<String>,
        topic: Option<String>,
        name: Option<String>,
    ) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        match op {
            SwarmChannelOp::List => {
                let channels = self
                    .0
                    .database
                    .read("swarm.channel.list", move |store| {
                        store.list_swarm_channels(&swarm_id)
                    })
                    .await?;
                Ok(SwarmActionResult {
                    channels: Some(channels),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmChannelOp::Create => {
                let ch = channel
                    .ok_or_else(|| Error::Invalid("channel name is required".into()))?;
                let topic = topic.unwrap_or_default();
                let created_by = name.unwrap_or_else(|| "coordinator".into());
                let lock = self.swarm_lock(&swarm_id).await;
                let _guard = lock.lock().await;
                let swm_id = swarm_id.clone();
                let channels = self
                    .0
                    .database
                    .call_control("swarm.channel.create", move |store| {
                        store.create_swarm_channel(&swm_id, &ch, &topic, &created_by)
                    })
                    .await?;
                let detail = self.get_detail(&swarm_id, None).await?;
                self.notify();
                Ok(SwarmActionResult {
                    channels: Some(channels),
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmChannelOp::Subscribe => {
                let ch = channel
                    .ok_or_else(|| Error::Invalid("channel name is required".into()))?;
                let member_name = name.unwrap_or_else(|| "coordinator".into());
                let lock = self.swarm_lock(&swarm_id).await;
                let _guard = lock.lock().await;
                let swm_id = swarm_id.clone();
                let (channels, members) = self
                    .0
                    .database
                    .call_control("swarm.channel.subscribe", move |store| {
                        store.subscribe_swarm_channel(&swm_id, &ch, &member_name)
                    })
                    .await?;
                let detail = self.get_detail(&swarm_id, None).await?;
                self.notify();
                Ok(SwarmActionResult {
                    channels: Some(channels),
                    members: Some(members),
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmChannelOp::Unsubscribe => {
                let ch = channel
                    .ok_or_else(|| Error::Invalid("channel name is required".into()))?;
                let member_name = name.unwrap_or_else(|| "coordinator".into());
                let lock = self.swarm_lock(&swarm_id).await;
                let _guard = lock.lock().await;
                let swm_id = swarm_id.clone();
                let (channels, members) = self
                    .0
                    .database
                    .call_control("swarm.channel.unsubscribe", move |store| {
                        store.unsubscribe_swarm_channel(&swm_id, &ch, &member_name)
                    })
                    .await?;
                let detail = self.get_detail(&swarm_id, None).await?;
                self.notify();
                Ok(SwarmActionResult {
                    channels: Some(channels),
                    members: Some(members),
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
            SwarmChannelOp::Archive => {
                let ch = channel
                    .ok_or_else(|| Error::Invalid("channel name is required".into()))?;
                let lock = self.swarm_lock(&swarm_id).await;
                let _guard = lock.lock().await;
                let swm_id = swarm_id.clone();
                let channels = self
                    .0
                    .database
                    .call_control("swarm.channel.archive", move |store| {
                        store.archive_swarm_channel(&swm_id, &ch)
                    })
                    .await?;
                let detail = self.get_detail(&swarm_id, None).await?;
                self.notify();
                Ok(SwarmActionResult {
                    channels: Some(channels),
                    swarm: Some(detail),
                    ..SwarmActionResult::ok()
                })
            }
        }
    }

    async fn archive_swarm(&self, swarm_id: String) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        let lock = self.swarm_lock(&swarm_id).await;
        let _guard = lock.lock().await;

        let members = self
            .0
            .database
            .read("swarm.archive_members", {
                let swm_id = swarm_id.clone();
                move |store| store.list_swarm_members(&swm_id)
            })
            .await?;

        for member in members {
            if member.killed_at.is_none() {
                let _ = self.0.agents.close(&member.session_id).await;
                self.0.agents.clear_swarm_environment(&member.session_id);
            }
        }

        let detail = self
            .0
            .database
            .call_control("swarm.archive", move |store| {
                store.mark_swarm_archived(&swarm_id)
            })
            .await?;
        self.notify();
        Ok(SwarmActionResult {
            swarm: Some(detail),
            ..SwarmActionResult::ok()
        })
    }

    async fn delete_swarm(&self, swarm_id: String) -> Result<SwarmActionResult> {
        validate_id(&swarm_id)?;
        let lock = self.swarm_lock(&swarm_id).await;
        let _guard = lock.lock().await;

        let members = self
            .0
            .database
            .read("swarm.delete_members", {
                let swm_id = swarm_id.clone();
                move |store| store.list_swarm_members(&swm_id)
            })
            .await?;

        let mut warnings = Vec::new();
        for member in members {
            if member.killed_at.is_none() {
                let _ = self.0.agents.close(&member.session_id).await;
                self.0.agents.clear_swarm_environment(&member.session_id);
            }
            if let Some(asset_id) = &member.worktree_asset_id {
                if let Ok(Some(warn)) = self.cleanup_member_worktree(asset_id, false).await {
                    warnings.push(format!("{}: {}", member.name, warn));
                }
            }
        }

        self.0
            .database
            .call_control("swarm.delete", move |store| store.delete_swarm(&swarm_id))
            .await?;
        let swarms = self.list_summaries().await?;
        self.notify();
        Ok(SwarmActionResult {
            swarms: Some(swarms),
            warning: (!warnings.is_empty()).then(|| warnings.join("\n")),
            ..SwarmActionResult::ok()
        })
    }

    async fn list_models_catalog(&self, workspace: Option<String>) -> Result<SwarmModelsCatalog> {
        let req_id = uuid::Uuid::new_v4().simple().to_string();
        let accounts_res = list_accounts(&self.0.database, &req_id).await?;
        let mut entries = Vec::new();
        let timeout = Duration::from_secs(4);

        for acc in accounts_res.accounts {
            let agent_str = label(acc.agent).unwrap_or_else(|_| "unknown".into());
            if let Some(profile) = acc.api_profile.as_ref() {
                let supported_efforts =
                    crate::accounts::profile::profile_supported_efforts(profile);
                entries.push(SwarmAgentModelsInfo {
                    agent: agent_str,
                    account_id: Some(acc.id),
                    account_name: Some(acc.name),
                    available: acc.status == AccountStatus::SignedIn,
                    models: vec![SwarmModelEntry {
                        id: profile.model.clone(),
                        label: Some(profile.model.clone()),
                        description: None,
                        supported_efforts,
                        default_effort: None,
                        is_default: true,
                    }],
                    current_model: Some(profile.model.clone()),
                    current_effort: None,
                });
                continue;
            }

            let catalog_res = match acc.agent {
                AgentKind::Codex => {
                    let db_dir = self.0.database.directory().to_owned();
                    let acc_id = acc.id.clone();
                    tokio::time::timeout(timeout, async move {
                        if acc_id == NATIVE_CODEX_ID {
                            crate::agent::read_native_codex_models(&db_dir).await
                        } else {
                            crate::agent::read_codex_models_for_account(&db_dir, &acc_id).await
                        }
                    })
                    .await
                }
                AgentKind::Claude => {
                    let agents = self.0.agents.clone();
                    let acc_id = if acc.id == NATIVE_CLAUDE_ID {
                        Some(NATIVE_CLAUDE_ID.to_owned())
                    } else {
                        Some(acc.id.clone())
                    };
                    tokio::time::timeout(timeout, async move {
                        agents.launch_catalog_for(acc_id.as_deref()).await
                    })
                    .await
                }
                AgentKind::Pi => {
                    let agents = self.0.agents.clone();
                    let acc_id = (acc.id != NATIVE_PI_ID).then(|| acc.id.clone());
                    tokio::time::timeout(timeout, async move {
                        agents.pi_launch_catalog(acc_id.as_deref()).await
                    })
                    .await
                }
                AgentKind::Agy => {
                    let agents = self.0.agents.clone();
                    let acc_id = (acc.id != NATIVE_AGY_ID).then(|| acc.id.clone());
                    tokio::time::timeout(timeout, async move {
                        agents.agy_launch_catalog(acc_id.as_deref()).await
                    })
                    .await
                }
                AgentKind::Deepseek => {
                    tokio::time::timeout(timeout, Agents::deepseek_launch_catalog()).await
                }
                AgentKind::Opencode => {
                    tokio::time::timeout(timeout, Agents::opencode_launch_catalog()).await
                }
                _ => continue,
            };

            match catalog_res {
                Ok(Ok(catalog)) => {
                    entries.push(SwarmAgentModelsInfo {
                        agent: agent_str,
                        account_id: Some(acc.id),
                        account_name: Some(acc.name),
                        available: acc.status == AccountStatus::SignedIn || !catalog.models.is_empty(),
                        models: catalog
                            .models
                            .into_iter()
                            .map(|m| SwarmModelEntry {
                                id: m.id,
                                label: Some(m.label),
                                description: m.description,
                                supported_efforts: m.supported_efforts,
                                default_effort: m.default_effort,
                                is_default: m.is_default,
                            })
                            .collect(),
                        current_model: catalog.current_model,
                        current_effort: catalog.current_effort,
                    });
                }
                _ => {
                    entries.push(SwarmAgentModelsInfo {
                        agent: agent_str,
                        account_id: Some(acc.id),
                        account_name: Some(acc.name),
                        available: false,
                        models: Vec::new(),
                        current_model: None,
                        current_effort: None,
                    });
                }
            }
        }

        Ok(SwarmModelsCatalog {
            workspace,
            agents: entries,
        })
    }
}

fn parse_agent_kind(raw: &str) -> Result<AgentKind> {
    match raw {
        "codex" => Ok(AgentKind::Codex),
        "claude" => Ok(AgentKind::Claude),
        "opencode" => Ok(AgentKind::Opencode),
        "pi" => Ok(AgentKind::Pi),
        "agy" => Ok(AgentKind::Agy),
        "deepseek" => Ok(AgentKind::Deepseek),
        _ => Err(Error::Invalid(format!("unsupported swarm agent: {raw}"))),
    }
}

fn classify_error(error: &Error) -> (&'static str, String) {
    match error {
        Error::NotFound => ("not_found", "Swarm or member not found".into()),
        Error::Invalid(msg) => ("invalid_request", msg.clone()),
        Error::Conflict => ("conflict", "Conflict".into()),
        Error::Closed => ("closed", "Daemon is shutting down".into()),
        Error::Timeout => ("timeout", "Request timed out".into()),
        Error::Feature(code, msg) => (
            match code.as_str() {
                "not_found" => "not_found",
                "forbidden" => "forbidden",
                _ => "swarm_error",
            },
            msg.clone(),
        ),
        other => ("internal_error", other.to_string()),
    }
}
