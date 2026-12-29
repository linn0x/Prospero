//! Lightweight, zero-API-cost automatic conversation title derivation.

use std::path::{Component, Path, PathBuf};

use serde_json::Value;

use crate::protocol::{AgentKind, SessionHead};

const MAX_TITLE_CHARS: usize = 48;
const MAX_OSC_BODY_BYTES: usize = 512;
const MAX_TRANSCRIPT_BYTES: u64 = 4 * 1024 * 1024;
const MAX_HEADER_LINES: usize = 200;

fn is_known_agent_label(value: &str) -> bool {
    matches!(
        value.trim().to_ascii_lowercase().as_str(),
        "codex"
            | "claude"
            | "claude code"
            | "agy"
            | "antigravity"
            | "opencode"
            | "pi"
            | "deepseek"
            | "grok"
            | "trae"
            | "shell"
            | "terminal"
    )
}

fn workspace_basename(workspace: &str) -> &str {
    workspace
        .split(['/', '\\'])
        .rfind(|segment| !segment.is_empty())
        .unwrap_or("")
}

fn strip_copy_suffix(value: &str) -> &str {
    let trimmed = value.trim();
    for suffix in [" 副本", " copy", " Copy", " COPY"] {
        if let Some(prefix) = trimmed.strip_suffix(suffix) {
            return prefix.trim_end();
        }
    }
    if trimmed.len() >= 5 {
        let split_at = trimmed.len() - 5;
        if trimmed.is_char_boundary(split_at) && trimmed[split_at..].eq_ignore_ascii_case(" copy") {
            return trimmed[..split_at].trim_end();
        }
    }
    trimmed
}

pub(crate) fn is_default_session_title(head: &SessionHead) -> bool {
    // A title of nothing but glyphs is what an older scanner left behind
    // when it cut "✳ …" in the middle of the "✳".
    let trimmed = head.title.trim();
    if strip_leading_glyphs(trimmed).is_empty() {
        return true;
    }
    let stripped = strip_copy_suffix(trimmed);
    if is_known_agent_label(stripped) {
        return true;
    }
    let ws_name = workspace_basename(&head.workspace);
    if !ws_name.is_empty() && stripped.eq_ignore_ascii_case(ws_name) {
        return true;
    }
    for separator in [" · ", " - ", " — ", " | ", ": "] {
        if let Some((left, right)) = stripped.split_once(separator)
            && is_known_agent_label(left)
            && !ws_name.is_empty()
            && right.trim().eq_ignore_ascii_case(ws_name)
        {
            return true;
        }
    }
    false
}

fn truncate_title_chars(value: &str, max_chars: usize) -> String {
    let mut chars = value.char_indices();
    match chars.nth(max_chars) {
        Some((idx, _)) => {
            let prefix = value[..idx].trim_end();
            format!("{prefix}…")
        }
        None => value.to_owned(),
    }
}

fn strip_leading_wrapper_blocks(mut input: &str) -> &str {
    const WRAPPER_TAGS: &[&str] = &[
        "environment_context",
        "system-reminder",
        "INSTRUCTIONS",
        "turn_aborted",
    ];
    loop {
        let trimmed = input.trim_start();
        let mut stripped_any = false;
        for tag in WRAPPER_TAGS {
            let open = format!("<{tag}>");
            let close = format!("</{tag}>");
            if let Some(rest) = trimmed.strip_prefix(&open)
                && let Some(end_idx) = rest.find(&close)
            {
                input = &rest[end_idx + close.len()..];
                stripped_any = true;
                break;
            }
        }
        if !stripped_any {
            return trimmed;
        }
    }
}

fn is_horizontal_rule(line: &str) -> bool {
    line.len() >= 3
        && (line.chars().all(|c| c == '-')
            || line.chars().all(|c| c == '=')
            || line.chars().all(|c| c == '*'))
}

fn normalize_single_line_title(raw: &str) -> Option<String> {
    let mut cleaned = String::with_capacity(raw.len().min(256));
    let mut last_was_space = true;
    for ch in raw.chars() {
        if ch.is_control() || ch.is_whitespace() {
            if !last_was_space {
                cleaned.push(' ');
                last_was_space = true;
            }
        } else {
            cleaned.push(ch);
            last_was_space = false;
        }
    }
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(truncate_title_chars(trimmed, MAX_TITLE_CHARS))
    }
}

pub(crate) fn derive_prompt_title(prompt: &str) -> Option<String> {
    let stripped = strip_leading_wrapper_blocks(prompt);
    let mut in_fence = false;
    for raw_line in stripped.lines() {
        let mut line = raw_line.trim();
        if line.starts_with("```") {
            in_fence = !in_fence;
            continue;
        }
        if in_fence || line.is_empty() {
            continue;
        }
        while let Some(rest) = line.strip_prefix('#') {
            line = rest.trim_start();
        }
        while let Some(rest) = line.strip_prefix('>') {
            line = rest.trim_start();
        }
        if line.is_empty() || is_horizontal_rule(line) {
            continue;
        }
        if let Some(title) = normalize_single_line_title(line) {
            return Some(title);
        }
    }
    None
}

#[derive(Default)]
enum OscState {
    #[default]
    Ground,
    Esc,
    OscCode,
    OscBody,
    OscIgnore,
    OscEsc {
        capture: bool,
    },
}

#[derive(Default)]
pub(crate) struct OscTitleScanner {
    state: OscState,
    code: u32,
    code_digits: usize,
    body: Vec<u8>,
}

impl OscTitleScanner {
    pub(crate) fn feed(&mut self, bytes: &[u8]) -> Option<String> {
        let mut latest = None;
        for &byte in bytes {
            match self.state {
                OscState::Ground => {
                    // Only the 7-bit forms: in UTF-8 the bytes 0x9d and 0x9c
                    // are parts of characters ("✳" is e2 9c b3), not controls.
                    if byte == 0x1b {
                        self.state = OscState::Esc;
                    }
                }
                OscState::Esc => {
                    if byte == b']' {
                        self.begin_osc();
                    } else if byte == 0x1b {
                        self.state = OscState::Esc;
                    } else {
                        self.state = OscState::Ground;
                    }
                }
                OscState::OscCode => {
                    if byte.is_ascii_digit() && self.code_digits < 4 {
                        self.code = self.code * 10 + u32::from(byte - b'0');
                        self.code_digits += 1;
                    } else if byte == b';'
                        && self.code_digits > 0
                        && (self.code == 0 || self.code == 2)
                    {
                        self.body.clear();
                        self.state = OscState::OscBody;
                    } else if byte == 0x07 {
                        self.state = OscState::Ground;
                    } else if byte == 0x1b {
                        self.state = OscState::OscEsc { capture: false };
                    } else {
                        self.state = OscState::OscIgnore;
                    }
                }
                OscState::OscBody => {
                    if byte == 0x07 {
                        if let Some(title) = self.finish_body() {
                            latest = Some(title);
                        }
                        self.state = OscState::Ground;
                    } else if byte == 0x1b {
                        self.state = OscState::OscEsc { capture: true };
                    } else if self.body.len() < MAX_OSC_BODY_BYTES {
                        self.body.push(byte);
                    }
                }
                OscState::OscIgnore => {
                    if byte == 0x07 {
                        self.state = OscState::Ground;
                    } else if byte == 0x1b {
                        self.state = OscState::OscEsc { capture: false };
                    }
                }
                OscState::OscEsc { capture } => {
                    if byte == b'\\' {
                        if capture && let Some(title) = self.finish_body() {
                            latest = Some(title);
                        }
                        self.state = OscState::Ground;
                    } else if byte == b']' {
                        self.begin_osc();
                    } else if byte == 0x1b {
                        self.state = OscState::OscEsc { capture };
                    } else if capture {
                        self.state = OscState::OscBody;
                    } else {
                        self.state = OscState::OscIgnore;
                    }
                }
            }
        }
        latest
    }

    fn begin_osc(&mut self) {
        self.code = 0;
        self.code_digits = 0;
        self.body.clear();
        self.state = OscState::OscCode;
    }

    fn finish_body(&mut self) -> Option<String> {
        if self.body.is_empty() {
            return None;
        }
        let text = String::from_utf8_lossy(&self.body).into_owned();
        self.body.clear();
        Some(text)
    }
}

fn is_spinner_or_status_glyph(ch: char) -> bool {
    ('\u{2800}'..='\u{28FF}').contains(&ch)
        || matches!(
            ch,
            '◐' | '◑'
                | '◒'
                | '◓'
                | '◴'
                | '◵'
                | '◶'
                | '◷'
                | '✳'
                | '✴'
                | '✦'
                | '✧'
                | '•'
                | '·'
                | '●'
                | '○'
                | '◉'
                | '⏳'
                | '⌛'
                | '🤖'
                | '⚡'
                | '✓'
                | '✔'
                | '✖'
                | '✗'
                | '▶'
                | '▸'
                | '▪'
                | '\u{FFFD}'
        )
}

fn strip_leading_glyphs(mut value: &str) -> &str {
    loop {
        let trimmed = value.trim_start();
        let Some(first) = trimmed.chars().next() else {
            return "";
        };
        if is_spinner_or_status_glyph(first) {
            value = &trimmed[first.len_utf8()..];
        } else {
            return trimmed;
        }
    }
}

fn strip_trailing_workspace(value: &str, ws_name: &str) -> String {
    if ws_name.is_empty() {
        return value.to_owned();
    }
    let trimmed = value.trim();
    for sep in [" | ", " · ", " - ", " — "] {
        if let Some(pos) = trimmed.rfind(sep) {
            let suffix = trimmed[pos + sep.len()..].trim();
            if suffix.eq_ignore_ascii_case(ws_name) {
                return trimmed[..pos].trim().to_owned();
            }
        }
    }
    trimmed.to_owned()
}

fn looks_like_user_at_host(value: &str) -> bool {
    let Some(at_idx) = value.find('@') else {
        return false;
    };
    let Some(colon_idx) = value[at_idx + 1..].find(':') else {
        return false;
    };
    let user = &value[..at_idx];
    let host = &value[at_idx + 1..at_idx + 1 + colon_idx];
    !user.is_empty()
        && !host.is_empty()
        && !user.chars().any(char::is_whitespace)
        && !host.chars().any(char::is_whitespace)
}

fn is_generic_cli_title(value: &str) -> bool {
    matches!(
        value.to_ascii_lowercase().as_str(),
        "zsh"
            | "bash"
            | "sh"
            | "fish"
            | "pwsh"
            | "powershell"
            | "cmd"
            | "login"
            | "ssh"
            | "tmux"
            | "vim"
            | "nvim"
            | "vi"
            | "less"
            | "more"
            | "cat"
            | "node"
            | "python"
            | "python3"
            | "cargo"
            | "git"
    )
}

pub(crate) fn sanitize_osc_title(raw: &str, agent: AgentKind, workspace: &str) -> Option<String> {
    if agent == AgentKind::Shell {
        return None;
    }
    let normalized = normalize_single_line_title_unbounded(raw)?;
    let without_glyphs = strip_leading_glyphs(&normalized);
    if without_glyphs.is_empty() {
        return None;
    }
    let ws_name = workspace_basename(workspace);
    let cleaned = strip_trailing_workspace(without_glyphs, ws_name);
    let cleaned = cleaned.trim();
    if cleaned.is_empty() {
        return None;
    }
    if cleaned.starts_with('/')
        || cleaned.starts_with("~/")
        || cleaned.starts_with("\\\\")
        || looks_like_user_at_host(cleaned)
        || is_known_agent_label(cleaned)
        || (!ws_name.is_empty() && cleaned.eq_ignore_ascii_case(ws_name))
        || is_generic_cli_title(cleaned)
    {
        return None;
    }
    let mut chars = cleaned.chars();
    if let Some(first) = chars.next()
        && chars.next().is_none()
        && first.is_ascii()
    {
        return None;
    }
    Some(truncate_title_chars(cleaned, MAX_TITLE_CHARS))
}

fn normalize_single_line_title_unbounded(raw: &str) -> Option<String> {
    let mut cleaned = String::with_capacity(raw.len().min(256));
    let mut last_was_space = true;
    for ch in raw.chars() {
        if ch.is_control() || ch.is_whitespace() {
            if !last_was_space {
                cleaned.push(' ');
                last_was_space = true;
            }
        } else {
            cleaned.push(ch);
            last_was_space = false;
        }
    }
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_owned())
    }
}

fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
}

fn read_bounded_text(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() > MAX_TRANSCRIPT_BYTES {
        return None;
    }
    std::fs::read_to_string(path).ok()
}

fn extract_text_from_content(content: &Value) -> String {
    if let Some(text) = content.as_str() {
        return text.to_owned();
    }
    let Some(blocks) = content.as_array() else {
        return String::new();
    };
    blocks
        .iter()
        .filter_map(|block| {
            let block_type = block.get("type").and_then(Value::as_str);
            if matches!(block_type, None | Some("text" | "input_text")) {
                block.get("text").and_then(Value::as_str)
            } else {
                None
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn find_claude_session_file(config_dir: &Path, native_id: &str) -> Option<PathBuf> {
    let projects_dir = config_dir.join("projects");
    let entries = std::fs::read_dir(&projects_dir).ok()?;
    let target_name = format!("{native_id}.jsonl");
    for entry in entries.flatten() {
        let project_path = entry.path();
        if !project_path.is_dir() {
            continue;
        }
        let candidate = project_path.join(&target_name);
        if candidate.is_file()
            && !candidate
                .components()
                .any(|c| matches!(c, Component::Normal(name) if name == "subagents"))
        {
            return Some(candidate);
        }
    }
    None
}

fn lookup_claude_title(config_dir: &Path, native_id: &str) -> Option<String> {
    let path = find_claude_session_file(config_dir, native_id)?;
    let raw = read_bounded_text(&path)?;
    let mut custom_title: Option<String> = None;
    let mut first_prompt_title: Option<String> = None;
    for (idx, line) in raw.lines().filter(|l| !l.trim().is_empty()).enumerate() {
        if idx >= MAX_HEADER_LINES && !line.contains("customTitle") {
            continue;
        }
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        if let Some(title) = value.get("customTitle").and_then(Value::as_str)
            && let Some(cleaned) = normalize_single_line_title(title)
        {
            custom_title = Some(cleaned);
        }
        if first_prompt_title.is_none()
            && idx < MAX_HEADER_LINES
            && value.get("type").and_then(Value::as_str) == Some("user")
            && value.get("isSidechain").and_then(Value::as_bool) != Some(true)
            && let Some(content) = value.get("message").and_then(|m| m.get("content"))
        {
            let text = extract_text_from_content(content);
            first_prompt_title = derive_prompt_title(&text);
        }
    }
    custom_title.or(first_prompt_title)
}

fn find_codex_rollout_in_dir(root: &Path, native_id: &str, budget: &mut usize) -> Option<PathBuf> {
    if *budget == 0 {
        return None;
    }
    let Ok(entries) = std::fs::read_dir(root) else {
        return None;
    };
    let mut dirs = Vec::new();
    let mut files = Vec::new();
    for entry in entries.flatten() {
        if *budget == 0 {
            return None;
        }
        *budget -= 1;
        let path = entry.path();
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            dirs.push(path);
        } else if kind.is_file() {
            files.push(path);
        }
    }
    let suffix = format!("-{native_id}.jsonl");
    let exact = format!("{native_id}.jsonl");
    for file in files {
        if let Some(name) = file.file_name().and_then(|n| n.to_str())
            && (name.ends_with(&suffix) || name == exact)
        {
            return Some(file);
        }
    }
    // Traverse newest year/month/day folders first.
    dirs.sort_by(|a, b| b.cmp(a));
    for dir in dirs {
        if let Some(found) = find_codex_rollout_in_dir(&dir, native_id, budget) {
            return Some(found);
        }
    }
    None
}

fn lookup_codex_title(config_dir: &Path, native_id: &str) -> Option<String> {
    let mut budget = 2_000usize;
    let path = find_codex_rollout_in_dir(&config_dir.join("sessions"), native_id, &mut budget)
        .or_else(|| {
            let mut archived_budget = 500usize;
            find_codex_rollout_in_dir(
                &config_dir.join("archived_sessions"),
                native_id,
                &mut archived_budget,
            )
        })?;
    let raw = read_bounded_text(&path)?;
    for line in raw
        .lines()
        .filter(|l| !l.trim().is_empty())
        .take(MAX_HEADER_LINES)
    {
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        if value.get("type").and_then(Value::as_str) != Some("response_item") {
            continue;
        }
        let Some(payload) = value.get("payload").and_then(Value::as_object) else {
            continue;
        };
        if payload.get("type").and_then(Value::as_str) != Some("message")
            || payload.get("role").and_then(Value::as_str) != Some("user")
        {
            continue;
        }
        let Some(content) = payload.get("content") else {
            continue;
        };
        let text = extract_text_from_content(content);
        if let Some(title) = derive_prompt_title(&text) {
            return Some(title);
        }
    }
    None
}

fn find_pi_session_file(root: &Path, native_id: &str, budget: &mut usize) -> Option<PathBuf> {
    if *budget == 0 {
        return None;
    }
    let Ok(entries) = std::fs::read_dir(root) else {
        return None;
    };
    let mut dirs = Vec::new();
    let mut other_files = Vec::new();
    for entry in entries.flatten() {
        if *budget == 0 {
            return None;
        }
        *budget -= 1;
        let path = entry.path();
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            dirs.push(path);
        } else if kind.is_file() && path.extension().and_then(|e| e.to_str()) == Some("jsonl") {
            if path
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.contains(native_id))
            {
                return Some(path);
            }
            other_files.push(path);
        }
    }
    dirs.sort_by(|a, b| b.cmp(a));
    for dir in dirs {
        if let Some(found) = find_pi_session_file(&dir, native_id, budget) {
            return Some(found);
        }
    }
    for file in other_files {
        let Some(raw) = read_bounded_text(&file) else {
            continue;
        };
        if let Some(first_line) = raw.lines().find(|l| !l.trim().is_empty())
            && let Ok(value) = serde_json::from_str::<Value>(first_line)
            && value.get("type").and_then(Value::as_str) == Some("session")
            && value.get("id").and_then(Value::as_str) == Some(native_id)
        {
            return Some(file);
        }
    }
    None
}

fn lookup_pi_title(config_dir: &Path, native_id: &str) -> Option<String> {
    let mut budget = 1_000usize;
    let path = find_pi_session_file(&config_dir.join("sessions"), native_id, &mut budget)?;
    let raw = read_bounded_text(&path)?;
    let mut session_name: Option<String> = None;
    let mut first_prompt_title: Option<String> = None;
    for line in raw
        .lines()
        .filter(|l| !l.trim().is_empty())
        .take(MAX_HEADER_LINES)
    {
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        match value.get("type").and_then(Value::as_str) {
            Some("session_info") => {
                if let Some(name) = value.get("name").and_then(Value::as_str)
                    && let Some(cleaned) = normalize_single_line_title(name)
                {
                    session_name = Some(cleaned);
                }
            }
            Some("message") => {
                if first_prompt_title.is_none()
                    && let Some(message) = value.get("message").and_then(Value::as_object)
                    && message.get("role").and_then(Value::as_str) == Some("user")
                    && let Some(content) = message.get("content")
                {
                    let text = extract_text_from_content(content);
                    first_prompt_title = derive_prompt_title(&text);
                }
            }
            _ => {}
        }
    }
    session_name.or(first_prompt_title)
}

fn lookup_agy_title_in_dbs(db_paths: &[PathBuf], native_id: &str) -> Option<String> {
    for db_path in db_paths {
        let Ok(meta) = std::fs::metadata(db_path) else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let Ok(conn) = rusqlite::Connection::open_with_flags(
            db_path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
        ) else {
            continue;
        };
        let Ok(mut stmt) = conn.prepare(
            "SELECT title, preview FROM conversation_summaries WHERE conversation_id = ?1 LIMIT 1",
        ) else {
            continue;
        };
        let Ok((title_opt, preview_opt)) = stmt.query_row([native_id], |row| {
            Ok((
                row.get::<_, Option<String>>(0)?,
                row.get::<_, Option<String>>(1)?,
            ))
        }) else {
            continue;
        };
        if let Some(title) = title_opt.as_deref().and_then(normalize_single_line_title) {
            return Some(title);
        }
        if let Some(preview) = preview_opt.as_deref().and_then(derive_prompt_title) {
            return Some(preview);
        }
    }
    None
}

pub(crate) fn lookup_native_session_title(
    agent: AgentKind,
    native_id: &str,
    config_dir: Option<&Path>,
) -> Option<String> {
    let native_id = native_id.trim();
    if native_id.is_empty() {
        return None;
    }
    match agent {
        AgentKind::Claude => {
            let dir = config_dir.map(Path::to_path_buf).or_else(|| {
                std::env::var_os("CLAUDE_CONFIG_DIR")
                    .map(PathBuf::from)
                    .or_else(|| home_dir().map(|h| h.join(".claude")))
            })?;
            lookup_claude_title(&dir, native_id)
        }
        AgentKind::Codex => {
            let dir = config_dir.map(Path::to_path_buf).or_else(|| {
                std::env::var_os("CODEX_HOME")
                    .map(PathBuf::from)
                    .or_else(|| home_dir().map(|h| h.join(".codex")))
            })?;
            lookup_codex_title(&dir, native_id)
        }
        AgentKind::Pi => {
            let dir = config_dir.map(Path::to_path_buf).or_else(|| {
                std::env::var_os("PI_CODING_AGENT_DIR")
                    .map(PathBuf::from)
                    .or_else(|| home_dir().map(|h| h.join(".pi/agent")))
            })?;
            lookup_pi_title(&dir, native_id)
        }
        AgentKind::Agy => {
            let home = home_dir()?;
            let db_paths = [
                home.join(".gemini/antigravity/conversation_summaries.db"),
                home.join(".gemini/antigravity-cli/conversation_summaries.db"),
            ];
            lookup_agy_title_in_dbs(&db_paths, native_id)
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::Store;
    use crate::protocol::{
        CreateSession, SessionKind, SessionLifecycle, SessionStatus, UpdateSession,
    };
    use tempfile::TempDir;

    fn sample_head(agent: AgentKind, title: &str, workspace: &str) -> SessionHead {
        SessionHead {
            id: "sess-1".into(),
            agent,
            kind: SessionKind::Pty,
            title: title.into(),
            workspace: workspace.into(),
            lifecycle: SessionLifecycle::Active,
            status: SessionStatus::Running,
            account_id: None,
            model: None,
            effort: None,
            approval_policy: None,
            busy_since: None,
            agent_state: None,
            agent_state_at: None,
            native_session: None,
            created_at: 1,
            updated_at: 1,
            revision: 1,
        }
    }

    #[test]
    fn recognizes_default_and_custom_session_titles() {
        assert!(is_default_session_title(&sample_head(
            AgentKind::Codex,
            "codex · tmp",
            "/private/tmp"
        )));
        assert!(is_default_session_title(&sample_head(
            AgentKind::Codex,
            "codex · tmp 副本",
            "/private/tmp"
        )));
        assert!(is_default_session_title(&sample_head(
            AgentKind::Claude,
            "claude · tmp Copy",
            "/private/tmp"
        )));
        assert!(is_default_session_title(&sample_head(
            AgentKind::Codex,
            "Codex",
            "/private/tmp"
        )));
        assert!(is_default_session_title(&sample_head(
            AgentKind::Claude,
            "Claude",
            "/private/tmp"
        )));
        assert!(is_default_session_title(&sample_head(
            AgentKind::Codex,
            "demo-repo",
            "/Users/example/demo-repo"
        )));

        assert!(!is_default_session_title(&sample_head(
            AgentKind::Codex,
            "Prospero Bot",
            "/private/tmp"
        )));
        assert!(!is_default_session_title(&sample_head(
            AgentKind::Claude,
            "TeamBot · 讨论群 · test",
            "/private/tmp"
        )));
        assert!(!is_default_session_title(&sample_head(
            AgentKind::Codex,
            "codex · tmp · 分支",
            "/private/tmp"
        )));
        assert!(!is_default_session_title(&sample_head(
            AgentKind::Codex,
            "修复终端权限配置",
            "/private/tmp"
        )));
    }

    #[test]
    fn derives_clean_prompt_titles() {
        let wrapped = "<environment_context>\n  <cwd>/private/tmp</cwd>\n</environment_context>\n<system-reminder>ignore</system-reminder>\n\n#   Fix   broken hooks\nin zsh  \nmore details";
        assert_eq!(
            derive_prompt_title(wrapped).as_deref(),
            Some("Fix broken hooks")
        );

        let only_env = "<environment_context>\n  <cwd>/private/tmp</cwd>\n</environment_context>";
        assert_eq!(derive_prompt_title(only_env), None);

        let long = "a".repeat(60);
        let derived = derive_prompt_title(&long).unwrap();
        assert_eq!(derived.chars().count(), 49);
        assert!(derived.ends_with('…'));

        let cjk = "让这个长对话标题在超过四十八个字符的时候能够正确截断并且不会在UTF8边界处崩溃";
        let derived_cjk = derive_prompt_title(cjk).unwrap();
        assert!(derived_cjk.chars().count() <= 49);
    }

    #[test]
    fn osc_scanner_and_sanitizer_extract_meaningful_titles() {
        let mut scanner = OscTitleScanner::default();
        assert_eq!(scanner.feed(b"\x1b]0;\xe2\xa0\xbc "), None);
        assert_eq!(
            scanner.feed("修复终端权限配置 | tmp\x07".as_bytes()),
            Some("⠼ 修复终端权限配置 | tmp".to_owned())
        );
        assert_eq!(
            scanner.feed(b"\x1b]2;Fix auth bug\x1b\\"),
            Some("Fix auth bug".to_owned())
        );
        // "✳" holds the byte 0x9c, which is no end of the title.
        let raw = scanner.feed("\x1b]0;✳ Fix the scanner\x07".as_bytes());
        assert_eq!(raw.as_deref(), Some("✳ Fix the scanner"));
        let raw = scanner.feed("\x1b]0;✳ Claude Code\x07".as_bytes()).unwrap();
        assert_eq!(
            sanitize_osc_title(&raw, AgentKind::Claude, "/private/tmp"),
            None
        );
        assert_eq!(scanner.feed("✝ plain text\u{9d}".as_bytes()), None);
        assert!(is_default_session_title(&sample_head(
            AgentKind::Claude,
            "\u{FFFD}",
            "/private/tmp"
        )));
        // Unrelated OSC like OSC 52 or OSC 11 must be ignored
        assert_eq!(scanner.feed(b"\x1b]11;rgb:1a1a/1b1b/2626\x1b\\"), None);

        assert_eq!(
            sanitize_osc_title("⠸ 修复终端权限配置 | tmp", AgentKind::Codex, "/private/tmp")
                .as_deref(),
            Some("修复终端权限配置")
        );
        assert_eq!(
            sanitize_osc_title("✳ Claude Code", AgentKind::Claude, "/private/tmp"),
            None
        );
        assert_eq!(
            sanitize_osc_title("◑ Claude Code", AgentKind::Claude, "/private/tmp"),
            None
        );
        assert_eq!(
            sanitize_osc_title("tmp", AgentKind::Codex, "/private/tmp"),
            None
        );
        assert_eq!(
            sanitize_osc_title("zsh", AgentKind::Codex, "/private/tmp"),
            None
        );
        assert_eq!(
            sanitize_osc_title("/private/tmp", AgentKind::Codex, "/private/tmp"),
            None
        );
        assert_eq!(
            sanitize_osc_title("Real title", AgentKind::Shell, "/private/tmp"),
            None
        );
    }

    #[test]
    fn looks_up_native_titles_from_claude_codex_and_pi_files() {
        let claude_dir = TempDir::new().unwrap();
        let claude_file = claude_dir.path().join("projects/-private-tmp/c1.jsonl");
        std::fs::create_dir_all(claude_file.parent().unwrap()).unwrap();
        std::fs::write(
            &claude_file,
            r#"{"type":"user","sessionId":"c1","message":{"role":"user","content":"排查构建脚本失败"}}
{"type":"custom-title","customTitle":"构建脚本修复"}
"#,
        )
        .unwrap();
        assert_eq!(
            lookup_native_session_title(AgentKind::Claude, "c1", Some(claude_dir.path()))
                .as_deref(),
            Some("构建脚本修复")
        );

        let claude_prompt_only = claude_dir.path().join("projects/-private-tmp/c2.jsonl");
        std::fs::write(
            &claude_prompt_only,
            r#"{"type":"user","sessionId":"c2","message":{"role":"user","content":"分析 daemon 内存占用"}}
"#,
        )
        .unwrap();
        assert_eq!(
            lookup_native_session_title(AgentKind::Claude, "c2", Some(claude_dir.path()))
                .as_deref(),
            Some("分析 daemon 内存占用")
        );

        let codex_dir = TempDir::new().unwrap();
        let codex_file = codex_dir
            .path()
            .join("sessions/2026/12/10/rollout-2026-12-10T21-53-10-01900000.jsonl");
        std::fs::create_dir_all(codex_file.parent().unwrap()).unwrap();
        std::fs::write(
            &codex_file,
            r#"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>\n  <cwd>/private/tmp</cwd>\n</environment_context>"}]}}
{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"帮我优化登录回调逻辑"}]}}
"#,
        )
        .unwrap();
        assert_eq!(
            lookup_native_session_title(AgentKind::Codex, "01900000", Some(codex_dir.path()))
                .as_deref(),
            Some("帮我优化登录回调逻辑")
        );

        let pi_dir = TempDir::new().unwrap();
        let pi_file = pi_dir.path().join("sessions/proj/pi-1.jsonl");
        std::fs::create_dir_all(pi_file.parent().unwrap()).unwrap();
        std::fs::write(
            &pi_file,
            r#"{"type":"session","id":"pi-1","cwd":"/tmp"}
{"type":"message","message":{"role":"user","content":[{"type":"text","text":"排查 SQLite 锁竞争"}]}}
"#,
        )
        .unwrap();
        assert_eq!(
            lookup_native_session_title(AgentKind::Pi, "pi-1", Some(pi_dir.path())).as_deref(),
            Some("排查 SQLite 锁竞争")
        );
    }

    #[test]
    fn try_auto_title_session_respects_manual_titles_and_shell() {
        let dir = TempDir::new().unwrap();
        let mut store = Store::open(dir.path()).unwrap();

        let pty = store
            .create_session(CreateSession {
                agent: AgentKind::Codex,
                kind: SessionKind::Pty,
                title: "codex · tmp".into(),
                workspace: "/private/tmp".into(),
            })
            .unwrap();
        assert!(
            store
                .try_auto_title_session(&pty.id, "修复登录回调".into())
                .unwrap()
        );
        let updated = store.session(&pty.id).unwrap();
        assert_eq!(updated.title, "修复登录回调");
        // Second auto-title must not overwrite an already customized title.
        assert!(
            !store
                .try_auto_title_session(&pty.id, "另一个标题".into())
                .unwrap()
        );

        let manual = store
            .create_session(CreateSession {
                agent: AgentKind::Claude,
                kind: SessionKind::Structured,
                title: "Claude".into(),
                workspace: "/private/tmp".into(),
            })
            .unwrap();
        store
            .update_session(
                &manual.id,
                UpdateSession {
                    revision: manual.revision,
                    title: Some("用户手动改的名字".into()),
                    lifecycle: None,
                    status: None,
                },
            )
            .unwrap();
        assert!(
            !store
                .try_auto_title_session(&manual.id, "自动标题".into())
                .unwrap()
        );
        assert_eq!(store.session(&manual.id).unwrap().title, "用户手动改的名字");

        let shell = store
            .create_session(CreateSession {
                agent: AgentKind::Shell,
                kind: SessionKind::Pty,
                title: "Terminal".into(),
                workspace: "/private/tmp".into(),
            })
            .unwrap();
        assert!(
            !store
                .try_auto_title_session(&shell.id, "ls -la".into())
                .unwrap()
        );
        assert_eq!(store.session(&shell.id).unwrap().title, "Terminal");
    }
}
