use super::*;

fn dispatch(workspace: &str, deliverable: Deliverable) -> Dispatch {
    Dispatch {
        item: "notice/3".into(),
        project: "demo".into(),
        workspace: workspace.into(),
        deliverable,
        summary: "整理\n周报".into(),
        instruction: "写一份草稿".into(),
    }
}

fn job(state: WorkState, dispatch: Option<Dispatch>) -> StoredJob {
    StoredJob {
        job: WorkJob {
            id: Uuid::new_v4().simple().to_string(),
            number: 1,
            parent: "notice".into(),
            anchor: String::new(),
            prompt: String::new(),
            state,
            created_at: 1,
            updated_at: 1,
            worker: None,
            dispatch,
            after: None,
            images: 0,
            result: None,
        },
        agent: AgentKind::Claude,
        account_id: None,
        model: None,
        effort: None,
        attempt: 1,
        workers: Vec::new(),
    }
}

#[test]
fn assignments_are_checked() {
    let dir = tempfile::tempdir().unwrap();
    let root = fs::canonicalize(dir.path()).unwrap();
    let (daemon, project) = (root.join("daemon"), root.join("project"));
    fs::create_dir_all(daemon.join("bots")).unwrap();
    fs::create_dir(&project).unwrap();
    let project = project.to_string_lossy().into_owned();
    let good = dispatch(&project, Deliverable::Code);
    let bad = |change: &dyn Fn(&mut Dispatch)| {
        let mut changed = good.clone();
        change(&mut changed);
        changed.check("notice", &daemon).is_err()
    };
    assert!(good.check("notice", &daemon).is_ok());
    assert!(good.check("other", &daemon).is_err());
    assert!(bad(&|d| d.item = "notice/x".into()));
    assert!(bad(&|d| d.item = "notice2/1".into()));
    assert!(bad(&|d| d.project = "a b".into()));
    assert!(bad(&|d| d.instruction = " ".into()));
    assert!(bad(&|d| d.instruction = "字".repeat(2001)));
    assert!(bad(&|d| d.workspace = String::new()));
    assert!(bad(&|d| d.workspace = "/".into()));
    let home = if cfg!(windows) { "USERPROFILE" } else { "HOME" };
    let home = fs::canonicalize(std::env::var_os(home).unwrap()).unwrap();
    assert!(bad(&|d| d.workspace = home.to_string_lossy().into()));
    assert!(bad(&|d| d.workspace = format!("{project}/../project")));
    assert!(bad(
        &|d| d.workspace = daemon.join("bots").to_string_lossy().into()
    ));
    #[cfg(unix)]
    {
        let link = root.join("link");
        std::os::unix::fs::symlink(&project, &link).unwrap();
        assert!(bad(&|d| d.workspace = link.to_string_lossy().into()));
    }
}

#[test]
fn a_brief_quotes_the_summary_and_limits_the_scope() {
    let draft = dispatch("", Deliverable::Draft).brief();
    assert!(draft.contains("不能修改文件") && draft.contains(r#""整理\n周报""#));
    assert!(draft.contains("Basic Memory") && !draft.contains("本地测试"));
    assert!(
        dispatch("/x", Deliverable::Code)
            .brief()
            .contains("本地测试")
    );
}

#[test]
fn code_has_its_folder_to_itself_and_slots_are_limited() {
    let next =
        |workspace, deliverable| job(WorkState::Queued, Some(dispatch(workspace, deliverable))).job;
    let mut file = WorkFile {
        jobs: vec![job(
            WorkState::Running,
            Some(dispatch("/a", Deliverable::Draft)),
        )],
    };
    assert!(!blocked(&file, &next("/a", Deliverable::Analysis)));
    assert!(blocked(&file, &next("/a", Deliverable::Code)));
    assert!(!blocked(&file, &next("/b", Deliverable::Code)));
    file.jobs
        .extend((1..PARALLEL).map(|_| job(WorkState::Waiting, None)));
    assert!(blocked(&file, &next("/b", Deliverable::Draft)));
}

#[tokio::test]
async fn a_restart_puts_every_state_in_order() {
    use crate::protocol::{MessageRole, TimelineBody, TimelineWrite};
    let dir = tempfile::tempdir().unwrap();
    let db = crate::worker::Database::open(dir.path().to_path_buf())
        .await
        .unwrap();
    let agents = crate::agent::Agents::new(db.clone());
    let worker = agents
        .create(CreateAgentSession {
            agent: AgentKind::Claude,
            title: "worker".into(),
            workspace: dir.path().to_string_lossy().into_owned(),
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
        .unwrap()
        .id;
    let write = |id: &str, body, text: &str| TimelineWrite {
        id: id.into(),
        turn_id: "turn1".into(),
        expected_revision: 0,
        body,
        text: text.into(),
        replace: false,
        subagent_id: None,
    };
    let part = "答".repeat(15_000);
    let answer = [part.as_str(); 3].join("\n\n");
    let message = TimelineBody::Message {
        role: MessageRole::Assistant,
        final_answer: true,
        attachments: Vec::new(),
    };
    let end = TimelineBody::TurnEnd {
        finish: "completed".into(),
        diffs: Vec::new(),
    };
    let records = vec![
        write("a", message.clone(), &part),
        write("b", message.clone(), &part),
        write("c", message, &part),
        write("end", end, ""),
    ];
    let sid = worker.clone();
    db.call(move |store| store.append_agent_records(&sid, records))
        .await
        .unwrap();

    let states = [
        WorkState::Queued,
        WorkState::Starting,
        WorkState::Running,
        WorkState::Pausing,
        WorkState::Cancelling,
        WorkState::Paused,
    ];
    let mut jobs: Vec<_> = states.into_iter().map(|state| job(state, None)).collect();
    // The first in line waits for one that fails, so nothing is launched here.
    jobs[0].job.after = Some(jobs[1].job.id.clone());
    jobs[2].job.worker = Some(worker);
    fs::create_dir_all(dir.path().join("bot-work")).unwrap();
    fs::write(
        dir.path().join("bot-work/work.json"),
        serde_json::to_vec(&WorkFile { jobs }).unwrap(),
    )
    .unwrap();

    let bots = BotsSupervisor::new(db.clone(), agents.clone());
    assert!(bots.work(None).await.is_err());
    bots.start_work().await;
    let view = bots.work(Some("notice")).await.unwrap();
    let states: Vec<_> = view.jobs.iter().map(|job| job.state).collect();
    assert_eq!(
        states,
        [
            WorkState::Queued,
            WorkState::Failed,
            WorkState::Done,
            WorkState::Paused,
            WorkState::Cancelled,
            WorkState::Paused,
        ]
    );
    let result = view.jobs[2].result.as_ref().unwrap();
    assert!(result.len() > 100_000 && answer.starts_with(result.trim_end_matches("\n…")));
    assert!(bots.work(None).await.unwrap().jobs[2].result.is_none());
    tokio::time::timeout(Duration::from_secs(10), async {
        while bots.work(None).await.unwrap().jobs[0].state != WorkState::Failed {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("a linked request fails with its predecessor");
    bots.stop_all().await;
    agents.shutdown().await.unwrap();
    db.shutdown().await.unwrap();
}

#[tokio::test]
async fn idle_reminder_keeps_its_unread_thread_and_resumes_on_demand() {
    let dir = tempfile::tempdir().unwrap();
    let db = crate::worker::Database::open(fs::canonicalize(dir.path()).unwrap())
        .await
        .unwrap();
    let agents = crate::agent::Agents::new(db.clone());
    let bots = BotsSupervisor::new(db.clone(), agents.clone());
    bots.0.work.live.lock().await.file = Some(WorkFile::default());
    let (thread, _) = bots
        .create_thread(
            MASTER_BOT_ID,
            Some("⏰ 工作提醒 · 012345abcdef"),
            BotThreadChannel::Desktop,
            None,
        )
        .await
        .unwrap();
    let id = thread.session_id.clone();
    db.call(move |store| {
        let (turn, _) = store.begin_agent_turn(&id)?;
        store.set_agent_native_id(&id, turn, "reminder-native")?;
        store.finish_agent_turn_status(&id, SessionStatus::Idle)
    })
    .await
    .unwrap();
    let original = {
        let mut state = bots.0.state.lock().await;
        let t = &mut state.threads.get_mut(MASTER_BOT_ID).unwrap().threads[0];
        t.last_proactive_at = Some(now());
        t.unread_count = 1;
        t.clone()
    };
    let later = now() + REMINDER_IDLE_MS + 1;
    bots.archive_idle_reminders(now()).await;
    assert_eq!(agents.count(), 1);
    let mut task = job(WorkState::Queued, None);
    task.job.parent = thread.session_id.clone();
    bots.0.work.live.lock().await.file = Some(WorkFile { jobs: vec![task] });
    bots.archive_idle_reminders(later).await;
    assert_eq!(agents.count(), 1);
    bots.0.work.live.lock().await.file = Some(WorkFile::default());
    bots.archive_idle_reminders(later).await;
    bots.archive_idle_reminders(later).await;
    assert_eq!(agents.count(), 0);
    assert_eq!(bots.list_public().await[0].threads, vec![original]);
    let archived = bots.worker_head(&thread.session_id).await.unwrap();
    assert_eq!(archived.lifecycle, SessionLifecycle::Archived);
    assert_eq!(archived.status, SessionStatus::Completed);
    let resumed = bots.master_chat(&thread.session_id, None).await.unwrap();
    assert_eq!(resumed.lifecycle, SessionLifecycle::Active);
    assert_eq!(
        resumed.native_session.unwrap().native_id.as_deref(),
        Some("reminder-native")
    );
    assert_eq!(agents.count(), 1);
    agents.shutdown().await.unwrap();
    db.shutdown().await.unwrap();
}
