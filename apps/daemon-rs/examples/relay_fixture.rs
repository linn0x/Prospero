//! Seed a new, disposable chat for apps/relay/bench/round3. No agent runs.
use prosperod_rs::{database::Store, protocol::*};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::path::PathBuf::from(std::env::args_os().nth(1).expect("new directory"));
    std::fs::create_dir(&path)?;
    let mut store = Store::open(&path)?;
    let id = store
        .create_session(CreateSession {
            agent: AgentKind::Codex,
            kind: SessionKind::Structured,
            title: "Relay fixture".into(),
            workspace: path.to_string_lossy().into_owned(),
        })?
        .id;
    for i in 0..600 {
        let user = i % 2 == 0;
        let text = if user {
            format!("Show the diff for file {i}.")
        } else {
            format!(
                "Answer {i}\n{}",
                "    let line = server.read_message().await?; // 本地测试\n".repeat(48)
            )
        };
        store.write_timeline(
            &id,
            TimelineWrite {
                id: format!("msg-{i}"),
                turn_id: format!("turn-{}", i / 2),
                expected_revision: 0,
                body: TimelineBody::Message {
                    role: if user {
                        MessageRole::User
                    } else {
                        MessageRole::Assistant
                    },
                    final_answer: !user,
                    attachments: Vec::new(),
                },
                text,
                replace: false,
                subagent_id: None,
            },
        )?;
    }
    println!("{id}");
    Ok(())
}
