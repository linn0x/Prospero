#![cfg(unix)]

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use axum::body::{Body, to_bytes};
use axum::http::{Request, StatusCode};
use base64::{Engine, engine::general_purpose::STANDARD};
use prosperod_rs::{
    auth::Token,
    database::Store,
    error::Error,
    protocol::{SessionLifecycle, SessionStatus},
    server::Api,
    terminal::{
        CreateTerminal, TerminalEvent, TerminalInput, TerminalQuery, TerminalSize,
        runtime::Terminals,
    },
    worker::{Database, DatabaseOptions},
};
use serde_json::{Value, json};
use tempfile::TempDir;
use tower::ServiceExt;

static ENV_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[tokio::test]
async fn terminal_fork_route_opens_native_picker_without_mutating_source() {
    let _lock = ENV_LOCK.lock().await;
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let api = Api::new(database.clone(), Token::parse("1".repeat(64)).unwrap());
    let cli = directory.path().join("fork-picker.py");
    let capture = directory.path().join("fork.json");
    executable_script(
        &cli,
        r#"#!/usr/bin/env python3
import json, os, sys
with open(os.environ["CAPTURE"], "w") as f:
    json.dump({"args": sys.argv[1:], "cwd": os.getcwd(),
               "model": os.getenv("ANTHROPIC_MODEL"),
               "effort": os.getenv("CLAUDE_CODE_EFFORT_LEVEL")}, f)
"#,
    );
    let _env = EnvGuard::new(vec!["PROSPERO_CODEX_BIN", "PROSPERO_CLAUDE_BIN", "CAPTURE"]);
    unsafe {
        std::env::set_var("PROSPERO_CODEX_BIN", &cli);
        std::env::set_var("PROSPERO_CLAUDE_BIN", &cli);
        std::env::set_var("CAPTURE", &capture);
    }
    for agent in [
        prosperod_rs::protocol::AgentKind::Codex,
        prosperod_rs::protocol::AgentKind::Claude,
    ] {
        let mut launch = input(&workspace);
        launch.agent = Some(agent);
        launch.model = Some("test-model".into());
        launch.effort = Some("high".into());
        let source = database
            .call(move |store| store.create_terminal(launch))
            .await
            .unwrap();
        let (status, branch) = request(
            &api,
            &"1".repeat(64),
            "POST",
            &format!("/v1/agent-sessions/{}/fork", source.id),
            json!({}),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{branch}");
        settled(&api.terminals).await;
        let captured = wait_for_json(&capture).await;
        assert_ne!(branch["id"], source.id);
        assert_eq!(branch["kind"], "pty");
        assert_eq!(branch["model"], "test-model");
        assert_eq!(branch["effort"], "high");
        assert_eq!(
            captured["cwd"],
            std::fs::canonicalize(workspace.path())
                .unwrap()
                .to_str()
                .unwrap()
        );
        let args = captured["args"].as_array().unwrap();
        assert!(!args.contains(&json!("--last")));
        assert!(!args.contains(&json!("--continue")));
        if agent == prosperod_rs::protocol::AgentKind::Codex {
            assert_eq!(args[0], "fork");
            assert!(args.contains(&json!("model=\"test-model\"")));
        } else {
            assert!(args.contains(&json!("--fork-session")));
            assert_eq!(args.last().unwrap(), "--resume");
            assert_eq!(captured["model"], "test-model");
        }
        let source_id = source.id.clone();
        let unchanged = database
            .call(move |store| store.session(&source_id))
            .await
            .unwrap();
        assert_eq!(unchanged.revision, source.revision);
        assert_eq!(unchanged.status, source.status);
        std::fs::remove_file(&capture).unwrap();
    }
    api.terminals.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn pi_terminal_can_link_before_archive_and_resume_the_same_file() {
    let _lock = ENV_LOCK.lock().await;
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let sessions = directory.path().join("custom-pi-sessions");
    std::fs::create_dir(&sessions).unwrap();
    let native = uuid::Uuid::new_v4().to_string();
    let saved = sessions.join(format!("2026_{native}.jsonl"));
    let header = json!({"type":"session","id":native,"cwd":workspace.path()});
    std::fs::write(&saved, header.to_string()).unwrap();
    let cli = directory.path().join("pi");
    let capture = directory.path().join("resume.json");
    executable_script(
        &cli,
        r#"#!/usr/bin/env python3
import json, os, sys
if "--session" in sys.argv:
    with open(os.environ["CAPTURE"], "w") as file:
        json.dump(sys.argv[1:], file)
else:
    sys.stdin.readline()
"#,
    );
    let _env = EnvGuard::new(vec![
        "PROSPERO_PI_BIN",
        "PI_CODING_AGENT_SESSION_DIR",
        "CAPTURE",
    ]);
    unsafe {
        std::env::set_var("PROSPERO_PI_BIN", &cli);
        std::env::set_var("PI_CODING_AGENT_SESSION_DIR", &sessions);
        std::env::set_var("CAPTURE", &capture);
    }
    let database = Database::open(directory.path().into()).await.unwrap();
    let api = Api::new(database.clone(), Token::parse("1".repeat(64)).unwrap());
    let mut launch = input(&workspace);
    launch.agent = Some(prosperod_rs::protocol::AgentKind::Pi);
    launch.model = Some("test-model".into());
    let id = api.terminals.create(launch).await.unwrap().id;
    let found = api
        .terminals
        .native_candidates(&id, "".into())
        .await
        .unwrap();
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].id, native);
    let linked = api
        .terminals
        .archive(&id, Some(native.clone()))
        .await
        .unwrap();
    assert_eq!(linked.native_session.unwrap().native_id, Some(native));
    api.terminals.resume(&id).await.unwrap();
    settled(&api.terminals).await;
    assert_eq!(
        wait_for_json(&capture).await,
        json!(["--model", "test-model", "--session", saved])
    );
    api.terminals.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

struct EnvGuard {
    keys: Vec<&'static str>,
}

impl EnvGuard {
    fn new(keys: Vec<&'static str>) -> Self {
        Self { keys }
    }
}

impl Drop for EnvGuard {
    fn drop(&mut self) {
        unsafe {
            for key in &self.keys {
                std::env::remove_var(key);
            }
        }
    }
}

fn executable_script(path: &std::path::Path, body: &str) {
    std::fs::write(path, body).unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755)).unwrap();
}

async fn wait_for_json(path: &std::path::Path) -> Value {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    loop {
        if let Ok(body) = std::fs::read_to_string(path) {
            return serde_json::from_str(&body).unwrap();
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "capture never appeared"
        );
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
}

fn input(directory: &TempDir) -> CreateTerminal {
    CreateTerminal {
        title: "Test terminal".into(),
        workspace: directory.path().to_str().unwrap().into(),
        size: TerminalSize { cols: 80, rows: 24 },
        agent: None,
        command: None,
        account_id: None,
        model: None,
        effort: None,
        approval_policy: None,
    }
}

async fn settled(runtime: &Terminals) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while runtime.count() > 0 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
}

async fn stable_checkpoint_count(connection: &rusqlite::Connection) -> i64 {
    let mut count = -1;
    let mut stable_since = tokio::time::Instant::now();
    loop {
        let latest = connection
            .query_row("SELECT count(*) FROM checkpoint_writes", [], |row| {
                row.get::<_, i64>(0)
            })
            .unwrap();
        if latest != count {
            count = latest;
            stable_since = tokio::time::Instant::now();
        // The live loop coalesces output behind a 250ms quiet window, then
        // goes through a semaphore permit, spawn_blocking and the single DB
        // worker thread. Under full-suite parallel load that tail write can
        // land well over a second after the previous one, so require a window
        // comfortably larger than the debounce plus scheduling slack.
        } else if stable_since.elapsed() >= Duration::from_millis(1800) {
            return count;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
}

#[tokio::test]
async fn transient_database_backpressure_does_not_fail_a_live_terminal() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open_with_options(
        directory.path().into(),
        None,
        DatabaseOptions {
            background_queue_capacity: 1,
            background_waiter_capacity: 4,
            background_enqueue_timeout: Duration::from_millis(30),
            ..Default::default()
        },
    )
    .await
    .unwrap();
    let runtime = Terminals::new(database.clone());
    let mut request = input(&workspace);
    request.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    request.command = Some("while :; do printf tick; sleep 0.05; done".into());
    let head = runtime.create(request).await.unwrap();
    tokio::time::sleep(Duration::from_millis(400)).await;
    let (release, blocked) = std::sync::mpsc::channel();
    let (started, ready) = tokio::sync::oneshot::channel();
    let clone = database.clone();
    let blocker = tokio::spawn(async move {
        clone
            .call_control("test.block", move |_| {
                let _ = started.send(());
                blocked.recv_timeout(Duration::from_secs(5)).unwrap();
                Ok(())
            })
            .await
    });
    ready.await.unwrap();
    let clone = database.clone();
    let queued = tokio::spawn(async move { clone.call_background("test.fill", |_| Ok(())).await });
    tokio::time::sleep(Duration::from_millis(1200)).await;
    assert!(database.metrics().database_rejected_total > 0);
    assert!(runtime.check().is_ok());
    assert_eq!(runtime.count(), 1);
    assert!(
        !runtime
            .read(head.id.clone(), TerminalQuery::default())
            .await
            .unwrap()
            .exited
    );
    runtime.close(&head.id).await.unwrap();
    tokio::time::sleep(Duration::from_millis(1400)).await;
    assert!(runtime.check().is_ok());
    assert_eq!(runtime.count(), 1);
    release.send(()).unwrap();
    blocker.await.unwrap().unwrap();
    queued.await.unwrap().unwrap();
    settled(&runtime).await;
    assert!(runtime.check().is_ok());
    let id = head.id;
    assert_eq!(
        database
            .call(move |store| Ok(store.session(&id)?.lifecycle))
            .await
            .unwrap(),
        SessionLifecycle::Archived
    );
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn terminal_activity_resumes_after_database_backpressure() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open_with_options(
        directory.path().into(),
        None,
        DatabaseOptions {
            background_queue_capacity: 1,
            background_waiter_capacity: 4,
            background_enqueue_timeout: Duration::from_millis(30),
            ..Default::default()
        },
    )
    .await
    .unwrap();
    let runtime = Terminals::new(database.clone());
    let mut request = input(&workspace);
    request.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    request.command = Some("sleep 0.8; printf 'working\\n'; sleep 30".into());
    let head = runtime.create(request).await.unwrap();
    tokio::time::sleep(Duration::from_millis(200)).await;
    let (release, blocked) = std::sync::mpsc::channel();
    let (started, ready) = tokio::sync::oneshot::channel();
    let clone = database.clone();
    let blocker = tokio::spawn(async move {
        clone
            .call_control("test.block", move |_| {
                let _ = started.send(());
                blocked.recv_timeout(Duration::from_secs(5)).unwrap();
                Ok(())
            })
            .await
    });
    ready.await.unwrap();
    let clone = database.clone();
    let queued = tokio::spawn(async move { clone.call_background("test.fill", |_| Ok(())).await });
    tokio::time::sleep(Duration::from_millis(1200)).await;
    assert!(database.metrics().database_rejected_total > 0);
    assert!(runtime.check().is_ok());
    release.send(()).unwrap();
    blocker.await.unwrap().unwrap();
    queued.await.unwrap().unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let id = head.id.clone();
            if database
                .call(move |store| Ok(store.session(&id)?.busy_since))
                .await
                .unwrap()
                .is_some()
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    })
    .await
    .unwrap();
    runtime.close(&head.id).await.unwrap();
    settled(&runtime).await;
    assert!(runtime.check().is_ok());
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn completed_terminal_is_archived_and_output_survives_restart() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let mut spec = input(&workspace);
    spec.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    spec.command = Some("printf 'READY\\n'; read value; printf 'runtime-marker\\n'; exit 0".into());
    let head = runtime.create(spec).await.unwrap();
    assert_eq!(head.status, SessionStatus::Running);
    assert_eq!(runtime.count(), 1);
    tokio::time::timeout(Duration::from_secs(5), async {
        let mut cursor = 0;
        let mut bytes = Vec::new();
        loop {
            let page = runtime
                .read(
                    head.id.clone(),
                    TerminalQuery {
                        after_seq: Some(cursor),
                        wait_ms: Some(100),
                    },
                )
                .await
                .unwrap();
            cursor = page.next_seq;
            bytes.extend(
                page.events
                    .into_iter()
                    .filter_map(|event| match event {
                        TerminalEvent::Output { data_b64 } => {
                            Some(STANDARD.decode(data_b64).unwrap())
                        }
                        _ => None,
                    })
                    .flatten(),
            );
            if String::from_utf8_lossy(&bytes).contains("READY") {
                break;
            }
            assert!(!page.exited, "receiver exited before READY");
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    runtime
        .input(
            &head.id,
            TerminalInput {
                data_b64: STANDARD.encode("continue\n"),
            },
        )
        .await
        .unwrap();
    settled(&runtime).await;
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
    drop(runtime);
    drop(database);
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let id = head.id.clone();
    let result = database
        .call(move |store| store.session(&id))
        .await
        .unwrap();
    assert_eq!(result.lifecycle, SessionLifecycle::Archived);
    assert_eq!(result.status, SessionStatus::Completed);
    let page = runtime
        .read(head.id, TerminalQuery::default())
        .await
        .unwrap();
    assert!(page.exited);
    assert_eq!(page.exit_code, Some(0));
    let bytes: Vec<u8> = page
        .events
        .into_iter()
        .filter_map(|event| match event {
            TerminalEvent::Output { data_b64 } => Some(STANDARD.decode(data_b64).unwrap()),
            _ => None,
        })
        .flatten()
        .collect();
    assert!(String::from_utf8_lossy(&bytes).contains("runtime-marker"));
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn terminal_busy_since_tracks_live_activity() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let mut launch = input(&workspace);
    launch.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    launch.command = Some("printf 'working\\n'; sleep 60".into());
    let head = runtime.create(launch).await.unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    let busy = loop {
        let id = head.id.clone();
        let busy = database
            .call(move |store| Ok(store.session(&id)?.busy_since))
            .await
            .unwrap();
        if busy.is_some() {
            break busy;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "terminal busySince was not persisted",
        );
        tokio::time::sleep(Duration::from_millis(25)).await;
    };
    assert!(busy.unwrap() >= head.created_at);
    runtime.close(&head.id).await.unwrap();
    settled(&runtime).await;
    let id = head.id.clone();
    let finished = database
        .call(move |store| store.session(&id))
        .await
        .unwrap();
    assert_eq!(finished.busy_since, None);
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn manual_agent_reclaim_requires_a_recognized_idle_prompt() {
    let _lock = ENV_LOCK.lock().await;
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let idle_cli = directory.path().join("idle-codex.py");
    let busy_cli = directory.path().join("busy-codex.py");
    executable_script(
        &idle_cli,
        "#!/usr/bin/env python3\nimport time\nprint('\\n' * 24 + 'Ask Codex to do anything', flush=True)\ntime.sleep(60)\n",
    );
    executable_script(
        &busy_cli,
        "#!/usr/bin/env python3\nimport time\nprint('working without a prompt', flush=True)\ntime.sleep(60)\n",
    );
    let _env = EnvGuard::new(vec!["PROSPERO_CODEX_BIN"]);
    unsafe { std::env::set_var("PROSPERO_CODEX_BIN", &idle_cli) };
    let mut idle_input = input(&workspace);
    idle_input.agent = Some(prosperod_rs::protocol::AgentKind::Codex);
    let idle = runtime.create(idle_input).await.unwrap();
    unsafe { std::env::set_var("PROSPERO_CODEX_BIN", &busy_cli) };
    let mut busy_input = input(&workspace);
    busy_input.agent = Some(prosperod_rs::protocol::AgentKind::Codex);
    let busy = runtime.create(busy_input).await.unwrap();

    for id in [&idle.id, &busy.id] {
        tokio::time::timeout(Duration::from_secs(15), async {
            loop {
                let page = runtime
                    .read(id.clone(), TerminalQuery::default())
                    .await
                    .unwrap();
                if page.latest_seq > 0 {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
    }

    assert_eq!(runtime.reclaim_idle_manual(i64::MAX, 2).await.unwrap(), 0);
    let connection = rusqlite::Connection::open(directory.path().join("prospero.sqlite")).unwrap();
    for id in [&idle.id, &busy.id] {
        let native = serde_json::json!({"runtimeId":id,"nativeId":uuid::Uuid::new_v4().to_string(),"managed":false,"state":"running","error":null});
        connection.execute("UPDATE session_heads SET payload=json_set(payload,'$.nativeSession',json(?1)) WHERE id=?2", rusqlite::params![native.to_string(), id]).unwrap();
    }
    drop(connection);
    assert_eq!(
        runtime
            .reclaim_idle_manual(
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap()
                    .as_millis() as i64
                    + 1,
                2,
            )
            .await
            .unwrap(),
        1
    );
    tokio::time::timeout(Duration::from_secs(5), async {
        while runtime.count() != 1 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    let idle_head = database
        .call({
            let id = idle.id.clone();
            move |store| store.session(&id)
        })
        .await
        .unwrap();
    assert_eq!(idle_head.lifecycle, SessionLifecycle::Archived);
    let busy_head = database
        .call({
            let id = busy.id.clone();
            move |store| store.session(&id)
        })
        .await
        .unwrap();
    assert_eq!(busy_head.lifecycle, SessionLifecycle::Active);
    runtime.close(&busy.id).await.unwrap();
    settled(&runtime).await;
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn custom_terminal_command_runs_and_archives() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let mut input = input(&workspace);
    input.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    input.command = Some("printf 'custom-marker\\n'".into());
    let head = runtime.create(input).await.unwrap();
    assert_eq!(head.agent, prosperod_rs::protocol::AgentKind::Custom);
    settled(&runtime).await;
    let page = runtime
        .read(head.id, TerminalQuery::default())
        .await
        .unwrap();
    assert!(page.exited);
    assert_eq!(page.exit_code, Some(0));
    let bytes: Vec<u8> = page
        .events
        .into_iter()
        .filter_map(|event| match event {
            TerminalEvent::Output { data_b64 } => Some(STANDARD.decode(data_b64).unwrap()),
            _ => None,
        })
        .flatten()
        .collect();
    assert!(String::from_utf8_lossy(&bytes).contains("custom-marker"));
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn claude_pty_uses_managed_account_environment_and_defaults() {
    let _lock = ENV_LOCK.lock().await;
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let api = Api::new(database.clone(), Token::parse("1".repeat(64)).unwrap());
    let cli = directory.path().join("fake-claude-pty.py");
    let capture = directory.path().join("claude-pty.json");
    executable_script(
        &cli,
        r#"#!/usr/bin/env python3
import json, os, sys
with open(os.environ["CAPTURE"], "w", encoding="utf-8") as handle:
    json.dump({"argv": sys.argv[1:], "env": dict(os.environ)}, handle)
sys.stdout.write("claude-pty-done\n")
sys.stdout.flush()
"#,
    );
    let _env = EnvGuard::new(vec!["PROSPERO_CLAUDE_BIN", "CAPTURE"]);
    unsafe {
        std::env::set_var("PROSPERO_CLAUDE_BIN", &cli);
        std::env::set_var("CAPTURE", &capture);
    }
    let (status, created) = request(
        &api,
        &"1".repeat(64),
        "POST",
        "/v1/accounts",
        json!({"type":"agent.account.create","requestId":"create","agent":"claude","name":"pty"}),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{created}");
    let account_id = created["accountId"].as_str().unwrap().to_owned();
    let (status, body) = request(
        &api,
        &"1".repeat(64),
        "POST",
        "/v1/accounts",
        json!({"type":"agent.account.credential.set","requestId":"cred","accountId":account_id,"credentialKind":"api_key","credential":"sk-prospero-terminal-secret-012345"}),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let account_root = directory
        .path()
        .join("agent-accounts")
        .join("claude")
        .join(&account_id);
    std::fs::write(
        account_root.join("prospero-overrides.yaml"),
        "default_model: claude-default\ndefault_effort: high\n",
    )
    .unwrap();

    let mut launch = input(&workspace);
    launch.agent = Some(prosperod_rs::protocol::AgentKind::Claude);
    launch.account_id = Some(account_id.clone());
    let head = api.terminals.create(launch).await.unwrap();
    settled(&api.terminals).await;
    let dumped = wait_for_json(&capture).await;
    assert_eq!(dumped["argv"], json!(["--permission-mode", "acceptEdits"]));
    let env = &dumped["env"];
    assert_eq!(
        env["ANTHROPIC_API_KEY"],
        "sk-prospero-terminal-secret-012345"
    );
    assert_eq!(env["CLAUDE_CODE_OAUTH_TOKEN"], "");
    assert_eq!(env["CLAUDE_CONFIG_DIR"], account_root.to_str().unwrap());
    assert_eq!(env["ANTHROPIC_MODEL"], "claude-default");
    assert_eq!(env["CLAUDE_CODE_EFFORT_LEVEL"], "high");
    let stored: Option<String> =
        rusqlite::Connection::open(directory.path().join("prospero.sqlite"))
            .unwrap()
            .query_row(
                "SELECT account_id FROM terminal_runs WHERE session_id=?1",
                [head.id.as_str()],
                |row| row.get(0),
            )
            .unwrap();
    assert_eq!(stored.as_deref(), Some(account_id.as_str()));
    api.terminals.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn codex_pty_uses_native_isolation_and_model_arguments() {
    let _lock = ENV_LOCK.lock().await;
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let cli = directory.path().join("fake-codex-pty.py");
    let capture = directory.path().join("codex-pty.json");
    let source_home = directory.path().join("native-source");
    std::fs::create_dir_all(&source_home).unwrap();
    let auth = r#"{"tokens":{"access_token":"synthetic"},"last_refresh":"2026-10-01T00:00:00Z"}"#;
    let config = "model = 'gpt-test-native'\nmodel_reasoning_effort = 'medium'\n";
    std::fs::write(source_home.join("auth.json"), auth).unwrap();
    std::fs::write(source_home.join("config.toml"), config).unwrap();
    executable_script(
        &cli,
        r#"#!/usr/bin/env python3
import json, os, sys
with open(os.environ["CAPTURE"], "w", encoding="utf-8") as handle:
    json.dump({"argv": sys.argv[1:], "env": dict(os.environ)}, handle)
sys.stdout.write("codex-pty-done\n")
sys.stdout.flush()
"#,
    );
    let _env = EnvGuard::new(vec![
        "PROSPERO_CODEX_BIN",
        "CAPTURE",
        "OPENAI_API_KEY",
        "CODEX_API_KEY",
        "CODEX_ACCESS_TOKEN",
        "CODEX_REFRESH_TOKEN",
        "CODEX_HOME",
        "NO_COLOR",
        "FORCE_COLOR",
        "TERM_PROGRAM",
        "PROSPERO_CODEX_CTRL_C_GUARD",
        "COLUMNS",
        "LINES",
        "TERM_PROGRAM_VERSION",
    ]);
    unsafe {
        std::env::set_var("PROSPERO_CODEX_BIN", &cli);
        std::env::set_var("CAPTURE", &capture);
        std::env::set_var("OPENAI_API_KEY", "parent-openai");
        std::env::set_var("CODEX_API_KEY", "parent-codex");
        std::env::set_var("CODEX_ACCESS_TOKEN", "parent-access");
        std::env::set_var("CODEX_REFRESH_TOKEN", "parent-refresh");
        std::env::set_var("CODEX_HOME", &source_home);
        std::env::set_var("NO_COLOR", "1");
        std::env::set_var("FORCE_COLOR", "0");
        std::env::set_var("TERM_PROGRAM", "outer-host");
        std::env::remove_var("PROSPERO_CODEX_CTRL_C_GUARD");
        std::env::set_var("COLUMNS", "99");
        std::env::set_var("LINES", "33");
        std::env::set_var("TERM_PROGRAM_VERSION", "old");
    }
    let mut launch = input(&workspace);
    launch.agent = Some(prosperod_rs::protocol::AgentKind::Codex);
    launch.account_id = Some("native-codex".into());
    launch.model = Some("gpt-6-test".into());
    launch.effort = Some("high".into());
    let head = runtime.create(launch).await.unwrap();
    assert_eq!(head.account_id.as_deref(), Some("native-codex"));
    assert_eq!(head.model.as_deref(), Some("gpt-6-test"));
    assert_eq!(head.effort.as_deref(), Some("high"));
    assert_eq!(
        head.approval_policy,
        Some(prosperod_rs::protocol::TerminalApprovalPolicy::Standard)
    );
    settled(&runtime).await;
    let dumped = wait_for_json(&capture).await;
    assert_eq!(
        dumped["argv"],
        json!([
            "--ask-for-approval",
            "on-request",
            "--sandbox",
            "workspace-write",
            "-c",
            format!(
                "developer_instructions={}",
                serde_json::to_string(prosperod_rs::cross_model_tool::CODEX_DEVELOPER_INSTRUCTIONS)
                    .unwrap()
            ),
            "-c",
            "model=\"gpt-6-test\"",
            "-c",
            "model_reasoning_effort=\"high\""
        ])
    );
    let env = &dumped["env"];
    let native_root = directory
        .path()
        .join("agent-accounts")
        .join("codex")
        .join("native-codex");
    assert_eq!(env["CODEX_HOME"], native_root.to_str().unwrap());
    assert_eq!(env["CODEX_SQLITE_HOME"], native_root.to_str().unwrap());
    assert_eq!(env["OPENAI_API_KEY"], "");
    assert_eq!(env["CODEX_API_KEY"], "");
    assert_eq!(env["CODEX_ACCESS_TOKEN"], "");
    assert_eq!(env["CODEX_REFRESH_TOKEN"], "");
    assert!(env.get("NO_COLOR").is_none());
    assert!(env.get("FORCE_COLOR").is_none());
    assert_eq!(env["TERM_PROGRAM"], "Prospero");
    assert_eq!(env["CLICOLOR"], "1");
    assert_eq!(env["TERM"], "xterm-256color");
    assert_eq!(env["COLORTERM"], "truecolor");
    for key in ["COLUMNS", "LINES", "TERM_PROGRAM_VERSION"] {
        assert!(env.get(key).is_none(), "{key} leaked from the parent");
    }
    assert_eq!(
        std::fs::read_to_string(native_root.join("auth.json")).unwrap(),
        auth
    );
    assert_eq!(
        std::fs::read_to_string(native_root.join("config.toml")).unwrap(),
        config
    );
    let restored = database
        .call({
            let id = head.id.clone();
            move |store| store.session(&id)
        })
        .await
        .unwrap();
    assert_eq!(restored.account_id, head.account_id);
    assert_eq!(restored.model, head.model);
    assert_eq!(restored.effort, head.effort);
    assert_eq!(restored.approval_policy, head.approval_policy);
    let stored: Option<String> =
        rusqlite::Connection::open(directory.path().join("prospero.sqlite"))
            .unwrap()
            .query_row(
                "SELECT account_id FROM terminal_runs WHERE session_id=?1",
                [head.id.as_str()],
                |row| row.get(0),
            )
            .unwrap();
    assert_eq!(stored.as_deref(), Some("native-codex"));

    let refreshed_auth = r#"{"tokens":{"access_token":"synthetic-refreshed"},"last_refresh":"2026-10-12T00:00:00Z"}"#;
    std::fs::write(native_root.join("auth.json"), refreshed_auth).unwrap();
    let mut inherited = input(&workspace);
    inherited.agent = Some(prosperod_rs::protocol::AgentKind::Codex);
    inherited.account_id = Some("native-codex".into());
    let inherited_head = runtime.create(inherited).await.unwrap();
    settled(&runtime).await;
    assert_eq!(inherited_head.model.as_deref(), Some("gpt-test-native"));
    assert_eq!(inherited_head.effort.as_deref(), Some("medium"));
    assert_eq!(
        std::fs::read_to_string(native_root.join("auth.json")).unwrap(),
        refreshed_auth
    );

    let mut rejected = input(&workspace);
    rejected.agent = Some(prosperod_rs::protocol::AgentKind::Codex);
    rejected.account_id = Some("00000000-0000-0000-0000-000000000000".into());
    assert!(runtime.create(rejected).await.is_err());
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn codex_pty_uses_api_profile_environment_and_provider_arguments() {
    let _lock = ENV_LOCK.lock().await;
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let api = Api::new(
        database.clone(),
        Token::parse("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef".into())
            .unwrap(),
    );
    let response = api
        .router()
        .oneshot(
            Request::builder()
                .method("POST")
                .uri("/v1/accounts")
                .header(
                    "authorization",
                    "Bearer 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                )
                .header("content-type", "application/json")
                .body(Body::from(
                    json!({
                        "type":"agent.account.api.create",
                        "requestId":"codex-profile",
                        "agent":"codex",
                        "name":"Codex API",
                        "baseUrl":"http://localhost:12345/responses",
                        "model":"gpt-profile",
                        "apiKey":"sk-profile-secret",
                        "modelCapabilities":{"contextWindow":12345,"reasoning":false}
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let body = to_bytes(response.into_body(), 4 * 1024 * 1024)
        .await
        .unwrap();
    let value: serde_json::Value = serde_json::from_slice(&body).unwrap();
    let account_id = value["accountId"].as_str().unwrap().to_owned();
    let runtime = Terminals::new(database.clone());
    let cli = directory.path().join("fake-codex-profile-pty.py");
    let capture = directory.path().join("codex-profile-pty.json");
    executable_script(
        &cli,
        r#"#!/usr/bin/env python3
import json, os, sys
with open(os.environ["CAPTURE"], "w", encoding="utf-8") as handle:
    json.dump({"argv": sys.argv[1:], "env": dict(os.environ)}, handle)
sys.stdout.write("codex-profile-pty-done\n")
sys.stdout.flush()
"#,
    );
    let _env = EnvGuard::new(vec![
        "PROSPERO_CODEX_BIN",
        "CAPTURE",
        "OPENAI_API_KEY",
        "CODEX_API_KEY",
        "CODEX_ACCESS_TOKEN",
        "CODEX_REFRESH_TOKEN",
    ]);
    unsafe {
        std::env::set_var("PROSPERO_CODEX_BIN", &cli);
        std::env::set_var("CAPTURE", &capture);
        std::env::set_var("OPENAI_API_KEY", "parent-openai");
        std::env::set_var("CODEX_API_KEY", "parent-codex");
    }
    let mut launch = input(&workspace);
    launch.agent = Some(prosperod_rs::protocol::AgentKind::Codex);
    launch.account_id = Some(account_id.clone());
    let head = runtime.create(launch).await.unwrap();
    settled(&runtime).await;
    let dumped = wait_for_json(&capture).await;
    let argv = dumped["argv"].as_array().unwrap();
    assert!(argv.iter().any(|arg| arg == "model_provider=\"prospero\""));
    assert!(argv.iter().any(|arg| arg == "model=\"gpt-profile\""));
    assert!(
        argv.iter()
            .any(|arg| arg == "model_providers.prospero.base_url=\"http://localhost:12345\"")
    );
    assert!(
        argv.iter()
            .any(|arg| arg == "model_providers.prospero.env_key=\"OPENAI_API_KEY\"")
    );
    assert!(argv.iter().any(|arg| arg == "model_context_window=12345"));
    assert_eq!(dumped["env"]["OPENAI_API_KEY"], "sk-profile-secret");
    assert_eq!(dumped["env"]["CODEX_API_KEY"], "");

    let stored: Option<String> =
        rusqlite::Connection::open(directory.path().join("prospero.sqlite"))
            .unwrap()
            .query_row(
                "SELECT account_id FROM terminal_runs WHERE session_id=?1",
                [head.id.as_str()],
                |row| row.get(0),
            )
            .unwrap();
    assert_eq!(stored.as_deref(), Some(account_id.as_str()));
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn pty_agent_commands_validate_like_legacy() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let mut deepseek = input(&workspace);
    deepseek.agent = Some(prosperod_rs::protocol::AgentKind::Deepseek);
    assert!(runtime.create(deepseek).await.is_err());
    let mut custom = input(&workspace);
    custom.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    assert!(runtime.create(custom).await.is_err());
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn caps_active_processes_and_shutdown_releases_every_slot() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    assert_eq!(Terminals::new(database.clone()).capacity(), 64);
    let runtime = Terminals::with_capacity(database.clone(), 16);
    for _ in 0..16 {
        runtime.create(input(&workspace)).await.unwrap();
    }
    assert_eq!(runtime.count(), 16);
    assert!(matches!(
        runtime.create(input(&workspace)).await,
        Err(Error::Backpressure(pressure)) if pressure.resource == "terminal_sessions" && pressure.queue_capacity == 16 && pressure.side_effect_committed == Some(false)
    ));
    runtime.shutdown().await.unwrap();
    assert_eq!(runtime.count(), 0);
    assert!(matches!(
        runtime.create(input(&workspace)).await,
        Err(Error::Closed)
    ));
    assert_eq!(
        database
            .call(|store| store.session_summary(None))
            .await
            .unwrap()
            .active,
        0
    );
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn cancelled_creation_and_missing_workspace_do_not_leave_running_sessions() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let mut missing = input(&workspace);
    missing.workspace.push_str("/missing");
    assert!(runtime.create(missing).await.is_err());
    let copy = runtime.clone();
    let creation = tokio::spawn(async move { copy.create(input(&workspace)).await });
    tokio::task::yield_now().await;
    creation.abort();
    let _ = creation.await;
    runtime.shutdown().await.unwrap();
    assert_eq!(runtime.count(), 0);
    assert_eq!(
        database
            .call(|store| store.session_summary(None))
            .await
            .unwrap()
            .active,
        0
    );
    database.shutdown().await.unwrap();
}

#[test]
fn recovery_only_finishes_persisted_terminal_leases() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let mut store = Store::open(directory.path()).unwrap();
    store.seed_archives(10_000).unwrap();
    let head = store.create_terminal(input(&workspace)).unwrap();
    drop(store);
    let mut store = Store::open(directory.path()).unwrap();
    assert_eq!(store.recover_terminals().unwrap(), 1);
    assert_eq!(store.recover_terminals().unwrap(), 0);
    let result = store.session(&head.id).unwrap();
    assert_eq!(result.lifecycle, SessionLifecycle::Archived);
    assert_eq!(result.status, SessionStatus::Failed);
    assert_eq!(store.session_summary(None).unwrap().total, 10_001);
}

async fn request(
    api: &Api,
    token: &str,
    method: &str,
    path: &str,
    body: Value,
) -> (StatusCode, Value) {
    let response = api
        .router()
        .oneshot(
            Request::builder()
                .method(method)
                .uri(path)
                .header("authorization", format!("Bearer {token}"))
                .header("content-type", "application/json")
                .body(Body::from(body.to_string()))
                .unwrap(),
        )
        .await
        .unwrap();
    let status = response.status();
    let body = serde_json::from_slice(&to_bytes(response.into_body(), 1024 * 1024).await.unwrap())
        .unwrap();
    (status, body)
}

#[tokio::test]
async fn terminal_http_contract_validates_commands_and_reports_live_count() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let token = "1".repeat(64);
    let api = Api::new(database.clone(), Token::parse(token.clone()).unwrap());
    let (status, created) = request(
        &api,
        &token,
        "POST",
        "/v1/terminals",
        serde_json::to_value(input(&workspace)).unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let id = created["id"].as_str().unwrap();
    assert_eq!(
        request(&api, &token, "GET", "/v1/health", Value::Null)
            .await
            .1["activeRuntimeSessions"],
        1
    );
    assert_eq!(
        request(
            &api,
            &token,
            "POST",
            &format!("/v1/terminals/{id}/input"),
            json!({"dataB64":"!"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        request(
            &api,
            &token,
            "POST",
            &format!("/v1/terminals/{id}/resize"),
            json!({"cols":100,"rows":30})
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        request(
            &api,
            &token,
            "GET",
            &format!("/v1/terminals/{id}/output?waitMs=5001"),
            Value::Null
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        request(
            &api,
            &token,
            "POST",
            &format!("/v1/terminals/{id}/close"),
            json!({})
        )
        .await
        .0,
        StatusCode::OK
    );
    settled(&api.terminals).await;
    let (status, page) = request(
        &api,
        &token,
        "GET",
        &format!("/v1/terminals/{id}/output"),
        Value::Null,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(page["exited"], true);
    api.terminals.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn storage_failure_rolls_back_exit_and_keeps_output_available_until_shutdown() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let head = runtime.create(input(&workspace)).await.unwrap();
    let connection = rusqlite::Connection::open(directory.path().join("prospero.sqlite")).unwrap();
    connection.execute_batch("CREATE TRIGGER fail_terminal_exit BEFORE INSERT ON change_events BEGIN SELECT RAISE(ABORT,'fixture failure'); END;").unwrap();
    runtime.close(&head.id).await.unwrap();
    settled(&runtime).await;
    assert!(runtime.check().is_err());
    assert!(
        runtime
            .read(head.id.clone(), TerminalQuery::default())
            .await
            .unwrap()
            .exited
    );
    let id = head.id.clone();
    assert_eq!(
        database
            .call(move |store| store.session(&id))
            .await
            .unwrap()
            .lifecycle,
        SessionLifecycle::Active
    );
    let active: i64 = connection
        .query_row(
            "SELECT active FROM terminal_runs WHERE session_id=?",
            [&head.id],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(active, 1);
    assert!(runtime.create(input(&workspace)).await.is_err());
    assert!(runtime.shutdown().await.is_err());
    connection
        .execute_batch("DROP TRIGGER fail_terminal_exit")
        .unwrap();
    assert_eq!(
        database
            .call(|store| store.recover_terminals())
            .await
            .unwrap(),
        1
    );
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn live_checkpoints_stop_writing_when_idle_and_fail_closed_on_storage_errors() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let head = runtime.create(input(&workspace)).await.unwrap();
    let connection = rusqlite::Connection::open(directory.path().join("prospero.sqlite")).unwrap();
    connection.execute_batch("CREATE TABLE checkpoint_writes(seq INTEGER); CREATE TRIGGER count_checkpoint AFTER UPDATE OF latest_seq ON terminal_runs BEGIN INSERT INTO checkpoint_writes VALUES(NEW.latest_seq); END;").unwrap();
    runtime
        .input(
            &head.id,
            TerminalInput {
                data_b64: STANDARD.encode("printf 'checkpoint-live'; read answer\n"),
            },
        )
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let id = head.id.clone();
            let snapshot = database
                .call(move |store| store.terminal_snapshot(&id))
                .await
                .unwrap();
            if snapshot.is_some_and(|snapshot| {
                String::from_utf8_lossy(&STANDARD.decode(snapshot.data_b64).unwrap())
                    .contains("checkpoint-live")
            }) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    })
    .await
    .unwrap();
    let count = stable_checkpoint_count(&connection).await;
    assert_eq!(
        connection
            .query_row("SELECT count(*) FROM checkpoint_writes", [], |row| row
                .get::<_, i64>(0))
            .unwrap(),
        count
    );
    connection.execute_batch("CREATE TRIGGER reject_live_output BEFORE INSERT ON terminal_output BEGIN SELECT RAISE(ABORT,'fixture failure'); END;").unwrap();
    runtime
        .input(
            &head.id,
            TerminalInput {
                data_b64: STANDARD.encode("new-uncommitted-input"),
            },
        )
        .await
        .unwrap();
    settled(&runtime).await;
    assert!(runtime.check().is_err());
    assert!(
        runtime
            .read(head.id.clone(), TerminalQuery::default())
            .await
            .unwrap()
            .exited
    );
    assert!(runtime.create(input(&workspace)).await.is_err());
    assert_eq!(
        connection
            .query_row("SELECT count(*) FROM checkpoint_writes", [], |row| row
                .get::<_, i64>(0))
            .unwrap(),
        count
    );
    let snapshot = database
        .call(move |store| store.terminal_snapshot(&head.id))
        .await
        .unwrap()
        .unwrap();
    assert!(
        String::from_utf8_lossy(&STANDARD.decode(snapshot.data_b64).unwrap())
            .contains("checkpoint-live")
    );
    assert!(runtime.shutdown().await.is_err());
    connection
        .execute_batch("DROP TRIGGER reject_live_output")
        .unwrap();
    database.shutdown().await.unwrap();
}

#[tokio::test]
async fn live_checkpoints_batch_continuous_output_with_a_bounded_delay() {
    let directory = TempDir::new().unwrap();
    let workspace = TempDir::new().unwrap();
    let database = Database::open(directory.path().into()).await.unwrap();
    let runtime = Terminals::new(database.clone());
    let mut request = input(&workspace);
    request.agent = Some(prosperod_rs::protocol::AgentKind::Custom);
    request.command = Some("read gate; i=0; while [ $i -lt 60 ]; do printf 'burst-%s\\n' $i; i=$((i+1)); sleep 0.01; done; printf 'BATCH_DONE\\n'; read finish".into());
    let head = runtime.create(request).await.unwrap();
    let connection = rusqlite::Connection::open(directory.path().join("prospero.sqlite")).unwrap();
    connection.execute_batch("CREATE TABLE batch_checkpoints(seq INTEGER); CREATE TRIGGER count_batch AFTER UPDATE OF latest_seq ON terminal_runs BEGIN INSERT INTO batch_checkpoints VALUES(NEW.latest_seq); END;").unwrap();
    let start = std::time::Instant::now();
    runtime
        .input(
            &head.id,
            TerminalInput {
                data_b64: STANDARD.encode("go\n"),
            },
        )
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        let mut cursor = 0;
        let mut text = String::new();
        while !text.contains("BATCH_DONE") {
            let page = runtime
                .read(
                    head.id.clone(),
                    TerminalQuery {
                        after_seq: Some(cursor),
                        wait_ms: Some(1000),
                    },
                )
                .await
                .unwrap();
            cursor = page.next_seq;
            for event in page.events {
                if let TerminalEvent::Output { data_b64 } = event {
                    text.push_str(&String::from_utf8_lossy(
                        &STANDARD.decode(data_b64).unwrap(),
                    ));
                }
            }
        }
    })
    .await
    .unwrap();
    tokio::time::sleep(Duration::from_millis(350)).await;
    let writes: i64 = connection
        .query_row("SELECT count(*) FROM batch_checkpoints", [], |row| {
            row.get(0)
        })
        .unwrap();
    assert!(writes >= 1);
    assert!(
        writes <= (start.elapsed().as_millis() / 250 + 2) as i64,
        "too many checkpoints: {writes}"
    );
    runtime.shutdown().await.unwrap();
    database.shutdown().await.unwrap();
}
