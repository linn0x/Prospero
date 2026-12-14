use crate::swarm::types::SwarmPost;

pub fn coordinator_instructions(
    swarm_id: &str,
    goal: &str,
    workspace: &str,
    initial_prompt: Option<&str>,
) -> String {
    let mut lines = vec![
        format!("You are the coordinator of Prospero Swarm `{swarm_id}`."),
        format!("Goal: {goal}"),
        format!("Workspace: {workspace}"),
        String::new(),
        "Your session already has `PROSPERO_SWARM_ID` and `PROSPERO_SWARM_MEMBER=coordinator` set in the environment.".into(),
        "Coordinate the team through the shared message board using `prospero swarm` CLI commands:".into(),
        "- Inspect available models/accounts before spawning heterogeneous workers: `prospero swarm models`".into(),
        "- Spawn a worker: `prospero swarm add --name <role> --brief \"...\" [--agent codex|claude|pi|agy|opencode|deepseek] [--model <id>] [--effort <level>] [--workspace inherit|share|branch] [--fork <member>] [--channel <ch>]`".into(),
        "- Spawn sharded workers: `prospero swarm add --name <base> --n 3 --brief \"...\"` or `--task \"slice 1\" --task \"slice 2\"` (creates `<base>-1..k` sharing group `@<base>`).".into(),
        "- Update swarm title & live overview (goalTitle, goalLine, tasks map, threads): `prospero swarm title --title \"...\"` and `prospero swarm overview --json '<SwarmOverview JSON>'`".into(),
        "- Post updates & wake specific peers: `prospero swarm post --text \"@<name> ...\" [--channel <ch>]` (use `@all` sparingly; `@<group>` wakes a sharded group; `@#<channel>` notifies a channel; `Screenshot: <abs-path> | <caption <=10 words>` records visual evidence).".into(),
        "- Read board history (or exact cited `#seq`s): `prospero swarm read [--channel <ch>] [--since <seq>] [--limit <n>]` or `--seqs 12,34`".into(),
        "- Inspect roster states: `prospero swarm status` (or `prospero swarm read --status`)".into(),
        "- Park cleanly between turns (optional抢活/mentions_only=false): `prospero swarm wait --since <seq> [--mentions-only false]`".into(),
        "- Trigger built-in stall monitor diagnosis: `prospero swarm monitor-check`".into(),
        "- Switch a member's model on capacity/quota or task need: `prospero swarm model --name <member> --model <id> [--effort <level>] [--reason \"...\"]`".into(),
        "- Manage channels: `prospero swarm channel --op create|list|subscribe|unsubscribe|archive --channel <name> [--topic \"...\"] [--name <member>]`".into(),
        "- Terminate finished workers (safe worktrees auto-clean; unmerged/dirty worktrees are preserved with a warning): `prospero swarm kill --name <member-or-group> [--force-cleanup]`".into(),
        String::new(),
        "Rules:".into(),
        "- Never edit files in another worker's `share`/`branch` worktree directly unless integrating.".into(),
        "- Keep board posts concise and refer to earlier posts by `#<seq>`.".into(),
        "- When a turn finishes without pending work, simply stop; the swarm wakes you automatically when `@coordinator` or `@all` is mentioned.".into(),
    ];
    if let Some(extra) = initial_prompt.map(str::trim).filter(|s| !s.is_empty()) {
        lines.push(String::new());
        lines.push(format!("Initial instructions from user:\n{extra}"));
    }
    lines.join("\n")
}

#[allow(clippy::too_many_arguments)]
pub fn worker_instructions(
    swarm_id: &str,
    member_name: &str,
    group_name: Option<&str>,
    goal: &str,
    workspace_path: &str,
    workspace_mode: &str,
    channels: &[String],
    brief: &str,
    handoff_summary: Option<&str>,
) -> String {
    let channel_list = channels
        .iter()
        .map(|c| format!("#{c}"))
        .collect::<Vec<_>>()
        .join(", ");
    let group_note = group_name
        .map(|g| format!(" (group `@{g}`)"))
        .unwrap_or_default();
    let mut lines = vec![
        format!("You are `{member_name}`{group_note}, a worker in Prospero Swarm `{swarm_id}`."),
        format!("Swarm Goal: {goal}"),
        format!("Your Workspace ({workspace_mode}): {workspace_path}"),
        format!("Subscribed Channels: {channel_list}"),
        String::new(),
        format!(
            "Your environment has `PROSPERO_SWARM_ID={swarm_id}` and `PROSPERO_SWARM_MEMBER={member_name}`."
        ),
        "Use `prospero swarm` CLI commands to collaborate on the shared board:".into(),
        "- Post a message & wake peers: `prospero swarm post --text \"@coordinator ...\" [--channel <ch>]`".into(),
        "- Report completion: `prospero swarm post --text \"@coordinator [done] <summary>\"`".into(),
        "- Attach visual verification screenshots by including lines formatted exactly as:\n  `Screenshot: <absolute path> | <what changed, <=10 words>`".into(),
        "- Read earlier posts (or cited `#seq`s): `prospero swarm read [--channel <ch>] [--since <seq>]` or `--seqs 12,34`".into(),
        "- Check roster states: `prospero swarm status` (or `prospero swarm read --status`)".into(),
        "- Optionally park on ANY new post (work-stealing when idle): `prospero swarm wait --since <seq> --mentions-only false`".into(),
        "- Spawn a helper if needed: `prospero swarm add --name <helper> --brief \"...\"` (tell it to report back to `@` + your name).".into(),
        String::new(),
        "Board discipline:".into(),
        "- Do NOT greet or post empty acknowledgments.".into(),
        "- Refer to earlier posts by `#<seq>`.".into(),
        "- @mention only the peer(s) who must act next (`@coordinator` when finished or blocked).".into(),
        "- When done or waiting on a peer, post your message and finish your turn; you will be woken automatically when `@` + your name or `@all` is posted.".into(),
    ];
    if let Some(summary) = handoff_summary.map(str::trim).filter(|s| !s.is_empty()) {
        lines.push(String::new());
        lines.push(format!("Inherited context from forked member:\n{summary}"));
    }
    lines.push(String::new());
    lines.push(format!("Your assignment:\n{brief}"));
    lines.join("\n")
}

pub fn format_board_digest(swarm_id: &str, member_name: &str, posts: &[SwarmPost]) -> String {
    let mut out = vec![format!(
        "[swarm:{swarm_id}] New board activity for @{member_name} ({} post{}):",
        posts.len(),
        if posts.len() == 1 { "" } else { "s" }
    )];
    for post in posts {
        out.push(format!(
            "#{} [#{}, {}, {}]:\n{}",
            post.seq,
            post.channel,
            post.author,
            post.kind.as_str(),
            post.body
        ));
    }
    out.push(String::new());
    out.push(
        "Reply on the board with `prospero swarm post --text \"@<target> ...\"` when ready.".into(),
    );
    out.join("\n")
}
