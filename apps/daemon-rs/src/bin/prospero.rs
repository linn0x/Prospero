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
        #[arg(long = "dx")]
        delta_x: Option<f64>,
        #[arg(long = "dy")]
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
