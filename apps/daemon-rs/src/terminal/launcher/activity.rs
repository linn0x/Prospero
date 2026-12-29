//! Observe the native session without touching CLI config, its transcript or its PTY.
use super::*;
use std::io::Write;
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum Phase {
    Working,
    Waiting,
    Finished,
}

#[derive(Default)]
struct Last {
    phase: Option<Phase>,
    issued: u64,
}

enum Source {
    Codex,
    AgySubmission,
    Claude { issued: u64, resume: bool },
}

pub(super) struct Activity {
    path: PathBuf,
    last: Mutex<Last>,
}

impl Activity {
    pub(super) fn new(binding: &Path) -> Arc<Self> {
        Arc::new(Self {
            path: binding.with_extension("activity"),
            last: Mutex::default(),
        })
    }

    pub(super) fn clear(&self) {
        if let Ok(mut last) = self.last.lock()
            && std::mem::take(&mut *last).phase.is_some()
        {
            let _ = std::fs::remove_file(&self.path);
        }
    }

    fn write(&self, phase: Phase) -> std::io::Result<()> {
        // Native identity is already bound, so this directory is private.
        let temp = self
            .path
            .with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temp)?;
        let label = match phase {
            Phase::Working => "working",
            Phase::Waiting => "waiting",
            Phase::Finished => "finished",
        };
        let result = write!(file, "{} {label}", crate::database::now())
            .and_then(|_| std::fs::rename(&temp, &self.path));
        if result.is_err() {
            let _ = std::fs::remove_file(&temp);
        }
        result
    }
}

impl Drop for Activity {
    fn drop(&mut self) {
        self.clear();
    }
}

impl LaunchState {
    // agy only emits a submission signal. A second prompt starts a new turn
    // even though its completion was inferred elsewhere by the terminal.
    pub(super) fn agy_submitted(&self, id: &str) {
        self.signal(id, Phase::Working, Source::AgySubmission);
    }

    // Ignore other threads, stale callbacks and all collection failures.
    fn signal(&self, id: &str, phase: Phase, source: Source) {
        let Ok(writer) = self.writer.lock() else {
            return;
        };
        if !matches!(writer.as_ref(), Some((bound, _)) if bound == id) {
            return;
        }
        let Ok(mut last) = self.activity.last.lock() else {
            return;
        };
        if let Source::Claude { issued, resume } = source {
            // Async callbacks can overtake each other while reading large tool
            // payloads. A late PostToolUse must never revive a finished turn.
            if issued <= last.issued || (resume && last.phase != Some(Phase::Waiting)) {
                return;
            }
            last.issued = issued;
        }
        if last.phase == Some(phase) && !matches!(source, Source::AgySubmission) {
            return;
        }
        if self.activity.write(phase).is_ok() {
            last.phase = Some(phase);
        }
    }
}

/// Add to an existing inline overlay, never replace a hook or rewrite a file.
pub(super) fn claude_settings(args: &mut Vec<String>, executable: &str) {
    let command = format!(
        "'{}' terminal-bind >/dev/null 2>&1 || :",
        executable.replace('\'', "'\\''")
    );
    let index = args
        .iter()
        .position(|arg| arg == "--settings" || arg.starts_with("--settings="));
    let mut settings = match index {
        None => json!({}),
        Some(i) => {
            let inline = args[i]
                .strip_prefix("--settings=")
                .or_else(|| args.get(i + 1).map(String::as_str));
            let Some(value) = inline.and_then(|v| serde_json::from_str::<Value>(v).ok()) else {
                return;
            };
            value
        }
    };
    let Some(object) = settings.as_object_mut() else {
        return;
    };
    let Some(hooks) = object
        .entry("hooks")
        .or_insert_with(|| json!({}))
        .as_object_mut()
    else {
        return;
    };
    for (event, matcher) in [
        ("SessionStart", ""),
        ("UserPromptSubmit", ""),
        ("PermissionRequest", ""),
        ("Notification", "permission_prompt|elicitation_dialog"),
        ("PreToolUse", "AskUserQuestion"),
        ("PostToolUse", ""),
        ("PostToolUseFailure", ""),
        ("Stop", ""),
    ] {
        let Some(entries) = hooks
            .entry(event)
            .or_insert_with(|| json!([]))
            .as_array_mut()
        else {
            return;
        };
        let mut entry = json!({"hooks":[{"type":"command","command":command,"timeout":1}]});
        // Identity must bind before the first submission. State observations
        // never block an agent or participate in its permission decisions.
        if event != "SessionStart" {
            entry["hooks"][0]["async"] = true.into();
        }
        if !matcher.is_empty() {
            entry["matcher"] = matcher.into();
        }
        entries.push(entry);
    }
    match index {
        None => args.extend(["--settings".into(), settings.to_string()]),
        Some(i) if args[i] == "--settings" => args[i + 1] = settings.to_string(),
        Some(i) => args[i] = format!("--settings={settings}"),
    }
}

#[derive(serde::Deserialize)]
pub(super) struct Signal {
    session_id: String,
    phase: Phase,
    issued: u64,
    resume: bool,
}

pub(super) async fn receive(
    State(state): State<LaunchState>,
    headers: HeaderMap,
    Json(event): Json<Signal>,
) -> StatusCode {
    if !state.authorized(&headers) {
        return StatusCode::UNAUTHORIZED;
    }
    state.signal(
        &event.session_id,
        event.phase,
        Source::Claude {
            issued: event.issued,
            resume: event.resume,
        },
    );
    StatusCode::NO_CONTENT
}

/// Strip all tool arguments, results, prompts and message text before forwarding.
pub(super) fn claude_message(input: &[u8], issued: u64) -> Option<(&'static str, Value)> {
    #[derive(serde::Deserialize)]
    struct Hook {
        session_id: String,
        hook_event_name: Option<String>,
        cwd: Option<String>,
        tool_name: Option<String>,
        notification_type: Option<String>,
    }
    let hook: Hook = serde_json::from_slice(input).ok()?;
    validate_native_id(&hook.session_id).ok()?;
    let resume = matches!(
        hook.hook_event_name.as_deref(),
        Some("PostToolUse" | "PostToolUseFailure")
    );
    let phase = match hook.hook_event_name.as_deref() {
        None | Some("SessionStart") => {
            return Some((
                "/bind",
                json!({"session_id":hook.session_id, "cwd":hook.cwd?}),
            ));
        }
        Some("UserPromptSubmit" | "PostToolUse" | "PostToolUseFailure") => Phase::Working,
        Some("PreToolUse") if hook.tool_name.as_deref() == Some("AskUserQuestion") => {
            Phase::Waiting
        }
        Some("Notification")
            if matches!(
                hook.notification_type.as_deref(),
                Some("permission_prompt" | "elicitation_dialog")
            ) =>
        {
            Phase::Waiting
        }
        Some("PermissionRequest") => Phase::Waiting,
        Some("Stop") => Phase::Finished,
        _ => return None,
    };
    Some((
        "/activity",
        json!({"session_id":hook.session_id, "phase":phase, "issued":issued, "resume":resume}),
    ))
}

#[derive(Default)]
pub(super) struct Codex {
    requests: HashMap<String, String>,
}

impl Codex {
    pub(super) fn answered(&mut self, state: &LaunchState, id: &Value) {
        if let Some(thread) = self.requests.remove(&id.to_string())
            && !self.requests.values().any(|other| other == &thread)
        {
            state.signal(&thread, Phase::Working, Source::Codex);
        }
    }

    pub(super) fn observe(&mut self, state: &LaunchState, line: &str) {
        // Skip unrelated fields, even on turn/completed with a very large transcript.
        #[derive(serde::Deserialize)]
        struct Event<'a> {
            method: &'a str,
            id: Option<Value>,
            #[serde(borrow)]
            params: Params<'a>,
        }
        #[derive(serde::Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Params<'a> {
            #[serde(alias = "conversationId")]
            thread_id: &'a str,
            request_id: Option<Value>,
            status: Option<Value>,
        }
        let Ok(event) = serde_json::from_str::<Event>(line) else {
            return;
        };
        let thread = event.params.thread_id;
        let phase = match event.method {
            "turn/started" => Phase::Working,
            "turn/completed" => {
                self.requests.retain(|_, id| id != thread);
                Phase::Finished
            }
            "item/commandExecution/requestApproval"
            | "item/fileChange/requestApproval"
            | "item/permissions/requestApproval"
            | "item/tool/requestUserInput"
            | "mcpServer/elicitation/request"
            | "execCommandApproval"
            | "applyPatchApproval" => {
                let Some(id) = event.id else { return };
                if !state.writer.lock().is_ok_and(
                    |writer| matches!(writer.as_ref(), Some((bound, _)) if bound == thread),
                ) {
                    return;
                }
                if self.requests.len() < 64 {
                    self.requests.insert(id.to_string(), thread.into());
                }
                Phase::Waiting
            }
            "serverRequest/resolved" => {
                if let Some(id) = event.params.request_id
                    && self
                        .requests
                        .get(&id.to_string())
                        .is_some_and(|owner| owner == thread)
                {
                    self.answered(state, &id)
                }
                return;
            }
            "thread/status/changed" => {
                let Some(status) = event.params.status else {
                    return;
                };
                if status["type"] != "active" {
                    return;
                }
                if status["activeFlags"].as_array().is_some_and(|flags| {
                    flags
                        .iter()
                        .any(|flag| flag == "waitingOnApproval" || flag == "waitingOnUserInput")
                }) {
                    Phase::Waiting
                } else if self.requests.values().any(|id| id == thread) {
                    return;
                } else {
                    Phase::Working
                }
            }
            _ => return,
        };
        state.signal(thread, phase, Source::Codex);
    }
}
