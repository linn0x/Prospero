//! Model-visible contract for Prospero's cross-model child-session CLI.
//!
//! Codex has its own sub-agent catalog.  Without an explicit contract a parent
//! interprets requests for Gemini/DeepSeek as requests for a Codex-internal
//! sub-agent and rejects models absent from that catalog.  Prospero-managed
//! Codex sessions receive the short developer instruction below, while
//! isolated Codex homes also receive the full skill for native discovery.

use std::path::Path;

use crate::error::Result;

#[doc(hidden)]
pub const CODEX_DEVELOPER_INSTRUCTIONS: &str = r#"Prospero cross-model & cross-workspace child tool is available in this session. When the user asks to delegate or dispatch work through Prospero (including dispatching sessions to specific workspaces or using external model sources or subscription agents such as Antigravity/agy, Claude, Codex, Pi, or DeepSeek), use the shell CLI `prospero child sources` (or `prospero child workspaces`) and then `prospero child start`; do not use Codex's internal sub-agent/Task model catalog for that request. `prospero child sources` returns live `items` (API model sources), `accounts` (subscription/native accounts, including `agent: "agy"` / `accountId: "native-agy"` for Antigravity subscription along with its `models` and `supportedEfforts`), and `workspaces` (known workspace paths). Never confuse third-party API routes in `items` with the native Antigravity (`agy`) subscription in `accounts`. For an API model source route, run `prospero child start --source <sourceId> --route <routeId> --revision <revision> --agent <agent> [--workspace <path>] --task <complete task>`. For a subscription/native account (such as Antigravity `agy` with `gemini-4-neon` / `gemini-4-argon` / `gemini-4-carbon` / `gemini-pro-orchestrator-neon` / `gemini-pro-orchestrator-claude-opus-5-5` + `--effort`), run `prospero child start --agent <codex|claude|opencode|pi|deepseek|agy> [--account <accountId>] [--model <model>] [--effort <effort>] [--workspace <path>] --task <complete task>`. Pass `--workspace <path>` whenever dispatching a task to another workspace/project directory. Use `prospero child list`, `prospero child get`, `prospero child logs`, and `prospero child result` to inspect child state and outputs. To guide a running child, use `prospero child message --child <sessionId> --text <guidance>`; if the child already completed, reuse its context with `prospero child follow-up --child <sessionId> --task <complete follow-up>` instead of starting a replacement. To stop a running child, use `prospero child cancel --child <sessionId> --reason <reason>`. To re-deliver a missed result, use `prospero child redeliver --child <sessionId>`; after synthesizing a child result, mark it processed with `prospero child ack --child <sessionId>`. To revisit child progress after a delay without blocking this turn, run `prospero child check --after <seconds>`; Prospero persistently schedules a one-shot parent wakeup. PROSPERO_SESSION_ID supplies the parent automatically. Each child is YOLO/auto-approved. Do not send premature stop, summarize-now, or no-more-exploration instructions. End the parent turn after dispatch. Prospero injects each completed child as an incremental fan-in; the last result is marked final, and any scheduled check injects a fresh status snapshot. Continue by synthesizing each report for the user.

Prospero also includes a native multi-agent **Swarm** workbench via the `prospero swarm` shell CLI (visualized in the Prospero Desktop Workspace Swarm panel), supporting both **Collaborative** (shared message board + `@mention` wakeups + stall monitor + isolated Git worktrees) and **Blackboard / Cairn** state-space search (`--mode blackboard` with Fact-Intent-Hint DAG + Bootstrap/Reason/Explore OODA loop). Use `prospero swarm` when the user asks for Swarm / shared-board multi-agent collaboration or Blackboard/Cairn search (use `prospero child` for independent one-off fan-out/fan-in child tasks). Key commands: `prospero swarm models`, `prospero swarm list`, `prospero swarm create --goal <goal> --workspace <path> --agent <agent> [--mode collaborative|blackboard] [--origin <text>] [--model <model>] [--effort <effort>] [--title <title>]`, `prospero swarm add`, `prospero swarm post`, `prospero swarm read [--seqs 12,34] [--status]`, `prospero swarm wait --since <seq> [--mentions-only false]`, `prospero swarm monitor-check`, `prospero swarm status`, `prospero swarm overview`, `prospero swarm title`, `prospero swarm model`, `prospero swarm channel`, `prospero swarm kill`, plus Blackboard commands `prospero swarm graph|hint|fact|intent|conclude|abandon|complete|blackboard`. Inside Swarm member sessions, `PROSPERO_SWARM_ID` and `PROSPERO_SWARM_MEMBER` supply `--swarm` and `--author` automatically."#;

pub(crate) const SKILL_NAME: &str = "prospero-cross-model";
pub(crate) const SWARM_SKILL_NAME: &str = "prospero-swarm";

const SKILL: &str = r#"---
name: prospero-cross-model
description: Dispatch independent YOLO child sessions through Prospero across workspaces or to a requested model source or subscription account (including Antigravity/agy, Claude, Codex, Pi, DeepSeek), then continue after Prospero fan-in. Use whenever the user asks to delegate, dispatch, send a task to a workspace, or run work with a named model/source through Prospero. Do not use Codex internal sub-agents for these requests.
---
# Prospero cross-model & cross-workspace child orchestration

Use Prospero's own child-session layer for cross-model and cross-workspace delegation.

1. Run `prospero child sources` (or `prospero child workspaces`). Treat its JSON output (`items` for API model sources, `accounts` for subscription/native accounts and their `models`/`supportedEfforts`, `workspaces` for known project directories) as the live source of truth.
2. Match the user's requested workspace (`workspaces`), subscription account (`accounts`: check `agent`, `accountId`, `name`, and `models[]`), or API model source route (`items`: `sourceName`, `routeName`, `model`). Note: Antigravity (`agy`, `accountId: "native-agy"`) is a subscription agent in `accounts` (with models such as `gemini-4-neon`, `gemini-pro-orchestrator-neon`, `gemini-pro-orchestrator`, `gemini-pro-orchestrator-argon`, `gemini-pro-orchestrator-claude-opus-5-5`, `gemini-4-argon`, `gemini-4-carbon`, `gemini-3.8-flash`, `claude-opus-5-5`, `claude-sonnet-5-5`, `gpt-oss-120b`; Orchestrator planners also accept `--effort`); do not confuse it with third-party API routes in `items`. Never cache or hardcode IDs or revisions.
3. For each independent task, run either:

   - Subscription / native account (e.g. Antigravity `agy`, Codex, Claude, Pi, DeepSeek):
     `prospero child start --agent <codex|claude|opencode|pi|deepseek|agy> [--account <accountId>] [--model <model>] [--effort <effort>] [--workspace <path>] --task <complete task>`
     (Example for Antigravity Argon 4 High: `prospero child start --agent agy --account native-agy --model gemini-4-argon --effort high --task "<complete task>"`)
   - API model source route:
     `prospero child start --source <sourceId> --route <routeId> --revision <revision> --agent <agent> [--workspace <path>] --task <complete task>`

   `PROSPERO_SESSION_ID` supplies the parent session. Only pass `--parent` when explicitly operating for another session. Pass `--workspace <path>` when dispatching into a specific workspace directory.
4. Children always run in YOLO/auto-approval mode. Give each child a complete objective and acceptance criteria. Do not tell it to stop exploring, summarize immediately, or otherwise force an early answer.
5. Use `prospero child list`, `prospero child get`, `prospero child logs`, and `prospero child result` to inspect state, recent transcript, full result text, diffs, delivery state, and acknowledgment state.
6. To guide a running child without starting a new turn, use `prospero child message --child <sessionId> --text <guidance>`. This is for live steering only; if it fails because the child is no longer running, use follow-up instead.
7. The fan-in report includes each child's Prospero session id. When the user asks an existing completed child to continue or refine its work, reuse its context with `prospero child follow-up --child <sessionId> --task <complete follow-up>`. Do not create a replacement session.
8. Use `prospero child cancel --child <sessionId> --reason <reason>` to stop a running child; use `prospero child redeliver --child <sessionId>` if the parent appears to have missed a result; after synthesizing a result, use `prospero child ack --child <sessionId>`.
9. If the user asks you to check progress later, run `prospero child check --after <seconds>`. This is a durable one-shot wakeup: end the current turn rather than sleeping or polling.
10. After all requested children are started, end the current parent turn. Do not poll or use Codex internal Task/sub-agent tools. Prospero injects each completed child as an incremental fan-in and marks the last fan-in final.
11. When a fan-in or scheduled status report arrives, continue the parent work and synthesize it for the user.

If no route or subscription model matches, report the live `accounts` (with their `models`) and `items` returned by `prospero child sources` and ask the user to choose.
"#;

const SWARM_SKILL: &str = r#"---
name: prospero-swarm
description: Create and coordinate multi-agent Swarms with a shared message board, @mention wakeups, worktree isolation, sharding, and live Desktop Workspace Swarm UI via `prospero swarm`. Use whenever the user asks to start, inspect, or collaborate in a Prospero Swarm.
---
# Prospero Multi-Agent Swarm Workbench

Use Prospero's built-in `prospero swarm` CLI to create and run persistent multi-agent Swarms backed by the daemon's shared message board and Desktop Workspace Swarm UI.

1. Discover live agents, accounts, models, and workspaces:
   `prospero swarm models`
2. List existing Swarms or inspect one:
   `prospero swarm list`
   `prospero swarm get --swarm <swarmId>`
   `prospero swarm status --swarm <swarmId>`
3. Create a new Swarm (launches its coordinator session and appears in the Desktop Workspace tabs & sidebar):
   `prospero swarm create --goal "<goal>" --workspace <path> --agent <codex|claude|agy|deepseek|opencode|pi> [--mode collaborative|blackboard] [--origin "<origin>"] [--hint "<hint>"] [--account <accountId>] [--model <model>] [--effort <effort>] [--title "<title>"]`
4. Add workers (single, heterogeneous, forked, or sharded via `--n` / `--task`):
   `prospero swarm add --swarm <swarmId> --name <role> --brief "<scope and done criteria>" [--agent <agent>] [--account <accountId>] [--model <model>] [--effort <effort>] [--workspace inherit|share|branch] [--fork <member>] [--n <count> | --task "<slice1>" --task "<slice2>"] [--channel <channel>]`
   - Use `inherit` for readers/verifiers and `share` (or `branch`) for parallel editors so each gets an isolated Git worktree.
5. Collaborate via the shared board (`@mention` wakes target workers automatically):
   `prospero swarm post --swarm <swarmId> [--channel <ch>] --text "@<member> <message>"`
   `prospero swarm read --swarm <swarmId> [--channel <ch>] [--since <seq>] [--limit <n>] [--seqs 12,34] [--status]`
   `prospero swarm wait --swarm <swarmId> --since <seq> [--mentions-only false]`
   `prospero swarm monitor-check --swarm <swarmId>`
   - Include `[done]` after `@coordinator` when reporting finished deliverables (`@coordinator [done] <summary>`).
   - Attach visual screenshots with a standalone line: `Screenshot: <absolute path> | <what changed, <=10 words>`
   - Inside Swarm sessions, `PROSPERO_SWARM_ID` and `PROSPERO_SWARM_MEMBER` auto-supply `--swarm` and `--author`.
6. Cairn Blackboard / State-Space Search commands (when `--mode blackboard`):
   `prospero swarm graph --swarm <swarmId> [--yaml]`
   `prospero swarm hint --swarm <swarmId> --content "<human guidance>"`
   `prospero swarm fact --swarm <swarmId> --description "<verified finding>"`
   `prospero swarm intent --swarm <swarmId> --from f001 --description "<direction to explore>"`
   `prospero swarm conclude --swarm <swarmId> --intent i001 [--description "<summary>" | --force-prompt]`
   `prospero swarm abandon --swarm <swarmId> --intent i001`
   `prospero swarm complete --swarm <swarmId> --from f001 --description "<goal proof>"`
   `prospero swarm blackboard --swarm <swarmId> --op pause|resume|reason`
7. Update live Overview, switch models, manage channels, or stop workers:
   `prospero swarm title --swarm <swarmId> --title "<title>"`
   `prospero swarm overview --swarm <swarmId> --json '{"goalTitle":"...","goalLine":"...","tasks":{"worker":"..."},"threads":[{"id":"t1","title":"...","goal":"...","tasks":["worker"]}]}'`
   `prospero swarm model --swarm <swarmId> --name <member> --model <model> [--effort <effort>] [--reason "<reason>"] [--force]`
   `prospero swarm channel --swarm <swarmId> --op create|list|subscribe|unsubscribe|archive --channel <name> [--topic "<topic>"] [--name <member>]`
   `prospero swarm kill --swarm <swarmId> --name <member-or-group> [--force-cleanup]`
"#;

/// Install a built-in skill idempotently into an isolated Codex home.
fn install_skill_file(codex_home: &Path, name: &str, content: &str) -> Result<()> {
    let directory = codex_home.join("skills").join(name);
    std::fs::create_dir_all(&directory)?;
    let path = directory.join("SKILL.md");
    if !matches!(std::fs::read_to_string(&path), Ok(existing) if existing == content) {
        std::fs::write(&path, content)?;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o700))?;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

/// Install the built-in Prospero skills into an isolated Codex home. Existing content
/// is only rewritten when Prospero ships a newer contract.
pub(crate) fn install_codex_skill(codex_home: &Path) -> Result<()> {
    install_skill_file(codex_home, SKILL_NAME, SKILL)?;
    install_skill_file(codex_home, SWARM_SKILL_NAME, SWARM_SKILL)
}

/// Best-effort refresh of `SKILL.md` across existing isolated Codex homes inside a daemon directory
/// so already-running Codex PTY sessions see updated orchestration instructions immediately.
pub fn refresh_codex_skills_in_daemon_home(daemon_home: &Path) {
    let codex_accounts_dir = daemon_home.join("agent-accounts").join("codex");
    let Ok(entries) = std::fs::read_dir(&codex_accounts_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            let _ = install_codex_skill(&path);
        }
    }
}

/// Encode a possibly-long fan-in report as bounded PTY writes. Bracketed
/// paste keeps intermediate newlines from submitting partial prompts; the
/// final carriage return submits exactly once.
pub(crate) fn terminal_fan_in_chunks(report: &str, maximum: usize) -> Vec<Vec<u8>> {
    assert!(maximum >= 16);
    let prefix = b"\x1b[200~\n\n";
    let suffix = b"\n\x1b[201~\r";
    let mut stream = Vec::with_capacity(prefix.len() + report.len() + suffix.len());
    stream.extend_from_slice(prefix);
    stream.extend_from_slice(report.as_bytes());
    stream.extend_from_slice(suffix);
    stream
        .chunks(maximum)
        .map(<[u8]>::to_vec)
        .collect::<Vec<_>>()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installs_discoverable_skill_idempotently() {
        let root = tempfile::tempdir().unwrap();
        install_codex_skill(root.path()).unwrap();
        install_codex_skill(root.path()).unwrap();
        let body =
            std::fs::read_to_string(root.path().join("skills/prospero-cross-model/SKILL.md"))
                .unwrap();
        assert_eq!(body, SKILL);
        assert!(body.contains("prospero child sources"));
        assert!(body.contains("PROSPERO_SESSION_ID"));
        let swarm_body =
            std::fs::read_to_string(root.path().join("skills/prospero-swarm/SKILL.md")).unwrap();
        assert_eq!(swarm_body, SWARM_SKILL);
        assert!(swarm_body.contains("prospero swarm create"));
        assert!(swarm_body.contains("PROSPERO_SWARM_ID"));
    }

    #[test]
    fn long_terminal_fan_in_is_bounded_and_submits_once() {
        let report = "结果🙂\n".repeat(10_000);
        let chunks = terminal_fan_in_chunks(&report, 8192);
        assert!(chunks.len() > 1);
        assert!(
            chunks
                .iter()
                .all(|chunk| !chunk.is_empty() && chunk.len() <= 8192)
        );
        let joined = chunks.concat();
        assert!(joined.starts_with(b"\x1b[200~\n\n"));
        assert!(joined.ends_with(b"\n\x1b[201~\r"));
        assert_eq!(joined.iter().filter(|byte| **byte == b'\r').count(), 1);
        assert_eq!(
            &joined[b"\x1b[200~\n\n".len()..joined.len() - b"\n\x1b[201~\r".len()],
            report.as_bytes()
        );
    }

    #[test]
    fn model_contract_exposes_completed_child_follow_up() {
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child follow-up --child"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child check --after"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child list"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child logs"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child result"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child message --child"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child cancel --child"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child redeliver --child"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero child ack --child"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("incremental fan-in"));
        assert!(SKILL.contains("Prospero session id"));
        assert!(SKILL.contains("Do not create a replacement session"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm create"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm add"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm post"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm status"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm models"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm overview"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("prospero swarm kill"));
        assert!(CODEX_DEVELOPER_INSTRUCTIONS.contains("PROSPERO_SWARM_ID"));
    }
}
