use std::collections::HashMap;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

use tokio::sync::Semaphore;

use super::handle::Handle;
use super::*;
use crate::protocol::{SessionHead, SessionStatus, UpdateSession};
use crate::worker::Database;

const NATIVE_CODEX_ID: &str = "native-codex";
pub const MAX_ACTIVE_TERMINALS: usize = 64;

type Turn = (i64, String);

async fn read_turn(path: Option<&Path>) -> Option<Turn> {
    use tokio::io::AsyncReadExt;
    let mut data = String::new();
    tokio::fs::File::open(path?)
        .await
        .ok()?
        .take(65)
        .read_to_string(&mut data)
        .await
        .ok()?;
    let (timestamp, phase) = data.trim().split_once(' ')?;
    let at = timestamp.parse::<i64>().ok()?;
    (data.len() <= 64
        && at > 0
        && at <= crate::database::now() + 1000
        && matches!(phase, "working" | "waiting" | "finished"))
    .then(|| (at, phase.to_owned()))
}

fn current_turn(
    agent: crate::protocol::AgentKind,
    hook: Option<Turn>,
    terminal: Option<Turn>,
    now: i64,
) -> Option<Turn> {
    // agy only confirms submission. It cannot tell us the turn has ended.
    let Some((at, phase)) = hook else {
        return terminal;
    };
    if agent == crate::protocol::AgentKind::Agy
        && (terminal.as_ref().is_some_and(|s| s.0 > at) || now - at >= ACTIVITY_IDLE_MS)
    {
        return terminal;
    }
    Some((at, phase))
}

struct State {
    guard: Option<PathBuf>,
    guard_hash: Option<String>,
    database: Database,
    entries: Mutex<HashMap<String, Handle>>,
    capacity: usize,
    slots: Arc<Semaphore>,
    closed: AtomicBool,
    failed: AtomicBool,
    changed: watch::Sender<u64>,
    checkpoints: Arc<Semaphore>,
    lifecycle: tokio::sync::Mutex<()>,
    control_environment: std::sync::Mutex<Option<crate::control_cli::ControlEnvironment>>,
}

#[derive(Clone)]
pub struct Terminals(Arc<State>);

/// Explicit program for a non-shell PTY (managed-account login flow).
#[derive(Debug, Clone)]
pub(crate) struct ProgramSpec {
    pub program: String,
    pub args: Vec<String>,
    pub environment: Vec<(String, String)>,
    pub account_id: Option<String>,
}

impl Terminals {
    pub fn new(database: Database) -> Self {
        Self::with_guard(database, None, None)
    }

    pub fn with_capacity(database: Database, capacity: usize) -> Self {
        Self::with_guard_and_capacity(database, None, None, capacity)
    }

    pub(crate) fn with_guard(
        database: Database,
        guard: Option<PathBuf>,
        guard_hash: Option<String>,
    ) -> Self {
        Self::with_guard_and_capacity(database, guard, guard_hash, MAX_ACTIVE_TERMINALS)
    }

    pub(crate) fn with_guard_and_capacity(
        database: Database,
        guard: Option<PathBuf>,
        guard_hash: Option<String>,
        capacity: usize,
    ) -> Self {
        let capacity = capacity.max(1);
        Self(Arc::new(State {
            guard,
            guard_hash,
            database,
            entries: Mutex::new(HashMap::new()),
            capacity,
            slots: Arc::new(Semaphore::new(capacity)),
            closed: AtomicBool::new(false),
            failed: AtomicBool::new(false),
            changed: watch::channel(0).0,
            checkpoints: Arc::new(Semaphore::new(4)),
            lifecycle: tokio::sync::Mutex::new(()),
            control_environment: std::sync::Mutex::new(None),
        }))
    }

    pub fn detached(&self) -> bool {
        self.0.guard.is_some()
    }

    pub fn capacity(&self) -> usize {
        self.0.capacity
    }

    pub fn count(&self) -> usize {
        self.0.capacity - self.0.slots.available_permits()
    }

    /// Reclaims old manual Agent PTYs only when their live terminal host still
    /// reports a recognized idle prompt. Managed orchestration workers have a
    /// separate dispatch-aware watchdog.
    pub async fn reclaim_idle_manual(&self, before: i64, limit: usize) -> Result<usize> {
        if limit == 0 {
            return Ok(0);
        }
        let capacity = self.0.capacity;
        let candidates = self
            .0
            .database
            .call(move |store| store.manual_terminal_reclaim_candidates(before, capacity))
            .await?;
        let mut reclaimed = 0;
        for id in candidates {
            if reclaimed >= limit {
                break;
            }
            let terminal = match self.terminal(&id) {
                Ok(terminal) => terminal,
                Err(Error::NotFound) => continue,
                Err(error) => return Err(error),
            };
            if terminal.reclaim_if_idle_prompt(before).await? {
                reclaimed += 1;
            }
        }
        Ok(reclaimed)
    }

    /// Spawns the managed-Claude login flow (`claude setup-token`) in a PTY
    /// rooted at the account's isolated config directory. The returned head is
    /// a normal pty session; its run is bound to the account for accounting.
    pub async fn create_login(
        &self,
        account_id: &str,
        title: String,
        size: TerminalSize,
        environment: Vec<(String, String)>,
    ) -> Result<SessionHead> {
        self.create_login_for_agent(
            account_id,
            crate::protocol::AgentKind::Claude,
            title,
            size,
            environment,
        )
        .await
    }

    /// Spawns the managed subscription login flow (`claude setup-token` or
    /// `codex login`) in a PTY rooted at the account's isolated config directory.
    pub async fn create_login_for_agent(
        &self,
        account_id: &str,
        agent: crate::protocol::AgentKind,
        title: String,
        size: TerminalSize,
        environment: Vec<(String, String)>,
    ) -> Result<SessionHead> {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
            .ok_or_else(|| Error::Invalid("无法定位用户目录".into()))?;
        let (program, args) = match agent {
            crate::protocol::AgentKind::Codex => (codex_binary(), vec!["login".into()]),
            _ => (claude_binary(), vec!["setup-token".into()]),
        };
        let input = CreateTerminal {
            title,
            workspace: home.to_string_lossy().into_owned(),
            size,
            agent: Some(crate::protocol::AgentKind::Shell),
            command: None,
            account_id: None,
            model: None,
            effort: None,
            approval_policy: None,
        };
        let spec = ProgramSpec {
            program,
            args,
            environment,
            account_id: Some(account_id.to_owned()),
        };
        self.create_with(input, Some(spec)).await
    }

    pub(crate) fn changes(&self) -> watch::Sender<u64> {
        self.0.changed.clone()
    }

    pub fn configure_control_environment(
        &self,
        base_url: String,
        token_path: PathBuf,
        socket_path: String,
        cli_dir: Option<PathBuf>,
    ) {
        if let Ok(mut environment) = self.0.control_environment.lock() {
            *environment = Some(crate::control_cli::ControlEnvironment {
                home: self.0.database.directory().to_owned(),
                base_url,
                token_path,
                socket_path,
                cli_dir,
            });
        }
    }

    pub fn check(&self) -> Result<()> {
        if self.closed() || self.failed() {
            Err(Error::Closed)
        } else {
            Ok(())
        }
    }

    pub fn closed(&self) -> bool {
        self.0.closed.load(Ordering::Acquire)
    }

    pub fn failed(&self) -> bool {
        self.0.failed.load(Ordering::Acquire)
    }

    pub async fn create(&self, mut input: CreateTerminal) -> Result<SessionHead> {
        let spec = self.pty_program_for(&mut input).await?;
        self.create_with(input, spec).await
    }

    /// Existing PTYs do not record a native conversation ID. Let the native
    /// picker identify the source explicitly; never guess using "last" or cwd.
    /// Both commands create an independent native history after selection.
    pub async fn fork_chat(&self, source: &str) -> Result<SessionHead> {
        crate::database::validate_id(source)?;
        let id = source.to_owned();
        let head = self
            .0
            .database
            .call(move |store| store.session(&id))
            .await?;
        if head.kind != crate::protocol::SessionKind::Pty
            || !matches!(
                head.agent,
                crate::protocol::AgentKind::Codex | crate::protocol::AgentKind::Claude
            )
        {
            return Err(Error::Invalid(
                "仅 Codex 和 Claude 终端支持原生聊天分支".into(),
            ));
        }
        let mut input = CreateTerminal {
            title: head.title.chars().take(470).collect::<String>() + " · 分支",
            workspace: head.workspace,
            size: TerminalSize {
                cols: 120,
                rows: 36,
            },
            agent: Some(head.agent),
            command: None,
            account_id: head.account_id,
            model: head.model,
            effort: head.effort,
            approval_policy: head.approval_policy,
        };
        let mut spec = self
            .pty_program_for(&mut input)
            .await?
            .ok_or(Error::Invalid("此终端没有可用的原生 Agent".into()))?;
        configure_fork_picker(head.agent, &mut spec.args)?;
        self.create_with(input, Some(spec)).await
    }

    /// A non-shell PTY (the managed-account login flow): runs an explicit
    /// program with private environment overrides and is bound to the account
    /// for active-session accounting.
    pub(crate) async fn create_with(
        &self,
        input: CreateTerminal,
        spec: Option<ProgramSpec>,
    ) -> Result<SessionHead> {
        validate_size(input.size)?;
        crate::database::validate_text(&input.title, 512, false)?;
        crate::database::validate_text(&input.workspace, 4096, false)?;
        if !Path::new(&input.workspace).is_absolute() {
            return Err(Error::Invalid("workspace must be absolute".into()));
        }
        if self.0.closed.load(Ordering::Acquire) {
            return Err(Error::Closed);
        }
        let permit = self.0.slots.clone().try_acquire_owned().map_err(|_| {
            self.0
                .database
                .record_rejection("terminal.create", "terminal_sessions");
            Error::Backpressure(crate::error::ResourceBackpressure {
                retry_after_ms: 1000,
                operation: "terminal.create".into(),
                resource: "terminal_sessions".into(),
                queue_depth: self.count(),
                queue_capacity: self.0.capacity,
                side_effect_committed: Some(false),
            })
        })?;
        let runtime = self.clone();
        let (reply, result) = oneshot::channel();
        tokio::spawn(async move {
            let created = if reply.is_closed() {
                Err(Error::Closed)
            } else {
                runtime.start(input, spec, None).await
            };
            match created {
                Ok((head, terminal)) => {
                    if reply.send(Ok(head.clone())).is_err()
                        || runtime.0.closed.load(Ordering::Acquire)
                    {
                        let _ = terminal.stop().await;
                    }
                    runtime.track(head, terminal, permit).await;
                    return;
                }
                Err(error) => {
                    let _ = reply.send(Err(error));
                }
            }
            drop(permit);
            runtime
                .0
                .changed
                .send_modify(|seq| *seq = seq.wrapping_add(1));
        });
        result.await.map_err(|_| Error::Closed)?
    }

    async fn track(
        &self,
        head: SessionHead,
        terminal: Handle,
        permit: tokio::sync::OwnedSemaphorePermit,
    ) {
        let runtime = self.clone();
        let activity_runtime = runtime.clone();
        let activity_id = head.id.clone();
        let activity_terminal = terminal.clone();
        let activity_task = tokio::spawn(async move {
            if let Err(error) = activity_runtime
                .persist_activity(&activity_id, &activity_terminal)
                .await
            {
                eprintln!("terminal activity sync failed: {error}");
            }
        });
        let persistence = runtime.persist_live(&head.id, &terminal).await;
        let _ = runtime.sync_native_binding(&head.id).await;
        if terminal.lost() {
            activity_task.abort();
            runtime.cleanup_launcher_files(&head);
            match runtime.fail(&head.id).await {
                Ok(()) => {
                    if let Ok(mut entries) = runtime.0.entries.lock() {
                        entries.remove(&head.id);
                    }
                }
                Err(_) => runtime.0.failed.store(true, Ordering::Release),
            }
            drop(permit);
            runtime
                .0
                .changed
                .send_modify(|seq| *seq = seq.wrapping_add(1));
            return;
        }
        if persistence.is_err() {
            runtime.0.failed.store(true, Ordering::Release);
            runtime.0.closed.store(true, Ordering::Release);
            let _ = terminal.stop().await;
            terminal.wait_exited().await;
            eprintln!("terminal checkpoint failed");
        }
        activity_task.abort();
        if terminal.hosted()
            && runtime.0.closed.load(Ordering::Acquire)
            && !runtime.0.failed.load(Ordering::Acquire)
        {
            if let Ok(mut entries) = runtime.0.entries.lock() {
                entries.remove(&head.id);
            }
            drop(permit);
            runtime
                .0
                .changed
                .send_modify(|seq| *seq = seq.wrapping_add(1));
            return;
        }
        let _ = runtime.sync_native_binding(&head.id).await;
        let finalized = runtime.finish_handle(&head.id, &terminal).await;
        if finalized.is_ok() {
            if let Ok(mut entries) = runtime.0.entries.lock() {
                entries.remove(&head.id);
            }
            let _ = runtime.sync_native_binding(&head.id).await;
            let _ = terminal.release().await;
        }
        runtime.cleanup_launcher_files(&head);
        if finalized.is_err() {
            runtime.0.failed.store(true, Ordering::Release);
            runtime.0.closed.store(true, Ordering::Release);
            eprintln!("terminal finalization failed");
        }
        if !runtime.0.failed.load(Ordering::Acquire)
            && let Ok(mut entries) = runtime.0.entries.lock()
        {
            entries.remove(&head.id);
        }
        drop(permit);
        runtime
            .0
            .changed
            .send_modify(|seq| *seq = seq.wrapping_add(1));
    }

    pub async fn recover(&self) -> Result<usize> {
        let ids = self
            .0
            .database
            .call(|store| store.active_terminal_ids())
            .await?;
        let mut retained = Vec::new();
        if self.0.guard.is_some() {
            for id in &ids {
                let stored_id = id.clone();
                let head = self
                    .0
                    .database
                    .call(move |store| store.session(&stored_id))
                    .await?;
                let instance = head
                    .native_session
                    .as_ref()
                    .map(|native| native.runtime_id.as_str())
                    .unwrap_or(id);
                let directory = self
                    .0
                    .database
                    .directory()
                    .join("terminal-hosts")
                    .join(instance);
                match host::Host::attach(directory.clone()).await {
                    Ok(host) => {
                        let permit = self
                            .0
                            .slots
                            .clone()
                            .try_acquire_owned()
                            .map_err(|_| Error::Busy)?;
                        let session_id = id.clone();
                        let head = self
                            .0
                            .database
                            .call(move |store| {
                                let head = store.session(&session_id)?;
                                store.update_session(
                                    &session_id,
                                    UpdateSession {
                                        revision: head.revision,
                                        title: None,
                                        lifecycle: None,
                                        status: Some(SessionStatus::Running),
                                    },
                                )
                            })
                            .await?;
                        let terminal = Handle::Hosted(host);
                        self.0
                            .entries
                            .lock()
                            .map_err(|_| Error::Closed)?
                            .insert(id.clone(), terminal.clone());
                        retained.push(id.clone());
                        let runtime = self.clone();
                        tokio::spawn(async move {
                            runtime.track(head, terminal, permit).await;
                        });
                    }
                    Err(_) => {
                        // An owned but temporarily unreachable host must not be
                        // declared dead or replaced by a second shell.
                        if host::owner_alive(&directory)? {
                            return Err(Error::Closed);
                        }
                    }
                }
            }
        }
        let pending = retained.clone();
        let runtime = self.clone();
        tokio::spawn(async move {
            for sid in pending {
                let query_id = sid.clone();
                if runtime
                    .0
                    .database
                    .call(move |store| store.session(&query_id))
                    .await
                    .is_ok_and(|head| {
                        head.native_session
                            .is_some_and(|native| native.is_archiving())
                    })
                {
                    let _ = runtime.archive(&sid, None).await;
                }
            }
        });
        let count = retained.len();
        self.0
            .database
            .call(move |store| store.recover_terminals_except(&retained))
            .await?;
        let mut instances = Vec::new();
        for id in ids {
            let head = self
                .0
                .database
                .call(move |store| store.session(&id))
                .await?;
            instances.push(
                head.native_session
                    .map(|native| native.runtime_id)
                    .unwrap_or(head.id),
            );
        }
        host::reap_exited(
            self.0.database.directory().join("terminal-hosts"),
            &instances,
        )
        .await?;
        Ok(count)
    }

    async fn stopping(&self) {
        let mut changed = self.0.changed.subscribe();
        while !self.0.closed.load(Ordering::Acquire) {
            if changed.changed().await.is_err() {
                return;
            }
        }
    }

    async fn finish(&self, id: &str, archive: Archive) -> Result<()> {
        let mut delay = Duration::from_millis(25);
        loop {
            let id = id.to_owned();
            let archive = archive.clone();
            match self
                .0
                .database
                .call_control("terminal.finish", move |store| {
                    store.finish_terminal(&id, archive)
                })
                .await
            {
                Ok(_) => return Ok(()),
                Err(error) if retryable_database_pressure(&error) => {
                    tokio::time::sleep(delay).await;
                    delay = (delay * 2).min(Duration::from_millis(500));
                }
                Err(error) => return Err(error),
            }
        }
    }

    async fn checkpoint_cursor(&self, id: &str) -> Result<i64> {
        let mut delay = Duration::from_millis(25);
        loop {
            let id = id.to_owned();
            match self
                .0
                .database
                .call_control("terminal.checkpoint.cursor", move |store| {
                    store.terminal_checkpoint_seq(&id)
                })
                .await
            {
                Ok(seq) => return Ok(seq),
                Err(error) if retryable_database_pressure(&error) => {
                    tokio::time::sleep(delay).await;
                    delay = (delay * 2).min(Duration::from_millis(500));
                }
                Err(error) => return Err(error),
            }
        }
    }

    async fn finish_handle(&self, id: &str, terminal: &Handle) -> Result<()> {
        let mut seq = self.checkpoint_cursor(id).await?;
        loop {
            let archive = match terminal.checkpoint(Some(seq)).await? {
                Some(archive) => archive,
                None => {
                    let page = terminal
                        .read(TerminalQuery {
                            after_seq: Some(seq),
                            wait_ms: Some(0),
                        })
                        .await?;
                    if !page.exited || page.latest_seq != seq || page.resync_required {
                        return Err(Error::Conflict);
                    }
                    Archive {
                        snapshot: terminal.snapshot().await?,
                        floor: page.floor_seq,
                        start: seq,
                        seq,
                        latest_seq: seq,
                        events: Vec::new(),
                        exit_code: page.exit_code,
                    }
                }
            };
            if archive.latest_seq <= archive.seq {
                return self.finish(id, archive).await;
            }
            if archive.seq <= seq {
                return Err(Error::Conflict);
            }
            let next = archive.seq;
            let mut delay = Duration::from_millis(25);
            loop {
                let id = id.to_owned();
                let archive = archive.clone();
                match self
                    .0
                    .database
                    .call_control("terminal.checkpoint", move |store| {
                        store.checkpoint_terminal(&id, archive)
                    })
                    .await
                {
                    Ok(()) => break,
                    Err(error) if retryable_database_pressure(&error) => {
                        tokio::time::sleep(delay).await;
                        delay = (delay * 2).min(Duration::from_millis(500));
                    }
                    Err(error) => return Err(error),
                }
            }
            seq = next;
        }
    }

    async fn fail(&self, id: &str) -> Result<()> {
        let mut delay = Duration::from_millis(25);
        loop {
            let id = id.to_owned();
            match self
                .0
                .database
                .call_control("terminal.fail", move |store| store.fail_terminal(&id))
                .await
            {
                Ok(_) => return Ok(()),
                Err(error) if retryable_database_pressure(&error) => {
                    tokio::time::sleep(delay).await;
                    delay = (delay * 2).min(Duration::from_millis(500));
                }
                Err(error) => return Err(error),
            }
        }
    }

    async fn persist_activity(&self, id: &str, terminal: &Handle) -> Result<()> {
        let mut published = None;
        let mut native_title_done = false;
        let mut first_seen_native_at: Option<tokio::time::Instant> = None;
        let mut last_native_title_check: Option<tokio::time::Instant> = None;
        let mut resolved_config_dir: Option<Option<PathBuf>> = None;
        loop {
            if terminal.hosted() && self.0.closed.load(Ordering::Acquire) {
                return Ok(());
            }
            let head = match self.sync_native_binding(id).await {
                Ok(head) => head,
                Err(error) if retryable_database_pressure(&error) => {
                    tokio::time::sleep(Duration::from_millis(25)).await;
                    continue;
                }
                Err(error) => return Err(error),
            };
            let mut codex_grace_remaining = None;
            if !native_title_done {
                if head.agent == crate::protocol::AgentKind::Shell
                    || !crate::auto_title::is_default_session_title(&head)
                {
                    native_title_done = true;
                } else if let Some(native_id) = head
                    .native_session
                    .as_ref()
                    .and_then(|native| native.native_id.as_deref())
                    .map(str::to_owned)
                {
                    let first_seen =
                        *first_seen_native_at.get_or_insert_with(tokio::time::Instant::now);
                    if head.agent == crate::protocol::AgentKind::Codex {
                        codex_grace_remaining =
                            Duration::from_secs(5).checked_sub(first_seen.elapsed());
                    }
                    if codex_grace_remaining.is_none()
                        && last_native_title_check
                            .is_none_or(|last| last.elapsed() >= Duration::from_secs(3))
                    {
                        last_native_title_check = Some(tokio::time::Instant::now());
                        if resolved_config_dir.is_none() {
                            resolved_config_dir = Some(
                                self.resolve_native_title_config_dir(
                                    head.agent,
                                    head.account_id.clone(),
                                )
                                .await,
                            );
                        }
                        let config_dir = resolved_config_dir.as_ref().and_then(|v| v.clone());
                        let agent = head.agent;
                        if let Ok(Some(candidate)) = tokio::task::spawn_blocking(move || {
                            crate::auto_title::lookup_native_session_title(
                                agent,
                                &native_id,
                                config_dir.as_deref(),
                            )
                        })
                        .await
                        {
                            let sid = id.to_owned();
                            match self
                                .0
                                .database
                                .call_background("terminal.auto_title", move |store| {
                                    store.try_auto_title_session(&sid, candidate)
                                })
                                .await
                            {
                                Ok(true) => {
                                    self.0.changed.send_modify(|seq| *seq = seq.wrapping_add(1));
                                    native_title_done = true;
                                }
                                Ok(false) => {
                                    native_title_done = true;
                                }
                                Err(_) => {}
                            }
                        }
                    }
                }
            }
            let activity = terminal.activity().await?;
            let path = head.native_session.as_ref().filter(|n| n.managed).map(|n| {
                super::session::binding_path(self.0.database.directory(), &n.runtime_id)
                    .with_extension("activity")
            });
            let hook = read_turn(path.as_deref()).await;
            let terminal_signal = activity
                .signal
                .clone()
                .filter(|_| activity.structured || head.agent != crate::protocol::AgentKind::Shell);
            let signal = current_turn(
                head.agent,
                hook.clone(),
                terminal_signal,
                crate::database::now(),
            );
            let busy_since = match &signal {
                Some((at, state)) if state == "working" => Some(*at),
                Some(_) => None,
                None => activity.busy_since,
            };
            let next = (busy_since, signal.clone());
            if !activity.exited && published.as_ref() != Some(&next) {
                let id = id.to_owned();
                match self
                    .0
                    .database
                    .call_background("terminal.activity", move |store| {
                        store.set_terminal_activity(&id, busy_since, signal)
                    })
                    .await
                {
                    Ok(true) => self.0.changed.send_modify(|seq| *seq = seq.wrapping_add(1)),
                    Ok(false) => {}
                    Err(Error::NotFound) if activity.exited => return Ok(()),
                    Err(error) if retryable_database_pressure(&error) => {
                        tokio::time::sleep(Duration::from_millis(25)).await;
                        continue;
                    }
                    Err(error) => return Err(error),
                }
                published = Some(next);
            }
            if activity.exited {
                return Ok(());
            }
            let mut timeout = activity
                .last_activity_at
                .map(|last| {
                    let now = crate::database::now();
                    Duration::from_millis(
                        last.saturating_add(super::ACTIVITY_IDLE_MS)
                            .saturating_sub(now)
                            .max(1) as u64,
                    )
                })
                .unwrap_or_else(|| Duration::from_secs(60));
            if head.agent == crate::protocol::AgentKind::Agy
                && let Some((at, _)) = &hook
            {
                let remaining = at
                    .saturating_add(ACTIVITY_IDLE_MS)
                    .saturating_sub(crate::database::now());
                if remaining > 0 {
                    timeout = timeout.min(Duration::from_millis(remaining as u64));
                }
            }
            if !native_title_done && let Some(remaining) = codex_grace_remaining {
                timeout = timeout.min(remaining.max(Duration::from_millis(200)));
            }
            if let Some(path) = path.as_deref() {
                // A hook can arrive with a completely quiet PTY. Only re-read
                // the session and host when a marker actually changes.
                tokio::select! {
                    _ = terminal.wait_activity(activity.version, timeout) => {}
                    _ = async {
                        loop {
                            tokio::time::sleep(Duration::from_millis(400)).await;
                            if read_turn(Some(path)).await != hook { break; }
                        }
                    } => {}
                }
            } else {
                terminal.wait_activity(activity.version, timeout).await;
            }
        }
    }

    async fn resolve_native_title_config_dir(
        &self,
        agent: crate::protocol::AgentKind,
        account_id: Option<String>,
    ) -> Option<PathBuf> {
        match agent {
            crate::protocol::AgentKind::Claude => {
                let (environment, _, _, _, _) = self
                    .resolve_claude_terminal_account(account_id)
                    .await
                    .ok()?;
                environment
                    .iter()
                    .find(|(key, _)| key == "CLAUDE_CONFIG_DIR")
                    .map(|(_, value)| PathBuf::from(value))
                    .or_else(|| std::env::var_os("CLAUDE_CONFIG_DIR").map(PathBuf::from))
                    .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".claude")))
            }
            crate::protocol::AgentKind::Codex => {
                let (environment, _, _) =
                    self.resolve_codex_terminal_account(account_id).await.ok()?;
                environment
                    .iter()
                    .find(|(key, _)| key == "CODEX_HOME")
                    .map(|(_, value)| PathBuf::from(value))
                    .or_else(|| std::env::var_os("CODEX_HOME").map(PathBuf::from))
                    .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".codex")))
            }
            crate::protocol::AgentKind::Pi => {
                let (environment, _, _) =
                    self.resolve_pi_terminal_account(account_id).await.ok()?;
                Some(crate::agent::pi::pi_agent_dir(&environment))
            }
            _ => None,
        }
    }

    async fn persist_live(&self, id: &str, terminal: &Handle) -> Result<()> {
        let head_info = {
            let sid = id.to_owned();
            self.0
                .database
                .call_background("terminal.auto_title_head", move |store| store.session(&sid))
                .await
                .ok()
        };
        let title_agent = head_info
            .as_ref()
            .map(|h| h.agent)
            .unwrap_or(crate::protocol::AgentKind::Shell);
        let title_workspace = head_info
            .as_ref()
            .map(|h| h.workspace.clone())
            .unwrap_or_default();
        let mut auto_title_done = title_agent == crate::protocol::AgentKind::Shell
            || !head_info
                .as_ref()
                .is_some_and(crate::auto_title::is_default_session_title);
        let mut osc_scanner = crate::auto_title::OscTitleScanner::default();
        let mut seq = self.checkpoint_cursor(id).await?;
        let mut catching_up = false;
        let mut replay_warning = false;
        let mut snapshot_dirty = false;
        loop {
            if !catching_up {
                let flush_idle_snapshot = if snapshot_dirty {
                    tokio::select! {
                        _ = self.stopping(), if terminal.hosted() => return Ok(()),
                        _ = terminal.wait_exited() => return Ok(()),
                        _ = terminal.wait_output(seq) => false,
                        _ = tokio::time::sleep(super::LIVE_SNAPSHOT_INTERVAL) => true,
                    }
                } else {
                    tokio::select! {
                        _ = self.stopping(), if terminal.hosted() => return Ok(()),
                        _ = terminal.wait_exited() => return Ok(()),
                        _ = terminal.wait_output(seq) => false,
                    }
                };
                if flush_idle_snapshot {
                    let permit = tokio::select! {
                        _ = self.stopping(), if terminal.hosted() => return Ok(()),
                        _ = terminal.wait_exited() => return Ok(()),
                        permit = self.0.checkpoints.clone().acquire_owned() => permit.map_err(|_| Error::Closed)?,
                    };
                    let idle_state = tokio::select! {
                        _ = self.stopping(), if terminal.hosted() => return Ok(()),
                        state = async {
                            let page = terminal.read(TerminalQuery {
                                after_seq: Some(seq),
                                wait_ms: Some(0),
                            }).await?;
                            let snapshot = terminal.snapshot().await?;
                            Ok::<_, Error>((page, snapshot))
                        } => state,
                    };
                    drop(permit);
                    if let Ok((page, Some(snapshot))) = idle_state
                        && !page.exited
                        && !page.resync_required
                        && page.latest_seq == seq
                        && snapshot.seq == seq
                    {
                        let archive = Archive {
                            snapshot: Some(snapshot),
                            floor: page.floor_seq,
                            start: seq,
                            seq,
                            latest_seq: seq,
                            events: Vec::new(),
                            exit_code: None,
                        };
                        let id = id.to_owned();
                        if self
                            .0
                            .database
                            .call_background("terminal.checkpoint", move |store| {
                                store.checkpoint_terminal(&id, archive)
                            })
                            .await
                            .is_ok()
                        {
                            snapshot_dirty = false;
                        }
                    } else {
                        snapshot_dirty = false;
                    }
                    continue;
                }
                tokio::select! {
                    _ = self.stopping(), if terminal.hosted() => return Ok(()),
                    _ = terminal.wait_exited() => return Ok(()),
                    _ = tokio::time::sleep(Duration::from_millis(250)) => {},
                }
            }
            let permit = tokio::select! {
                _ = self.stopping(), if terminal.hosted() => return Ok(()),
                _ = terminal.wait_exited() => return Ok(()),
                permit = self.0.checkpoints.clone().acquire_owned() => permit.map_err(|_| Error::Closed)?,
            };
            let archive = tokio::select! {
                _ = self.stopping(), if terminal.hosted() => return Ok(()),
                archive = terminal.checkpoint(Some(seq)) => archive,
            };
            drop(permit);
            let archive = match archive {
                Ok(archive) => archive,
                Err(Error::Feature(code, _)) if code == "terminal_replay_unavailable" => {
                    if !replay_warning {
                        eprintln!(
                            "terminal replay journal is unavailable; preserving the live terminal"
                        );
                        replay_warning = true;
                    }
                    catching_up = true;
                    tokio::select! {
                        _ = self.stopping(), if terminal.hosted() => return Ok(()),
                        _ = terminal.wait_exited() => return Ok(()),
                        _ = tokio::time::sleep(Duration::from_secs(1)) => {},
                    }
                    continue;
                }
                Err(error) => return Err(error),
            };
            let Some(archive) = archive else {
                catching_up = false;
                continue;
            };
            let next = archive.seq;
            if next <= seq {
                return Err(Error::Conflict);
            }
            let more = archive.latest_seq > next;
            let had_snapshot = archive.snapshot.is_some();
            let mut osc_candidate = None;
            if !auto_title_done {
                use base64::{Engine, engine::general_purpose::STANDARD};
                for event in &archive.events {
                    if let crate::protocol::TerminalEvent::Output { data_b64 } = event
                        && let Ok(bytes) = STANDARD.decode(data_b64)
                        && let Some(raw_title) = osc_scanner.feed(&bytes)
                        && let Some(sanitized) = crate::auto_title::sanitize_osc_title(
                            &raw_title,
                            title_agent,
                            &title_workspace,
                        )
                    {
                        osc_candidate = Some(sanitized);
                    }
                }
            }
            let checkpoint_id = id.to_owned();
            match self
                .0
                .database
                .call_background("terminal.checkpoint", move |store| {
                    store.checkpoint_terminal(&checkpoint_id, archive)
                })
                .await
            {
                Ok(()) => {
                    seq = next;
                    catching_up = more;
                    snapshot_dirty = !more && !had_snapshot;
                    self.0
                        .changed
                        .send_modify(|value| *value = value.wrapping_add(1));
                    if !auto_title_done && let Some(candidate) = osc_candidate {
                        let sid = id.to_owned();
                        match self
                            .0
                            .database
                            .call_background("terminal.auto_title", move |store| {
                                store.try_auto_title_session(&sid, candidate)
                            })
                            .await
                        {
                            Ok(true) => {
                                self.0
                                    .changed
                                    .send_modify(|value| *value = value.wrapping_add(1));
                                auto_title_done = true;
                            }
                            Ok(false) => {
                                auto_title_done = true;
                            }
                            Err(_) => {}
                        }
                    }
                }
                Err(error) if retryable_database_pressure(&error) => {
                    catching_up = true;
                    tokio::time::sleep(Duration::from_millis(25)).await;
                }
                Err(error) => return Err(error),
            }
        }
    }

    async fn start(
        &self,
        mut input: CreateTerminal,
        spec: Option<ProgramSpec>,
        restored: Option<SessionHead>,
    ) -> Result<(SessionHead, Handle)> {
        let workspace = input.workspace.clone();
        let directory = tokio::task::spawn_blocking(move || std::fs::canonicalize(workspace))
            .await
            .map_err(|_| Error::Closed)??;
        if !directory.is_dir() {
            return Err(Error::Invalid("workspace is not a directory".into()));
        }
        input.workspace = directory
            .to_str()
            .ok_or_else(|| Error::Invalid("workspace must be Unicode".into()))?
            .into();
        if self.0.closed.load(Ordering::Acquire) {
            return Err(Error::Closed);
        }
        let size = input.size;
        let executable = self.0.guard.clone();
        let expected_hash = self.0.guard_hash.clone();
        let host_directory = self.0.database.directory().join("terminal-hosts");
        let account_id = spec.as_ref().and_then(|spec| spec.account_id.clone());
        let control_environment = self
            .0
            .control_environment
            .lock()
            .ok()
            .and_then(|environment| environment.clone());
        let managed = self.0.guard.is_some()
            && input.command.is_none()
            && matches!(
                input.agent,
                Some(
                    crate::protocol::AgentKind::Claude
                        | crate::protocol::AgentKind::Codex
                        | crate::protocol::AgentKind::Agy
                )
            )
            && spec.as_ref().is_some_and(|spec| {
                !spec
                    .args
                    .iter()
                    .any(|arg| arg == "setup-token" || arg == "login")
            });
        let restored_native_id = restored
            .as_ref()
            .and_then(|head| head.native_session.as_ref())
            .and_then(|native| native.native_id.clone());
        let mut native = if managed {
            Some(crate::protocol::NativeSession {
                output_start_seq: None,
                runtime_id: uuid::Uuid::new_v4().to_string(),
                native_id: restored_native_id.clone(),
                managed: true,
                state: if restored.is_some() && restored_native_id.is_some() {
                    "resuming"
                } else {
                    "binding"
                }
                .into(),
                error: None,
            })
        } else if restored.is_some() || restored_native_id.is_some() {
            Some(crate::protocol::NativeSession {
                output_start_seq: None,
                runtime_id: uuid::Uuid::new_v4().to_string(),
                native_id: restored_native_id,
                managed: false,
                state: "running".into(),
                error: None,
            })
        } else {
            None
        };
        let base_seq = if let Some(head) = &restored {
            let id = head.id.clone();
            self.0
                .database
                .call(move |store| {
                    Ok(store
                        .terminal_output(&id, TerminalQuery::default())?
                        .latest_seq
                        + 1)
                })
                .await?
        } else {
            0
        };
        if let Some(native) = &mut native {
            native.output_start_seq = Some(base_seq);
        }
        let native_for_store = native.clone();
        let head = self
            .0
            .database
            .call(move |store| {
                if let Some(head) = restored {
                    store
                        .reset_terminal_instance(&head.id, native_for_store.ok_or(Error::Conflict)?)
                } else {
                    let head = store.create_terminal_with(input, account_id)?;
                    match native_for_store {
                        Some(native) => store.set_native_session(&head.id, native),
                        None => Ok(head),
                    }
                }
            })
            .await?;
        let session_id = head.id.clone();
        let host_directory = host_directory.join(
            native
                .as_ref()
                .map(|n| n.runtime_id.as_str())
                .unwrap_or(&head.id),
        );
        let binding = native
            .as_ref()
            .map(|n| super::session::binding_path(self.0.database.directory(), &n.runtime_id));
        let launcher = executable.clone();
        let agent = crate::database::label(head.agent)?;
        let command = tokio::task::spawn_blocking(move || {
            let mut command = match &spec {
                Some(spec) => {
                    // Explicit program (managed-account login): no shell, no
                    // guard, private env overrides only.
                    let mut command = if let (Some(native), Some(binding), Some(launcher)) =
                        (native.as_ref().filter(|n| n.managed), &binding, &launcher)
                    {
                        let mut command = portable_pty::CommandBuilder::new(launcher);
                        command.args([
                            "agent-terminal",
                            "--agent",
                            &agent,
                            "--cli",
                            &spec.program,
                            "--binding",
                        ]);
                        command.arg(binding);
                        if let Some(id) = &native.native_id {
                            command.args(["--native-id", id]);
                        }
                        command.arg("--");
                        command.args(&spec.args);
                        command
                    } else {
                        let mut command = portable_pty::CommandBuilder::new(&spec.program);
                        command.args(&spec.args);
                        if let Some(id) = native.as_ref().and_then(|n| n.native_id.as_deref()) {
                            match agent.as_str() {
                                "agy" => command.args(["--conversation", id]),
                                "pi" => {
                                    if let Some(existing_path) =
                                        crate::agent::pi::find_session_file(&spec.environment, id)
                                    {
                                        command.arg("--session");
                                        command.arg(existing_path);
                                    } else {
                                        command.args(["--session", id]);
                                    }
                                }
                                "claude" => command.args(["--resume", id]),
                                "codex" => command.args(["resume", id]),
                                _ => {}
                            }
                        }
                        command
                    };
                    for (key, value) in &spec.environment {
                        command.env(key, value);
                    }
                    command
                }
                None => {
                    let shell = login_shell(default_shell());
                    login_shell_command(shell)
                }
            };
            command.cwd(directory);
            command.env("TERM", "xterm-256color");
            command.env("COLORTERM", "truecolor");
            command.env("CLICOLOR", "1");
            command.env("COLORFGBG", "15;0");
            command.env("TERM_PROGRAM", "Prospero");
            command.env_remove("NO_COLOR");
            if command
                .get_env("FORCE_COLOR")
                .is_some_and(|value| value == "0")
            {
                command.env_remove("FORCE_COLOR");
            }
            if command.get_env("LANG").is_none_or(|lang| lang.is_empty()) {
                command.env("LANG", "en_US.UTF-8");
            }
            if let Some(control) = control_environment {
                for (key, value) in control.vars(Some(&session_id)) {
                    command.env(key, value);
                }
            }
            // Inherited rows/columns override TIOCGWINSZ in curses and other
            // TUIs, even after a resize. The parent terminal's session and
            // capabilities likewise say nothing about this new PTY.
            for key in [
                "TMUX",
                "TMUX_PANE",
                "STY",
                "COLUMNS",
                "LINES",
                "TERMCAP",
                "TERM_PROGRAM_VERSION",
                "TERM_SESSION_ID",
                "ITERM_SESSION_ID",
            ] {
                command.env_remove(key);
            }
            command
        })
        .await
        .map_err(|_| Error::Closed)?;
        let child = match executable {
            Some(exe) => host::Host::start_at(
                exe,
                host_directory,
                command,
                size,
                expected_hash.unwrap_or_default(),
                base_seq,
            )
            .await
            .map(Handle::Hosted),
            None => tokio::task::spawn_blocking(move || {
                super::native::spawn_at(command, size, base_seq)
            })
            .await
            .map_err(|_| Error::Closed)?
            .map(Handle::Local),
        };
        let terminal = match child {
            Ok(terminal) => terminal,
            Err(error) => {
                self.cleanup_launcher_files(&head);
                let id = head.id;
                self.finish(
                    &id,
                    Archive {
                        snapshot: None,
                        floor: base_seq,
                        start: base_seq,
                        seq: base_seq,
                        latest_seq: base_seq,
                        events: Vec::new(),
                        exit_code: None,
                    },
                )
                .await?;
                return Err(error);
            }
        };
        let id = head.id.clone();
        let running = self
            .0
            .database
            .call(move |store| {
                let head = store.session(&id)?;
                store.update_session(
                    &id,
                    UpdateSession {
                        revision: head.revision,
                        title: None,
                        lifecycle: None,
                        status: Some(SessionStatus::Running),
                    },
                )
            })
            .await;
        if let Err(error) = running {
            let _ = terminal.stop().await;
            terminal.wait_exited().await;
            let id = head.id;
            self.finish_handle(&id, &terminal).await?;
            return Err(error);
        }
        self.0
            .entries
            .lock()
            .map_err(|_| Error::Closed)?
            .insert(head.id.clone(), terminal.clone());
        Ok((running?, terminal))
    }

    fn terminal(&self, id: &str) -> Result<Handle> {
        crate::database::validate_id(id)?;
        self.0
            .entries
            .lock()
            .map_err(|_| Error::Closed)?
            .get(id)
            .cloned()
            .ok_or(Error::NotFound)
    }

    pub async fn read(&self, id: String, query: TerminalQuery) -> Result<TerminalPage> {
        match self.terminal(&id) {
            Ok(terminal) => match terminal.read(query.clone()).await {
                Ok(page) => Ok(page),
                Err(error @ (Error::NotFound | Error::Closed)) => {
                    self.0
                        .database
                        .call(move |store| {
                            if matches!(error, Error::Closed)
                                && store.session(&id)?.lifecycle
                                    != crate::protocol::SessionLifecycle::Archived
                            {
                                return Err(Error::Closed);
                            }
                            store.terminal_output(&id, query)
                        })
                        .await
                }
                Err(error) => Err(error),
            },
            Err(Error::NotFound) => {
                self.0
                    .database
                    .call(move |store| store.terminal_output(&id, query))
                    .await
            }
            Err(error) => Err(error),
        }
    }

    pub async fn snapshot(&self, id: String) -> Result<Option<TerminalSnapshot>> {
        match self.terminal(&id) {
            Ok(terminal) => match terminal.snapshot().await {
                Ok(snapshot) => Ok(snapshot),
                Err(error @ (Error::NotFound | Error::Closed)) => {
                    self.0
                        .database
                        .call(move |store| {
                            if matches!(error, Error::Closed)
                                && store.session(&id)?.lifecycle
                                    != crate::protocol::SessionLifecycle::Archived
                            {
                                return Err(Error::Closed);
                            }
                            store.terminal_snapshot(&id)
                        })
                        .await
                }
                Err(error) => Err(error),
            },
            Err(Error::NotFound) => {
                self.0
                    .database
                    .call(move |store| store.terminal_snapshot(&id))
                    .await
            }
            Err(error) => Err(error),
        }
    }

    pub async fn input(&self, id: &str, input: TerminalInput) -> Result<()> {
        self.terminal(id)?.input(input).await
    }
    pub async fn remote_input(&self, id: &str, input: TerminalInput) -> Result<()> {
        self.terminal(id)?.remote_input(input).await
    }
    pub(crate) async fn phone_size(
        &self,
        id: &str,
        owner: &str,
        action: &str,
        size: Option<TerminalSize>,
    ) -> Result<()> {
        self.terminal(id)?.phone_size(owner, action, size).await
    }

    pub async fn resize(&self, id: &str, size: TerminalSize) -> Result<()> {
        self.terminal(id)?.resize(size).await
    }
    pub(crate) fn host(&self, id: &str) -> Result<Option<super::host::Host>> {
        Ok(self.terminal(id)?.host())
    }
    pub(crate) fn local(&self, id: &str) -> Result<Option<Terminal>> {
        Ok(self.terminal(id)?.local())
    }
    fn cleanup_launcher_files(&self, head: &SessionHead) {
        if let Some(native) = head.native_session.as_ref().filter(|n| n.managed) {
            let binding =
                super::session::binding_path(self.0.database.directory(), &native.runtime_id);
            // A killed launcher never runs its Drop implementation.
            let _ = std::fs::remove_file(binding.with_extension("activity"));
            if head.agent == crate::protocol::AgentKind::Agy {
                let _ = std::fs::remove_file(super::session::agy_log_path_for_binding(&binding));
            }
        }
    }

    pub async fn sync_native_binding(&self, id: &str) -> Result<SessionHead> {
        let sid = id.to_owned();
        let head = self
            .0
            .database
            .call(move |store| store.session(&sid))
            .await?;
        let Some(native) = head.native_session.as_ref().filter(|native| native.managed) else {
            return Ok(head);
        };
        let path = super::session::binding_path(self.0.database.directory(), &native.runtime_id);
        let binding = tokio::task::spawn_blocking(move || super::session::read_binding(&path))
            .await
            .map_err(|_| Error::Closed)??;
        let Some(binding) = binding else {
            return Ok(head);
        };
        if native.native_id.as_deref() == Some(&binding.native_id)
            && !matches!(native.state.as_str(), "binding" | "resuming")
        {
            return Ok(head);
        }
        let instance = native.runtime_id.clone();
        let sid = id.to_owned();
        let updated = self
            .0
            .database
            .call(move |store| {
                let head = store.session(&sid)?;
                let Some(mut native) = head.native_session else {
                    return Err(Error::Conflict);
                };
                if native.runtime_id != instance {
                    return Err(Error::Conflict);
                }
                native.native_id = Some(binding.native_id);
                if matches!(native.state.as_str(), "binding" | "resuming") {
                    native.state = "running".into();
                }
                native.error = None;
                store.set_native_session(&sid, native)
            })
            .await?;
        self.0.changed.send_modify(|seq| *seq = seq.wrapping_add(1));
        Ok(updated)
    }

    pub async fn native_candidates(
        &self,
        id: &str,
        query: String,
    ) -> Result<Vec<crate::agent::ResumableConversation>> {
        crate::database::validate_text(&query, 300, true)?;
        let sid = id.to_owned();
        let head = self
            .0
            .database
            .call(move |store| store.session(&sid))
            .await?;
        let rows = match head.agent {
            crate::protocol::AgentKind::Codex => {
                let (environment, _, _) =
                    self.resolve_codex_terminal_account(head.account_id).await?;
                crate::agent::usage::search_codex_conversations_in(
                    self.0.database.directory(),
                    PathBuf::from(&head.workspace),
                    environment,
                    &query,
                    50,
                )
                .await?
            }
            crate::protocol::AgentKind::Claude => {
                let (environment, _, _, _, _) = self
                    .resolve_claude_terminal_account(head.account_id)
                    .await?;
                let config = environment
                    .iter()
                    .find(|(key, _)| key == "CLAUDE_CONFIG_DIR")
                    .map(|(_, value)| PathBuf::from(value))
                    .or_else(|| std::env::var_os("CLAUDE_CONFIG_DIR").map(PathBuf::from))
                    .unwrap_or_else(|| {
                        PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".claude")
                    });
                tokio::task::spawn_blocking(move || {
                    crate::agent::conversations::search_claude_config_dir(&config, &query, Some(50))
                })
                .await
                .map_err(|_| Error::Closed)??
            }
            crate::protocol::AgentKind::Pi => {
                let (environment, _, _) = self.resolve_pi_terminal_account(head.account_id).await?;
                let sessions = crate::agent::pi::pi_sessions_dir(&environment);
                tokio::task::spawn_blocking(move || {
                    crate::agent::conversations::search_pi_sessions(&sessions, &query, Some(50))
                })
                .await
                .map_err(|_| Error::Closed)??
            }
            crate::protocol::AgentKind::Agy => {
                crate::agent::conversations::search_agy_conversations(
                    head.account_id,
                    query,
                    Some(50),
                )
                .await?
            }
            _ => return Err(Error::Invalid("此终端不支持原生会话绑定".into())),
        };
        let workspace = std::fs::canonicalize(&head.workspace)?;
        Ok(rows
            .into_iter()
            .filter(|row| std::fs::canonicalize(&row.cwd).is_ok_and(|path| path == workspace))
            .collect())
    }

    pub async fn validate_binding(&self, id: &str, native_id: &str) -> Result<()> {
        super::session::validate_native_id(native_id)?;
        if !self
            .native_candidates(id, native_id.into())
            .await?
            .iter()
            .any(|row| row.id == native_id)
        {
            return Err(Error::Invalid("所选原生对话不属于此账号和工作目录".into()));
        }
        Ok(())
    }

    pub async fn archive(&self, id: &str, native_id: Option<String>) -> Result<SessionHead> {
        let _guard = self.0.lifecycle.try_lock().map_err(|_| Error::Busy)?;
        let mut head = self.sync_native_binding(id).await?;
        if head.agent == crate::protocol::AgentKind::Agy
            && let Some(native) = head
                .native_session
                .as_ref()
                .filter(|n| n.managed && n.native_id.is_none())
            && super::session::agy_log_path(self.0.database.directory(), &native.runtime_id)
                .exists()
        {
            tokio::time::sleep(Duration::from_millis(100)).await;
            head = self.sync_native_binding(id).await?;
        }
        if let Some(native_id) = native_id.filter(|value| !value.trim().is_empty()) {
            self.validate_binding(id, &native_id).await?;
            if head.native_session.as_ref().is_some_and(|n| n.managed) {
                return Err(Error::Conflict);
            }
            let runtime_id = head
                .native_session
                .as_ref()
                .map(|n| n.runtime_id.clone())
                .unwrap_or_else(|| head.id.clone());
            let output_start_seq = head
                .native_session
                .as_ref()
                .and_then(|n| n.output_start_seq);
            let native = crate::protocol::NativeSession {
                output_start_seq,
                runtime_id,
                native_id: Some(native_id),
                managed: false,
                state: if head.lifecycle == crate::protocol::SessionLifecycle::Archived {
                    "archived"
                } else {
                    "running"
                }
                .into(),
                error: None,
            };
            let sid = id.to_owned();
            self.0
                .database
                .call(move |store| store.set_native_session(&sid, native))
                .await?;
        }
        if self.terminal(id).is_err() {
            let sid = id.to_owned();
            return self
                .0
                .database
                .call(move |store| store.archive_terminal_head(&sid))
                .await;
        }
        let sid = id.to_owned();
        self.0
            .database
            .call(move |store| store.set_native_state(&sid, "archiving", None))
            .await?;
        let result: Result<()> = async {
            self.terminal(id)?.stop().await?;
            let mut changes = self.0.changed.subscribe();
            tokio::time::timeout(Duration::from_secs(20), async {
                loop {
                    changes.borrow_and_update();
                    if self.terminal(id).is_err() {
                        return Ok::<(), Error>(());
                    }
                    changes.changed().await.map_err(|_| Error::Closed)?;
                }
            })
            .await
            .map_err(|_| Error::Timeout)?
        }
        .await;
        let sid = id.to_owned();
        match result {
            Ok(()) => {
                self.0
                    .database
                    .call(move |store| store.archive_terminal_head(&sid))
                    .await
            }
            Err(error) => {
                let detail = error.to_string();
                self.0
                    .database
                    .call(move |store| store.set_native_state(&sid, "failed", Some(detail)))
                    .await?;
                Err(error)
            }
        }
    }

    pub async fn resume(&self, id: &str) -> Result<SessionHead> {
        let _guard = self.0.lifecycle.try_lock().map_err(|_| Error::Busy)?;
        if self.terminal(id).is_ok() {
            return Err(Error::Conflict);
        }
        let sid = id.to_owned();
        let head = self
            .0
            .database
            .call(move |store| store.session(&sid))
            .await?;
        if head.lifecycle != crate::protocol::SessionLifecycle::Archived {
            return Err(Error::Conflict);
        }
        let old_runtime_id = head
            .native_session
            .as_ref()
            .map(|native| native.runtime_id.as_str())
            .unwrap_or(&head.id);
        let old_directory = self
            .0
            .database
            .directory()
            .join("terminal-hosts")
            .join(old_runtime_id);
        if host::owner_alive(&old_directory)? {
            if let Ok(host) = host::Host::attach(old_directory.clone()).await {
                let _ = Handle::Hosted(host).release().await;
            }
            for _ in 0..50 {
                if !host::owner_alive(&old_directory)? {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            if host::owner_alive(&old_directory)? {
                return Err(Error::Busy);
            }
        }
        let mut input = CreateTerminal {
            title: head.title.clone(),
            workspace: head.workspace.clone(),
            agent: Some(head.agent),
            command: None,
            size: TerminalSize {
                cols: 120,
                rows: 36,
            },
            account_id: head.account_id.clone(),
            model: head.model.clone(),
            effort: head.effort.clone(),
            approval_policy: head.approval_policy,
        };
        let spec = self.pty_program_for(&mut input).await?;
        let permit = self
            .0
            .slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| Error::Busy)?;
        let wait_for_managed_resume = head
            .native_session
            .as_ref()
            .is_some_and(|native| native.managed && native.native_id.is_some())
            && self.0.guard.is_some();
        let (head, terminal) = self.start(input, spec, Some(head)).await?;
        let runtime = self.clone();
        let saved = head.clone();
        tokio::spawn(async move {
            runtime.track(saved, terminal, permit).await;
        });
        if !wait_for_managed_resume {
            return Ok(head);
        }
        let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
        loop {
            let current = self.sync_native_binding(id).await?;
            if current.lifecycle == crate::protocol::SessionLifecycle::Archived {
                return Err(Error::Invalid(
                    "原生对话恢复失败；原历史已保留，请查看终端错误".into(),
                ));
            }
            if current
                .native_session
                .as_ref()
                .is_some_and(|native| native.state == "running")
            {
                return Ok(current);
            }
            if tokio::time::Instant::now() >= deadline {
                if let Ok(terminal) = self.terminal(id) {
                    let _ = terminal.stop().await;
                    let mut changes = self.0.changed.subscribe();
                    let _ = tokio::time::timeout(Duration::from_secs(5), async {
                        loop {
                            changes.borrow_and_update();
                            if self.terminal(id).is_err() {
                                break;
                            }
                            if changes.changed().await.is_err() {
                                break;
                            }
                        }
                    })
                    .await;
                }
                if let Ok(mut entries) = self.0.entries.lock() {
                    entries.remove(id);
                }
                let sid = id.to_owned();
                let _ = self
                    .0
                    .database
                    .call(move |store| store.set_native_state(&sid, "archived", None))
                    .await;
                return Err(Error::Feature(
                    "resume_unconfirmed".into(),
                    "尚未确认恢复；请打开终端完成原生 CLI 的确认，不要重复新建".into(),
                ));
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    pub async fn close(&self, id: &str) -> Result<()> {
        self.terminal(id)?.stop().await
    }

    pub async fn shutdown(&self) -> Result<()> {
        self.0.closed.store(true, Ordering::Release);
        self.0.changed.send_modify(|seq| *seq = seq.wrapping_add(1));
        let terminals: Vec<_> = self
            .0
            .entries
            .lock()
            .map_err(|_| Error::Closed)?
            .values()
            .cloned()
            .collect();
        for terminal in terminals {
            if !terminal.hosted() {
                terminal.stop().await?;
            }
        }
        let mut changed = self.0.changed.subscribe();
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                changed.borrow_and_update();
                if self.count() == 0 {
                    return;
                }
                if changed.changed().await.is_err() {
                    return;
                }
            }
        })
        .await
        .map_err(|_| Error::Timeout)?;
        if self.failed() {
            Err(Error::Closed)
        } else {
            Ok(())
        }
    }
}

fn shell_command(command: &str) -> Result<ProgramSpec> {
    if command.len() > 2000 || command.contains('\0') || command.trim().is_empty() {
        return Err(Error::Invalid("invalid terminal command".into()));
    }
    let shell = login_shell(default_shell());
    let shell = shell
        .into_string()
        .map_err(|_| Error::Invalid("shell path must be Unicode".into()))?;
    #[cfg(windows)]
    let args = if is_windows_powershell(&shell) {
        vec![
            "-NoLogo".into(),
            "-NoProfile".into(),
            "-Command".into(),
            command.to_owned(),
        ]
    } else {
        vec!["/d".into(), "/s".into(), "/c".into(), command.to_owned()]
    };
    #[cfg(not(windows))]
    let args = vec!["-c".into(), command.to_owned()];
    Ok(ProgramSpec {
        program: shell,
        args,
        environment: Vec::new(),
        account_id: None,
    })
}

fn configure_fork_picker(agent: crate::protocol::AgentKind, args: &mut Vec<String>) -> Result<()> {
    match agent {
        crate::protocol::AgentKind::Codex => args.insert(0, "fork".into()),
        crate::protocol::AgentKind::Claude => {
            args.extend(["--fork-session".into(), "--resume".into()]);
        }
        _ => return Err(Error::Invalid("此 Agent 不支持原生聊天分支".into())),
    }
    Ok(())
}

fn retryable_database_pressure(error: &Error) -> bool {
    match error {
        Error::Busy => true,
        Error::Backpressure(pressure) => pressure.resource.starts_with("database."),
        _ => false,
    }
}

fn normalize_selection(
    value: Option<&String>,
    maximum: usize,
    message: &'static str,
) -> Result<Option<String>> {
    let Some(value) = value else {
        return Ok(None);
    };
    if value.chars().count() > maximum || value.chars().any(|c| c.is_control()) {
        return Err(Error::Invalid(message.into()));
    }
    let value = value.trim();
    if value.is_empty() {
        return Err(Error::Invalid(message.into()));
    }
    Ok(Some(value.to_owned()))
}

fn push_env(env: &mut Vec<(String, String)>, key: &str, value: impl Into<String>) {
    env.retain(|(existing, _)| existing != key);
    env.push((key.into(), value.into()));
}

fn claude_binary() -> String {
    std::env::var("PROSPERO_CLAUDE_BIN").unwrap_or_else(|_| "claude".into())
}

fn codex_binary() -> String {
    std::env::var("PROSPERO_CODEX_BIN").unwrap_or_else(|_| "codex".into())
}

impl Terminals {
    async fn pty_program_for(&self, input: &mut CreateTerminal) -> Result<Option<ProgramSpec>> {
        let policy = input.approval_policy.unwrap_or_default();
        input.approval_policy = Some(policy);
        let Some(agent) = input.agent else {
            if input.account_id.is_some() || input.model.is_some() || input.effort.is_some() {
                return Err(Error::Invalid(
                    "terminal launch selection is invalid".into(),
                ));
            }
            return Ok(None);
        };
        let model = normalize_selection(input.model.as_ref(), 160, "模型无效")?;
        let effort = normalize_selection(input.effort.as_ref(), 80, "思考强度无效")?;
        if effort.is_some()
            && model.is_none()
            && !matches!(
                agent,
                crate::protocol::AgentKind::Codex | crate::protocol::AgentKind::Agy
            )
        {
            return Err(Error::Invalid("推理强度必须和启动模型一起指定".into()));
        }
        match (agent, input.command.as_deref()) {
            (crate::protocol::AgentKind::Shell, None) => {
                if input.account_id.is_some() || model.is_some() || effort.is_some() {
                    return Err(Error::Invalid(
                        "terminal launch selection is invalid".into(),
                    ));
                }
                Ok(None)
            }
            (
                crate::protocol::AgentKind::Shell | crate::protocol::AgentKind::Custom,
                Some(command),
            ) => {
                if input.account_id.is_some() || model.is_some() || effort.is_some() {
                    return Err(Error::Invalid(
                        "custom terminal launch selection is invalid".into(),
                    ));
                }
                Ok(Some(shell_command(command)?))
            }
            (crate::protocol::AgentKind::Custom, None) => {
                Err(Error::Invalid("custom agent requires a command".into()))
            }
            (_, Some(command)) => {
                if input.account_id.is_some() || model.is_some() || effort.is_some() {
                    return Err(Error::Invalid(
                        "custom terminal launch selection is invalid".into(),
                    ));
                }
                Ok(Some(shell_command(command)?))
            }
            (crate::protocol::AgentKind::Claude, None) => {
                let (mut environment, account_id, default_model, default_effort, profile) = self
                    .resolve_claude_terminal_account(input.account_id.clone())
                    .await?;
                let effective_model = model.or(default_model);
                let raw_effort = if input.effort.is_some() {
                    effort
                } else {
                    default_effort
                };
                let effective_effort = match profile.as_ref() {
                    Some(profile) => crate::accounts::profile::normalize_profile_effort(
                        profile,
                        raw_effort.as_deref(),
                    ),
                    None => raw_effort,
                };
                input.model = effective_model.clone();
                input.effort = effective_effort.clone();
                if let Some(model) = effective_model {
                    push_env(&mut environment, "ANTHROPIC_MODEL", model);
                }
                if let Some(effort) = effective_effort {
                    push_env(&mut environment, "CLAUDE_CODE_EFFORT_LEVEL", effort);
                }
                Ok(Some(ProgramSpec {
                    program: claude_binary(),
                    args: match policy {
                        crate::protocol::TerminalApprovalPolicy::Strict => {
                            vec!["--permission-mode".into(), "default".into()]
                        }
                        crate::protocol::TerminalApprovalPolicy::Standard => {
                            vec!["--permission-mode".into(), "acceptEdits".into()]
                        }
                        crate::protocol::TerminalApprovalPolicy::Yolo => {
                            vec!["--dangerously-skip-permissions".into()]
                        }
                    },
                    environment,
                    account_id,
                }))
            }
            (crate::protocol::AgentKind::Codex, None) => {
                let (environment, account_id, profile) = self
                    .resolve_codex_terminal_account(input.account_id.clone())
                    .await?;
                let mut effective_model = model.clone();
                let mut effective_effort = effort.clone();
                {
                    let data = self.0.database.directory().to_owned();
                    let target_id = account_id
                        .clone()
                        .unwrap_or_else(|| NATIVE_CODEX_ID.to_owned());
                    let profile_model = profile.as_ref().map(|p| p.model.clone());
                    let profile_caps = profile.as_ref().and_then(|p| p.model_capabilities.clone());
                    let has_profile = profile.is_some();
                    let override_defaults = tokio::task::spawn_blocking(move || {
                        let target = crate::accounts::config::ConfigTarget {
                            account_id: target_id,
                            model: profile_model,
                            model_capabilities: profile_caps,
                            active_sessions: 0,
                        };
                        crate::accounts::config::read_defaults(&data, &target).ok()
                    })
                    .await
                    .map_err(|_| Error::Closed)?;
                    if let Some((default_model, default_effort)) = override_defaults {
                        if !has_profile {
                            effective_model = effective_model.or(default_model);
                        }
                        effective_effort = effective_effort.or(default_effort);
                    }
                }
                if let Some((_, home)) = environment.iter().find(|(key, _)| key == "CODEX_HOME") {
                    let config_path = PathBuf::from(home).join("config.toml");
                    let defaults = tokio::task::spawn_blocking(move || {
                        let source = std::fs::read_to_string(config_path).ok()?;
                        let config = toml::from_str::<toml::Value>(&source).ok()?;
                        let selected = config
                            .get("profile")
                            .and_then(toml::Value::as_str)
                            .and_then(|name| config.get("profiles")?.get(name));
                        let value = |key: &str| {
                            selected
                                .and_then(|table| table.get(key))
                                .or_else(|| config.get(key))
                                .and_then(toml::Value::as_str)
                                .map(str::to_owned)
                        };
                        Some((value("model"), value("model_reasoning_effort")))
                    })
                    .await
                    .map_err(|_| Error::Closed)?;
                    if let Some((default_model, default_effort)) = defaults {
                        effective_model = effective_model.or(default_model);
                        effective_effort = effective_effort.or(default_effort);
                    }
                }
                if let Some(profile) = profile.as_ref() {
                    effective_effort = crate::accounts::profile::normalize_profile_effort(
                        profile,
                        effective_effort.as_deref(),
                    );
                }
                input.model = effective_model.clone();
                input.effort = effective_effort.clone();
                let mut args = match policy {
                    crate::protocol::TerminalApprovalPolicy::Strict => vec![
                        "--ask-for-approval".into(),
                        "untrusted".into(),
                        "--sandbox".into(),
                        "read-only".into(),
                    ],
                    crate::protocol::TerminalApprovalPolicy::Standard => vec![
                        "--ask-for-approval".into(),
                        "on-request".into(),
                        "--sandbox".into(),
                        "workspace-write".into(),
                    ],
                    crate::protocol::TerminalApprovalPolicy::Yolo => {
                        vec!["--dangerously-bypass-approvals-and-sandbox".into()]
                    }
                };
                args.extend([
                    "-c".into(),
                    format!(
                        "developer_instructions={}",
                        serde_json::to_string(
                            crate::cross_model_tool::CODEX_DEVELOPER_INSTRUCTIONS
                        )?
                    ),
                ]);
                // Keep Codex's own Ctrl-C and Ctrl-U bindings unless the daemon
                // was explicitly started with the legacy exit guard.
                if std::env::var_os("PROSPERO_CODEX_CTRL_C_GUARD").is_some_and(|v| v == "1") {
                    args.extend([
                        "-c".into(),
                        "tui.keymap.editor.kill_line_start=[]".into(),
                        "-c".into(),
                        super::CODEX_INTERRUPT_BINDING.into(),
                    ]);
                }
                if let Some(profile) = profile.as_ref() {
                    if profile.protocol() != "openai_responses" {
                        return Err(Error::Invalid(
                            "Codex PTY 仅支持 OpenAI Responses Profile".into(),
                        ));
                    }
                    args.extend(crate::accounts::profile::codex_app_server_args(profile));
                    input.model = Some(profile.model.clone());
                }
                if let Some(model) = effective_model {
                    let (resolved, daybreak) =
                        crate::agent::codex::parse_codex_daybreak_model(Some(&model));
                    let resolved_model = resolved.unwrap_or_else(|| model.clone());
                    input.model = Some(model.clone());
                    args.extend([
                        "-c".into(),
                        format!("model={}", serde_json::to_string(&resolved_model)?),
                    ]);
                    if daybreak && !args.iter().any(|arg| arg.trim() == "daybreak=true") {
                        args.extend(["-c".into(), "daybreak=true".into()]);
                    }
                }
                if let Some(effort) = effective_effort {
                    input.effort = Some(effort.clone());
                    args.extend([
                        "-c".into(),
                        format!("model_reasoning_effort={}", serde_json::to_string(&effort)?),
                    ]);
                }
                Ok(Some(ProgramSpec {
                    program: codex_binary(),
                    args,
                    environment,
                    account_id,
                }))
            }
            (crate::protocol::AgentKind::Opencode, None) => {
                if input.account_id.is_some() || model.is_some() || effort.is_some() {
                    return Err(Error::Invalid(
                        "terminal launch selection is invalid".into(),
                    ));
                }
                Ok(Some(ProgramSpec {
                    program: crate::agent::opencode::binary(),
                    args: Vec::new(),
                    environment: Vec::new(),
                    account_id: None,
                }))
            }
            (crate::protocol::AgentKind::Pi, None) => {
                let (environment, account_id, profile) = self
                    .resolve_pi_terminal_account(input.account_id.clone())
                    .await?;
                let effective_model = model.or_else(|| profile.as_ref().map(|p| p.model.clone()));
                let effective_effort = match profile.as_ref() {
                    Some(profile) => crate::accounts::profile::normalize_profile_effort(
                        profile,
                        effort.as_deref(),
                    ),
                    None => effort,
                };
                input.model = effective_model.clone();
                input.effort = effective_effort.clone();
                let mut args = Vec::new();
                if let Some(model) = effective_model {
                    // Use the provider registered in Pi's models.json, even for
                    // model IDs that contain a slash. Leave native choices alone.
                    let model_arg = if profile.as_ref().is_some_and(|p| p.model == model) {
                        environment
                            .iter()
                            .find(|(key, _)| key == "PROSPERO_API_PROFILE_MODEL")
                            .map(|(_, value)| value.clone())
                            .unwrap_or(model)
                    } else {
                        model
                    };
                    args.extend(["--model".into(), model_arg]);
                }
                if let Some(effort) = effective_effort {
                    let level = match effort.trim() {
                        "none" | "off" => "off",
                        "minimal" => "minimal",
                        "low" => "low",
                        "medium" => "medium",
                        "high" => "high",
                        "xhigh" | "max" | "ultra" => "xhigh",
                        other => other,
                    };
                    args.extend(["--thinking".into(), level.into()]);
                }
                Ok(Some(ProgramSpec {
                    program: crate::agent::pi::binary(),
                    args,
                    environment,
                    account_id,
                }))
            }
            (crate::protocol::AgentKind::Agy, None) => {
                let (environment, account_id, profile) = self
                    .resolve_agy_terminal_account(input.account_id.clone())
                    .await?;
                let model_effort_args = if let Some(profile) = profile.as_ref() {
                    input.model = Some(profile.model.clone());
                    input.effort = None;
                    vec!["--model".into(), profile.model.clone()]
                } else {
                    let (resolved_model, resolved_effort, args) =
                        crate::agent::agy::resolve_cli_model_and_effort_async(
                            model.as_deref(),
                            effort.as_deref(),
                        )
                        .await;
                    input.model = resolved_model;
                    input.effort = resolved_effort;
                    args
                };
                let mut args = match policy {
                    crate::protocol::TerminalApprovalPolicy::Strict => Vec::new(),
                    crate::protocol::TerminalApprovalPolicy::Standard => {
                        vec!["--mode".into(), "accept-edits".into()]
                    }
                    crate::protocol::TerminalApprovalPolicy::Yolo => {
                        vec!["--dangerously-skip-permissions".into()]
                    }
                };
                args.extend(model_effort_args);
                Ok(Some(ProgramSpec {
                    program: crate::agent::agy::binary(),
                    args,
                    environment,
                    account_id,
                }))
            }
            (crate::protocol::AgentKind::Grok, None) => {
                if input.account_id.is_some() || model.is_some() || effort.is_some() {
                    return Err(Error::Invalid(
                        "terminal launch selection is invalid".into(),
                    ));
                }
                Ok(Some(ProgramSpec {
                    program: "grok".into(),
                    args: Vec::new(),
                    environment: Vec::new(),
                    account_id: None,
                }))
            }
            (crate::protocol::AgentKind::Trae, None) => {
                if input.account_id.is_some() || model.is_some() || effort.is_some() {
                    return Err(Error::Invalid(
                        "terminal launch selection is invalid".into(),
                    ));
                }
                Ok(Some(ProgramSpec {
                    program: "trae-cli".into(),
                    args: vec!["interactive".into()],
                    environment: Vec::new(),
                    account_id: None,
                }))
            }
            (crate::protocol::AgentKind::Deepseek, None) => Err(Error::Invalid(
                "DeepSeek Harness only supports structured sessions".into(),
            )),
        }
    }

    async fn resolve_claude_terminal_account(
        &self,
        account_id: Option<String>,
    ) -> Result<(
        Vec<(String, String)>,
        Option<String>,
        Option<String>,
        Option<String>,
        Option<crate::accounts::ApiProfile>,
    )> {
        let Some(id) = account_id else {
            let data = self.0.database.directory().to_owned();
            let (env, (default_model, default_effort)) = tokio::task::spawn_blocking(move || {
                let env =
                    crate::accounts::managed::native_claude_environment(&data).unwrap_or_default();
                let target = crate::accounts::config::ConfigTarget {
                    account_id: crate::accounts::NATIVE_CLAUDE_ID.into(),
                    model: None,
                    model_capabilities: None,
                    active_sessions: 0,
                };
                let defaults =
                    crate::accounts::config::read_defaults(&data, &target).unwrap_or((None, None));
                (env, defaults)
            })
            .await
            .map_err(|_| Error::Closed)?;
            return Ok((env, None, default_model, default_effort, None));
        };
        if id == crate::accounts::NATIVE_CLAUDE_ID {
            let data = self.0.database.directory().to_owned();
            let (env, (default_model, default_effort)) = tokio::task::spawn_blocking(move || {
                let env =
                    crate::accounts::managed::native_claude_environment(&data).unwrap_or_default();
                let target = crate::accounts::config::ConfigTarget {
                    account_id: crate::accounts::NATIVE_CLAUDE_ID.into(),
                    model: None,
                    model_capabilities: None,
                    active_sessions: 0,
                };
                let defaults =
                    crate::accounts::config::read_defaults(&data, &target).unwrap_or((None, None));
                (env, defaults)
            })
            .await
            .map_err(|_| Error::Closed)?;
            return Ok((env, None, default_model, default_effort, None));
        };
        crate::database::validate_id(&id)?;
        let data = self.0.database.directory().to_owned();
        let record = self
            .0
            .database
            .call({
                let database = self.0.database.clone();
                let data = data.clone();
                let id = id.clone();
                move |store| {
                    if let Some(message) =
                        crate::accounts::source_bound_launch_error(&database, &id)?
                    {
                        return Err(Error::Invalid(message));
                    }
                    let record = store.managed_snapshot_row(&data, &id)?;
                    let target = crate::accounts::config::ConfigTarget {
                        account_id: record.id.clone(),
                        model: record
                            .api_profile
                            .as_ref()
                            .map(|profile| profile.model.clone()),
                        model_capabilities: record
                            .api_profile
                            .as_ref()
                            .and_then(|profile| profile.model_capabilities.clone()),
                        active_sessions: 0,
                    };
                    let (default_model, default_effort) =
                        crate::accounts::config::read_defaults(&data, &target)?;
                    let defaults = (target.model.or(default_model), default_effort);
                    Ok((record, defaults))
                }
            })
            .await?;
        let (record, (default_model, default_effort)) = record;
        let account_id = record.id.clone();
        let env_id = account_id.clone();
        let agent = record.agent;
        let profile = record.api_profile.clone();
        let env = tokio::task::spawn_blocking(move || match record.api_profile {
            Some(profile) => crate::accounts::managed::profile_account_environment(
                &data, &env_id, agent, &profile,
            ),
            None => crate::accounts::managed::claude_environment(&data, &env_id, false),
        })
        .await
        .map_err(|_| Error::Closed)??;
        Ok((
            env,
            Some(account_id),
            default_model,
            default_effort,
            profile,
        ))
    }

    async fn resolve_codex_terminal_account(
        &self,
        account_id: Option<String>,
    ) -> Result<(
        Vec<(String, String)>,
        Option<String>,
        Option<crate::accounts::ApiProfile>,
    )> {
        match account_id.as_deref() {
            None => Ok((Vec::new(), None, None)),
            Some(NATIVE_CODEX_ID) => {
                let data = self.0.database.directory().to_owned();
                let env = tokio::task::spawn_blocking(move || {
                    crate::agent::native_codex_terminal_environment(&data)
                })
                .await
                .map_err(|_| Error::Closed)??;
                Ok((env, Some(NATIVE_CODEX_ID.into()), None))
            }
            Some(account_id) => {
                let data = self.0.database.directory().to_owned();
                let id = account_id.to_owned();
                let record = self
                    .0
                    .database
                    .call({
                        let data = data.clone();
                        let id = id.clone();
                        move |store| store.managed_snapshot_row(&data, &id)
                    })
                    .await?;
                if record.agent != crate::protocol::AgentKind::Codex {
                    return Err(Error::Invalid("所选账号与 Agent 不匹配".into()));
                }
                let Some(profile) = record.api_profile else {
                    let env_id = record.id.clone();
                    let env = tokio::task::spawn_blocking(move || {
                        crate::accounts::managed::codex_subscription_environment(&data, &env_id)
                    })
                    .await
                    .map_err(|_| Error::Closed)??;
                    return Ok((env, Some(record.id), None));
                };
                if profile.protocol() != "openai_responses" {
                    return Err(Error::Invalid(
                        "Codex PTY 仅支持 OpenAI Responses Profile".into(),
                    ));
                }
                let env_id = record.id.clone();
                let env_profile = profile.clone();
                let agent = record.agent;
                let env = tokio::task::spawn_blocking(move || {
                    crate::accounts::managed::profile_account_environment(
                        &data,
                        &env_id,
                        agent,
                        &env_profile,
                    )
                })
                .await
                .map_err(|_| Error::Closed)??;
                Ok((env, Some(record.id), Some(profile)))
            }
        }
    }

    async fn resolve_pi_terminal_account(
        &self,
        account_id: Option<String>,
    ) -> Result<(
        Vec<(String, String)>,
        Option<String>,
        Option<crate::accounts::ApiProfile>,
    )> {
        match account_id.as_deref() {
            None => Ok((Vec::new(), None, None)),
            Some(crate::accounts::NATIVE_PI_ID) => {
                Ok((Vec::new(), Some(crate::accounts::NATIVE_PI_ID.into()), None))
            }
            Some(account_id) => {
                let data = self.0.database.directory().to_owned();
                let id = account_id.to_owned();
                let record = self
                    .0
                    .database
                    .call({
                        let database = self.0.database.clone();
                        let data = data.clone();
                        let id = id.clone();
                        move |store| {
                            if let Some(message) =
                                crate::accounts::source_bound_launch_error(&database, &id)?
                            {
                                return Err(Error::Invalid(message));
                            }
                            store.managed_snapshot_row(&data, &id)
                        }
                    })
                    .await?;
                let profile = record
                    .api_profile
                    .ok_or_else(|| Error::Invalid("所选账号不支持 Pi PTY".into()))?;
                if record.agent != crate::protocol::AgentKind::Pi {
                    return Err(Error::Invalid("所选账号与 Agent 不匹配".into()));
                }
                let env_id = record.id.clone();
                let env_profile = profile.clone();
                let agent = record.agent;
                let env = tokio::task::spawn_blocking(move || {
                    crate::accounts::managed::profile_account_environment(
                        &data,
                        &env_id,
                        agent,
                        &env_profile,
                    )
                })
                .await
                .map_err(|_| Error::Closed)??;
                Ok((env, Some(record.id), Some(profile)))
            }
        }
    }

    async fn resolve_agy_terminal_account(
        &self,
        account_id: Option<String>,
    ) -> Result<(
        Vec<(String, String)>,
        Option<String>,
        Option<crate::accounts::ApiProfile>,
    )> {
        match account_id.as_deref() {
            None | Some(crate::accounts::NATIVE_AGY_ID) => Ok((
                Vec::new(),
                Some(crate::accounts::NATIVE_AGY_ID.into()),
                None,
            )),
            Some(account_id) => {
                let data = self.0.database.directory().to_owned();
                let id = account_id.to_owned();
                let record = self
                    .0
                    .database
                    .call({
                        let database = self.0.database.clone();
                        let data = data.clone();
                        let id = id.clone();
                        move |store| {
                            if let Some(message) =
                                crate::accounts::source_bound_launch_error(&database, &id)?
                            {
                                return Err(Error::Invalid(message));
                            }
                            store.managed_snapshot_row(&data, &id)
                        }
                    })
                    .await?;
                let profile = record
                    .api_profile
                    .ok_or_else(|| Error::Invalid("所选账号不支持 Antigravity (agy) PTY".into()))?;
                if record.agent != crate::protocol::AgentKind::Agy
                    || profile.protocol() != "openai_chat_completions"
                {
                    return Err(Error::Invalid("所选账号与 Agent 不匹配".into()));
                }
                let env_id = record.id.clone();
                let env_profile = profile.clone();
                let agent = record.agent;
                let env = tokio::task::spawn_blocking(move || {
                    crate::accounts::managed::profile_account_environment(
                        &data,
                        &env_id,
                        agent,
                        &env_profile,
                    )
                })
                .await
                .map_err(|_| Error::Closed)??;
                Ok((env, Some(record.id), Some(profile)))
            }
        }
    }

    /// Switch an API-profile/model-source TUI (PTY) session to another model
    /// source route (same-engine or cross-engine) and restart the PTY in-place.
    pub async fn switch_model_source(
        &self,
        id: &str,
        input: crate::agent::AgentModelSourceSwitch,
    ) -> Result<crate::agent::AgentModelSourceSwitchResult> {
        let _guard = self.0.lifecycle.try_lock().map_err(|_| Error::Busy)?;
        crate::database::validate_id(id)?;
        crate::accounts::sources::validate_source_id(&input.source_id)?;
        crate::accounts::sources::validate_source_id(&input.route_id)?;
        if input.revision <= 0 {
            return Err(Error::Invalid("模型源版本无效".into()));
        }
        let requested_effort = match input.effort {
            Some(raw) => {
                if raw.chars().count() > 80 || raw.chars().any(char::is_control) {
                    return Err(Error::Invalid("思考强度无效".into()));
                }
                let trimmed = raw.trim();
                (!trimmed.is_empty()).then(|| trimmed.to_owned())
            }
            None => None,
        };

        let head = self.sync_native_binding(id).await?;
        if head.kind != crate::protocol::SessionKind::Pty
            || !matches!(
                head.agent,
                crate::protocol::AgentKind::Claude
                    | crate::protocol::AgentKind::Codex
                    | crate::protocol::AgentKind::Pi
                    | crate::protocol::AgentKind::Agy
            )
        {
            return Err(Error::Conflict);
        }

        let old_account_id = head.account_id.clone();
        let old_profile = match old_account_id.as_deref() {
            Some(acct_id)
                if !matches!(
                    acct_id,
                    crate::accounts::NATIVE_CLAUDE_ID
                        | NATIVE_CODEX_ID
                        | crate::accounts::NATIVE_PI_ID
                        | crate::accounts::NATIVE_AGY_ID
                ) =>
            {
                let data = self.0.database.directory().to_owned();
                let acct_id = acct_id.to_owned();
                self.0
                    .database
                    .call(move |store| Ok(store.managed_snapshot_row(&data, &acct_id)?.api_profile))
                    .await?
            }
            _ => None,
        };
        let Some(old_profile) = old_profile else {
            return Err(Error::Invalid(
                "仅 API 模型源会话支持会话内切换模型源".into(),
            ));
        };
        let previous_engine = head.agent;

        if input.agent == Some(crate::protocol::AgentKind::Opencode) {
            return Err(Error::Invalid(
                "OpenCode 仅支持结构化对话，TUI 终端请选择 Pi 或 Antigravity (agy)".into(),
            ));
        }

        let data = self.0.database.directory().to_owned();
        let source_id = input.source_id.clone();
        let route_id = input.route_id.clone();
        let revision = input.revision;
        let requested_credential_id = input
            .credential_id
            .clone()
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty());
        let requested_agent = input.agent;
        let current_agent = head.agent;

        let (
            target_account_id,
            target_agent,
            target_profile,
            source_name,
            route_name,
            resolved_credential_id,
            resolved_credential_name,
            route_default_effort,
        ) = self
            .0
            .database
            .call(move |store| {
                let accounts = store.list_managed_accounts(&data)?;
                let known = accounts
                    .iter()
                    .map(|account| account.id.clone())
                    .collect::<std::collections::HashSet<_>>();
                let account_agents = accounts
                    .into_iter()
                    .map(|account| (account.id, account.agent))
                    .collect::<HashMap<_, _>>();
                let mut sources = crate::accounts::sources::ModelSources::open(&data)?;
                let details = sources.route_details(
                    &source_id,
                    &route_id,
                    revision,
                    requested_credential_id.as_deref(),
                )?;
                let resolved_profile = details.profile;
                if resolved_profile
                    .model_capabilities
                    .as_ref()
                    .is_some_and(|caps| caps.tools == Some(false))
                {
                    return Err(Error::Invalid("此模型未启用 Agent 所需的工具调用".into()));
                }
                let target_agent = if let Some(agent) = requested_agent {
                    agent
                } else if crate::accounts::managed::validate_profile_agent(
                    current_agent,
                    &resolved_profile,
                )
                .is_ok()
                {
                    current_agent
                } else {
                    match resolved_profile.protocol() {
                        "anthropic" => crate::protocol::AgentKind::Claude,
                        "openai_responses" => crate::protocol::AgentKind::Codex,
                        "openai_chat_completions" => crate::protocol::AgentKind::Pi,
                        _ => crate::protocol::AgentKind::Codex,
                    }
                };
                if !matches!(
                    target_agent,
                    crate::protocol::AgentKind::Claude
                        | crate::protocol::AgentKind::Codex
                        | crate::protocol::AgentKind::Pi
                        | crate::protocol::AgentKind::Agy
                ) {
                    return Err(Error::Invalid("所选执行引擎不支持 TUI 终端会话".into()));
                }
                let outcome = sources.bind(
                    &source_id,
                    &route_id,
                    revision,
                    requested_credential_id.as_deref(),
                    Some(target_agent),
                    &known,
                    &account_agents,
                )?;
                let account_id = match outcome {
                    crate::accounts::sources::BindOutcome::Existing(id) => id,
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
                        account_id
                    }
                };
                let record = store.managed_snapshot_row(&data, &account_id)?;
                let target_profile = record
                    .api_profile
                    .ok_or_else(|| Error::Invalid("目标模型源未绑定有效的 API Profile".into()))?;
                Ok((
                    account_id,
                    target_agent,
                    target_profile,
                    details.source_name,
                    details.route_name,
                    details.credential_id,
                    details.credential_name,
                    details.default_effort,
                ))
            })
            .await?;

        let target_effort = if target_agent == crate::protocol::AgentKind::Agy {
            None
        } else {
            crate::accounts::profile::normalize_profile_effort(
                &target_profile,
                requested_effort
                    .as_deref()
                    .or(route_default_effort.as_deref()),
            )
        };

        let sid = id.to_owned();
        let size = self
            .0
            .database
            .call(move |store| store.terminal_size(&sid))
            .await?;
        let mut launch_input = CreateTerminal {
            title: head.title.clone(),
            workspace: head.workspace.clone(),
            agent: Some(target_agent),
            command: None,
            size,
            account_id: Some(target_account_id.clone()),
            model: Some(target_profile.model.clone()),
            effort: target_effort.clone(),
            approval_policy: head.approval_policy,
        };
        // Validate and prepare the target command before stopping the live PTY.
        let spec = self.pty_program_for(&mut launch_input).await?;

        if self.terminal(id).is_ok() {
            self.terminal(id)?.stop().await?;
            let mut changes = self.0.changed.subscribe();
            tokio::time::timeout(Duration::from_secs(20), async {
                loop {
                    changes.borrow_and_update();
                    if self.terminal(id).is_err() {
                        return Ok::<(), Error>(());
                    }
                    changes.changed().await.map_err(|_| Error::Closed)?;
                }
            })
            .await
            .map_err(|_| Error::Timeout)??;
        }

        let old_runtime_id = head
            .native_session
            .as_ref()
            .map(|native| native.runtime_id.as_str())
            .unwrap_or(&head.id);
        let old_directory = self
            .0
            .database
            .directory()
            .join("terminal-hosts")
            .join(old_runtime_id);
        if host::owner_alive(&old_directory)? {
            if let Ok(host) = host::Host::attach(old_directory.clone()).await {
                let _ = Handle::Hosted(host).release().await;
            }
            for _ in 0..50 {
                if !host::owner_alive(&old_directory)? {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            if host::owner_alive(&old_directory)? {
                return Err(Error::Busy);
            }
        }

        let latest_head = self.sync_native_binding(id).await?;
        if latest_head.lifecycle != crate::protocol::SessionLifecycle::Archived {
            let sid = id.to_owned();
            self.0
                .database
                .call(move |store| store.archive_terminal_head(&sid))
                .await?;
        }

        let old_native_id = latest_head
            .native_session
            .as_ref()
            .and_then(|native| native.native_id.clone());
        let same_account = old_account_id.as_deref() == Some(target_account_id.as_str());
        let (next_native_id, handoff_mode) = if same_account {
            let mode = if old_native_id.is_some() {
                "native"
            } else {
                "fresh"
            };
            (old_native_id, mode.to_owned())
        } else if previous_engine == target_agent
            && let Some(old_id) = old_native_id
        {
            let migrated = match target_agent {
                crate::protocol::AgentKind::Claude => {
                    if let (Some(old_acct), Some(new_env)) = (
                        old_account_id.clone(),
                        spec.as_ref().map(|item| item.environment.clone()),
                    ) {
                        let data = self.0.database.directory().to_owned();
                        let old_env = tokio::task::spawn_blocking(move || {
                            crate::accounts::managed::profile_account_environment(
                                &data,
                                &old_acct,
                                crate::protocol::AgentKind::Claude,
                                &old_profile,
                            )
                        })
                        .await
                        .ok()
                        .and_then(Result::ok);
                        if let Some((old_dir, new_dir)) = old_env.and_then(|env| {
                            Some((
                                crate::agent::claude::resolve_claude_config_dir(&env)?,
                                crate::agent::claude::resolve_claude_config_dir(&new_env)?,
                            ))
                        }) {
                            let workspace = latest_head.workspace.clone();
                            tokio::task::spawn_blocking(move || {
                                crate::agent::claude::migrate_session_file_to_config_dir(
                                    &old_dir, &new_dir, &workspace, &old_id, true,
                                )
                            })
                            .await
                            .ok()
                            .and_then(Result::ok)
                        } else {
                            None
                        }
                    } else {
                        None
                    }
                }
                crate::protocol::AgentKind::Pi => {
                    if let (Some(old_acct), Some(new_env)) = (
                        old_account_id.clone(),
                        spec.as_ref().map(|item| item.environment.clone()),
                    ) {
                        let data = self.0.database.directory().to_owned();
                        let old_env = tokio::task::spawn_blocking(move || {
                            crate::accounts::managed::profile_account_environment(
                                &data,
                                &old_acct,
                                crate::protocol::AgentKind::Pi,
                                &old_profile,
                            )
                        })
                        .await
                        .ok()
                        .and_then(Result::ok);
                        if let Some(old_env) = old_env {
                            let workspace = latest_head.workspace.clone();
                            tokio::task::spawn_blocking(move || {
                                crate::agent::pi::migrate_session_file(
                                    &old_env, &new_env, &workspace, &old_id,
                                )
                            })
                            .await
                            .ok()
                            .and_then(Result::ok)
                        } else {
                            None
                        }
                    } else {
                        None
                    }
                }
                crate::protocol::AgentKind::Agy => Some(old_id),
                _ => None,
            };
            match migrated {
                Some(new_id) => (Some(new_id), "native".to_owned()),
                None => (None, "fresh".to_owned()),
            }
        } else {
            (None, "fresh".to_owned())
        };

        let sid = id.to_owned();
        let target_acct_for_prepare = target_account_id.clone();
        let target_model_for_prepare = target_profile.model.clone();
        let target_effort_for_prepare = target_effort.clone();
        let prepared_head = self
            .0
            .database
            .call(move |store| {
                store.prepare_terminal_model_source_switch(
                    &sid,
                    target_agent,
                    &target_acct_for_prepare,
                    &target_model_for_prepare,
                    target_effort_for_prepare.as_deref(),
                    next_native_id.as_deref(),
                )
            })
            .await?;

        let permit = self
            .0
            .slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| Error::Busy)?;
        let (started_head, terminal) = self.start(launch_input, spec, Some(prepared_head)).await?;
        let runtime = self.clone();
        tokio::spawn(async move {
            runtime.track(started_head, terminal, permit).await;
        });

        Ok(crate::agent::AgentModelSourceSwitchResult {
            account_id: target_account_id,
            agent: target_agent,
            engine: target_agent,
            previous_engine,
            current_model: target_profile.model,
            current_effort: target_effort,
            source_id: input.source_id,
            route_id: input.route_id,
            source_name,
            route_name,
            credential_id: resolved_credential_id,
            credential_name: resolved_credential_name,
            handoff_mode,
        })
    }
}

fn login_shell(shell: Option<OsString>) -> OsString {
    #[cfg(windows)]
    {
        let shell = shell
            .or_else(|| std::env::var_os("COMSPEC"))
            .or_else(|| std::env::var_os("ComSpec"));
        let Some(shell) = shell else {
            return "cmd.exe".into();
        };
        let value = shell.to_string_lossy();
        if value.contains('\0') || value.trim().is_empty() {
            return "cmd.exe".into();
        }
        shell
    }
    #[cfg(not(windows))]
    {
        let Some(shell) = shell else {
            return "/bin/sh".into();
        };
        let path = Path::new(&shell);
        if !path.is_absolute() {
            return "/bin/sh".into();
        }
        let allowed = path
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| {
                matches!(
                    name,
                    "sh" | "bash" | "zsh" | "dash" | "ksh" | "fish" | "csh" | "tcsh"
                )
            });
        if allowed { shell } else { "/bin/sh".into() }
    }
}

fn default_shell() -> Option<OsString> {
    #[cfg(windows)]
    {
        std::env::var_os("COMSPEC")
            .or_else(|| std::env::var_os("ComSpec"))
            .or_else(|| std::env::var_os("SHELL"))
    }
    #[cfg(not(windows))]
    {
        // A daemon started by launchd need not have SHELL. Ask the system
        // for the login shell in that case, just as a new terminal would.
        Some(
            portable_pty::CommandBuilder::new_default_prog()
                .get_shell()
                .into(),
        )
    }
}

fn login_shell_command(shell: OsString) -> portable_pty::CommandBuilder {
    let mut command = portable_pty::CommandBuilder::new(shell.clone());
    #[cfg(windows)]
    {
        let shell = shell.to_string_lossy();
        if is_windows_powershell(&shell) {
            command.arg("-NoLogo");
        } else {
            command.arg("/d");
        }
    }
    #[cfg(not(windows))]
    {
        command.env("SHELL", shell);
        command.arg("-l");
    }
    command
}

#[cfg(windows)]
fn is_windows_powershell(shell: &str) -> bool {
    let name = Path::new(shell)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or(shell)
        .to_ascii_lowercase();
    matches!(
        name.as_str(),
        "powershell.exe" | "pwsh.exe" | "powershell" | "pwsh"
    )
}

#[cfg(test)]
mod tests {
    use super::{default_shell, login_shell};
    use std::ffi::OsString;

    #[tokio::test]
    async fn approval_policies_control_agent_launch_arguments() {
        use crate::protocol::{AgentKind, TerminalApprovalPolicy};
        let directory = tempfile::tempdir().unwrap();
        let database = crate::worker::Database::open(directory.path().into())
            .await
            .unwrap();
        let runtime = super::Terminals::new(database.clone());
        for (agent, policy, expected) in [
            (
                AgentKind::Claude,
                TerminalApprovalPolicy::Strict,
                vec!["--permission-mode", "default"],
            ),
            (
                AgentKind::Claude,
                TerminalApprovalPolicy::Standard,
                vec!["--permission-mode", "acceptEdits"],
            ),
            (
                AgentKind::Claude,
                TerminalApprovalPolicy::Yolo,
                vec!["--dangerously-skip-permissions"],
            ),
            (
                AgentKind::Codex,
                TerminalApprovalPolicy::Strict,
                vec!["--ask-for-approval", "untrusted", "--sandbox", "read-only"],
            ),
            (
                AgentKind::Codex,
                TerminalApprovalPolicy::Standard,
                vec![
                    "--ask-for-approval",
                    "on-request",
                    "--sandbox",
                    "workspace-write",
                ],
            ),
            (
                AgentKind::Codex,
                TerminalApprovalPolicy::Yolo,
                vec!["--dangerously-bypass-approvals-and-sandbox"],
            ),
        ] {
            let mut input = super::CreateTerminal {
                title: "policy".into(),
                workspace: directory.path().to_string_lossy().into_owned(),
                size: super::TerminalSize { cols: 80, rows: 24 },
                agent: Some(agent),
                command: None,
                account_id: None,
                model: None,
                effort: None,
                approval_policy: Some(policy),
            };
            let spec = runtime.pty_program_for(&mut input).await.unwrap().unwrap();
            assert_eq!(&spec.args[..expected.len()], expected.as_slice());
            assert_eq!(input.approval_policy, Some(policy));
        }
        database.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn native_codex_effort_uses_cli_default_model() {
        use crate::protocol::{AgentKind, TerminalApprovalPolicy};
        let directory = tempfile::tempdir().unwrap();
        let source_home = tempfile::tempdir().unwrap();
        std::fs::write(
            source_home.path().join("config.toml"),
            "model_reasoning_effort = 'high'\n",
        )
        .unwrap();
        let previous = std::env::var_os("CODEX_HOME");
        unsafe { std::env::set_var("CODEX_HOME", source_home.path()) };
        let database = crate::worker::Database::open(directory.path().into())
            .await
            .unwrap();
        let runtime = super::Terminals::new(database.clone());
        let mut input = super::CreateTerminal {
            title: "native default".into(),
            workspace: directory.path().to_string_lossy().into_owned(),
            size: super::TerminalSize { cols: 80, rows: 24 },
            agent: Some(AgentKind::Codex),
            command: None,
            account_id: Some("native-codex".into()),
            model: None,
            effort: Some("high".into()),
            approval_policy: Some(TerminalApprovalPolicy::Standard),
        };
        let spec = runtime.pty_program_for(&mut input).await.unwrap().unwrap();
        assert!(!spec.args.iter().any(|arg| arg == "model=\""));
        assert!(
            spec.args
                .iter()
                .any(|arg| arg == "model_reasoning_effort=\"high\"")
        );
        assert_eq!(input.model, None);
        assert_eq!(input.effort.as_deref(), Some("high"));
        database.shutdown().await.unwrap();
        unsafe {
            match previous {
                Some(value) => std::env::set_var("CODEX_HOME", value),
                None => std::env::remove_var("CODEX_HOME"),
            }
        }
    }

    #[cfg(not(windows))]
    #[test]
    fn login_shell_rejects_non_shell() {
        assert_eq!(
            login_shell(Some(OsString::from("/bin/cat"))),
            OsString::from("/bin/sh")
        );
    }

    #[cfg(not(windows))]
    #[test]
    fn login_shell_rejects_relative_path() {
        assert_eq!(
            login_shell(Some(OsString::from("zsh"))),
            OsString::from("/bin/sh")
        );
    }

    #[test]
    fn login_shell_accepts_known_shell() {
        assert_eq!(
            login_shell(Some(OsString::from("/bin/zsh"))),
            OsString::from("/bin/zsh")
        );
    }

    #[cfg(windows)]
    #[test]
    fn login_shell_accepts_windows_command_processor() {
        assert_eq!(
            login_shell(Some(OsString::from("cmd.exe"))),
            OsString::from("cmd.exe")
        );
    }

    #[test]
    fn default_shell_is_available() {
        assert!(!default_shell().unwrap_or_default().is_empty());
    }
}

#[cfg(test)]
mod turn_tests {
    use super::*;
    use crate::protocol::AgentKind;

    #[tokio::test]
    async fn hooks_override_repaint_and_legacy_submission_yields_to_completion() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("turn.activity");
        let now = crate::database::now();
        for invalid in [
            "",
            "12 noise",
            "oops finished",
            "-1 working",
            "99999999999999999 waiting",
        ] {
            std::fs::write(&path, invalid).unwrap();
            assert_eq!(read_turn(Some(&path)).await, None);
        }
        std::fs::write(&path, format!("{now} waiting")).unwrap();
        let waiting = read_turn(Some(&path)).await;
        let done = Some((now + 1, "finished".to_owned()));
        assert_eq!(
            current_turn(AgentKind::Claude, waiting, done.clone(), now),
            Some((now, "waiting".into()))
        );
        let submitted = Some((now, "working".to_owned()));
        assert_eq!(
            current_turn(AgentKind::Agy, submitted.clone(), done.clone(), now),
            done
        );
        assert_eq!(
            current_turn(AgentKind::Agy, submitted, None, now + ACTIVITY_IDLE_MS),
            None
        );
    }
}
