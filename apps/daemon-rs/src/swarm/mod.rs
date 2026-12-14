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
            assert_eq!(version, 37);
            store
                .connection
                .execute_batch(
                    "DROP TABLE swarm_posts;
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
        assert_eq!(version, 37);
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
}
