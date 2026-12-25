pub mod blackboard;
pub mod service;
pub mod skill;
pub mod store;
pub mod types;

pub use service::SwarmSupervisor;
pub use store::{
    detect_post_kind, extract_screenshots, member_matches_post, normalize_author_name,
    normalize_channel_name, normalize_member_name, parse_mentions, post_visible_to_member,
};
pub use types::*;

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::path::Path;
    use std::process::Command;

    use tempfile::tempdir;

    use crate::agent::Agents;
    use crate::database::Store;
    use crate::protocol::AgentKind;
    use crate::swarm::*;
    use crate::worker::Database;

    #[test]
    fn mention_and_screenshot_and_kind_parsers() {
        let text = "@reviewer, @worker-1 @#frontend @all check `foo@bar.com` and @prospero/desktop\n\
                    Screenshot: /tmp/ui-dark.png | Dark mode swarm board\n\
                    - Screenshot: `/tmp/ui-light.png` | Light mode overview";
        let mentions = parse_mentions(text);
        assert_eq!(mentions, vec!["reviewer", "worker-1", "#frontend", "all"]);

        let shots = extract_screenshots(text);
        assert_eq!(shots.len(), 2);
        assert_eq!(shots[0].path, "/tmp/ui-dark.png");
        assert_eq!(shots[0].caption, "Dark mode swarm board");
        assert_eq!(shots[1].path, "/tmp/ui-light.png");
        assert_eq!(shots[1].caption, "Light mode overview");
        // Lines whose eleventh byte is inside a character.
        assert!(extract_screenshots("请保留旧地址，谢谢\n- 登录页已经完成").is_empty());

        assert_eq!(
            detect_post_kind("@coordinator [done] Finished implementing routes"),
            SwarmPostKind::Done
        );
        assert_eq!(
            detect_post_kind("[status] Running tests"),
            SwarmPostKind::Status
        );
        assert_eq!(detect_post_kind("@worker check #4"), SwarmPostKind::Post);
    }

    #[test]
    fn schema_v37_migration_from_v36_preserves_data_and_creates_swarm_tables() {
        let dir = tempdir().unwrap();
        {
            let store = Store::open(dir.path()).unwrap();
            let version: i64 = store
                .connection
                .query_row("PRAGMA user_version", [], |r| r.get(0))
                .unwrap();
            assert_eq!(version, 38);
            store
                .connection
                .execute_batch(
                    "DROP TABLE IF EXISTS swarm_reason_runs;
                     DROP TABLE IF EXISTS swarm_hints;
                     DROP TABLE IF EXISTS swarm_intents;
                     DROP TABLE IF EXISTS swarm_facts;
                     DROP TABLE swarm_posts;
                     DROP TABLE swarm_members;
                     DROP TABLE swarm_channels;
                     DROP TABLE swarms;
                     PRAGMA user_version = 36;",
                )
                .unwrap();
        }
        let reopened = Store::open(dir.path()).unwrap();
        let version: i64 = reopened
            .connection
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .unwrap();
        assert_eq!(version, 38);
        let table_count: i64 = reopened
            .connection
            .query_row(
                "SELECT count(*) FROM sqlite_schema WHERE type='table' AND name IN ('swarms','swarm_channels','swarm_members','swarm_posts')",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(table_count, 4);
    }

    #[test]
    fn store_crud_channels_mentions_and_unread_scoping() {
        let dir = tempdir().unwrap();
        let mut store = Store::open(dir.path()).unwrap();
        let coord_sess = store
            .create_session(crate::protocol::CreateSession {
                agent: AgentKind::Codex,
                kind: crate::protocol::SessionKind::Structured,
                title: "coord".into(),
                workspace: dir.path().to_string_lossy().into_owned(),
            })
            .unwrap();
        let w1_sess = store
            .create_session(crate::protocol::CreateSession {
                agent: AgentKind::Claude,
                kind: crate::protocol::SessionKind::Structured,
                title: "w1".into(),
                workspace: dir.path().to_string_lossy().into_owned(),
            })
            .unwrap();
        let w2_sess = store
            .create_session(crate::protocol::CreateSession {
                agent: AgentKind::Codex,
                kind: crate::protocol::SessionKind::Structured,
                title: "w2".into(),
                workspace: dir.path().to_string_lossy().into_owned(),
            })
            .unwrap();

        let detail = store
            .create_swarm(store::CreateSwarmRow {
                id: "swm-test1".into(),
                title: "Test Swarm".into(),
                goal: "Build swarm".into(),
                workspace: dir.path().to_string_lossy().into_owned(),
                coordinator_session_id: coord_sess.id.clone(),
                agent: AgentKind::Codex,
                account_id: None,
                model: Some("gpt-5".into()),
                effort: None,
                mode: SwarmMode::Collaborative,
                origin: None,
                monitor_enabled: true,
                blackboard_config: BlackboardConfig::default(),
                initial_hints: Vec::new(),
            })
            .unwrap();
        assert_eq!(detail.channels.len(), 1);
        assert_eq!(detail.channels[0].name, "main");
        assert_eq!(detail.members.len(), 1);

        store
            .create_swarm_channel("swm-test1", "frontend", "UI work", "coordinator")
            .unwrap();

        let w1 = store
            .add_swarm_member(store::AddSwarmMemberRow {
                swarm_id: "swm-test1".into(),
                name: "ui-1".into(),
                added_by: "coordinator".into(),
                group_name: Some("ui".into()),
                session_id: w1_sess.id.clone(),
                agent: AgentKind::Claude,
                account_id: None,
                model: Some("claude-sonnet-4-5".into()),
                effort: None,
                workspace_mode: SwarmWorkspaceMode::Inherit,
                workspace_path: dir.path().to_string_lossy().into_owned(),
                worktree_asset_id: None,
                channels: vec!["main".into(), "frontend".into()],
                last_seen_seq: 1,
            })
            .unwrap();
        let w2 = store
            .add_swarm_member(store::AddSwarmMemberRow {
                swarm_id: "swm-test1".into(),
                name: "backend".into(),
                added_by: "coordinator".into(),
                group_name: None,
                session_id: w2_sess.id.clone(),
                agent: AgentKind::Codex,
                account_id: None,
                model: None,
                effort: None,
                workspace_mode: SwarmWorkspaceMode::Inherit,
                workspace_path: dir.path().to_string_lossy().into_owned(),
                worktree_asset_id: None,
                channels: vec!["main".into()],
                last_seen_seq: 1,
            })
            .unwrap();

        // Post in #frontend mentioning @ui (group) and @backend (cross-channel)
        let p_fe = store
            .insert_swarm_post(
                "swm-test1",
                "frontend",
                "coordinator",
                SwarmPostKind::Post,
                "@ui please start; @backend FYI",
            )
            .unwrap();
        // Post in #frontend without mentioning backend
        let _p_fe_only = store
            .insert_swarm_post(
                "swm-test1",
                "frontend",
                "ui-1",
                SwarmPostKind::Post,
                "@coordinator UI progress",
            )
            .unwrap();

        assert!(member_matches_post(&w1, &p_fe));
        assert!(member_matches_post(&w2, &p_fe));

        let unread_w1 = store
            .unread_swarm_posts_for_member("swm-test1", &w1)
            .unwrap();
        assert_eq!(unread_w1.len(), 1); // excludes ui-1's own post

        let unread_w2 = store
            .unread_swarm_posts_for_member("swm-test1", &w2)
            .unwrap();
        assert_eq!(unread_w2.len(), 1); // only the cross-channel mention, not #frontend-only chatter

        let mut tasks = BTreeMap::new();
        tasks.insert("ui-1".into(), "Build sidebar".into());
        let updated = store
            .set_swarm_overview(
                "swm-test1",
                &SwarmOverview {
                    goal_title: "Swarm UI".into(),
                    goal_line: "Complete UI".into(),
                    tasks,
                    threads: vec![SwarmOverviewThread {
                        id: "t1".into(),
                        title: "UI".into(),
                        goal: "Build views".into(),
                        tasks: vec!["ui-1".into()],
                    }],
                },
            )
            .unwrap();
        assert_eq!(updated.overview.threads.len(), 1);
    }

    fn init_git_repo(path: &Path) {
        let run = |args: &[&str]| {
            let out = Command::new("git")
                .arg("-C")
                .arg(path)
                .args(args)
                .output()
                .unwrap();
            assert!(
                out.status.success(),
                "git {:?} failed: {}",
                args,
                String::from_utf8_lossy(&out.stderr)
            );
        };
        run(&["init"]);
        run(&["config", "user.email", "test@example.com"]);
        run(&["config", "user.name", "Test"]);
        std::fs::write(path.join("README.md"), "hello\n").unwrap();
        run(&["add", "README.md"]);
        run(&["commit", "-m", "init"]);
    }

    #[tokio::test]
    async fn supervisor_sharding_channels_post_wakeup_and_worktree_safety() {
        let data_dir = tempdir().unwrap();
        let repo_dir = tempdir().unwrap();
        init_git_repo(repo_dir.path());

        let db = Database::open(data_dir.path().to_path_buf()).await.unwrap();
        let agents = Agents::new(db.clone());
        let supervisor = SwarmSupervisor::new(db.clone(), agents.clone());

        let created = supervisor
            .handle_action(SwarmAction::Create {
                title: Some("Swarm Test".into()),
                goal: "Test full flow".into(),
                workspace: repo_dir.path().to_string_lossy().into_owned(),
                agent: AgentKind::Codex,
                account_id: None,
                model: Some("gpt-5".into()),
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                initial_prompt: None,
                mode: None,
                origin: None,
                monitor_enabled: None,
                blackboard_config: None,
                initial_hints: None,
            })
            .await;
        assert!(created.ok, "create failed: {:?}", created.error);
        let swarm_id = created.swarm.unwrap().swarm.id;

        // Add sharded workers with branch worktrees
        let added = supervisor
            .handle_action(SwarmAction::Add {
                swarm_id: swarm_id.clone(),
                name: "worker".into(),
                brief: "Handle slices".into(),
                agent: None,
                account_id: None,
                model: None,
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                workspace: Some(SwarmWorkspaceMode::Branch),
                fork: Some("coordinator".into()),
                n: None,
                tasks: Some(vec!["slice A".into(), "slice B".into()]),
                channels: None,
                added_by: None,
            })
            .await;
        assert!(added.ok, "add failed: {:?}", added.error);
        let added_members = added.members.unwrap();
        assert_eq!(added_members.len(), 2);
        assert_eq!(added_members[0].name, "worker-1");
        assert_eq!(added_members[0].group_name.as_deref(), Some("worker"));
        assert_eq!(added_members[1].name, "worker-2");
        assert!(added_members[0].worktree_asset_id.is_some());
        let wt1_path = added_members[0].workspace_path.clone();
        let wt2_path = added_members[1].workspace_path.clone();
        assert!(Path::new(&wt1_path).is_dir());
        assert!(Path::new(&wt2_path).is_dir());

        // Make worker-1 dirty so kill preserves its worktree with warning
        std::fs::write(Path::new(&wt1_path).join("uncommitted.txt"), "dirty").unwrap();
        let kill_dirty = supervisor
            .handle_action(SwarmAction::Kill {
                swarm_id: swarm_id.clone(),
                name: "worker-1".into(),
                force_cleanup_worktree: Some(false),
                caller: None,
            })
            .await;
        assert!(kill_dirty.ok);
        assert!(
            kill_dirty
                .warning
                .as_deref()
                .is_some_and(|w| w.contains("worktree preserved")),
            "expected dirty worktree warning, got: {:?}",
            kill_dirty.warning
        );
        assert!(Path::new(&wt1_path).is_dir());

        // worker-2 is clean and merged with HEAD -> kill cleans up its worktree
        let kill_clean = supervisor
            .handle_action(SwarmAction::Kill {
                swarm_id: swarm_id.clone(),
                name: "worker-2".into(),
                force_cleanup_worktree: Some(false),
                caller: None,
            })
            .await;
        assert!(kill_clean.ok);
        assert!(kill_clean.warning.is_none());
        assert!(!Path::new(&wt2_path).exists());

        // Force cleanup dirty worker-1
        let kill_force = supervisor
            .handle_action(SwarmAction::Kill {
                swarm_id: swarm_id.clone(),
                name: "worker-1".into(),
                force_cleanup_worktree: Some(true),
                caller: None,
            })
            .await;
        assert!(kill_force.ok);
        assert!(!Path::new(&wt1_path).exists());

        // Post with screenshot
        let posted = supervisor
            .handle_action(SwarmAction::Post {
                swarm_id: swarm_id.clone(),
                channel: Some("main".into()),
                author: Some("coordinator".into()),
                text: "@all [done] All verified\nScreenshot: /tmp/final.png | Final check".into(),
            })
            .await;
        assert!(posted.ok);
        let detail = posted.swarm.unwrap();
        assert_eq!(detail.screenshots.len(), 1);
        assert_eq!(detail.screenshots[0].path, "/tmp/final.png");

        // Channel operations
        let ch_res = supervisor
            .handle_action(SwarmAction::Channel {
                swarm_id: swarm_id.clone(),
                op: SwarmChannelOp::Create,
                channel: Some("backend".into()),
                topic: Some("API work".into()),
                name: Some("coordinator".into()),
            })
            .await;
        assert!(ch_res.ok);
        assert_eq!(ch_res.channels.unwrap().len(), 2);

        // Archive and delete
        let archived = supervisor
            .handle_action(SwarmAction::Archive {
                swarm_id: swarm_id.clone(),
            })
            .await;
        assert!(archived.ok);
        assert_eq!(archived.swarm.unwrap().swarm.status, SwarmStatus::Archived);

        let deleted = supervisor
            .handle_action(SwarmAction::Delete {
                swarm_id: swarm_id.clone(),
            })
            .await;
        assert!(deleted.ok);
        assert!(deleted.swarms.unwrap().is_empty());

        agents.shutdown().await.unwrap();
        db.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn swarm_injects_env_vars_and_handles_stopped_revival_and_models() {
        let data_dir = tempdir().unwrap();
        let ws_dir = tempdir().unwrap();

        let db = Database::open(data_dir.path().to_path_buf()).await.unwrap();
        let agents = Agents::new(db.clone());
        let supervisor = SwarmSupervisor::new(db.clone(), agents.clone());

        let created = supervisor
            .handle_action(SwarmAction::Create {
                title: Some("Env & Revival".into()),
                goal: "Test env and stopped revival".into(),
                workspace: ws_dir.path().to_string_lossy().into_owned(),
                agent: AgentKind::Codex,
                account_id: None,
                model: Some("gpt-5".into()),
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                initial_prompt: None,
                mode: None,
                origin: None,
                monitor_enabled: None,
                blackboard_config: None,
                initial_hints: None,
            })
            .await;
        assert!(created.ok);
        let detail = created.swarm.unwrap();
        let swarm_id = detail.swarm.id.clone();
        let coord = &detail.members[0];
        assert_eq!(
            agents.swarm_environment_for(&coord.session_id),
            Some(vec![
                ("PROSPERO_SWARM_ID".into(), swarm_id.clone()),
                ("PROSPERO_SWARM_MEMBER".into(), "coordinator".into()),
            ])
        );

        let added = supervisor
            .handle_action(SwarmAction::Add {
                swarm_id: swarm_id.clone(),
                name: "reviewer".into(),
                brief: "Review PR".into(),
                agent: Some(AgentKind::Claude),
                account_id: None,
                model: Some("claude-sonnet-4-5".into()),
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                workspace: Some(SwarmWorkspaceMode::Share),
                fork: None,
                n: None,
                tasks: None,
                channels: None,
                added_by: None,
            })
            .await;
        assert!(added.ok);
        // Non-git workspace cleanly falls back to inherited workspace with a warning
        assert!(
            added
                .warning
                .as_deref()
                .is_some_and(|w| w.contains("not a git repository"))
        );
        let reviewer = &added.members.unwrap()[0];
        assert_eq!(reviewer.workspace_mode, SwarmWorkspaceMode::Inherit);
        assert_eq!(
            agents.swarm_environment_for(&reviewer.session_id),
            Some(vec![
                ("PROSPERO_SWARM_ID".into(), swarm_id.clone()),
                ("PROSPERO_SWARM_MEMBER".into(), "reviewer".into()),
            ])
        );

        // Close reviewer session -> status reflects Stopped
        agents.close(&reviewer.session_id).await.unwrap();
        let status = supervisor
            .handle_action(SwarmAction::Status {
                swarm_id: swarm_id.clone(),
            })
            .await;
        let rev_state = status
            .members
            .unwrap()
            .into_iter()
            .find(|m| m.name == "reviewer")
            .unwrap()
            .state;
        assert_eq!(rev_state, SwarmMemberState::Stopped);

        // Posting @reviewer triggers revival (session becomes active again even if CLI binary isn't present for turn launch)
        let posted = supervisor
            .handle_action(SwarmAction::Post {
                swarm_id: swarm_id.clone(),
                channel: None,
                author: Some("coordinator".into()),
                text: "@reviewer please check".into(),
            })
            .await;
        assert!(posted.ok);
        let rev_after = posted
            .swarm
            .unwrap()
            .members
            .into_iter()
            .find(|m| m.name == "reviewer")
            .unwrap();
        let rev_sid = rev_after.session_id.clone();
        let revived_head = db
            .read("swarm.test.revived", move |store| store.session(&rev_sid))
            .await
            .unwrap();
        assert_eq!(
            revived_head.lifecycle,
            crate::protocol::SessionLifecycle::Active
        );
        assert_eq!(
            agents.swarm_environment_for(&rev_after.session_id),
            Some(vec![
                ("PROSPERO_SWARM_ID".into(), swarm_id.clone()),
                ("PROSPERO_SWARM_MEMBER".into(), "reviewer".into()),
            ])
        );

        // Test models catalog action
        let models = supervisor
            .handle_action(SwarmAction::Models { workspace: None })
            .await;
        assert!(models.ok);
        assert!(models.models.is_some());

        agents.shutdown().await.unwrap();
        db.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn agy_parity_wait_read_status_acl_and_stall_dormancy() {
        let data_dir = tempdir().unwrap();
        let ws_dir = tempdir().unwrap();

        let db = Database::open(data_dir.path().to_path_buf()).await.unwrap();
        let agents = Agents::new(db.clone());
        let supervisor = SwarmSupervisor::new(db.clone(), agents.clone());

        let created = supervisor
            .handle_action(SwarmAction::Create {
                title: Some("Parity Swarm".into()),
                goal: "Verify AGY Swarm parity features".into(),
                workspace: ws_dir.path().to_string_lossy().into_owned(),
                agent: AgentKind::Codex,
                account_id: None,
                model: Some("gpt-5".into()),
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                initial_prompt: None,
                mode: Some(types::SwarmMode::Collaborative),
                origin: None,
                monitor_enabled: Some(true),
                blackboard_config: None,
                initial_hints: None,
            })
            .await;
        assert!(created.ok, "create failed: {:?}", created.error);
        let swarm_id = created.swarm.unwrap().swarm.id;

        let added = supervisor
            .handle_action(SwarmAction::Add {
                swarm_id: swarm_id.clone(),
                name: "alpha".into(),
                brief: "Work slice".into(),
                agent: Some(AgentKind::Codex),
                account_id: None,
                model: Some("gpt-5".into()),
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                workspace: None,
                fork: None,
                n: None,
                tasks: None,
                channels: None,
                added_by: Some("coordinator".into()),
            })
            .await;
        assert!(added.ok, "add failed: {:?}", added.error);

        // Caller ACL checks: worker `alpha` cannot rename, update overview, kill, or change coordinator model
        let denied_title = supervisor
            .handle_action(SwarmAction::Title {
                swarm_id: swarm_id.clone(),
                title: "Hijack".into(),
                caller: Some("alpha".into()),
            })
            .await;
        assert!(!denied_title.ok);

        let denied_kill = supervisor
            .handle_action(SwarmAction::Kill {
                swarm_id: swarm_id.clone(),
                name: "coordinator".into(),
                force_cleanup_worktree: None,
                caller: Some("alpha".into()),
            })
            .await;
        assert!(!denied_kill.ok);

        let denied_model = supervisor
            .handle_action(SwarmAction::Model {
                swarm_id: swarm_id.clone(),
                name: "coordinator".into(),
                model: "gpt-5.4".into(),
                effort: None,
                agent: None,
                account_id: None,
                reason: None,
                caller: Some("alpha".into()),
                force: Some(false),
            })
            .await;
        assert!(!denied_model.ok);

        // Self-model switch by alpha succeeds with force=true even if brief turn is still settling,
        // and then closing alpha's updated session makes it idle/stopped so force=false succeeds cleanly.
        let forced_model = supervisor
            .handle_action(SwarmAction::Model {
                swarm_id: swarm_id.clone(),
                name: "alpha".into(),
                model: "claude-sonnet-4-5".into(),
                effort: None,
                agent: Some(AgentKind::Claude),
                account_id: None,
                reason: Some("self upgrade".into()),
                caller: Some("alpha".into()),
                force: Some(true),
            })
            .await;
        assert!(
            forced_model.ok,
            "forced self model failed: {:?}",
            forced_model.error
        );

        let alpha_sid = forced_model
            .swarm
            .unwrap()
            .members
            .into_iter()
            .find(|m| m.name == "alpha")
            .unwrap()
            .session_id;
        let _ = agents.close(&alpha_sid).await;
        let idle_model = supervisor
            .handle_action(SwarmAction::Model {
                swarm_id: swarm_id.clone(),
                name: "alpha".into(),
                model: "gpt-5".into(),
                effort: None,
                agent: Some(AgentKind::Codex),
                account_id: None,
                reason: Some("idle switch".into()),
                caller: Some("alpha".into()),
                force: Some(false),
            })
            .await;
        assert!(
            idle_model.ok,
            "idle self model failed: {:?}",
            idle_model.error
        );

        // Wait behind head returns immediate wake_now
        let wake_now_res = supervisor
            .handle_action(SwarmAction::Wait {
                swarm_id: swarm_id.clone(),
                member: Some("alpha".into()),
                since_seq: 0,
                mentions_only: Some(true),
            })
            .await;
        assert!(wake_now_res.ok);
        assert_eq!(wake_now_res.wake_now, Some(true));
        let head_seq = wake_now_res
            .posts
            .as_ref()
            .and_then(|p| p.last())
            .map_or(0, |p| p.seq);

        // Park with mentions_only=false, verify wakeMode flips to Anything, then unmentioned post wakes and resets to Mentions
        let parked = supervisor
            .handle_action(SwarmAction::Wait {
                swarm_id: swarm_id.clone(),
                member: Some("alpha".into()),
                since_seq: head_seq,
                mentions_only: Some(false),
            })
            .await;
        assert!(parked.ok);
        assert_eq!(parked.parked, Some(true));
        let alpha_parked = parked
            .members
            .unwrap()
            .into_iter()
            .find(|m| m.name == "alpha")
            .unwrap();
        assert_eq!(alpha_parked.wake_mode, types::SwarmWakeMode::Anything);

        // Unmentioned post in main wakes alpha and resets wake_mode to Mentions
        let unmentioned = supervisor
            .handle_action(SwarmAction::Post {
                swarm_id: swarm_id.clone(),
                channel: Some("main".into()),
                author: Some("coordinator".into()),
                text: "Open work available on main board".into(),
            })
            .await;
        assert!(unmentioned.ok);
        let warning = unmentioned.warning.clone();
        let alpha_woken = unmentioned
            .swarm
            .unwrap()
            .members
            .into_iter()
            .find(|m| m.name == "alpha")
            .unwrap();
        // Without the Codex CLI, as on a build machine, it cannot be woken: it
        // stays parked, and the answer says so.
        match warning {
            None => assert_eq!(alpha_woken.wake_mode, types::SwarmWakeMode::Mentions),
            Some(warning) => {
                assert!(warning.contains("Failed to wake @alpha"), "{warning}");
                assert_eq!(alpha_woken.wake_mode, types::SwarmWakeMode::Anything);
            }
        }

        // Post [done] without @mention and check read --seqs / --status
        let done_post = supervisor
            .handle_action(SwarmAction::Post {
                swarm_id: swarm_id.clone(),
                channel: Some("main".into()),
                author: Some("alpha".into()),
                text: "[done] finished slice".into(),
            })
            .await;
        assert!(done_post.ok);
        let done_seq = done_post.posts.unwrap()[0].seq;

        let read_exact = supervisor
            .handle_action(SwarmAction::Read {
                swarm_id: swarm_id.clone(),
                channel: None,
                since_seq: None,
                limit: None,
                seqs: Some(vec![done_seq]),
                status: None,
            })
            .await;
        assert!(read_exact.ok);
        assert_eq!(read_exact.posts.as_ref().map(Vec::len), Some(1));
        assert_eq!(read_exact.posts.as_ref().unwrap()[0].seq, done_seq);

        let read_status = supervisor
            .handle_action(SwarmAction::Read {
                swarm_id: swarm_id.clone(),
                channel: None,
                since_seq: None,
                limit: None,
                seqs: None,
                status: Some(true),
            })
            .await;
        assert!(read_status.ok);
        let members_status = read_status.members.unwrap();
        let alpha_status = members_status.iter().find(|m| m.name == "alpha").unwrap();
        assert_eq!(alpha_status.last_post_seq, Some(done_seq));
        for member in &members_status {
            let _ = agents.close(&member.session_id).await;
        }

        // Within idle window without force_post, check_stall stays quiet
        let window_check = supervisor
            .handle_action(SwarmAction::CheckStall {
                swarm_id: swarm_id.clone(),
                force_post: Some(false),
            })
            .await;
        assert!(window_check.ok);
        assert!(!window_check.stall.unwrap().stalled);

        // With force_post=true when all members are idle, check_stall diagnoses result_to_nobody
        let check = supervisor
            .handle_action(SwarmAction::CheckStall {
                swarm_id: swarm_id.clone(),
                force_post: Some(true),
            })
            .await;
        assert!(check.ok);
        let stall = check.stall.unwrap();
        assert!(stall.stalled);
        assert_eq!(stall.cause.as_deref(), Some("result_to_nobody"));
        assert!(stall.alerted);

        agents.shutdown().await.unwrap();
        db.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn blackboard_cairn_dag_crud_yaml_and_reap_advance() {
        assert_eq!(
            blackboard::extract_json_object(
                "noise ```json\n{\"fact\":\"ok\",\"done\":true}\n``` tail"
            )
            .and_then(|v| v.get("fact").and_then(|s| s.as_str()).map(str::to_owned)),
            Some("ok".to_string())
        );

        let data_dir = tempdir().unwrap();
        let ws_dir = tempdir().unwrap();

        let db = Database::open(data_dir.path().to_path_buf()).await.unwrap();
        let agents = Agents::new(db.clone());
        let supervisor = SwarmSupervisor::new(db.clone(), agents.clone());

        let created = supervisor
            .handle_action(SwarmAction::Create {
                title: Some("Cairn Test".into()),
                goal: "Find root cause of latency".into(),
                workspace: ws_dir.path().to_string_lossy().into_owned(),
                agent: AgentKind::Codex,
                account_id: None,
                model: Some("gpt-5".into()),
                effort: None,
                source_id: None,
                route_id: None,
                revision: None,
                initial_prompt: None,
                mode: Some(types::SwarmMode::Blackboard),
                origin: Some("Baseline p99 is 450ms".into()),
                monitor_enabled: Some(true),
                blackboard_config: Some(types::BlackboardConfig {
                    bootstrap_enabled: true,
                    max_concurrency: 2,
                    ..types::BlackboardConfig::default()
                }),
                initial_hints: Some(vec!["Check DB locks first".into()]),
            })
            .await;
        assert!(created.ok, "blackboard create failed: {:?}", created.error);
        let detail = created.swarm.unwrap();
        assert_eq!(detail.swarm.mode, types::SwarmMode::Blackboard);
        assert_eq!(detail.swarm.coordinator_session_id, "blackboard");
        assert!(detail.members.is_empty());
        let bb = detail.blackboard.unwrap();
        assert_eq!(bb.facts.len(), 1);
        assert_eq!(bb.facts[0].id, "f001");
        assert_eq!(bb.hints.len(), 1);
        assert_eq!(bb.intents.len(), 1);
        assert_eq!(bb.intents[0].kind, types::SwarmIntentKind::Bootstrap);

        let swarm_id = detail.swarm.id;

        // Pause auto loop, conclude bootstrap intent manually, add custom fact & intent, abandon, inspect YAML, complete
        let paused = supervisor
            .handle_action(SwarmAction::BlackboardControl {
                swarm_id: swarm_id.clone(),
                op: types::BlackboardControlOp::Pause,
                config: None,
            })
            .await;
        assert!(paused.ok);
        assert!(paused.blackboard.unwrap().config.paused);

        let concluded = supervisor
            .handle_action(SwarmAction::BlackboardConclude {
                swarm_id: swarm_id.clone(),
                intent_id: "i001".into(),
                description: Some("SQLite write lock contention during batch inserts".into()),
                creator: Some("user".into()),
                force_prompt: None,
            })
            .await;
        assert!(concluded.ok, "conclude failed: {:?}", concluded.error);
        let bb2 = concluded.blackboard.unwrap();
        assert_eq!(bb2.facts.len(), 2);
        assert_eq!(bb2.facts[1].id, "f002");

        let intent_res = supervisor
            .handle_action(SwarmAction::BlackboardIntent {
                swarm_id: swarm_id.clone(),
                from_facts: vec!["f002".into()],
                description: "Benchmark WAL batching".into(),
                creator: Some("user".into()),
            })
            .await;
        assert!(intent_res.ok);
        let abandoned = supervisor
            .handle_action(SwarmAction::BlackboardAbandon {
                swarm_id: swarm_id.clone(),
                intent_id: "i002".into(),
                reason: Some("Already verified".into()),
            })
            .await;
        assert!(abandoned.ok);

        let graph = supervisor
            .handle_action(SwarmAction::BlackboardGraph {
                swarm_id: swarm_id.clone(),
            })
            .await;
        assert!(graph.ok);
        let yaml = graph.yaml.unwrap();
        assert!(yaml.contains("f002"));
        assert!(yaml.contains("Check DB locks first"));

        let completed = supervisor
            .handle_action(SwarmAction::BlackboardComplete {
                swarm_id: swarm_id.clone(),
                from_facts: vec!["f002".into()],
                description: "Verified SQLite WAL lock contention fix".into(),
                creator: Some("user".into()),
            })
            .await;
        assert!(completed.ok);
        assert_eq!(
            completed.swarm.unwrap().swarm.status,
            SwarmStatus::Completed
        );

        agents.shutdown().await.unwrap();
        db.shutdown().await.unwrap();
    }
}
