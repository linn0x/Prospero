use std::path::PathBuf;

use base64::Engine;
use clap::{Parser, Subcommand};
use prosperod_rs::browser_bridge::{BrowserBridgeClient, run_mcp_stdio};
use prosperod_rs::control_cli::{control_method, prospero_home};
use serde_json::{Value, json};

#[derive(Parser)]
#[command(name = "prospero", version)]
struct Arguments {
    #[arg(long = "home")]
    home: Option<PathBuf>,
    #[arg(long = "session")]
    session: Option<String>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    Run {
        #[command(subcommand)]
        command: RunCommand,
    },
    Task {
        #[command(subcommand)]
        command: TaskCommand,
    },
    Operation {
        #[arg(long)]
        id: String,
        #[arg(long)]
        wait: bool,
        #[arg(long, default_value_t = 30)]
        timeout: u64,
    },
    Worker {
        #[command(subcommand)]
        command: WorkerCommand,
    },
    /// Dispatch an independent YOLO child session on another model source.
    Child {
        #[command(subcommand)]
        command: ChildCommand,
    },
    Worktree {
        #[command(subcommand)]
        command: WorktreeCommand,
    },
    Send {
        #[arg(long)]
        run: String,
        #[arg(long)]
        to: String,
        #[arg(long)]
        subject: String,
        #[arg(long)]
        body: String,
        #[arg(long = "type", default_value = "note")]
        kind: String,
        #[arg(long)]
        thread: Option<String>,
        #[arg(long)]
        task: Option<String>,
    },
    Check {
        #[arg(long)]
        run: Option<String>,
        #[arg(long)]
        recipient: Option<String>,
        #[arg(long)]
        wait: bool,
    },
    Ask {
        #[arg(long)]
        run: String,
        #[arg(long)]
        to: String,
        #[arg(long)]
        subject: String,
        #[arg(long)]
        body: String,
        #[arg(long)]
        task: Option<String>,
        #[arg(long = "no-wait", action = clap::ArgAction::SetFalse, default_value_t = true)]
        wait: bool,
    },
    Reply {
        #[arg(long)]
        run: String,
        #[arg(long)]
        to: String,
        #[arg(long)]
        thread: String,
        #[arg(long)]
        subject: String,
        #[arg(long)]
        body: String,
        #[arg(long)]
        task: Option<String>,
    },
    Gate {
        #[command(subcommand)]
        command: GateCommand,
    },
    Schedule {
        #[command(subcommand)]
        command: ScheduleCommand,
    },
    /// Inspect or dispatch tasks to configured Prospero Bots.
    Bot {
        #[command(subcommand)]
        command: BotCommand,
    },
    /// Manage multi-agent Swarms, boards, channels, and workers.
    Swarm {
        #[command(subcommand)]
        command: SwarmCommand,
    },
    /// Control Prospero Desktop's built-in browser.
    Browser {
        #[command(subcommand)]
        command: BrowserCommand,
    },
    /// Run a local stdio MCP server (e.g. for Prospero's built-in browser).
    Mcp {
        #[command(subcommand)]
        command: McpCommand,
    },
    Status {
        #[arg(long)]
        run: Option<String>,
        #[arg(long)]
        all: bool,
        #[arg(long)]
        json: bool,
    },
}

#[derive(Subcommand)]
enum SwarmCommand {
    /// List active, completed, and archived Swarms.
    List,
    /// Fetch full Swarm detail (roster, overview, channels, posts, screenshots).
    Get {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        /// Only return posts with seq > sinceSeq.
        #[arg(long)]
        since: Option<u64>,
    },
    /// Create a new Swarm and launch its coordinator session.
    Create {
        #[arg(long)]
        title: Option<String>,
        #[arg(long)]
        goal: String,
        #[arg(long, default_value = ".")]
        workspace: PathBuf,
        #[arg(long, default_value = "codex")]
        agent: String,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long)]
        effort: Option<String>,
        #[arg(long)]
        source: Option<String>,
        #[arg(long)]
        route: Option<String>,
        #[arg(long)]
        revision: Option<i64>,
        #[arg(long = "initial-prompt")]
        initial_prompt: Option<String>,
        /// Swarm mode: collaborative (default) or blackboard (Cairn search).
        #[arg(long)]
        mode: Option<String>,
        /// Origin / baseline description for Blackboard mode.
        #[arg(long)]
        origin: Option<String>,
        /// Disable automatic stall monitor notifications for collaborative mode.
        #[arg(long = "no-monitor")]
        no_monitor: bool,
        /// Disable automatic bootstrap exploration when starting a Blackboard swarm.
        #[arg(long = "no-bootstrap")]
        no_bootstrap: bool,
        #[arg(long = "max-concurrency")]
        max_concurrency: Option<usize>,
        #[arg(long = "max-intents")]
        max_intents: Option<usize>,
        #[arg(long = "explore-agent")]
        explore_agent: Option<String>,
        #[arg(long = "explore-model")]
        explore_model: Option<String>,
        #[arg(long = "explore-effort")]
        explore_effort: Option<String>,
        /// Initial steering hints for Blackboard mode (repeatable).
        #[arg(long = "hint")]
        hint: Vec<String>,
    },
    /// Rename an existing Swarm.
    Title {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        title: String,
    },
    /// Set or update the Swarm Overview (goal card, task map, work threads).
    Overview {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        /// Inline JSON matching SwarmOverview.
        #[arg(long)]
        json: Option<String>,
        /// Path to a JSON file matching SwarmOverview.
        #[arg(long)]
        file: Option<PathBuf>,
        #[arg(long = "goal-title")]
        goal_title: Option<String>,
        #[arg(long = "goal-line")]
        goal_line: Option<String>,
        /// Task entry formatted as KEY=DESCRIPTION (repeatable).
        #[arg(long = "task")]
        task: Vec<String>,
        /// Thread entry formatted as JSON object or id|title|goal[|t1,t2] (repeatable).
        #[arg(long = "thread")]
        thread: Vec<String>,
    },
    /// Add one or more worker agents to the Swarm.
    Add {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        name: String,
        #[arg(long)]
        brief: String,
        #[arg(long)]
        agent: Option<String>,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long)]
        effort: Option<String>,
        #[arg(long)]
        source: Option<String>,
        #[arg(long)]
        route: Option<String>,
        #[arg(long)]
        revision: Option<i64>,
        /// Workspace mode: inherit, share, or branch.
        #[arg(long)]
        workspace: Option<String>,
        /// Existing member name to fork conversation history from.
        #[arg(long)]
        fork: Option<String>,
        /// Spawn N homogeneous worker copies (<name>-1..N).
        #[arg(long)]
        n: Option<u32>,
        /// Per-worker slice targets (<name>-1..K, repeatable).
        #[arg(long = "task")]
        task: Vec<String>,
        /// Initial channel subscriptions (repeatable).
        #[arg(long = "channel")]
        channel: Vec<String>,
        /// Member name adding the worker. Defaults to PROSPERO_SWARM_MEMBER.
        #[arg(long = "added-by")]
        added_by: Option<String>,
    },
    /// Post a message to the Swarm board.
    Post {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        channel: Option<String>,
        /// Posting member name. Defaults to PROSPERO_SWARM_MEMBER.
        #[arg(long)]
        author: Option<String>,
        #[arg(long)]
        text: String,
    },
    /// Read messages from the Swarm board.
    Read {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        channel: Option<String>,
        #[arg(long)]
        since: Option<u64>,
        #[arg(long)]
        limit: Option<u64>,
        /// Specific post sequence numbers to fetch (comma-separated or repeatable).
        #[arg(long = "seqs", value_delimiter = ',')]
        seqs: Vec<i64>,
        /// Also include live member roster status (wake mode, last post seq/at).
        #[arg(long)]
        status: bool,
    },
    /// Park a member on the board until matching posts arrive (zero-token wait).
    Wait {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        /// Member name parking to wait. Defaults to PROSPERO_SWARM_MEMBER.
        #[arg(long)]
        member: Option<String>,
        /// Wake for posts strictly after this sequence number.
        #[arg(long, default_value_t = 0)]
        since: u64,
        /// Set false to wake on any message in subscribed channels (work-stealing).
        #[arg(long = "mentions-only")]
        mentions_only: Option<bool>,
    },
    /// Run zero-token stall diagnostics (and optionally post a gentle nudge).
    MonitorCheck {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long = "force-post")]
        force_post: bool,
    },
    /// Inspect the Blackboard graph and YAML snapshot.
    Graph {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
    },
    /// Add a user/operator hint to a Blackboard swarm.
    Hint {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        content: String,
        #[arg(long)]
        creator: Option<String>,
    },
    /// Record a verified Fact directly on a Blackboard swarm.
    Fact {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        description: String,
        #[arg(long)]
        creator: Option<String>,
    },
    /// Create a new Intent frontier node on a Blackboard swarm.
    Intent {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        /// Parent Fact IDs (comma-separated or repeatable, e.g. f001,f002).
        #[arg(long = "from", value_delimiter = ',')]
        from: Vec<String>,
        #[arg(long)]
        description: String,
        #[arg(long)]
        creator: Option<String>,
    },
    /// Conclude a running/open Blackboard intent directly or with a steer override.
    Conclude {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long = "intent")]
        intent_id: String,
        #[arg(long)]
        description: Option<String>,
        #[arg(long)]
        creator: Option<String>,
        #[arg(long = "force-prompt")]
        force_prompt: bool,
    },
    /// Abandon an open/running Blackboard intent.
    Abandon {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long = "intent")]
        intent_id: String,
        #[arg(long)]
        reason: Option<String>,
    },
    /// Mark a Blackboard search complete with a synthesized goal conclusion.
    Complete {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        /// Supporting Fact IDs (comma-separated or repeatable).
        #[arg(long = "from", value_delimiter = ',')]
        from: Vec<String>,
        #[arg(long)]
        description: String,
        #[arg(long)]
        creator: Option<String>,
    },
    /// Control Blackboard loop state: pause, resume, trigger_reason, or update_config.
    Blackboard {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        op: String,
        #[arg(long = "max-concurrency")]
        max_concurrency: Option<usize>,
        #[arg(long = "max-intents")]
        max_intents: Option<usize>,
        #[arg(long = "explore-agent")]
        explore_agent: Option<String>,
        #[arg(long = "explore-model")]
        explore_model: Option<String>,
        #[arg(long = "explore-effort")]
        explore_effort: Option<String>,
        #[arg(long = "bootstrap")]
        bootstrap: Option<bool>,
    },
    /// Show Swarm member roster and live states.
    Status {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
    },
    /// List available agents, accounts, models, and workspaces for Swarms.
    Models {
        #[arg(long)]
        workspace: Option<PathBuf>,
    },
    /// Switch a Swarm member's model/agent/account.
    Model {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        name: String,
        #[arg(long)]
        model: String,
        #[arg(long)]
        effort: Option<String>,
        #[arg(long)]
        agent: Option<String>,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long)]
        reason: Option<String>,
        /// Allow switching model even while the member is currently working.
        #[arg(long)]
        force: bool,
    },
    /// Kill a Swarm worker (or sharded group) and inspect/clean its worktree.
    Kill {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        #[arg(long)]
        name: String,
        #[arg(long = "force-cleanup")]
        force_cleanup: bool,
    },
    /// Manage Swarm channels (create, list, subscribe, unsubscribe, archive).
    Channel {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
        /// Channel operation: create, list, subscribe, unsubscribe, or archive.
        #[arg(long)]
        op: String,
        #[arg(long)]
        channel: Option<String>,
        #[arg(long)]
        topic: Option<String>,
        /// Member name for subscribe/unsubscribe. Defaults to PROSPERO_SWARM_MEMBER.
        #[arg(long)]
        name: Option<String>,
    },
    /// Archive a Swarm.
    Archive {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
    },
    /// Permanently delete a Swarm.
    Delete {
        /// Swarm ID. Defaults to PROSPERO_SWARM_ID.
        #[arg(long)]
        swarm: Option<String>,
    },
}

#[derive(Subcommand)]
enum BotCommand {
    /// List configured Bots and their threads.
    List,
    /// Dispatch a task to a Bot (creating or reusing a thread).
    Dispatch {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        task: String,
        #[arg(long)]
        thread: Option<String>,
        #[arg(long)]
        title: Option<String>,
    },
    /// List scheduled tasks and reminders for a Bot.
    TaskList {
        #[arg(long)]
        bot: String,
    },
    /// Create a scheduled task or reminder for a Bot.
    TaskCreate {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        name: String,
        #[arg(long)]
        prompt: String,
        #[arg(long, default_value = "cron")]
        kind: String,
        #[arg(long)]
        rrule: Option<String>,
        #[arg(long = "run-at")]
        run_at: Option<i64>,
        #[arg(long, default_value = "primary_thread")]
        delivery: String,
        #[arg(long = "feishu-chat")]
        feishu_chat: Option<String>,
    },
    /// Pause a Bot background task.
    TaskPause {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        task: String,
    },
    /// Resume a paused Bot background task.
    TaskResume {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        task: String,
    },
    /// Delete a Bot background task.
    TaskDelete {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        task: String,
    },
    /// Trigger a Bot background task immediately.
    TaskRun {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        task: String,
    },
    /// List structured Active Memory items for a Bot.
    MemoryList {
        #[arg(long)]
        bot: String,
    },
    /// Add a structured Active Memory item for a Bot.
    MemoryAdd {
        #[arg(long)]
        bot: String,
        #[arg(long, default_value = "fact")]
        category: String,
        #[arg(long)]
        content: String,
        #[arg(long)]
        pinned: bool,
    },
    /// Soft-delete a structured Active Memory item for a Bot.
    MemoryDelete {
        #[arg(long)]
        bot: String,
        #[arg(long)]
        item: String,
    },
}

#[derive(Subcommand)]
enum RunCommand {
    Create {
        #[arg(long)]
        objective: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    List,
    Complete {
        #[arg(long)]
        id: String,
        #[arg(long = "allow-failed-tasks")]
        allow_failed_tasks: bool,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Abandon {
        #[arg(long)]
        id: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Delete {
        #[arg(long)]
        id: String,
        #[arg(long)]
        force: bool,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
}

#[derive(Subcommand)]
enum TaskCommand {
    Create {
        #[arg(long)]
        run: String,
        #[arg(long)]
        title: String,
        #[arg(long)]
        spec: String,
        #[arg(long)]
        skill: Vec<String>,
        #[arg(long)]
        dep: Vec<String>,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    List {
        #[arg(long)]
        run: Option<String>,
    },
    Get {
        #[arg(long)]
        id: String,
    },
    Done {
        #[arg(long)]
        id: String,
        #[arg(long)]
        body: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Fail {
        #[arg(long)]
        id: String,
        #[arg(long)]
        body: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Retry {
        #[arg(long)]
        id: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Cancel {
        #[arg(long)]
        id: String,
        #[arg(long)]
        reason: Option<String>,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
}

#[derive(Subcommand)]
enum WorkerCommand {
    Start {
        #[arg(long)]
        task: String,
        #[arg(long)]
        agent: String,
        #[arg(long, default_value = "none")]
        worktree: String,
        #[arg(long, default_value = ".")]
        cwd: PathBuf,
        #[arg(long)]
        kind: Option<String>,
        #[arg(long = "approval-policy")]
        approval_policy: Option<String>,
        #[arg(long)]
        skill: Vec<String>,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
        #[arg(long)]
        queued: bool,
    },
    Stop {
        #[arg(long)]
        task: String,
        #[arg(long)]
        reason: Option<String>,
        #[arg(long = "final-status")]
        final_status: Option<String>,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
}

#[derive(Subcommand)]
enum ChildCommand {
    /// List enabled model-source routes, subscription accounts, and workspaces that can be targeted by a child.
    Sources,
    /// List known workspaces, subscription accounts, and model-source routes.
    Workspaces,
    /// List cross-model children for the current or specified parent.
    List {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        status: Option<String>,
        #[arg(long = "pending-result")]
        pending_result: bool,
    },
    /// Inspect one cross-model child.
    Get {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
    },
    /// Read the child session's recent timeline events.
    Logs {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
        #[arg(long, default_value_t = 80)]
        limit: usize,
    },
    /// Read the child session's final result and diffs.
    Result {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
    },
    /// Start an independent child session (in the current or another workspace) and return its session id.
    Start {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        source: Option<String>,
        #[arg(long)]
        route: Option<String>,
        #[arg(long)]
        revision: Option<i64>,
        #[arg(long, default_value = "codex")]
        agent: String,
        #[arg(long)]
        workspace: Option<PathBuf>,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long)]
        effort: Option<String>,
        #[arg(long)]
        task: String,
        #[arg(long)]
        title: Option<String>,
    },
    /// Send another task to an existing completed cross-model child session.
    FollowUp {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        /// Existing cross-model child session id.
        #[arg(long)]
        child: String,
        #[arg(long)]
        task: String,
    },
    /// Add guidance to a currently running cross-model child.
    Message {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
        #[arg(long)]
        text: String,
    },
    /// Stop a currently running cross-model child and fan in a stopped result.
    Cancel {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
        #[arg(long)]
        reason: Option<String>,
    },
    /// Re-deliver a completed child's result to the parent.
    Redeliver {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
    },
    /// Mark a completed child's result as processed by the parent.
    Ack {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        child: String,
    },
    /// Wake the parent after a delay with a fresh status snapshot of all children.
    Check {
        /// Parent session id. Defaults to PROSPERO_SESSION_ID.
        #[arg(long)]
        parent: Option<String>,
        /// Delay in seconds before Prospero wakes and checks the children.
        #[arg(long = "after")]
        after_seconds: i64,
    },
}

#[derive(Subcommand)]
enum WorktreeCommand {
    List {
        #[arg(long)]
        run: Option<String>,
    },
    Inspect {
        #[arg(long)]
        id: String,
        #[arg(long, default_value = "HEAD")]
        target: String,
    },
    Cleanup {
        #[arg(long)]
        id: String,
        #[arg(long, default_value = "HEAD")]
        target: String,
        #[arg(long = "delete-branch")]
        delete_branch: bool,
        #[arg(long)]
        confirm: bool,
        #[arg(long = "operation-id")]
        operation_id: String,
    },
}

#[derive(Subcommand)]
enum GateCommand {
    Create {
        #[arg(long)]
        run: String,
        #[arg(long)]
        question: String,
        #[arg(long = "option")]
        options: Vec<String>,
        #[arg(long)]
        task: Option<String>,
    },
    Resolve {
        #[arg(long)]
        id: String,
        #[arg(long)]
        decision: String,
    },
    List {
        #[arg(long)]
        run: Option<String>,
        #[arg(long)]
        status: Option<String>,
    },
}

#[derive(Subcommand)]
enum ScheduleCommand {
    List,
    Get {
        #[arg(long)]
        id: String,
    },
    Create {
        #[arg(long)]
        name: String,
        #[arg(long)]
        prompt: String,
        #[arg(long)]
        rrule: String,
        #[arg(long)]
        id: Option<String>,
        #[arg(long)]
        kind: Option<String>,
        #[arg(long)]
        agent: Option<String>,
        #[arg(long = "approval-policy")]
        approval_policy: Option<String>,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long)]
        cwd: Option<PathBuf>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long = "effort")]
        reasoning_effort: Option<String>,
        #[arg(long)]
        mode: Option<String>,
        #[arg(long = "target-thread")]
        target_thread_id: Option<String>,
        #[arg(long)]
        paused: bool,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Update {
        #[arg(long)]
        id: String,
        #[arg(long)]
        name: Option<String>,
        #[arg(long)]
        prompt: Option<String>,
        #[arg(long)]
        rrule: Option<String>,
        #[arg(long)]
        kind: Option<String>,
        #[arg(long)]
        agent: Option<String>,
        #[arg(long = "approval-policy")]
        approval_policy: Option<String>,
        #[arg(long = "account")]
        account_id: Option<String>,
        #[arg(long = "clear-account")]
        clear_account: bool,
        #[arg(long)]
        cwd: Option<PathBuf>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long = "clear-model")]
        clear_model: bool,
        #[arg(long = "effort")]
        reasoning_effort: Option<String>,
        #[arg(long = "clear-effort")]
        clear_effort: bool,
        #[arg(long)]
        mode: Option<String>,
        #[arg(long = "clear-mode")]
        clear_mode: bool,
        #[arg(long = "target-thread")]
        target_thread_id: Option<String>,
        #[arg(long = "clear-target-thread")]
        clear_target_thread: bool,
        #[arg(long)]
        paused: bool,
        #[arg(long)]
        enabled: bool,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Pause {
        #[arg(long)]
        id: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Resume {
        #[arg(long)]
        id: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Delete {
        #[arg(long)]
        id: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
    Run {
        #[arg(long)]
        id: String,
        #[arg(long = "operation-id")]
        operation_id: Option<String>,
    },
}

#[derive(Subcommand)]
enum McpCommand {
    /// Serve the built-in browser control MCP over stdio.
    Browser,
}

#[derive(Subcommand)]
enum BrowserCommand {
    /// List open tabs and browser state.
    Tabs,
    /// Navigate to an http(s) URL.
    Open {
        url: String,
        #[arg(long = "tab")]
        tab_id: Option<String>,
        #[arg(long = "new-tab")]
        new_tab: bool,
    },
    /// Capture accessibility snapshot with [ref=eN] handles.
    Snapshot {
        #[arg(long = "tab")]
        tab_id: Option<String>,
        #[arg(long = "interactive-only")]
        interactive_only: bool,
        #[arg(long = "max-nodes")]
        max_nodes: Option<u64>,
    },
    /// Click an element by ref or CSS selector.
    Click {
        #[arg(long = "ref")]
        ref_id: Option<String>,
        #[arg(long)]
        selector: Option<String>,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Type text into an element by ref or CSS selector.
    Type {
        #[arg(long = "ref")]
        ref_id: Option<String>,
        #[arg(long)]
        selector: Option<String>,
        #[arg(long)]
        text: String,
        #[arg(long)]
        clear: bool,
        #[arg(long)]
        submit: bool,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Press a key or shortcut (e.g. Enter, Escape, Meta+a).
    Press {
        key: String,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Scroll the active page.
    Scroll {
        #[arg(long = "dx", allow_negative_numbers = true)]
        delta_x: Option<f64>,
        #[arg(long = "dy", allow_negative_numbers = true)]
        delta_y: Option<f64>,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Select an option inside a <select> element.
    Select {
        #[arg(long = "ref")]
        ref_id: Option<String>,
        #[arg(long)]
        selector: Option<String>,
        #[arg(long)]
        value: String,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Wait for text, selector, URL substring, or delay in ms.
    Wait {
        #[arg(long)]
        text: Option<String>,
        #[arg(long)]
        selector: Option<String>,
        #[arg(long = "url-includes")]
        url_includes: Option<String>,
        #[arg(long)]
        ms: Option<u64>,
        #[arg(long = "timeout-ms")]
        timeout_ms: Option<u64>,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Capture a PNG screenshot (optionally saving to --output).
    Screenshot {
        #[arg(long = "tab")]
        tab_id: Option<String>,
        #[arg(long)]
        output: Option<PathBuf>,
    },
    /// Read recent console logs and exceptions.
    Console {
        #[arg(long = "tab")]
        tab_id: Option<String>,
        #[arg(long)]
        level: Option<String>,
        #[arg(long)]
        limit: Option<u64>,
    },
    /// Read recent network requests and HTTP errors.
    Network {
        #[arg(long = "tab")]
        tab_id: Option<String>,
        #[arg(long = "errors-only")]
        errors_only: bool,
        #[arg(long)]
        limit: Option<u64>,
    },
    /// Evaluate JavaScript in the page via CDP.
    Eval {
        expression: String,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Navigate back.
    Back {
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Reload the tab.
    Reload {
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Close a browser tab.
    CloseTab {
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
    /// Pause and ask the user to complete login/verification in the built-in browser.
    Handoff {
        #[arg(long)]
        reason: Option<String>,
        #[arg(long = "tab")]
        tab_id: Option<String>,
    },
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    if let Err(error) = run().await {
        eprintln!("prospero: {}: {}", error.public().code, error);
        std::process::exit(1);
    }
}

async fn run() -> prosperod_rs::error::Result<()> {
    let args = Arguments::parse();
    let home = prospero_home(args.home);
    let session = args
        .session
        .or_else(|| std::env::var("PROSPERO_SESSION_ID").ok())
        .filter(|value| !value.trim().is_empty());
    match args.command {
        Command::Mcp { command } => match command {
            McpCommand::Browser => run_mcp_stdio(&home, session.as_deref()).await,
        },
        Command::Browser { command } => {
            run_browser_command(&home, command, session.as_deref()).await
        }
        other => {
            let (method, params) = command_request(other, session)?;
            print(control_method(&home, method, params).await?);
            Ok(())
        }
    }
}

async fn run_browser_command(
    home: &std::path::Path,
    command: BrowserCommand,
    session: Option<&str>,
) -> prosperod_rs::error::Result<()> {
    let client = BrowserBridgeClient::from_home(home)?;
    let (action, params, output_path) = match command {
        BrowserCommand::Tabs => ("tabs", json!({}), None),
        BrowserCommand::Open {
            url,
            tab_id,
            new_tab,
        } => (
            "open",
            json!({ "url": url, "tabId": tab_id, "newTab": new_tab }),
            None,
        ),
        BrowserCommand::Snapshot {
            tab_id,
            interactive_only,
            max_nodes,
        } => (
            "snapshot",
            json!({ "tabId": tab_id, "interactiveOnly": interactive_only, "maxNodes": max_nodes }),
            None,
        ),
        BrowserCommand::Click {
            ref_id,
            selector,
            tab_id,
        } => (
            "click",
            json!({ "ref": ref_id, "selector": selector, "tabId": tab_id }),
            None,
        ),
        BrowserCommand::Type {
            ref_id,
            selector,
            text,
            clear,
            submit,
            tab_id,
        } => (
            "type",
            json!({ "ref": ref_id, "selector": selector, "text": text, "clear": clear, "submit": submit, "tabId": tab_id }),
            None,
        ),
        BrowserCommand::Press { key, tab_id } => {
            ("press", json!({ "key": key, "tabId": tab_id }), None)
        }
        BrowserCommand::Scroll {
            delta_x,
            delta_y,
            tab_id,
        } => (
            "scroll",
            json!({ "deltaX": delta_x, "deltaY": delta_y, "tabId": tab_id }),
            None,
        ),
        BrowserCommand::Select {
            ref_id,
            selector,
            value,
            tab_id,
        } => (
            "select",
            json!({ "ref": ref_id, "selector": selector, "value": value, "tabId": tab_id }),
            None,
        ),
        BrowserCommand::Wait {
            text,
            selector,
            url_includes,
            ms,
            timeout_ms,
            tab_id,
        } => (
            "wait",
            json!({ "text": text, "selector": selector, "urlIncludes": url_includes, "ms": ms, "timeoutMs": timeout_ms, "tabId": tab_id }),
            None,
        ),
        BrowserCommand::Screenshot { tab_id, output } => {
            ("screenshot", json!({ "tabId": tab_id }), output)
        }
        BrowserCommand::Console {
            tab_id,
            level,
            limit,
        } => (
            "console",
            json!({ "tabId": tab_id, "level": level, "limit": limit }),
            None,
        ),
        BrowserCommand::Network {
            tab_id,
            errors_only,
            limit,
        } => (
            "network",
            json!({ "tabId": tab_id, "errorsOnly": errors_only, "limit": limit }),
            None,
        ),
        BrowserCommand::Eval { expression, tab_id } => (
            "eval",
            json!({ "expression": expression, "tabId": tab_id }),
            None,
        ),
        BrowserCommand::Back { tab_id } => ("back", json!({ "tabId": tab_id }), None),
        BrowserCommand::Reload { tab_id } => ("reload", json!({ "tabId": tab_id }), None),
        BrowserCommand::CloseTab { tab_id } => ("close_tab", json!({ "tabId": tab_id }), None),
        BrowserCommand::Handoff { reason, tab_id } => (
            "handoff",
            json!({ "reason": reason, "tabId": tab_id }),
            None,
        ),
    };

    let mut result = client.action(action, params, session).await?;
    if let Some(output) = output_path
        && let Some(b64) = result
            .get("dataBase64")
            .and_then(Value::as_str)
            .map(str::to_owned)
    {
        let bytes = base64::engine::general_purpose::STANDARD
            .decode(b64.as_bytes())
            .map_err(|err| prosperod_rs::error::Error::Invalid(format!("截图解码失败: {err}")))?;
        if let Some(parent) = output.parent()
            && !parent.as_os_str().is_empty()
        {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(&output, bytes)?;
        if let Some(obj) = result.as_object_mut() {
            obj.remove("dataBase64");
            obj.insert("savedTo".into(), json!(output.to_string_lossy()));
        }
    }
    print(result);
    Ok(())
}

fn command_request(
    command: Command,
    session: Option<String>,
) -> prosperod_rs::error::Result<(&'static str, Value)> {
    let request = match command {
        Command::Operation { id, wait, timeout } => (
            "operation.get",
            json!({"operationId": id, "wait": wait, "timeout": timeout}),
        ),
        Command::Run { command } => match command {
            RunCommand::Create {
                objective,
                operation_id,
            } => (
                "run.create",
                json!({"objective": require_text(objective, "--objective")?, "coordinatorSessionId": session, "operationId": operation_id}),
            ),
            RunCommand::List => ("run.list", json!({})),
            RunCommand::Complete {
                id,
                allow_failed_tasks,
                operation_id,
            } => (
                "run.complete",
                json!({"runId": id, "allowFailedTasks": allow_failed_tasks, "actorSessionId": session, "operationId": operation_id}),
            ),
            RunCommand::Abandon { id, operation_id } => (
                "run.abandon",
                json!({"runId": id, "actorSessionId": session, "operationId": operation_id}),
            ),
            RunCommand::Delete {
                id,
                force,
                operation_id,
            } => (
                "run.delete",
                json!({"runId": id, "force": force, "actorSessionId": session, "operationId": operation_id}),
            ),
        },
        Command::Task { command } => match command {
            TaskCommand::Create {
                run,
                title,
                spec,
                skill,
                dep,
                parent,
                operation_id,
            } => (
                "task.create",
                json!({"runId": run, "title": title, "spec": spec, "skills": skill, "deps": dep, "parentId": parent, "actorSessionId": session, "operationId": operation_id}),
            ),
            TaskCommand::List { run } => ("task.list", json!({"runId": run})),
            TaskCommand::Get { id } => ("task.get", json!({"taskId": id})),
            TaskCommand::Done {
                id,
                body,
                operation_id,
            } => (
                "task.done",
                json!({"taskId": id, "body": require_text(body, "--body")?, "actorSessionId": session, "operationId": operation_id}),
            ),
            TaskCommand::Fail {
                id,
                body,
                operation_id,
            } => (
                "task.fail",
                json!({"taskId": id, "body": require_text(body, "--body")?, "actorSessionId": session, "operationId": operation_id}),
            ),
            TaskCommand::Retry { id, operation_id } => (
                "task.retry",
                json!({"taskId": id, "actorSessionId": session, "operationId": operation_id}),
            ),
            TaskCommand::Cancel {
                id,
                reason,
                operation_id,
            } => (
                "task.cancel",
                json!({"taskId": id, "reason": reason, "actorSessionId": session, "operationId": operation_id}),
            ),
        },
        Command::Worker { command } => match command {
            WorkerCommand::Start {
                task,
                agent,
                worktree,
                cwd,
                kind,
                approval_policy,
                skill,
                account_id,
                operation_id,
                queued,
            } => (
                "worker.start",
                json!({"taskId": task, "agent": agent, "worktree": worktree, "cwd": absolute(cwd)?, "kind": kind, "approvalPolicy": approval_policy, "skills": skill, "accountId": account_id, "operationId": operation_id, "actorSessionId": session, "queued": queued}),
            ),
            WorkerCommand::Stop {
                task,
                reason,
                final_status,
                operation_id,
            } => (
                "worker.stop",
                json!({"taskId": task, "reason": reason, "finalStatus": final_status, "operationId": operation_id, "actorSessionId": session}),
            ),
        },
        Command::Child { command } => match command {
            ChildCommand::Sources | ChildCommand::Workspaces => {
                ("cross_model.child.sources", json!({}))
            }
            ChildCommand::List {
                parent,
                status,
                pending_result,
            } => (
                "cross_model.child.list",
                json!({"parentSessionId": parent.or(session), "status": status, "pendingResult": pending_result}),
            ),
            ChildCommand::Get { parent, child } => (
                "cross_model.child.get",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child}),
            ),
            ChildCommand::Logs {
                parent,
                child,
                limit,
            } => (
                "cross_model.child.logs",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child, "limit": limit}),
            ),
            ChildCommand::Result { parent, child } => (
                "cross_model.child.result",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child}),
            ),
            ChildCommand::Start {
                parent,
                source,
                route,
                revision,
                agent,
                workspace,
                account_id,
                model,
                effort,
                task,
                title,
            } => {
                let parent = parent.or(session).ok_or_else(|| {
                    prosperod_rs::error::Error::Invalid(
                        "缺少 --parent（或 PROSPERO_SESSION_ID）".into(),
                    )
                })?;
                if !matches!(
                    agent.as_str(),
                    "codex" | "claude" | "opencode" | "pi" | "deepseek" | "agy"
                ) {
                    return Err(prosperod_rs::error::Error::Invalid(
                        "--agent 仅支持 codex、claude、opencode、pi、deepseek 或 agy".into(),
                    ));
                }
                if source.is_some()
                    && !matches!(source.as_deref(), Some("subscription" | "native"))
                    && revision.unwrap_or(0) < 1
                {
                    return Err(prosperod_rs::error::Error::Invalid(
                        "--revision 必须为正整数".into(),
                    ));
                }
                let workspace = match workspace {
                    Some(path) => Some(absolute(path)?),
                    None => None,
                };
                (
                    "cross_model.child.start",
                    json!({
                        "parentSessionId": parent,
                        "sourceId": source,
                        "routeId": route,
                        "revision": revision.unwrap_or(0),
                        "agent": agent,
                        "workspace": workspace,
                        "accountId": account_id,
                        "model": model,
                        "effort": effort,
                        "task": require_text(task, "--task")?,
                        "title": title,
                    }),
                )
            }
            ChildCommand::FollowUp {
                parent,
                child,
                task,
            } => {
                let parent = parent.or(session).ok_or_else(|| {
                    prosperod_rs::error::Error::Invalid(
                        "缺少 --parent（或 PROSPERO_SESSION_ID）".into(),
                    )
                })?;
                (
                    "cross_model.child.follow_up",
                    json!({"parentSessionId": parent, "childSessionId": child, "task": require_text(task, "--task")?}),
                )
            }
            ChildCommand::Message {
                parent,
                child,
                text,
            } => (
                "cross_model.child.message",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child, "text": require_text(text, "--text")?}),
            ),
            ChildCommand::Cancel {
                parent,
                child,
                reason,
            } => (
                "cross_model.child.cancel",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child, "reason": reason}),
            ),
            ChildCommand::Redeliver { parent, child } => (
                "cross_model.child.redeliver",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child}),
            ),
            ChildCommand::Ack { parent, child } => (
                "cross_model.child.ack",
                json!({"parentSessionId": child_parent(parent, session)?, "childSessionId": child}),
            ),
            ChildCommand::Check {
                parent,
                after_seconds,
            } => {
                let parent = parent.or(session).ok_or_else(|| {
                    prosperod_rs::error::Error::Invalid(
                        "缺少 --parent（或 PROSPERO_SESSION_ID）".into(),
                    )
                })?;
                if !(1..=7 * 24 * 60 * 60).contains(&after_seconds) {
                    return Err(prosperod_rs::error::Error::Invalid(
                        "--after 必须在 1 秒到 7 天之间".into(),
                    ));
                }
                (
                    "cross_model.child.check",
                    json!({"parentSessionId": parent, "delaySeconds": after_seconds}),
                )
            }
        },
        Command::Worktree { command } => match command {
            WorktreeCommand::List { run } => (
                "worktree.list",
                json!({"runId": run, "actorSessionId": session}),
            ),
            WorktreeCommand::Inspect { id, target } => (
                "worktree.inspect",
                json!({"assetId": id, "targetRef": target, "actorSessionId": session}),
            ),
            WorktreeCommand::Cleanup {
                id,
                target,
                delete_branch,
                confirm,
                operation_id,
            } => (
                "worktree.cleanup",
                json!({"assetId": id, "targetRef": target, "deleteBranch": delete_branch, "confirm": confirm, "operationId": operation_id, "actorSessionId": session}),
            ),
        },
        Command::Send {
            run,
            to,
            subject,
            body,
            kind,
            thread,
            task,
        } => (
            "mail.send",
            json!({"runId": run, "from": sender(session)?, "to": to, "type": kind, "subject": subject, "body": body, "threadId": thread, "taskId": task}),
        ),
        Command::Check {
            run,
            recipient,
            wait,
        } => {
            let recipient = match recipient {
                Some(recipient) => recipient,
                None => sender(session)?,
            };
            (
                "mail.check",
                json!({"runId": run, "recipient": recipient, "wait": wait}),
            )
        }
        Command::Ask {
            run,
            to,
            subject,
            body,
            task,
            wait,
        } => (
            "mail.ask",
            json!({"runId": run, "from": sender(session)?, "to": to, "subject": subject, "body": body, "taskId": task, "wait": wait}),
        ),
        Command::Reply {
            run,
            to,
            thread,
            subject,
            body,
            task,
        } => (
            "mail.reply",
            json!({"runId": run, "from": sender(session)?, "to": to, "threadId": thread, "subject": subject, "body": body, "taskId": task}),
        ),
        Command::Gate { command } => match command {
            GateCommand::Create {
                run,
                question,
                options,
                task,
            } => (
                "gate.create",
                json!({"runId": run, "question": question, "options": options, "taskId": task, "actorSessionId": session}),
            ),
            GateCommand::Resolve { id, decision } => (
                "gate.resolve",
                json!({"gateId": id, "decision": decision, "actorSessionId": session}),
            ),
            GateCommand::List { run, status } => {
                ("gate.list", json!({"runId": run, "status": status}))
            }
        },
        Command::Schedule { command } => schedule_request(command, session)?,
        Command::Browser { .. } | Command::Mcp { .. } => {
            return Err(prosperod_rs::error::Error::Invalid(
                "browser/mcp command must be dispatched in run()".into(),
            ));
        }
        Command::Bot { command } => match command {
            BotCommand::List => ("bot.list", json!({})),
            BotCommand::Dispatch {
                bot,
                task,
                thread,
                title,
            } => (
                "bot.dispatch",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "task": require_text(task, "--task")?,
                    "threadId": thread,
                    "title": title,
                }),
            ),
            BotCommand::TaskList { bot } => (
                "bot.task.list",
                json!({ "botId": require_text(bot, "--bot")? }),
            ),
            BotCommand::TaskCreate {
                bot,
                name,
                prompt,
                kind,
                rrule,
                run_at,
                delivery,
                feishu_chat,
            } => (
                "bot.task.create",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "name": require_text(name, "--name")?,
                    "prompt": require_text(prompt, "--prompt")?,
                    "kind": kind,
                    "rrule": rrule,
                    "runAt": run_at,
                    "delivery": delivery,
                    "notifyFeishuChatId": feishu_chat,
                }),
            ),
            BotCommand::TaskPause { bot, task } => (
                "bot.task.pause",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "taskId": require_text(task, "--task")?,
                }),
            ),
            BotCommand::TaskResume { bot, task } => (
                "bot.task.resume",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "taskId": require_text(task, "--task")?,
                }),
            ),
            BotCommand::TaskDelete { bot, task } => (
                "bot.task.delete",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "taskId": require_text(task, "--task")?,
                }),
            ),
            BotCommand::TaskRun { bot, task } => (
                "bot.task.run",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "taskId": require_text(task, "--task")?,
                }),
            ),
            BotCommand::MemoryList { bot } => (
                "bot.memory.list",
                json!({ "botId": require_text(bot, "--bot")? }),
            ),
            BotCommand::MemoryAdd {
                bot,
                category,
                content,
                pinned,
            } => (
                "bot.memory.add",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "category": category,
                    "content": require_text(content, "--content")?,
                    "pinned": pinned,
                }),
            ),
            BotCommand::MemoryDelete { bot, item } => (
                "bot.memory.delete",
                json!({
                    "botId": require_text(bot, "--bot")?,
                    "itemId": require_text(item, "--item")?,
                }),
            ),
        },
        Command::Swarm { command } => swarm_request(command)?,
        Command::Status { run, all, json } => {
            let mut params = serde_json::Map::new();
            if let Some(run) = run {
                params.insert("runId".into(), json!(run));
            }
            if all {
                params.insert("all".into(), json!(true));
            }
            if json {
                params.insert("json".into(), json!(true));
            }
            params.insert(
                "actorSessionId".into(),
                session.map(Value::String).unwrap_or(Value::Null),
            );
            ("orchestration.snapshot", Value::Object(params))
        }
    };
    Ok(request)
}

fn schedule_request(
    command: ScheduleCommand,
    session: Option<String>,
) -> prosperod_rs::error::Result<(&'static str, Value)> {
    Ok(match command {
        ScheduleCommand::List => ("schedule.list", json!({})),
        ScheduleCommand::Get { id } => ("schedule.get", json!({"id": id})),
        ScheduleCommand::Create {
            name,
            prompt,
            rrule,
            id,
            kind,
            agent,
            approval_policy,
            account_id,
            cwd,
            model,
            reasoning_effort,
            mode,
            target_thread_id,
            paused,
            operation_id,
        } => (
            "schedule.create",
            json!({
            "id": id,
            "kind": kind,
            "name": name,
            "prompt": prompt,
            "rrule": rrule,
            "status": paused.then_some("PAUSED"),
            "agent": agent,
            "approvalPolicy": approval_policy,
            "accountId": account_id,
            "cwd": optional_absolute(cwd)?,
            "model": model,
            "reasoningEffort": reasoning_effort,
            "mode": mode,
            "targetThreadId": target_thread_id,
            "actorSessionId": session,
            "operationId": operation_id,
            }),
        ),
        ScheduleCommand::Update {
            id,
            name,
            prompt,
            rrule,
            kind,
            agent,
            approval_policy,
            account_id,
            clear_account,
            cwd,
            model,
            clear_model,
            reasoning_effort,
            clear_effort,
            mode,
            clear_mode,
            target_thread_id,
            clear_target_thread,
            paused,
            enabled,
            operation_id,
        } => {
            if paused && enabled {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--paused 与 --enabled 不能同时使用".into(),
                ));
            }
            let mut body = serde_json::Map::new();
            body.insert("id".into(), json!(id));
            put(&mut body, "name", name);
            put(&mut body, "prompt", prompt);
            put(&mut body, "rrule", rrule);
            put(&mut body, "kind", kind);
            put(&mut body, "agent", agent);
            put(&mut body, "approvalPolicy", approval_policy);
            put_clearable(&mut body, "accountId", account_id, clear_account);
            put(&mut body, "cwd", optional_absolute(cwd)?);
            put_clearable(&mut body, "model", model, clear_model);
            put_clearable(&mut body, "reasoningEffort", reasoning_effort, clear_effort);
            put_clearable(&mut body, "mode", mode, clear_mode);
            put_clearable(
                &mut body,
                "targetThreadId",
                target_thread_id,
                clear_target_thread,
            );
            if paused {
                body.insert("status".into(), json!("PAUSED"));
            } else if enabled {
                body.insert("status".into(), json!("ENABLED"));
            }
            put(&mut body, "actorSessionId", session);
            put(&mut body, "operationId", operation_id);
            ("schedule.update", Value::Object(body))
        }
        ScheduleCommand::Pause { id, operation_id } => (
            "schedule.pause",
            json!({"id": id, "operationId": operation_id}),
        ),
        ScheduleCommand::Resume { id, operation_id } => (
            "schedule.resume",
            json!({"id": id, "operationId": operation_id}),
        ),
        ScheduleCommand::Delete { id, operation_id } => (
            "schedule.delete",
            json!({"id": id, "operationId": operation_id}),
        ),
        ScheduleCommand::Run { id, operation_id } => (
            "schedule.run",
            json!({"id": id, "operationId": operation_id}),
        ),
    })
}

fn child_parent(
    parent: Option<String>,
    session: Option<String>,
) -> prosperod_rs::error::Result<String> {
    parent.or(session).ok_or_else(|| {
        prosperod_rs::error::Error::Invalid("缺少 --parent（或 PROSPERO_SESSION_ID）".into())
    })
}

fn sender(session: Option<String>) -> prosperod_rs::error::Result<String> {
    session.ok_or_else(|| {
        prosperod_rs::error::Error::Invalid("缺少 --session（或 PROSPERO_SESSION_ID）".into())
    })
}

fn require_text(value: String, name: &str) -> prosperod_rs::error::Result<String> {
    if value.trim().is_empty() {
        return Err(prosperod_rs::error::Error::Invalid(format!("缺少 {name}")));
    }
    Ok(value)
}

fn absolute(path: PathBuf) -> prosperod_rs::error::Result<String> {
    let path = if path.is_absolute() {
        path
    } else {
        std::env::current_dir()?.join(path)
    };
    Ok(path.to_string_lossy().into_owned())
}

fn optional_absolute(path: Option<PathBuf>) -> prosperod_rs::error::Result<Option<String>> {
    path.map(absolute).transpose()
}

fn put(map: &mut serde_json::Map<String, Value>, key: &str, value: Option<String>) {
    if let Some(value) = value {
        map.insert(key.into(), json!(value));
    }
}

fn put_clearable(
    map: &mut serde_json::Map<String, Value>,
    key: &str,
    value: Option<String>,
    clear: bool,
) {
    if clear {
        map.insert(key.into(), Value::Null);
    } else {
        put(map, key, value);
    }
}

fn print(value: Value) {
    println!(
        "{}",
        serde_json::to_string_pretty(&value).unwrap_or_default()
    );
}

fn swarm_request(command: SwarmCommand) -> prosperod_rs::error::Result<(&'static str, Value)> {
    Ok(match command {
        SwarmCommand::List => ("swarm.list", json!({})),
        SwarmCommand::Get { swarm, since } => {
            ("swarm.get", json!({ "swarmId": swarm, "sinceSeq": since }))
        }
        SwarmCommand::Create {
            title,
            goal,
            workspace,
            agent,
            account_id,
            model,
            effort,
            source,
            route,
            revision,
            initial_prompt,
            mode,
            origin,
            no_monitor,
            no_bootstrap,
            max_concurrency,
            max_intents,
            explore_agent,
            explore_model,
            explore_effort,
            hint,
        } => {
            if let Some(m) = mode.as_deref()
                && !matches!(m, "collaborative" | "blackboard")
            {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--mode 仅支持 collaborative 或 blackboard".into(),
                ));
            }
            let has_bb_config = no_bootstrap
                || max_concurrency.is_some()
                || max_intents.is_some()
                || explore_agent.is_some()
                || explore_model.is_some()
                || explore_effort.is_some();
            let bb_config = has_bb_config.then(|| {
                let mut map = serde_json::Map::new();
                map.insert("bootstrapEnabled".into(), json!(!no_bootstrap));
                if let Some(v) = max_concurrency {
                    map.insert("maxConcurrency".into(), json!(v));
                }
                if let Some(v) = max_intents {
                    map.insert("maxIntentsPerReason".into(), json!(v));
                }
                put(&mut map, "exploreAgent", explore_agent);
                put(&mut map, "exploreModel", explore_model);
                put(&mut map, "exploreEffort", explore_effort);
                Value::Object(map)
            });
            (
                "swarm.create",
                json!({
                    "title": title,
                    "goal": require_text(goal, "--goal")?,
                    "workspace": absolute(workspace)?,
                    "agent": require_text(agent, "--agent")?,
                    "accountId": account_id,
                    "model": model,
                    "effort": effort,
                    "sourceId": source,
                    "routeId": route,
                    "revision": revision,
                    "initialPrompt": initial_prompt,
                    "mode": mode,
                    "origin": origin,
                    "monitorEnabled": (!no_monitor).then_some(true).or(Some(false)),
                    "blackboardConfig": bb_config,
                    "initialHints": (!hint.is_empty()).then_some(hint),
                }),
            )
        }
        SwarmCommand::Title { swarm, title } => (
            "swarm.title",
            json!({
                "swarmId": swarm,
                "title": require_text(title, "--title")?,
            }),
        ),
        SwarmCommand::Overview {
            swarm,
            json: raw_json,
            file,
            goal_title,
            goal_line,
            task,
            thread,
        } => {
            if raw_json.is_some() && file.is_some() {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--json 与 --file 不能同时使用".into(),
                ));
            }
            if raw_json.is_none()
                && file.is_none()
                && goal_title.is_none()
                && goal_line.is_none()
                && task.is_empty()
                && thread.is_empty()
            {
                return Err(prosperod_rs::error::Error::Invalid(
                    "请至少提供 --json、--file、--goal-title、--goal-line、--task 或 --thread"
                        .into(),
                ));
            }
            let mut overview = if let Some(path) = file {
                let contents = std::fs::read_to_string(&path).map_err(|error| {
                    prosperod_rs::error::Error::Invalid(format!(
                        "无法读取 overview 文件 {}：{error}",
                        path.display()
                    ))
                })?;
                serde_json::from_str::<Value>(&contents)?
            } else if let Some(raw) = raw_json {
                serde_json::from_str::<Value>(&raw)?
            } else {
                json!({
                    "goalTitle": "",
                    "goalLine": "",
                    "tasks": {},
                    "threads": [],
                })
            };
            let Some(obj) = overview.as_object_mut() else {
                return Err(prosperod_rs::error::Error::Invalid(
                    "overview 必须为 JSON 对象".into(),
                ));
            };
            if !obj.contains_key("goalTitle") {
                obj.insert("goalTitle".into(), json!(""));
            }
            if !obj.contains_key("goalLine") {
                obj.insert("goalLine".into(), json!(""));
            }
            if !obj.contains_key("tasks") {
                obj.insert("tasks".into(), json!({}));
            }
            if !obj.contains_key("threads") {
                obj.insert("threads".into(), json!([]));
            }
            if let Some(title) = goal_title {
                obj.insert("goalTitle".into(), json!(title));
            }
            if let Some(line) = goal_line {
                obj.insert("goalLine".into(), json!(line));
            }
            if !task.is_empty() {
                let tasks_map = obj
                    .entry("tasks")
                    .or_insert_with(|| json!({}))
                    .as_object_mut()
                    .ok_or_else(|| {
                        prosperod_rs::error::Error::Invalid("overview.tasks 必须为对象".into())
                    })?;
                for entry in task {
                    let Some((k, v)) = entry.split_once('=') else {
                        return Err(prosperod_rs::error::Error::Invalid(
                            "--task 格式应为 KEY=DESCRIPTION".into(),
                        ));
                    };
                    let key = k.trim();
                    if key.is_empty() {
                        return Err(prosperod_rs::error::Error::Invalid(
                            "--task key 不能为空".into(),
                        ));
                    }
                    tasks_map.insert(key.to_owned(), json!(v.trim()));
                }
            }
            if !thread.is_empty() {
                let threads_arr = obj
                    .entry("threads")
                    .or_insert_with(|| json!([]))
                    .as_array_mut()
                    .ok_or_else(|| {
                        prosperod_rs::error::Error::Invalid("overview.threads 必须为数组".into())
                    })?;
                for entry in thread {
                    threads_arr.push(parse_swarm_thread_arg(&entry)?);
                }
            }
            (
                "swarm.overview_set",
                json!({
                    "swarmId": swarm,
                    "overview": overview,
                }),
            )
        }
        SwarmCommand::Add {
            swarm,
            name,
            brief,
            agent,
            account_id,
            model,
            effort,
            source,
            route,
            revision,
            workspace,
            fork,
            n,
            task,
            channel,
            added_by,
        } => {
            if let Some(ws) = workspace.as_deref()
                && !matches!(ws, "inherit" | "share" | "branch")
            {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--workspace 仅支持 inherit、share 或 branch".into(),
                ));
            }
            if n == Some(0) {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--n 必须为正整数".into(),
                ));
            }
            (
                "swarm.add",
                json!({
                    "swarmId": swarm,
                    "name": require_text(name, "--name")?,
                    "brief": require_text(brief, "--brief")?,
                    "agent": agent,
                    "accountId": account_id,
                    "model": model,
                    "effort": effort,
                    "sourceId": source,
                    "routeId": route,
                    "revision": revision,
                    "workspace": workspace,
                    "fork": fork,
                    "n": n,
                    "tasks": task,
                    "channels": channel,
                    "addedBy": added_by,
                }),
            )
        }
        SwarmCommand::Post {
            swarm,
            channel,
            author,
            text,
        } => (
            "swarm.post",
            json!({
                "swarmId": swarm,
                "channel": channel,
                "author": author,
                "text": require_text(text, "--text")?,
            }),
        ),
        SwarmCommand::Read {
            swarm,
            channel,
            since,
            limit,
            seqs,
            status,
        } => (
            "swarm.read",
            json!({
                "swarmId": swarm,
                "channel": channel,
                "sinceSeq": since,
                "limit": limit,
                "seqs": (!seqs.is_empty()).then_some(seqs),
                "status": status.then_some(true),
            }),
        ),
        SwarmCommand::Wait {
            swarm,
            member,
            since,
            mentions_only,
        } => (
            "swarm.wait",
            json!({
                "swarmId": swarm,
                "member": member,
                "sinceSeq": since,
                "mentionsOnly": mentions_only,
            }),
        ),
        SwarmCommand::MonitorCheck { swarm, force_post } => (
            "swarm.check_stall",
            json!({
                "swarmId": swarm,
                "forcePost": force_post.then_some(true),
            }),
        ),
        SwarmCommand::Graph { swarm } => ("swarm.blackboard_graph", json!({ "swarmId": swarm })),
        SwarmCommand::Hint {
            swarm,
            content,
            creator,
        } => (
            "swarm.blackboard_hint",
            json!({
                "swarmId": swarm,
                "content": require_text(content, "--content")?,
                "creator": creator,
            }),
        ),
        SwarmCommand::Fact {
            swarm,
            description,
            creator,
        } => (
            "swarm.blackboard_fact",
            json!({
                "swarmId": swarm,
                "description": require_text(description, "--description")?,
                "creator": creator,
            }),
        ),
        SwarmCommand::Intent {
            swarm,
            from,
            description,
            creator,
        } => (
            "swarm.blackboard_intent",
            json!({
                "swarmId": swarm,
                "fromFacts": from,
                "description": require_text(description, "--description")?,
                "creator": creator,
            }),
        ),
        SwarmCommand::Conclude {
            swarm,
            intent_id,
            description,
            creator,
            force_prompt,
        } => (
            "swarm.blackboard_conclude",
            json!({
                "swarmId": swarm,
                "intentId": require_text(intent_id, "--intent")?,
                "description": description,
                "creator": creator,
                "forcePrompt": force_prompt.then_some(true),
            }),
        ),
        SwarmCommand::Abandon {
            swarm,
            intent_id,
            reason,
        } => (
            "swarm.blackboard_abandon",
            json!({
                "swarmId": swarm,
                "intentId": require_text(intent_id, "--intent")?,
                "reason": reason,
            }),
        ),
        SwarmCommand::Complete {
            swarm,
            from,
            description,
            creator,
        } => (
            "swarm.blackboard_complete",
            json!({
                "swarmId": swarm,
                "fromFacts": from,
                "description": require_text(description, "--description")?,
                "creator": creator,
            }),
        ),
        SwarmCommand::Blackboard {
            swarm,
            op,
            max_concurrency,
            max_intents,
            explore_agent,
            explore_model,
            explore_effort,
            bootstrap,
        } => {
            let op = require_text(op, "--op")?;
            if !matches!(
                op.as_str(),
                "pause" | "resume" | "trigger_reason" | "update_config"
            ) {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--op 仅支持 pause、resume、trigger_reason 或 update_config".into(),
                ));
            }
            let has_config = bootstrap.is_some()
                || max_concurrency.is_some()
                || max_intents.is_some()
                || explore_agent.is_some()
                || explore_model.is_some()
                || explore_effort.is_some();
            let config = has_config.then(|| {
                let mut map = serde_json::Map::new();
                if let Some(v) = bootstrap {
                    map.insert("bootstrapEnabled".into(), json!(v));
                }
                if let Some(v) = max_concurrency {
                    map.insert("maxConcurrency".into(), json!(v));
                }
                if let Some(v) = max_intents {
                    map.insert("maxIntentsPerReason".into(), json!(v));
                }
                put(&mut map, "exploreAgent", explore_agent);
                put(&mut map, "exploreModel", explore_model);
                put(&mut map, "exploreEffort", explore_effort);
                Value::Object(map)
            });
            (
                "swarm.blackboard_control",
                json!({
                    "swarmId": swarm,
                    "op": op,
                    "config": config,
                }),
            )
        }
        SwarmCommand::Status { swarm } => ("swarm.status", json!({ "swarmId": swarm })),
        SwarmCommand::Models { workspace } => (
            "swarm.models",
            json!({ "workspace": optional_absolute(workspace)? }),
        ),
        SwarmCommand::Model {
            swarm,
            name,
            model,
            effort,
            agent,
            account_id,
            reason,
            force,
        } => (
            "swarm.model",
            json!({
                "swarmId": swarm,
                "name": require_text(name, "--name")?,
                "model": require_text(model, "--model")?,
                "effort": effort,
                "agent": agent,
                "accountId": account_id,
                "reason": reason,
                "force": force.then_some(true),
            }),
        ),
        SwarmCommand::Kill {
            swarm,
            name,
            force_cleanup,
        } => (
            "swarm.kill",
            json!({
                "swarmId": swarm,
                "name": require_text(name, "--name")?,
                "forceCleanupWorktree": force_cleanup,
            }),
        ),
        SwarmCommand::Channel {
            swarm,
            op,
            channel,
            topic,
            name,
        } => {
            let op = require_text(op, "--op")?;
            if !matches!(
                op.as_str(),
                "create" | "list" | "subscribe" | "unsubscribe" | "archive"
            ) {
                return Err(prosperod_rs::error::Error::Invalid(
                    "--op 仅支持 create、list、subscribe、unsubscribe 或 archive".into(),
                ));
            }
            (
                "swarm.channel",
                json!({
                    "swarmId": swarm,
                    "op": op,
                    "channel": channel,
                    "topic": topic,
                    "name": name,
                }),
            )
        }
        SwarmCommand::Archive { swarm } => ("swarm.archive", json!({ "swarmId": swarm })),
        SwarmCommand::Delete { swarm } => ("swarm.delete", json!({ "swarmId": swarm })),
    })
}

fn parse_swarm_thread_arg(raw: &str) -> prosperod_rs::error::Result<Value> {
    let trimmed = raw.trim();
    if trimmed.starts_with('{') {
        let mut parsed = serde_json::from_str::<Value>(trimmed)?;
        let Some(obj) = parsed.as_object_mut() else {
            return Err(prosperod_rs::error::Error::Invalid(
                "--thread JSON 必须为对象".into(),
            ));
        };
        if !obj.contains_key("tasks") {
            obj.insert("tasks".into(), json!([]));
        }
        if !obj.contains_key("goal") {
            obj.insert("goal".into(), json!(""));
        }
        return Ok(parsed);
    }
    let parts: Vec<&str> = trimmed.split('|').collect();
    if parts.len() < 3 || parts.len() > 4 {
        return Err(prosperod_rs::error::Error::Invalid(
            "--thread 格式应为 JSON 或 id|title|goal[|t1,t2]".into(),
        ));
    }
    let id = parts[0].trim();
    let title = parts[1].trim();
    let goal = parts[2].trim();
    if id.is_empty() || title.is_empty() {
        return Err(prosperod_rs::error::Error::Invalid(
            "--thread id 与 title 不能为空".into(),
        ));
    }
    let tasks = parts
        .get(3)
        .map(|s| {
            s.split(',')
                .map(str::trim)
                .filter(|t| !t.is_empty())
                .map(str::to_owned)
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    Ok(json!({
        "id": id,
        "title": title,
        "goal": goal,
        "tasks": tasks,
    }))
}

#[cfg(test)]
mod swarm_cli_tests {
    use super::*;

    #[test]
    fn parses_all_swarm_subcommands_into_expected_requests() {
        let parsed = Arguments::try_parse_from([
            "prospero",
            "swarm",
            "add",
            "--swarm",
            "swm_1",
            "--name",
            "worker",
            "--brief",
            "Build module",
            "--agent",
            "codex",
            "--account",
            "acct-1",
            "--model",
            "gpt-5.4",
            "--effort",
            "high",
            "--workspace",
            "share",
            "--fork",
            "coordinator",
            "--n",
            "2",
            "--task",
            "slice-1",
            "--task",
            "slice-2",
            "--channel",
            "main",
            "--channel",
            "backend",
        ])
        .unwrap();
        let (method, params) = command_request(parsed.command, None).unwrap();
        assert_eq!(method, "swarm.add");
        assert_eq!(params["swarmId"], "swm_1");
        assert_eq!(params["name"], "worker");
        assert_eq!(params["workspace"], "share");
        assert_eq!(params["fork"], "coordinator");
        assert_eq!(params["n"], 2);
        assert_eq!(params["tasks"], json!(["slice-1", "slice-2"]));
        assert_eq!(params["channels"], json!(["main", "backend"]));

        // Minimal post without --swarm or --author (relying on env defaults in control_cli)
        let post = Arguments::try_parse_from([
            "prospero",
            "swarm",
            "post",
            "--text",
            "@verifier check #4",
            "--channel",
            "main",
        ])
        .unwrap();
        let (method, params) = command_request(post.command, None).unwrap();
        assert_eq!(method, "swarm.post");
        assert!(params["swarmId"].is_null());
        assert!(params["author"].is_null());
        assert_eq!(params["channel"], "main");
        assert_eq!(params["text"], "@verifier check #4");

        // Overview with structured flags
        let overview = Arguments::try_parse_from([
            "prospero",
            "swarm",
            "overview",
            "--goal-title",
            "Swarm Mode",
            "--goal-line",
            "Ship Prospero Swarm",
            "--task",
            "cli=Build CLI",
            "--thread",
            "t1|CLI|Implement subcommands|prospero.rs,control_cli.rs",
        ])
        .unwrap();
        let (method, params) = command_request(overview.command, None).unwrap();
        assert_eq!(method, "swarm.overview_set");
        assert_eq!(params["overview"]["goalTitle"], "Swarm Mode");
        assert_eq!(params["overview"]["tasks"]["cli"], "Build CLI");
        assert_eq!(
            params["overview"]["threads"][0],
            json!({
                "id": "t1",
                "title": "CLI",
                "goal": "Implement subcommands",
                "tasks": ["prospero.rs", "control_cli.rs"],
            })
        );

        // Kill with --force-cleanup
        let kill = Arguments::try_parse_from([
            "prospero",
            "swarm",
            "kill",
            "--name",
            "worker-1",
            "--force-cleanup",
        ])
        .unwrap();
        let (method, params) = command_request(kill.command, None).unwrap();
        assert_eq!(method, "swarm.kill");
        assert_eq!(params["name"], "worker-1");
        assert_eq!(params["forceCleanupWorktree"], true);

        // Channel, read, model, status, models, archive, delete, get, list, title, create
        for argv in [
            vec!["prospero", "swarm", "list"],
            vec!["prospero", "swarm", "get", "--since", "4"],
            vec![
                "prospero",
                "swarm",
                "create",
                "--title",
                "S1",
                "--goal",
                "G1",
                "--workspace",
                ".",
            ],
            vec!["prospero", "swarm", "title", "--title", "S2"],
            vec![
                "prospero",
                "swarm",
                "read",
                "--channel",
                "main",
                "--since",
                "2",
                "--limit",
                "10",
            ],
            vec!["prospero", "swarm", "status"],
            vec!["prospero", "swarm", "models"],
            vec![
                "prospero",
                "swarm",
                "model",
                "--name",
                "w1",
                "--model",
                "claude-opus-4-6",
                "--effort",
                "max",
                "--reason",
                "quota",
            ],
            vec![
                "prospero",
                "swarm",
                "channel",
                "--op",
                "create",
                "--channel",
                "ops",
                "--topic",
                "Ops",
            ],
            vec!["prospero", "swarm", "archive"],
            vec!["prospero", "swarm", "delete"],
        ] {
            let parsed = Arguments::try_parse_from(argv).unwrap();
            assert!(command_request(parsed.command, None).is_ok());
        }
    }
}
