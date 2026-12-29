use rusqlite::{OptionalExtension, params};

use super::*;
use crate::database::Store;
use crate::error::{Error, Result};
use crate::protocol::*;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApprovalPolicy {
    Strict,
    Standard,
    Auto,
}

impl ApprovalPolicy {
    fn label(self) -> &'static str {
        match self {
            ApprovalPolicy::Strict => "strict",
            ApprovalPolicy::Standard => "standard",
            ApprovalPolicy::Auto => "auto",
        }
    }

    pub(crate) fn from_wire(value: &str) -> Result<Self> {
        match value {
            "strict" => Ok(ApprovalPolicy::Strict),
            "standard" | "manual" => Ok(ApprovalPolicy::Standard),
            "yolo" | "auto" => Ok(ApprovalPolicy::Auto),
            _ => Err(Error::Invalid("审批策略无效".into())),
        }
    }

    pub(crate) fn to_terminal_policy(self) -> TerminalApprovalPolicy {
        match self {
            ApprovalPolicy::Strict => TerminalApprovalPolicy::Strict,
            ApprovalPolicy::Standard => TerminalApprovalPolicy::Standard,
            ApprovalPolicy::Auto => TerminalApprovalPolicy::Yolo,
        }
    }

    pub(crate) fn as_u8(self) -> u8 {
        match self {
            ApprovalPolicy::Strict => 0,
            ApprovalPolicy::Standard => 1,
            ApprovalPolicy::Auto => 2,
        }
    }

    pub(crate) fn from_u8(value: u8) -> Self {
        match value {
            1 => ApprovalPolicy::Standard,
            2 => ApprovalPolicy::Auto,
            _ => ApprovalPolicy::Strict,
        }
    }
}

/// Claude collaboration mode persisted per session; applied as the headless
/// CLI's `--permission-mode` on each turn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PermissionMode {
    Default,
    Plan,
}

impl PermissionMode {
    pub(crate) fn label(self) -> &'static str {
        match self {
            PermissionMode::Default => "default",
            PermissionMode::Plan => "plan",
        }
    }

    pub(crate) fn from_wire(value: &str) -> Result<Self> {
        match value {
            "default" => Ok(PermissionMode::Default),
            "plan" => Ok(PermissionMode::Plan),
            _ => Err(Error::Invalid("会话模式无效".into())),
        }
    }
}

#[derive(Debug, Clone)]
pub(crate) struct AgentRun {
    pub agent: AgentKind,
    pub active: bool,
    pub policy: ApprovalPolicy,
    pub mode: PermissionMode,
    pub turn: i64,
    pub native_id: Option<String>,
    /// Launch-time model/effort selection; applied on every chained turn.
    pub model: Option<String>,
    pub effort: Option<String>,
    pub agent_preset: Option<String>,
    /// Managed account bound to the run; None for the native environment.
    pub account_id: Option<String>,
    /// Pending timeline handoff context to inject into the next turn after switching.
    pub handoff_context: Option<String>,
}

/// Maximum number of messages that may wait for the current turn to finish
/// (mirrors legacy `MAX_MESSAGE_QUEUE`).
pub(crate) const MAX_MESSAGE_QUEUE: i64 = 50;

#[derive(Debug, Clone)]
pub(crate) struct QueuedRow {
    pub id: String,
    pub kind: String,
    pub text: String,
    pub created_at: i64,
    pub attachments: Vec<crate::agent::AttachmentInput>,
    /// Present only for an internally queued cross-model fan-in report. The
    /// child summaries remain claimed (not delivered) until this row starts a
    /// real parent turn.
    pub cross_model_claim_id: Option<String>,
}

pub(crate) struct CrossModelFanIn {
    pub report: String,
    pub claim_id: String,
    pub children: Vec<(String, i64)>,
}
pub(crate) type ClaimedCrossModelCheck = (super::CrossModelCheck, String);

const CROSS_MODEL_REPORT_BYTES: usize = 60_000;
const CROSS_MODEL_REPORT_CHILDREN: usize = 100;
const CROSS_MODEL_FAN_IN_CLAIM_LEASE_MILLIS: i64 = 60_000;
// Timeline metadata is capped at 8192 bytes after JSON escaping. Keep enough
// headroom for quotes/backslashes expanding to two bytes plus the remaining
// subagent-card fields.
const CROSS_MODEL_CARD_TASK_BYTES: usize = 3_000;
const CROSS_MODEL_CARD_SUMMARY_BYTES: usize = 300;

pub(crate) fn truncate_utf8_bytes(value: &str, maximum: usize) -> String {
    if value.len() <= maximum {
        return value.to_owned();
    }
    let mut end = maximum;
    while !value.is_char_boundary(end) {
        end -= 1;
    }
    value[..end].to_owned()
}

fn repeated_char_label(value: char) -> String {
    match value {
        '\n' => "\\n".into(),
        '\r' => "\\r".into(),
        '\t' => "\\t".into(),
        ' ' => "space".into(),
        other => other.to_string(),
    }
}

fn collapse_repeated_char_runs(value: &str) -> String {
    const MIN_RUN: usize = 120;
    const HEAD: usize = 24;
    const TAIL: usize = 8;

    let mut output = String::with_capacity(value.len().min(4096));
    let mut chars = value.chars().peekable();
    while let Some(current) = chars.next() {
        let mut count = 1usize;
        while chars.peek() == Some(&current) {
            chars.next();
            count += 1;
        }
        if count >= MIN_RUN {
            output.extend(std::iter::repeat_n(current, HEAD.min(count)));
            output.push_str(&format!(
                "...[连续重复 {} 个 `{}`]...",
                count,
                repeated_char_label(current)
            ));
            if count > HEAD {
                output.extend(std::iter::repeat_n(current, TAIL.min(count - HEAD)));
            }
        } else {
            output.extend(std::iter::repeat_n(current, count));
        }
    }
    output
}

fn cross_model_report_text(value: &str, maximum: usize) -> String {
    truncate_utf8_bytes(&collapse_repeated_char_runs(value), maximum)
}

pub(crate) fn cross_model_card_task(value: &str) -> String {
    truncate_utf8_bytes(value, CROSS_MODEL_CARD_TASK_BYTES)
}

pub(crate) fn cross_model_card_summary(value: &str) -> String {
    truncate_utf8_bytes(value, CROSS_MODEL_CARD_SUMMARY_BYTES)
}

fn cross_model_select_columns() -> &'static str {
    "child_session_id,parent_session_id,task,source_id,route_id,account_id,status,result,summary_delivered,summary_delivered_at,summary_acknowledged,summary_acknowledged_at,created_at,updated_at"
}

fn cross_model_child_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<super::CrossModelChild> {
    let summary_delivered: i64 = row.get(8)?;
    let summary_acknowledged: i64 = row.get(10)?;
    Ok(super::CrossModelChild {
        session_id: row.get(0)?,
        parent_session_id: row.get(1)?,
        task: row.get(2)?,
        source_id: row.get(3)?,
        route_id: row.get(4)?,
        account_id: row.get(5)?,
        status: row.get(6)?,
        result: row.get(7)?,
        summary_delivered: summary_delivered != 0,
        summary_delivered_at: row.get(9)?,
        summary_acknowledged: summary_acknowledged != 0,
        summary_acknowledged_at: row.get(11)?,
        created_at: row.get(12)?,
        updated_at: row.get(13)?,
    })
}

fn decode_attachments(raw: &str) -> Vec<crate::agent::AttachmentInput> {
    serde_json::from_str(raw).unwrap_or_default()
}

/// Validates a launch catalog selection (model alias / effort level):
/// trims, rejects empty values, control characters and over-long inputs.
/// Mirrors the desktop launch-dialog validation (model <= 160, effort <= 80).
fn normalize_selection(
    value: Option<String>,
    maximum: usize,
    message: &'static str,
) -> Result<Option<String>> {
    let Some(value) = value else {
        return Ok(None);
    };
    // Check the raw value: trimming must not launder an embedded newline.
    if value.chars().count() > maximum || value.chars().any(|c| c.is_control()) {
        return Err(Error::Invalid(message.into()));
    }
    let value = value.trim();
    if value.is_empty() {
        return Err(Error::Invalid(message.into()));
    }
    Ok(Some(value.to_owned()))
}

impl Store {
    pub(crate) fn register_cross_model_child(
        &mut self,
        child_session_id: &str,
        parent_session_id: &str,
        task: &str,
        source_id: &str,
        route_id: &str,
        account_id: &str,
    ) -> Result<super::CrossModelChild> {
        crate::database::validate_id(child_session_id)?;
        crate::database::validate_id(parent_session_id)?;
        crate::accounts::sources::validate_source_id(source_id)?;
        crate::accounts::sources::validate_source_id(route_id)?;
        crate::database::validate_id(account_id)?;
        crate::database::validate_text(task, 65_536, false)?;
        self.session(parent_session_id)?;
        self.session(child_session_id)?;
        let now = crate::database::now();
        self.connection.execute(
            "INSERT INTO cross_model_children(child_session_id,parent_session_id,task,source_id,route_id,account_id,status,result,created_at,updated_at) VALUES(?1,?2,?3,?4,?5,?6,'starting',NULL,?7,?7)",
            params![child_session_id,parent_session_id,task,source_id,route_id,account_id,now],
        )?;
        self.cross_model_child(child_session_id)
    }

    pub(crate) fn cross_model_child(
        &self,
        child_session_id: &str,
    ) -> Result<super::CrossModelChild> {
        crate::database::validate_id(child_session_id)?;
        self.connection
            .query_row(
                &format!(
                    "SELECT {} FROM cross_model_children WHERE child_session_id=?",
                    cross_model_select_columns()
                ),
                [child_session_id],
                cross_model_child_row,
            )
            .optional()?
            .ok_or(Error::NotFound)
    }

    pub(crate) fn list_cross_model_children(
        &self,
        parent_session_id: Option<&str>,
        status: Option<&str>,
        pending_result: bool,
    ) -> Result<Vec<super::CrossModelChild>> {
        if let Some(parent_session_id) = parent_session_id {
            crate::database::validate_id(parent_session_id)?;
        }
        if let Some(status) = status
            && super::CrossModelChildStatus::from_wire(status).is_none()
        {
            return Err(Error::Invalid("跨模型子任务状态无效".into()));
        }
        let mut conditions = Vec::new();
        let mut params = Vec::new();
        if let Some(parent) = parent_session_id {
            params.push(parent.to_owned());
            conditions.push(format!("parent_session_id=?{}", params.len()));
        }
        if let Some(status) = status {
            params.push(status.to_owned());
            conditions.push(format!("status=?{}", params.len()));
        }
        if pending_result {
            conditions.push(
                "status IN ('completed','failed','stopped') AND summary_delivered=1 AND summary_acknowledged=0".into(),
            );
        }
        let sql = format!(
            "SELECT {} FROM cross_model_children{} ORDER BY updated_at DESC,child_session_id",
            cross_model_select_columns(),
            if conditions.is_empty() {
                String::new()
            } else {
                format!(" WHERE {}", conditions.join(" AND "))
            },
        );
        let mut statement = self.connection.prepare(&sql)?;
        let rows =
            statement.query_map(rusqlite::params_from_iter(params), cross_model_child_row)?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Error::from)
    }

    pub(crate) fn cross_model_child_needs_reactivation(
        &self,
        parent_session_id: &str,
        child_session_id: &str,
    ) -> Result<bool> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(child_session_id)?;
        let current = self.cross_model_child(child_session_id)?;
        if current.parent_session_id != parent_session_id {
            return Err(Error::NotFound);
        }
        if !current.is_terminal() {
            return Err(Error::Conflict);
        }
        let head = self.session(child_session_id)?;
        let run = self.agent_run(child_session_id)?;
        if head.kind != SessionKind::Structured {
            return Err(Error::Conflict);
        }
        if run.active != (head.lifecycle == SessionLifecycle::Active) {
            return Err(Error::Conflict);
        }
        if !run.active && self.agent_execution_unknown(child_session_id)? {
            return Err(Error::Conflict);
        }
        Ok(!run.active)
    }

    pub(crate) fn reopen_cross_model_child(
        &mut self,
        parent_session_id: &str,
        child_session_id: &str,
        task: &str,
    ) -> Result<(super::CrossModelChild, bool)> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(child_session_id)?;
        crate::database::validate_text(task, 65_536, false)?;
        let current = self.cross_model_child(child_session_id)?;
        if current.parent_session_id != parent_session_id {
            return Err(Error::NotFound);
        }
        if !current.is_terminal() {
            return Err(Error::Conflict);
        }
        let head = self.session(child_session_id)?;
        let run = self.agent_run(child_session_id)?;
        if head.kind != SessionKind::Structured
            || run.active != (head.lifecycle == SessionLifecycle::Active)
            || (!run.active && self.agent_execution_unknown(child_session_id)?)
        {
            return Err(Error::Conflict);
        }
        let reactivated = !run.active;
        if reactivated {
            self.update_session_with(
                child_session_id,
                UpdateSession {
                    revision: head.revision,
                    title: None,
                    lifecycle: Some(SessionLifecycle::Active),
                    status: Some(SessionStatus::Idle),
                },
                |transaction| {
                    transaction.execute(
                        "UPDATE agent_runs SET active=1 WHERE session_id=?",
                        [child_session_id],
                    )?;
                    transaction.execute(
                        "UPDATE cross_model_children SET task=?1,status='starting',result=NULL,summary_delivered=0,summary_delivered_at=NULL,summary_acknowledged=0,summary_acknowledged_at=NULL,summary_claim_id=NULL,summary_claimed_at=NULL,task_generation=task_generation+1,task_turn=?2,updated_at=?3 WHERE child_session_id=?4",
                        params![task, run.turn + 1, crate::database::now(), child_session_id],
                    )?;
                    Ok(())
                },
            )?;
        } else {
            self.connection.execute(
                "UPDATE cross_model_children SET task=?1,status='starting',result=NULL,summary_delivered=0,summary_delivered_at=NULL,summary_acknowledged=0,summary_acknowledged_at=NULL,summary_claim_id=NULL,summary_claimed_at=NULL,task_generation=task_generation+1,task_turn=?2,updated_at=?3 WHERE child_session_id=?4",
                params![task, run.turn + 1, crate::database::now(), child_session_id],
            )?;
        }
        Ok((self.cross_model_child(child_session_id)?, reactivated))
    }

    /// Cross-model children are independently persisted sessions.  A daemon
    /// restart or an adapter edge case must not leave a completed provider
    /// turn stuck forever as `starting`, so the runtime periodically queries
    /// these rows and settles the ones whose session has reached a terminal
    /// state.
    pub(crate) fn unsettled_cross_model_children(&self) -> Result<Vec<super::CrossModelChild>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT child_session_id,parent_session_id,task,source_id,route_id,account_id,status,result,summary_delivered,summary_delivered_at,summary_acknowledged,summary_acknowledged_at,created_at,updated_at \
             FROM cross_model_children WHERE status IN ('starting','running') ORDER BY created_at,child_session_id",
        )?;
        let rows = statement.query_map([], cross_model_child_row)?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Error::from)
    }

    pub(crate) fn complete_cross_model_child(
        &mut self,
        child_session_id: &str,
        task_turn: i64,
        status: &str,
        result: Option<&str>,
    ) -> Result<super::CrossModelChild> {
        if task_turn <= 0 {
            return Err(Error::Invalid("跨模型子任务轮次无效".into()));
        }
        let Some(target_status) =
            super::CrossModelChildStatus::from_wire(status).filter(|status| status.is_terminal())
        else {
            return Err(Error::Invalid("跨模型子任务状态无效".into()));
        };
        if let Some(result) = result {
            // Final answers are multiline Markdown in the normal case.  Do
            // not run the strict single-line user-input validator here: it
            // rejects newlines and used to leave an otherwise completed
            // cross-model child permanently in `starting`.
            if result.len() > 65_536 {
                return Err(Error::Invalid("跨模型子任务摘要过长".into()));
            }
        }
        let current = self.cross_model_child(child_session_id)?;
        if self.cross_model_child_task_turn(child_session_id)? != task_turn {
            return Err(Error::Conflict);
        }
        if current.is_terminal() {
            return Ok(current);
        }
        let updated = self.connection.execute(
            "UPDATE cross_model_children SET status=?1,result=?2,updated_at=?3 WHERE child_session_id=?4 AND task_turn=?5 AND status IN ('starting','running')",
            params![target_status.as_str(),result,crate::database::now(),child_session_id,task_turn],
        )?;
        if updated != 1 {
            return Err(Error::Conflict);
        }
        self.cross_model_child(child_session_id)
    }

    pub(crate) fn mark_cross_model_child_running(
        &mut self,
        child_session_id: &str,
    ) -> Result<super::CrossModelChild> {
        crate::database::validate_id(child_session_id)?;
        let updated = self.connection.execute(
            "UPDATE cross_model_children SET status='running',updated_at=?1 WHERE child_session_id=?2 AND status='starting'",
            params![crate::database::now(), child_session_id],
        )?;
        if updated > 1 {
            return Err(Error::Conflict);
        }
        self.cross_model_child(child_session_id)
    }

    fn cross_model_child_turn_text(
        &self,
        child_session_id: &str,
        max_bytes: usize,
    ) -> Result<Option<String>> {
        crate::database::validate_id(child_session_id)?;
        let Some(task_turn): Option<i64> = self
            .connection
            .query_row(
                "SELECT task_turn FROM cross_model_children WHERE child_session_id=?",
                [child_session_id],
                |row| row.get(0),
            )
            .optional()?
        else {
            return Ok(None);
        };
        let turn_id = format!("turn{task_turn}");

        // 1. Prefer `finalAnswer = 1` assistant message segment(s) in chronological order.
        let final_ids: Vec<String> = {
            let mut stmt = self.connection.prepare_cached(
                "SELECT id FROM timeline_records WHERE session_id=?1 AND turn_id=?2 AND json_extract(body,'$.kind')='message' AND json_extract(body,'$.role')='assistant' AND coalesce(json_extract(body,'$.finalAnswer'),0)=1 ORDER BY position ASC",
            )?;
            stmt.query_map(params![child_session_id, &turn_id], |row| row.get(0))?
                .collect::<std::result::Result<Vec<_>, _>>()?
        };
        if !final_ids.is_empty() {
            let mut parts = Vec::with_capacity(final_ids.len());
            for record_id in final_ids {
                let page =
                    self.timeline_text(child_session_id, &record_id, TimelineTextQuery::default())?;
                if !page.text.trim().is_empty() {
                    parts.push(page.text);
                }
            }
            if !parts.is_empty() {
                let joined = parts.join("\n\n");
                return Ok(Some(super::store::truncate_utf8_bytes(&joined, max_bytes)));
            }
        }

        // 2. Fall back to the latest error record in the task turn (e.g. 401/429/CLI crash).
        if let Some(error_id) = self
            .connection
            .query_row(
                "SELECT id FROM timeline_records WHERE session_id=?1 AND turn_id=?2 AND json_extract(body,'$.kind')='error' ORDER BY position DESC LIMIT 1",
                params![child_session_id, &turn_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?
        {
            let page =
                self.timeline_text(child_session_id, &error_id, TimelineTextQuery::default())?;
            if !page.text.trim().is_empty() {
                return Ok(Some(super::store::truncate_utf8_bytes(
                    &page.text, max_bytes,
                )));
            }
        }

        // 3. Fall back to `agent.driver_error` event message for this turn if recorded.
        let scope = format!("timeline:{child_session_id}");
        let error_entity = format!("{turn_id}-error");
        if let Some(driver_msg) = self
            .connection
            .query_row(
                "SELECT json_extract(payload,'$.message') FROM change_events WHERE scope=?1 AND kind='agent.driver_error' AND entity_id=?2 ORDER BY seq DESC LIMIT 1",
                params![scope, error_entity],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()?
            .flatten()
            .filter(|msg| !msg.trim().is_empty())
        {
            return Ok(Some(super::store::truncate_utf8_bytes(
                &driver_msg, max_bytes,
            )));
        }

        // 4. Fall back to the last non-final assistant message in the task turn.
        if let Some(assistant_id) = self
            .connection
            .query_row(
                "SELECT id FROM timeline_records WHERE session_id=?1 AND turn_id=?2 AND json_extract(body,'$.kind')='message' AND json_extract(body,'$.role')='assistant' ORDER BY position DESC LIMIT 1",
                params![child_session_id, &turn_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?
        {
            let page = self.timeline_text(
                child_session_id,
                &assistant_id,
                TimelineTextQuery::default(),
            )?;
            if !page.text.trim().is_empty() {
                return Ok(Some(super::store::truncate_utf8_bytes(
                    &page.text, max_bytes,
                )));
            }
        }

        Ok(None)
    }

    pub(crate) fn cross_model_child_summary(
        &self,
        child_session_id: &str,
    ) -> Result<Option<String>> {
        self.cross_model_child_turn_text(child_session_id, 65_536)
    }

    pub(crate) fn cross_model_child_result(&self, child_session_id: &str) -> Result<String> {
        if let Some(text) = self.cross_model_child_turn_text(child_session_id, 65_536)? {
            return Ok(text);
        }
        let stored: Option<String> = self
            .connection
            .query_row(
                "SELECT result FROM cross_model_children WHERE child_session_id=? AND status IN ('completed','failed','stopped')",
                [child_session_id],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()?
            .flatten()
            .filter(|text| !text.trim().is_empty());
        Ok(stored
            .map(|text| truncate_utf8_bytes(&text, 65_536))
            .unwrap_or_default())
    }

    /// How the last finished turn ended, with its final answer.
    pub(crate) fn last_turn_answer(
        &self,
        session_id: &str,
        max_bytes: usize,
    ) -> Result<Option<(String, Option<String>)>> {
        crate::database::validate_id(session_id)?;
        let Some((turn_id, finish)) = self
            .connection
            .query_row(
                "SELECT turn_id,json_extract(body,'$.finish') FROM timeline_records WHERE session_id=?1 AND json_extract(body,'$.kind')='turn_end' ORDER BY position DESC LIMIT 1",
                [session_id],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
            )
            .optional()?
        else {
            return Ok(None);
        };
        let ids: Vec<String> = self
            .connection
            .prepare_cached(
                "SELECT id FROM timeline_records WHERE session_id=?1 AND turn_id=?2 AND json_extract(body,'$.kind')='message' AND json_extract(body,'$.role')='assistant' AND coalesce(json_extract(body,'$.finalAnswer'),0)=1 ORDER BY position ASC",
            )?
            .query_map(params![session_id, &turn_id], |row| row.get(0))?
            .collect::<std::result::Result<_, _>>()?;
        let mut answer = String::new();
        for id in ids {
            if !answer.is_empty() {
                answer.push_str("\n\n");
            }
            let mut query = TimelineTextQuery::default();
            loop {
                let page = self.timeline_text(session_id, &id, query)?;
                answer.push_str(&page.text);
                if answer.len() > max_bytes {
                    return Ok(Some((
                        finish,
                        Some(truncate_utf8_bytes(&answer, max_bytes) + "\n…"),
                    )));
                }
                let Some(next) = page.next_part else { break };
                query = TimelineTextQuery {
                    part: Some(next),
                    generation: Some(page.generation),
                };
            }
        }
        Ok(Some((finish, (!answer.is_empty()).then_some(answer))))
    }

    pub(crate) fn cross_model_child_diffs(&self, child_session_id: &str) -> Result<Vec<FileDiff>> {
        crate::database::validate_id(child_session_id)?;
        self.connection
            .query_row(
                "SELECT body FROM timeline_records WHERE session_id=?1 AND turn_id='turn' || (SELECT task_turn FROM cross_model_children WHERE child_session_id=?1) AND json_extract(body,'$.kind')='turn_end' ORDER BY position DESC LIMIT 1",
                [child_session_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?
            .map(|body| {
                let body: TimelineBody = serde_json::from_str(&body)?;
                match body {
                    TimelineBody::TurnEnd { diffs, .. } => Ok(diffs),
                    _ => Ok(Vec::new()),
                }
            })
            .transpose()
            .map(|value| value.unwrap_or_default())
    }

    pub(crate) fn cross_model_child_task_turn(&self, child_session_id: &str) -> Result<i64> {
        crate::database::validate_id(child_session_id)?;
        self.connection
            .query_row(
                "SELECT task_turn FROM cross_model_children WHERE child_session_id=?",
                [child_session_id],
                |row| row.get(0),
            )
            .optional()?
            .ok_or(Error::NotFound)
    }

    /// Claim every newly-terminal child exactly once and build an incremental
    /// report. Running siblings never block a completed result; the report
    /// produced for the last terminal child carries the all-finished marker.
    pub(crate) fn claim_cross_model_fan_in(
        &mut self,
        parent_session_id: &str,
    ) -> Result<Option<CrossModelFanIn>> {
        crate::database::validate_id(parent_session_id)?;
        let now = crate::database::now();
        let expired_before = now.saturating_sub(CROSS_MODEL_FAN_IN_CLAIM_LEASE_MILLIS);
        let transaction = self.connection.transaction()?;
        transaction.execute(
            "DELETE FROM agent_message_queue WHERE session_id=?1 AND cross_model_claim_id IN ( \
                 SELECT summary_claim_id FROM cross_model_children \
                 WHERE parent_session_id=?1 AND summary_delivered=0 AND summary_claim_id IS NOT NULL \
                 AND (summary_claimed_at IS NULL OR summary_claimed_at<=?2) \
             )",
            params![parent_session_id, expired_before],
        )?;
        transaction.execute(
            "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 \
             WHERE parent_session_id=?2 AND summary_delivered=0 AND summary_claim_id IS NOT NULL \
             AND (summary_claimed_at IS NULL OR summary_claimed_at<=?3)",
            params![now, parent_session_id, expired_before],
        )?;
        let pending: i64 = transaction.query_row(
            "SELECT count(*) FROM cross_model_children WHERE parent_session_id=? AND status IN ('starting','running')",
            [parent_session_id], |row| row.get(0),
        )?;
        let undelivered: i64 = transaction.query_row(
            "SELECT count(*) FROM cross_model_children WHERE parent_session_id=? AND summary_delivered=0 AND summary_claim_id IS NULL AND status IN ('completed','failed','stopped')",
            [parent_session_id], |row| row.get(0),
        )?;
        if undelivered == 0 {
            transaction.commit()?;
            return Ok(None);
        }
        // Coalesce newly completed sibling results with any still-unpopped
        // queued fan-in report for this parent so a busy parent receives one
        // combined fan-in turn instead of N consecutive turns.
        let unpopped_released = transaction.execute(
            "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 \
             WHERE parent_session_id=?2 AND summary_delivered=0 AND summary_claim_id IN ( \
                 SELECT cross_model_claim_id FROM agent_message_queue \
                 WHERE session_id=?2 AND cross_model_claim_id IS NOT NULL \
             )",
            params![now, parent_session_id],
        )?;
        if unpopped_released > 0 {
            transaction.execute(
                "DELETE FROM agent_message_queue WHERE session_id=?1 AND cross_model_claim_id IS NOT NULL",
                [parent_session_id],
            )?;
        }
        let undelivered: i64 = transaction.query_row(
            "SELECT count(*) FROM cross_model_children WHERE parent_session_id=? AND summary_delivered=0 AND summary_claim_id IS NULL AND status IN ('completed','failed','stopped')",
            [parent_session_id], |row| row.get(0),
        )?;
        let mut rows = Vec::new();
        {
            let mut statement = transaction.prepare_cached(
                "SELECT child_session_id,task_generation,status,source_id,route_id,task,coalesce(result,'') FROM cross_model_children WHERE parent_session_id=? AND summary_delivered=0 AND summary_claim_id IS NULL AND status IN ('completed','failed','stopped') ORDER BY updated_at,child_session_id LIMIT ?2",
            )?;
            for row in statement.query_map(
                params![parent_session_id, CROSS_MODEL_REPORT_CHILDREN as i64],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, i64>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, String>(3)?,
                        row.get::<_, String>(4)?,
                        row.get::<_, String>(5)?,
                        row.get::<_, String>(6)?,
                    ))
                },
            )? {
                rows.push(row?);
            }
        }
        if rows.is_empty() {
            transaction.rollback()?;
            return Ok(None);
        }
        let claims = rows
            .iter()
            .map(|(session_id, generation, ..)| (session_id.clone(), *generation))
            .collect::<Vec<_>>();
        let claim_id = format!("cross-fan-in-{}", uuid::Uuid::new_v4().simple());
        let claimed_at = crate::database::now();
        for (child_session_id, generation) in &claims {
            let claimed = transaction.execute(
                "UPDATE cross_model_children SET summary_claim_id=?1,summary_claimed_at=?2,updated_at=?2 WHERE parent_session_id=?3 AND child_session_id=?4 AND task_generation=?5 AND summary_delivered=0 AND summary_claim_id IS NULL",
                params![claim_id, claimed_at, parent_session_id, child_session_id, generation],
            )?;
            if claimed != 1 {
                transaction.rollback()?;
                return Ok(None);
            }
        }
        transaction.commit()?;
        let remaining_terminal = undelivered.saturating_sub(rows.len() as i64);
        let mut report = if pending == 0 && remaining_terminal == 0 {
            String::from(
                "跨模型子 Agent 最终 fan-in：本批所有子任务均已结束。请整合结果并继续主任务；不要未经核验直接采纳。\n",
            )
        } else if remaining_terminal > 0 {
            format!(
                "跨模型子 Agent 增量 fan-in：以下子任务刚刚结束；另有 {remaining_terminal} 个已结束结果等待下一批投递，{pending} 个子任务仍在运行。你可以先处理这些结果；不要未经核验直接采纳。\n"
            )
        } else {
            format!(
                "跨模型子 Agent 增量 fan-in：以下子任务刚刚结束，仍有 {pending} 个子任务运行中。你可以先处理这些结果，或继续等待后续 fan-in；不要未经核验直接采纳。\n"
            )
        };
        let row_count = rows.len();
        for (index, (session_id, _generation, status, source, route, task, result)) in
            rows.into_iter().enumerate()
        {
            // Share the remaining UTF-8 byte budget fairly across every row
            // so all claimed children are represented and send() can always
            // accept the resulting prompt.
            let remaining_rows = row_count - index;
            let section_budget = (CROSS_MODEL_REPORT_BYTES - report.len()) / remaining_rows;
            let prefix = format!(
                "\n[子任务 {} · {} · {}/{} · 会话 {}]\n任务：",
                index + 1,
                status,
                source,
                route,
                session_id,
            );
            let separator = "\n结果：";
            let suffix = "\n";
            let fixed = prefix.len() + separator.len() + suffix.len();
            let content_budget = section_budget.saturating_sub(fixed);
            let task_budget = content_budget.min(1_800).min(content_budget / 3);
            let task = cross_model_report_text(&task, task_budget);
            let result = if result.is_empty() {
                "（没有可用摘要）".to_owned()
            } else {
                cross_model_report_text(&result, content_budget.saturating_sub(task.len()))
            };
            report.push_str(&prefix);
            report.push_str(&task);
            report.push_str(separator);
            report.push_str(&cross_model_report_text(
                &result,
                section_budget
                    .saturating_sub(prefix.len() + task.len() + separator.len() + suffix.len()),
            ));
            report.push_str(suffix);
        }
        debug_assert!(report.len() <= CROSS_MODEL_REPORT_BYTES);
        Ok(Some(CrossModelFanIn {
            report,
            claim_id,
            children: claims,
        }))
    }

    /// Complete a reserved fan-in after its report has actually started a
    /// parent turn (or was fully written to a PTY parent). Queued reports do
    /// not reach this state merely because enqueueing succeeded.
    pub(crate) fn mark_cross_model_fan_in_delivered(
        &mut self,
        parent_session_id: &str,
        claim_id: &str,
    ) -> Result<usize> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(claim_id)?;
        let now = crate::database::now();
        let changed = self.connection.execute(
            "UPDATE cross_model_children SET summary_delivered=1,summary_delivered_at=?1,updated_at=?1 WHERE parent_session_id=?2 AND summary_claim_id=?3 AND summary_delivered=0",
            params![now, parent_session_id, claim_id],
        )?;
        Ok(changed)
    }

    /// Heartbeat active queued/in-flight fan-in claims while the parent session
    /// is actively running so a >60s parent turn never causes lease expiry and
    /// duplicate fan-in turns.
    pub(crate) fn renew_cross_model_fan_in_claims(
        &mut self,
        parent_session_id: &str,
    ) -> Result<usize> {
        crate::database::validate_id(parent_session_id)?;
        let now = crate::database::now();
        let changed = self.connection.execute(
            "UPDATE cross_model_children SET summary_claimed_at=?1,updated_at=?1 \
             WHERE parent_session_id=?2 AND summary_delivered=0 AND summary_claim_id IS NOT NULL \
             AND summary_claim_id IN ( \
                 SELECT cross_model_claim_id FROM agent_message_queue \
                 WHERE session_id=?2 AND cross_model_claim_id IS NOT NULL \
             )",
            params![now, parent_session_id],
        )?;
        Ok(changed)
    }

    /// A provider launch failed after the parent prompt was persisted but
    /// before the provider could consume it. Restore the queued claim so the
    /// same report can be retried without becoming a false delivery.
    pub(crate) fn rollback_cross_model_fan_in_delivery(
        &mut self,
        parent_session_id: &str,
        claim_id: &str,
    ) -> Result<usize> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(claim_id)?;
        let now = crate::database::now();
        let changed = self.connection.execute(
            "UPDATE cross_model_children SET summary_delivered=0,summary_delivered_at=NULL,updated_at=?1 WHERE parent_session_id=?2 AND summary_claim_id=?3 AND summary_delivered=1 AND summary_acknowledged=0",
            params![now, parent_session_id, claim_id],
        )?;
        Ok(changed)
    }

    pub(crate) fn release_cross_model_fan_in_claim(
        &mut self,
        parent_session_id: &str,
        claim_id: &str,
    ) -> Result<usize> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(claim_id)?;
        let now = crate::database::now();
        let changed = self.connection.execute(
            "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 WHERE parent_session_id=?2 AND summary_claim_id=?3 AND summary_delivered=0",
            params![now, parent_session_id, claim_id],
        )?;
        Ok(changed)
    }

    /// Claims with no durable queue row were interrupted before the report
    /// reached its parent. This is called during startup recovery, before new
    /// fan-in work begins, so those terminal results become retryable.
    pub(crate) fn release_orphaned_cross_model_fan_in_claims(&mut self) -> Result<usize> {
        let now = crate::database::now();
        let changed = self.connection.execute(
            "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 \
             WHERE summary_delivered=0 AND summary_claim_id IS NOT NULL \
             AND NOT EXISTS (SELECT 1 FROM agent_message_queue q WHERE q.cross_model_claim_id=cross_model_children.summary_claim_id)",
            [now],
        )?;
        Ok(changed)
    }

    /// Persist a one-shot parent wakeup. The delay is represented as an
    /// absolute wall-clock deadline so it survives daemon restarts.
    pub(crate) fn schedule_cross_model_check(
        &mut self,
        parent_session_id: &str,
        delay_seconds: i64,
    ) -> Result<super::CrossModelCheck> {
        crate::database::validate_id(parent_session_id)?;
        if !(1..=7 * 24 * 60 * 60).contains(&delay_seconds) {
            return Err(Error::Invalid("检查延时必须在 1 秒到 7 天之间".into()));
        }
        self.session(parent_session_id)?;
        let now = crate::database::now();
        let due_at = now
            .checked_add(delay_seconds.saturating_mul(1_000))
            .ok_or_else(|| Error::Invalid("检查时间无效".into()))?;
        let id = format!("cross-check-{}", uuid::Uuid::new_v4().simple());
        self.connection.execute(
            "INSERT INTO cross_model_checks(id,parent_session_id,due_at,state,claimed_at,created_at,delivered_at) VALUES(?1,?2,?3,'pending',NULL,?4,NULL)",
            params![id, parent_session_id, due_at, now],
        )?;
        Ok(super::CrossModelCheck {
            id,
            parent_session_id: parent_session_id.to_owned(),
            due_at,
            state: "pending".into(),
            created_at: now,
        })
    }

    /// Claim the next due check, including a claim whose delivery lease
    /// expired after a daemon crash, and snapshot all current child states.
    pub(crate) fn claim_due_cross_model_check(
        &mut self,
        lease_millis: i64,
    ) -> Result<Option<ClaimedCrossModelCheck>> {
        if lease_millis <= 0 {
            return Err(Error::Invalid("检查租约无效".into()));
        }
        let now = crate::database::now();
        let stale_before = now.saturating_sub(lease_millis);
        let candidate = self
            .connection
            .query_row(
                "SELECT id,parent_session_id,due_at,state,created_at FROM cross_model_checks \
                 WHERE (state='pending' AND due_at<=?1) OR (state='claimed' AND claimed_at<=?2) \
                 ORDER BY due_at,id LIMIT 1",
                params![now, stale_before],
                |row| {
                    Ok(super::CrossModelCheck {
                        id: row.get(0)?,
                        parent_session_id: row.get(1)?,
                        due_at: row.get(2)?,
                        state: row.get(3)?,
                        created_at: row.get(4)?,
                    })
                },
            )
            .optional()?;
        let Some(mut check) = candidate else {
            return Ok(None);
        };
        let claimed = self.connection.execute(
            "UPDATE cross_model_checks SET state='claimed',claimed_at=?1 \
             WHERE id=?2 AND ((state='pending' AND due_at<=?1) OR (state='claimed' AND claimed_at<=?3))",
            params![now, check.id, stale_before],
        )?;
        if claimed != 1 {
            return Ok(None);
        }
        check.state = "claimed".into();

        let (total, starting, running, completed, failed, stopped) = self.connection.query_row(
            "SELECT count(*), \
             coalesce(sum(status='starting'),0),coalesce(sum(status='running'),0), \
             coalesce(sum(status='completed'),0),coalesce(sum(status='failed'),0), \
             coalesce(sum(status='stopped'),0) \
             FROM cross_model_children WHERE parent_session_id=?1",
            [&check.parent_session_id],
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, i64>(1)?,
                    row.get::<_, i64>(2)?,
                    row.get::<_, i64>(3)?,
                    row.get::<_, i64>(4)?,
                    row.get::<_, i64>(5)?,
                ))
            },
        )?;
        let mut rows = Vec::new();
        {
            let mut statement = self.connection.prepare_cached(
                "SELECT child_session_id,task_generation,status,task,coalesce(result,'') \
                 FROM cross_model_children WHERE parent_session_id=?1 AND status IN ('starting','running') \
                 ORDER BY updated_at DESC,child_session_id LIMIT ?2",
            )?;
            for row in statement.query_map(
                params![&check.parent_session_id, CROSS_MODEL_REPORT_CHILDREN as i64],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, i64>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, String>(3)?,
                        row.get::<_, String>(4)?,
                    ))
                },
            )? {
                rows.push(row?);
            }
        }
        let mut report = format!(
            "跨模型子 Agent 定时检查（检查 {}）：共 {} 个；starting {}，running {}，completed {}，failed {}，stopped {}。请根据当前状态继续主任务；仍在运行的子任务无需重复派发。\n",
            check.id, total, starting, running, completed, failed, stopped,
        );
        if rows.is_empty() {
            if total == 0 {
                report.push_str("当前主会话没有跨模型子 Agent。\n");
            } else {
                report.push_str("当前没有仍在运行的子任务；已结束结果由 fan-in 单独交付，定时检查不重复列出已交付内容。\n");
            }
        } else if total > rows.len() as i64 {
            report.push_str(&format!(
                "以下仅列出仍在运行的 {} 个子任务；已结束结果由 fan-in 单独交付，汇总数量覆盖全部子任务。\n",
                rows.len()
            ));
        }
        let row_count = rows.len();
        for (index, (session_id, generation, status, task, result)) in rows.into_iter().enumerate()
        {
            let remaining_rows = row_count - index;
            let section_budget = (CROSS_MODEL_REPORT_BYTES - report.len()) / remaining_rows;
            let prefix = format!(
                "\n[子任务 {} · generation {} · {} · 会话 {}]\n任务：",
                index + 1,
                generation,
                status,
                session_id
            );
            let separator = "\n最近结果：";
            let suffix = "\n";
            let fixed = prefix.len() + separator.len() + suffix.len();
            let content_budget = section_budget.saturating_sub(fixed);
            let task_budget = content_budget.min(1_800).min(content_budget / 3);
            let task = cross_model_report_text(&task, task_budget);
            let result = if result.is_empty() {
                "（尚无最终结果）".to_owned()
            } else {
                cross_model_report_text(&result, content_budget.saturating_sub(task.len()))
            };
            report.push_str(&prefix);
            report.push_str(&task);
            report.push_str(separator);
            report.push_str(&cross_model_report_text(
                &result,
                section_budget
                    .saturating_sub(prefix.len() + task.len() + separator.len() + suffix.len()),
            ));
            report.push_str(suffix);
        }
        debug_assert!(report.len() <= CROSS_MODEL_REPORT_BYTES);
        Ok(Some((check, report)))
    }

    pub(crate) fn mark_cross_model_check_delivered(&mut self, id: &str) -> Result<()> {
        crate::database::validate_id(id)?;
        let changed = self.connection.execute(
            "UPDATE cross_model_checks SET state='delivered',delivered_at=?1 WHERE id=?2 AND state='claimed'",
            params![crate::database::now(), id],
        )?;
        if changed != 1 {
            return Err(Error::Conflict);
        }
        Ok(())
    }

    pub(crate) fn release_cross_model_check(&mut self, id: &str) -> Result<()> {
        crate::database::validate_id(id)?;
        let changed = self.connection.execute(
            "UPDATE cross_model_checks SET state='pending',claimed_at=NULL WHERE id=?1 AND state='claimed'",
            [id],
        )?;
        if changed != 1 {
            return Err(Error::Conflict);
        }
        Ok(())
    }

    /// Undo a fan-in claim when delivery to the parent did not happen.  The
    /// report stays durable and can be retried after a transient daemon or
    /// terminal-host failure.
    pub(crate) fn release_cross_model_fan_in(
        &mut self,
        parent_session_id: &str,
        claim_id: &str,
        claims: &[(String, i64)],
    ) -> Result<()> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(claim_id)?;
        let transaction = self.connection.transaction()?;
        for (child_session_id, generation) in claims {
            crate::database::validate_id(child_session_id)?;
            transaction.execute(
                "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 WHERE parent_session_id=?2 AND child_session_id=?3 AND task_generation=?4 AND summary_delivered=0 AND summary_claim_id=?5",
                params![crate::database::now(), parent_session_id, child_session_id, generation, claim_id],
            )?;
        }
        transaction.commit()?;
        Ok(())
    }

    /// Active parents with fully-terminal children whose report has not yet
    /// reached the parent. Archived parents retain their truthful pending
    /// state but cannot accept an automatic turn.
    pub(crate) fn pending_cross_model_fan_in_parents(&self) -> Result<Vec<String>> {
        self.pending_cross_model_fan_in_parents_limit(None, i64::MAX)
    }

    pub(crate) fn pending_cross_model_fan_in_parents_limit(
        &self,
        after_parent: Option<&str>,
        limit: i64,
    ) -> Result<Vec<String>> {
        if limit <= 0 {
            return Err(Error::Invalid("fan-in retry limit is invalid".into()));
        }
        if let Some(parent) = after_parent {
            crate::database::validate_id(parent)?;
        }
        let expired_before =
            crate::database::now().saturating_sub(CROSS_MODEL_FAN_IN_CLAIM_LEASE_MILLIS);
        let mut statement = self.connection.prepare_cached(
            "SELECT c.parent_session_id FROM cross_model_children c \
             JOIN session_heads h ON h.id=c.parent_session_id \
             WHERE h.lifecycle='active' AND (?1 IS NULL OR c.parent_session_id>?1) \
             GROUP BY c.parent_session_id \
             HAVING sum(c.summary_delivered=0 AND (c.summary_claim_id IS NULL OR c.summary_claimed_at IS NULL OR c.summary_claimed_at<=?3) AND c.status IN ('completed','failed','stopped'))>0 \
             ORDER BY c.parent_session_id LIMIT ?2",
        )?;
        statement
            .query_map(params![after_parent, limit, expired_before], |row| {
                row.get(0)
            })?
            .collect::<std::result::Result<Vec<String>, _>>()
            .map_err(Error::from)
    }

    pub(crate) fn acknowledge_cross_model_child(
        &mut self,
        parent_session_id: &str,
        child_session_id: &str,
    ) -> Result<super::CrossModelChild> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(child_session_id)?;
        let current = self.cross_model_child(child_session_id)?;
        if current.parent_session_id != parent_session_id {
            return Err(Error::NotFound);
        }
        if !current.is_terminal() {
            return Err(Error::Conflict);
        }
        if !current.summary_delivered {
            return Err(Error::Conflict);
        }
        let now = crate::database::now();
        let expired_before = now.saturating_sub(CROSS_MODEL_FAN_IN_CLAIM_LEASE_MILLIS);
        let changed = self.connection.execute(
            "UPDATE cross_model_children SET summary_acknowledged=1,summary_acknowledged_at=?1,updated_at=?1 WHERE parent_session_id=?2 AND child_session_id=?3 AND summary_delivered=1 AND NOT (summary_claim_id IS NOT NULL AND summary_delivered=0 AND summary_claimed_at>?4)",
            params![now, parent_session_id, child_session_id, expired_before],
        )?;
        if changed != 1 {
            return Err(Error::Conflict);
        }
        self.cross_model_child(child_session_id)
    }

    pub(crate) fn reset_cross_model_delivery(
        &mut self,
        parent_session_id: &str,
        child_session_id: &str,
    ) -> Result<super::CrossModelChild> {
        crate::database::validate_id(parent_session_id)?;
        crate::database::validate_id(child_session_id)?;
        let current = self.cross_model_child(child_session_id)?;
        if current.parent_session_id != parent_session_id {
            return Err(Error::NotFound);
        }
        if !current.is_terminal() {
            return Err(Error::Conflict);
        }
        let now = crate::database::now();
        let transaction = self.connection.transaction()?;
        let claim_id: Option<String> = transaction.query_row(
            "SELECT summary_claim_id FROM cross_model_children WHERE parent_session_id=?1 AND child_session_id=?2",
            params![parent_session_id, child_session_id],
            |row| row.get(0),
        )?;
        if let Some(claim_id) = claim_id {
            transaction.execute(
                "DELETE FROM agent_message_queue WHERE cross_model_claim_id=?1",
                [&claim_id],
            )?;
            transaction.execute(
                "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 WHERE summary_claim_id=?2 AND summary_delivered=0",
                params![now, claim_id],
            )?;
        }
        transaction.execute(
            "UPDATE cross_model_children SET summary_delivered=0,summary_delivered_at=NULL,summary_acknowledged=0,summary_acknowledged_at=NULL,summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 WHERE parent_session_id=?2 AND child_session_id=?3",
            params![now, parent_session_id, child_session_id],
        )?;
        transaction.commit()?;
        self.cross_model_child(child_session_id)
    }

    pub fn create_agent_session(
        &mut self,
        input: CreateAgentSession,
        policy: ApprovalPolicy,
    ) -> Result<SessionHead> {
        self.create_agent_session_with_id(input, policy, None)
    }

    pub(crate) fn create_agent_session_with_id(
        &mut self,
        input: CreateAgentSession,
        policy: ApprovalPolicy,
        id: Option<String>,
    ) -> Result<SessionHead> {
        self.create_agent_session_with_history(input, policy, id, None)
    }

    pub(crate) fn create_agent_session_with_history(
        &mut self,
        input: CreateAgentSession,
        policy: ApprovalPolicy,
        id: Option<String>,
        history: Option<(String, i64)>,
    ) -> Result<SessionHead> {
        let mode = match input.mode.as_deref() {
            Some(value) => PermissionMode::from_wire(value)?,
            None => PermissionMode::Default,
        };
        let model = normalize_selection(input.model, 300, "模型无效")?;
        let effort = normalize_selection(input.effort, 80, "思考强度无效")?;
        let agent_preset = normalize_selection(input.agent_preset, 300, "Agent 预设无效")?;
        let native_id = input
            .resume
            .map(|resume| resume.id)
            .map(|id| normalize_selection(Some(id), 256, "原生会话 ID 无效"))
            .transpose()?
            .flatten();
        // The native id collapses to NULL; anything else must reference a
        // surviving managed account so sessions never bind to a deleted row.
        let account_id = match input.account_id.as_deref() {
            None
            | Some(crate::accounts::NATIVE_CLAUDE_ID)
            | Some(crate::agent::NATIVE_CODEX_ID)
            | Some(crate::accounts::NATIVE_PI_ID)
            | Some(crate::accounts::NATIVE_AGY_ID) => None,
            Some(id) => {
                crate::database::validate_id(id)?;
                let _record = self.managed_account(id)?;
                Some(id.to_owned())
            }
        };
        let agent = input.agent;
        self.create_session_with_launch(
            CreateSession {
                agent,
                kind: SessionKind::Structured,
                title: input.title,
                workspace: input.workspace,
            },
            id,
            SessionLaunchOptions {
                account_id: account_id.clone().or_else(|| match agent {
                    AgentKind::Codex => Some(crate::agent::NATIVE_CODEX_ID.into()),
                    AgentKind::Claude => Some(crate::accounts::NATIVE_CLAUDE_ID.into()),
                    AgentKind::Pi => Some(crate::accounts::NATIVE_PI_ID.into()),
                    AgentKind::Agy => Some(crate::accounts::NATIVE_AGY_ID.into()),
                    _ => None,
                }),
                model: model.clone(),
                effort: effort.clone(),
                approval_policy: Some(policy.to_terminal_policy()),
            },
            |tx, head| {
                tx.execute(
                    "INSERT INTO agent_runs(session_id,agent,active,approval_policy,permission_mode,turn,native_id,model,effort,account_id,agent_preset) \
                     VALUES(?1,?2,1,?3,?4,0,?5,?6,?7,?8,?9)",
                    params![head.id, crate::database::label(agent)?, policy.label(), mode.label(), native_id, model, effort, account_id, agent_preset],
                )?;
                if let Some((source, turn)) = history {
                    let (current_turn, status): (i64, String) = tx.query_row(
                        "SELECT a.turn,json_extract(s.payload,'$.status') FROM agent_runs a JOIN session_heads s ON s.id=a.session_id WHERE a.session_id=?1", [&source], |r| Ok((r.get(0)?, r.get(1)?)))?;
                    if current_turn != turn || !matches!(status.as_str(), "idle" | "completed") { return Err(Error::Conflict); }
                    tx.execute("INSERT INTO content_heads(session_id,id,bytes) SELECT ?1,id,bytes FROM content_heads WHERE session_id=?2", params![head.id, source])?;
                    tx.execute("INSERT INTO content_chunks(session_id,content_id,offset,body) SELECT ?1,content_id,offset,body FROM content_chunks WHERE session_id=?2", params![head.id, source])?;
                    tx.execute("INSERT INTO timeline_heads(session_id,position) SELECT ?1,position FROM timeline_heads WHERE session_id=?2", params![head.id, source])?;
                    tx.execute("INSERT INTO timeline_records(session_id,id,turn_id,position,revision,generation,body,preview,subagent_id) SELECT ?1,id,turn_id,position,revision,generation,body,preview,subagent_id FROM timeline_records WHERE session_id=?2", params![head.id, source])?;
                    tx.execute("INSERT INTO agent_subagents(session_id,subagent_id,name,role,task,status,can_message,summary,created_at,updated_at) SELECT ?1,subagent_id,name,role,task,status,0,summary,created_at,updated_at FROM agent_subagents WHERE session_id=?2", params![head.id, source])?;
                    let old_scope = format!("timeline:{source}");
                    let new_scope = format!("timeline:{}", head.id);
                    tx.execute("INSERT INTO stream_heads(scope,last_seq,floor_seq) SELECT ?1,last_seq,floor_seq FROM stream_heads WHERE scope=?2", params![new_scope, old_scope])?;
                    tx.execute("INSERT INTO change_events(scope,seq,kind,entity_id,payload) SELECT ?1,seq,kind,entity_id,payload FROM change_events WHERE scope=?2", params![new_scope, old_scope])?;
                    tx.execute("UPDATE agent_runs SET turn=?2 WHERE session_id=?1", params![head.id, turn])?;
                }
                Ok(())
            },
        )
    }

    pub(crate) fn agent_execution_unknown(&self, id: &str) -> Result<bool> {
        self.connection
            .query_row(
                "SELECT execution_unknown=1 FROM agent_runs WHERE session_id=?1",
                [id],
                |row| row.get(0),
            )
            .optional()?
            .ok_or(Error::NotFound)
    }

    pub(crate) fn resume_archived_agent(&mut self, id: &str) -> Result<SessionHead> {
        let head = self.session(id)?;
        let run = self.agent_run(id)?;
        let has_incomplete_recovery: bool = self.connection.query_row(
            "SELECT EXISTS(SELECT 1 FROM orch_recovery_jobs WHERE kind='legacy_session' AND object_id=?1 AND state<>'complete')",
            [id],
            |row| row.get(0),
        )?;
        if head.lifecycle != SessionLifecycle::Archived
            || run.active
            || self.agent_execution_unknown(id)?
            || has_incomplete_recovery
        {
            return Err(Error::Conflict);
        }
        let native_id = run.native_id.clone().or_else(|| {
            head.native_session
                .as_ref()
                .and_then(|native| native.native_id.clone())
        });
        if let Some(native_id) = &native_id {
            self.ensure_native_available(id, native_id)?;
        }
        let native_id_for_run = native_id.clone();
        self.update_session_with_native(id, UpdateSession {
            revision: head.revision, title: None, lifecycle: Some(SessionLifecycle::Active), status: Some(SessionStatus::Idle),
        }, Some(NativeSession { output_start_seq: None, runtime_id: uuid::Uuid::new_v4().to_string(), native_id, managed: true, state: "running".into(), error: None }), |tx| {
            if tx.execute("UPDATE agent_runs SET active=1, native_id=COALESCE(native_id, ?2) WHERE session_id=?1 AND active=0 AND execution_unknown=0", params![id, native_id_for_run])? != 1 { return Err(Error::Conflict); }
            Ok(())
        })
    }

    pub(crate) fn agent_execution_stopped(&self, id: &str) -> Result<bool> {
        self.connection.query_row("SELECT EXISTS(SELECT 1 FROM agent_runs a JOIN orch_recovery_jobs j ON j.kind='legacy_session' AND j.object_id=a.session_id AND j.state='complete' WHERE a.session_id=?1 AND a.active=0 AND a.execution_unknown=0)", [id], |row| row.get(0)).map_err(Into::into)
    }

    pub(crate) fn clear_agent_execution_unknown(&mut self, id: &str) -> Result<()> {
        let transaction = self.connection.transaction()?;
        Self::resolve_agent_requests_in_transaction(&transaction, id)?;
        transaction.execute(
            "UPDATE agent_runs SET execution_unknown=0 WHERE session_id=?1",
            [id],
        )?;
        transaction.execute("UPDATE orch_recovery_jobs SET state='complete',revision=revision+1,updated_at=max(updated_at,?2) WHERE kind='legacy_session' AND object_id=?1", params![id, crate::database::now()])?;
        transaction.commit()?;
        Ok(())
    }

    pub(crate) fn mark_agent_execution_unknown(&mut self, id: &str) -> Result<()> {
        let transaction = self.connection.transaction()?;
        Self::mark_agent_execution_unknown_in_transaction(&transaction, id)?;
        transaction.commit()?;
        Ok(())
    }

    fn mark_agent_execution_unknown_in_transaction(
        transaction: &rusqlite::Transaction<'_>,
        id: &str,
    ) -> Result<()> {
        let timestamp = crate::database::now();
        transaction.execute(
            "UPDATE agent_runs SET execution_unknown=1 WHERE session_id=?1",
            [id],
        )?;
        transaction.execute("INSERT INTO orch_recovery_jobs(job_id,kind,object_id,state,owner,next_check_at,revision,detail,created_at,updated_at) VALUES(?1,'legacy_session',?2,'manual_required','manual-legacy-session-cleanup',?3,1,'Verify the original direct executor has exited before releasing its session occupancy',?4,?4) ON CONFLICT(kind,object_id) DO UPDATE SET state='manual_required',next_check_at=excluded.next_check_at,revision=orch_recovery_jobs.revision+1,updated_at=max(orch_recovery_jobs.updated_at,excluded.updated_at)", params![format!("legacy-session-{}", uuid::Uuid::new_v4().simple()), id, timestamp.saturating_add(60_000), timestamp])?;
        Ok(())
    }

    pub(crate) fn agent_run(&self, id: &str) -> Result<AgentRun> {
        crate::database::validate_id(id)?;
        type Row = (
            String,
            bool,
            String,
            String,
            i64,
            Option<String>,
            Option<String>,
            Option<String>,
            Option<String>,
            Option<String>,
            Option<String>,
        );
        let row: Row = self
            .connection
            .query_row(
                "SELECT agent,active,approval_policy,permission_mode,turn,native_id,model,effort,account_id,agent_preset,handoff_context FROM agent_runs WHERE session_id=?",
                [id],
                |row| {
                    Ok((
                        row.get(0)?,
                        row.get(1)?,
                        row.get(2)?,
                        row.get(3)?,
                        row.get(4)?,
                        row.get(5)?,
                        row.get(6)?,
                        row.get(7)?,
                        row.get(8)?,
                        row.get(9)?,
                        row.get(10)?,
                    ))
                },
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        let policy = match row.2.as_str() {
            "strict" => ApprovalPolicy::Strict,
            "standard" | "manual" => ApprovalPolicy::Standard,
            "auto" => ApprovalPolicy::Auto,
            _ => return Err(Error::Schema),
        };
        let mode = match row.3.as_str() {
            "default" => PermissionMode::Default,
            "plan" => PermissionMode::Plan,
            _ => return Err(Error::Schema),
        };
        let agent = match row.0.as_str() {
            "claude" => AgentKind::Claude,
            "codex" => AgentKind::Codex,
            "deepseek" => AgentKind::Deepseek,
            "opencode" => AgentKind::Opencode,
            "pi" => AgentKind::Pi,
            "agy" => AgentKind::Agy,
            _ => {
                return Err(Error::Invalid(
                    "Agent 暂未接入 Rust structured runtime".into(),
                ));
            }
        };
        Ok(AgentRun {
            agent,
            active: row.1,
            policy,
            mode,
            turn: row.4,
            native_id: row.5,
            model: row.6,
            effort: row.7,
            account_id: row.8,
            agent_preset: row.9,
            handoff_context: row.10,
        })
    }

    pub(crate) fn set_approval_policy(&mut self, id: &str, policy: ApprovalPolicy) -> Result<()> {
        crate::database::validate_id(id)?;
        let run = self.agent_run(id)?;
        if !run.active {
            return Err(Error::Conflict);
        }
        let head_policy = policy.to_terminal_policy();
        self.update_session_metadata_with(
            id,
            |head| head.approval_policy = Some(head_policy),
            |transaction| {
                transaction.execute(
                    "UPDATE agent_runs SET approval_policy=?1 WHERE session_id=?2",
                    params![policy.label(), id],
                )?;
                Ok(())
            },
        )?;
        Ok(())
    }

    /// Persist the selected collaboration mode. Allowed only while the
    /// session is active; the running turn keeps its mode until the next send.
    pub(crate) fn set_agent_mode(&mut self, id: &str, mode: PermissionMode) -> Result<()> {
        crate::database::validate_id(id)?;
        let run = self.agent_run(id)?;
        if !run.active {
            return Err(Error::Conflict);
        }
        self.connection.execute(
            "UPDATE agent_runs SET permission_mode=?1 WHERE session_id=?2",
            params![mode.label(), id],
        )?;
        Ok(())
    }

    /// Persist an in-session model/effort switch. The selection applies to
    /// the next chained turn via argv; the live turn is notified separately.
    pub(crate) fn set_agent_selection(
        &mut self,
        id: &str,
        model: &str,
        effort: Option<&str>,
    ) -> Result<(String, Option<String>)> {
        crate::database::validate_id(id)?;
        let model = normalize_selection(Some(model.to_owned()), 160, "模型无效")?.unwrap();
        let effort = normalize_selection(effort.map(str::to_owned), 80, "思考强度无效")?;
        let run = self.agent_run(id)?;
        if !run.active {
            return Err(Error::Conflict);
        }
        self.update_session_metadata_with(
            id,
            |head| {
                head.model = Some(model.clone());
                head.effort = effort.clone();
            },
            |transaction| {
                transaction.execute(
                    "UPDATE agent_runs SET model=?1, effort=?2 WHERE session_id=?3",
                    params![model, effort, id],
                )?;
                Ok(())
            },
        )?;
        Ok((model, effort))
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn switch_agent_model_source(
        &mut self,
        id: &str,
        agent: AgentKind,
        account_id: &str,
        model: &str,
        effort: Option<&str>,
        native_id: Option<&str>,
        mode: PermissionMode,
        handoff_context: Option<&str>,
    ) -> Result<SessionHead> {
        crate::database::validate_id(id)?;
        crate::database::validate_id(account_id)?;
        let model = normalize_selection(Some(model.to_owned()), 300, "模型无效")?.unwrap();
        let effort = normalize_selection(effort.map(str::to_owned), 80, "思考强度无效")?;
        let agent_label = crate::database::label(agent)?;
        let head = self.session(id)?;
        let run = self.agent_run(id)?;
        if head.kind != SessionKind::Structured
            || !run.active
            || self.agent_execution_unknown(id)?
        {
            return Err(Error::Conflict);
        }
        if matches!(
            head.status,
            SessionStatus::Starting
                | SessionStatus::Running
                | SessionStatus::WaitingPermission
                | SessionStatus::WaitingInput
        ) {
            return Err(Error::Invalid(
                "当前轮仍在运行，请等待当前轮结束或中断后再切换模型源".into(),
            ));
        }
        let mode_label = mode.label();
        let account_id_owned = account_id.to_owned();
        let model_owned = model.clone();
        let effort_owned = effort.clone();
        self.update_session_metadata_with(
            id,
            |session| {
                session.agent = agent;
                session.account_id = Some(account_id_owned);
                session.model = Some(model_owned);
                session.effort = effort_owned;
            },
            |transaction| {
                transaction.execute(
                    "UPDATE agent_runs SET agent=?1, account_id=?2, model=?3, effort=?4, native_id=?5, permission_mode=?6, handoff_context=?7 WHERE session_id=?8",
                    params![
                        agent_label,
                        account_id,
                        model,
                        effort,
                        native_id,
                        mode_label,
                        handoff_context,
                        id
                    ],
                )?;
                Ok(())
            },
        )
    }

    pub(crate) fn clear_agent_handoff_context(&mut self, id: &str) -> Result<()> {
        crate::database::validate_id(id)?;
        self.connection.execute(
            "UPDATE agent_runs SET handoff_context=NULL WHERE session_id=?1",
            [id],
        )?;
        Ok(())
    }

    pub(crate) fn build_timeline_handoff_context(
        &self,
        session_id: &str,
        from_engine: &str,
        from_model: Option<&str>,
        to_engine: &str,
        to_model: &str,
    ) -> Result<Option<String>> {
        const MAX_USER_BYTES: usize = 6 * 1024;
        const MAX_ASSISTANT_BYTES: usize = 8 * 1024;
        const MAX_TOOL_BYTES: usize = 300;
        const MAX_HANDOFF_BYTES: usize = 48 * 1024;

        crate::database::validate_id(session_id)?;
        let rows: Vec<(String, String)> = {
            let mut stmt = self.connection.prepare_cached(
                "SELECT id, body FROM timeline_records WHERE session_id=?1 AND subagent_id IS NULL ORDER BY position ASC",
            )?;
            stmt.query_map([session_id], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?
        };
        let mut entries: Vec<(bool, String)> = Vec::new();
        let mut has_message = false;
        let mut first_user_idx: Option<usize> = None;

        for (record_id, body_json) in rows {
            let Ok(body) = serde_json::from_str::<TimelineBody>(&body_json) else {
                continue;
            };
            match body {
                TimelineBody::Message { role, .. } => {
                    let page =
                        self.timeline_text(session_id, &record_id, TimelineTextQuery::default())?;
                    let trimmed = page.text.trim();
                    if trimmed.is_empty() {
                        continue;
                    }
                    has_message = true;
                    match role {
                        MessageRole::User => {
                            if first_user_idx.is_none() {
                                first_user_idx = Some(entries.len());
                            }
                            let text = truncate_utf8_bytes(trimmed, MAX_USER_BYTES);
                            entries.push((true, format!("[User]\n{text}")));
                        }
                        MessageRole::Assistant => {
                            let text = truncate_utf8_bytes(trimmed, MAX_ASSISTANT_BYTES);
                            entries.push((false, format!("[Assistant]\n{text}")));
                        }
                    }
                }
                TimelineBody::Tool {
                    name,
                    state,
                    summary,
                    ..
                } => {
                    let line = format!("[Tool: {name} ({state:?})] {}", summary.trim());
                    entries.push((false, truncate_utf8_bytes(&line, MAX_TOOL_BYTES)));
                }
                _ => {}
            }
        }

        if !has_message {
            return Ok(None);
        }

        let joined = entries
            .iter()
            .map(|(_, entry)| entry.as_str())
            .collect::<Vec<_>>()
            .join("\n\n");
        let transcript = if joined.len() <= MAX_HANDOFF_BYTES {
            joined
        } else {
            let marker = "\n\n[... earlier conversation entries omitted ...]\n\n";
            let mut prefix = String::new();
            let mut tail_start = 0usize;
            if let Some(idx) = first_user_idx {
                prefix = truncate_utf8_bytes(&entries[idx].1, 8 * 1024);
                tail_start = idx + 1;
            }
            let budget_for_tail = MAX_HANDOFF_BYTES
                .saturating_sub(prefix.len())
                .saturating_sub(marker.len());
            let mut tail_rev: Vec<&str> = Vec::new();
            let mut used = 0usize;
            for (_, entry) in entries[tail_start..].iter().rev() {
                let extra = if tail_rev.is_empty() {
                    entry.len()
                } else {
                    entry.len() + 2
                };
                if used + extra > budget_for_tail {
                    break;
                }
                used += extra;
                tail_rev.push(entry.as_str());
            }
            if tail_rev.is_empty()
                && let Some((_, last)) = entries[tail_start..].last()
                && budget_for_tail > 0
            {
                let truncated = truncate_utf8_bytes(last, budget_for_tail);
                if prefix.is_empty() {
                    truncated
                } else {
                    format!("{prefix}{marker}{truncated}")
                }
            } else {
                tail_rev.reverse();
                let tail = tail_rev.join("\n\n");
                if prefix.is_empty() {
                    format!("[... earlier conversation entries omitted ...]\n\n{tail}")
                } else if tail.is_empty() {
                    prefix
                } else {
                    format!("{prefix}{marker}{tail}")
                }
            }
        };

        let from_model_display = from_model
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("unknown");
        Ok(Some(format!(
            "[Prospero Session Handoff]\n\
             This session switched from {from_engine} ({from_model_display}) to {to_engine} ({to_model}).\n\
             Below is the prior conversation history from this session so you can continue seamlessly:\n\n\
             {transcript}\n\n\
             [End of Handoff]\n\
             Respond directly to the user's new message below without repeating this handoff notice."
        )))
    }

    /// Active structured sessions' persisted selections, for the desktop
    /// `agentControls` projection in the session list.
    pub(crate) fn agent_controls(&self) -> Result<Vec<crate::agent::SessionAgentControls>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT ar.session_id,ar.agent,ar.permission_mode,ar.model,ar.effort,ar.approval_policy,
                    ma.api_profile IS NOT NULL
             FROM agent_runs ar
             LEFT JOIN managed_accounts ma ON ma.id = ar.account_id
             WHERE ar.active=1",
        )?;
        let rows = statement.query_map([], |row| {
            let agent: String = row.get(1)?;
            let mode: String = row.get(2)?;
            let profile_bound: bool = row.get(6)?;
            Ok(crate::agent::SessionAgentControls {
                session_id: row.get(0)?,
                approval_policy: row.get(5)?,
                compact: agent == "claude"
                    || agent == "codex"
                    || agent == "deepseek"
                    || agent == "opencode"
                    || agent == "pi",
                model: (agent == "claude"
                    || agent == "codex"
                    || agent == "deepseek"
                    || agent == "opencode"
                    || agent == "pi"
                    || agent == "agy")
                    && !profile_bound,
                mode: (agent == "claude" || agent == "codex" || agent == "agy") && !profile_bound,
                current_model: row.get(3)?,
                current_effort: row.get(4)?,
                current_mode: Some(mode),
            })
        })?;
        rows.collect::<rusqlite::Result<Vec<_>>>()
            .map_err(Error::from)
    }

    pub(crate) fn begin_agent_turn(&mut self, id: &str) -> Result<(i64, Option<String>)> {
        let run = self.agent_run(id)?;
        if !run.active || self.agent_execution_unknown(id)? {
            return Err(Error::Conflict);
        }
        let turn = run.turn + 1;
        self.connection.execute(
            "UPDATE agent_runs SET turn=?1 WHERE session_id=?2",
            params![turn, id],
        )?;
        Ok((turn, run.native_id))
    }

    pub(crate) fn set_agent_native_id(
        &mut self,
        id: &str,
        turn: i64,
        native_id: &str,
    ) -> Result<()> {
        let native_id = normalize_selection(Some(native_id.to_owned()), 256, "原生会话 ID 无效")?
            .ok_or_else(|| Error::Invalid("原生会话 ID 无效".into()))?;
        let updated = self.connection.execute(
            "UPDATE agent_runs SET native_id=?1 WHERE session_id=?2 AND turn>=?3",
            params![native_id, id, turn],
        )?;
        if updated != 1 {
            return Err(Error::Conflict);
        }
        Ok(())
    }

    /// Terminal status for a turn (Idle/Failed). The write is a no-op when
    /// the session has been archived meanwhile (e.g. user closed the session
    /// while the turn was still running): archival's Failed/Completed status
    /// must not be resurrected to Idle by a late turn completion.
    pub(crate) fn finish_agent_turn_status(
        &mut self,
        id: &str,
        status: SessionStatus,
    ) -> Result<bool> {
        crate::database::validate_id(id)?;
        let head = self.session(id)?;
        let run = self.agent_run(id)?;
        if !run.active {
            return Ok(false);
        }
        self.update_session(
            id,
            UpdateSession {
                revision: head.revision,
                title: None,
                lifecycle: None,
                status: Some(status),
            },
        )?;
        Ok(true)
    }

    /// Mark a permission-request timeline record as resolved. Returns
    /// NotFound when no unresolved permission record exists.
    pub(crate) fn resolve_agent_permission(
        &mut self,
        session_id: &str,
        record_id: &str,
        allowed: bool,
    ) -> Result<()> {
        self.resolve_agent_request_record(
            session_id,
            record_id,
            "permission_request",
            "$.allowed",
            allowed,
        )
    }

    /// Mark a question timeline record as resolved.
    pub(crate) fn resolve_agent_question(
        &mut self,
        session_id: &str,
        record_id: &str,
        cancelled: bool,
    ) -> Result<()> {
        self.resolve_agent_request_record(
            session_id,
            record_id,
            "question",
            "$.cancelled",
            cancelled,
        )
    }

    fn resolve_agent_request_record(
        &mut self,
        session_id: &str,
        record_id: &str,
        kind: &str,
        path: &str,
        decision: bool,
    ) -> Result<()> {
        crate::database::validate_id(session_id)?;
        crate::database::validate_id(record_id)?;
        let transaction = self.connection.transaction()?;
        // Record only the decision. An answer may contain a password or other secret.
        let (position, revision): (i64, i64) = transaction
            .query_row(
                "UPDATE timeline_records SET revision=revision+1,
             body=json_set(body,'$.resolved',json('true'),?4,json(?5))
             WHERE session_id=?1 AND id=?2 AND json_extract(body,'$.kind')=?3
             AND coalesce(json_extract(body,'$.resolved'),0)=0 RETURNING position,revision",
                params![session_id, record_id, kind, path, decision.to_string()],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        Self::append_event(
            &transaction,
            &format!("timeline:{session_id}"),
            "timeline.updated",
            record_id,
            serde_json::json!({"position": position, "revision": revision, "resolved": true}),
        )?;
        transaction.commit()?;
        Ok(())
    }

    /// Resolve every still-pending permission or question record in a
    /// session (used by interrupt and crash recovery; the CLI answers are
    /// denies or dropped callbacks).
    pub(crate) fn resolve_all_agent_requests(&mut self, session_id: &str) -> Result<usize> {
        crate::database::validate_id(session_id)?;
        let transaction = self.connection.transaction()?;
        let resolved = Self::resolve_agent_requests_in_transaction(&transaction, session_id)?;
        transaction.commit()?;
        Ok(resolved)
    }

    fn resolve_agent_requests_in_transaction(
        transaction: &rusqlite::Transaction<'_>,
        session_id: &str,
    ) -> Result<usize> {
        let pending = {
            let mut statement = transaction.prepare_cached("SELECT id,position,revision FROM timeline_records WHERE session_id=?1 AND json_extract(body,'$.kind') IN ('permission_request','question') AND coalesce(json_extract(body,'$.resolved'),0)=0 ORDER BY position")?;
            statement
                .query_map([session_id], |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, i64>(1)?,
                        row.get::<_, i64>(2)?,
                    ))
                })?
                .collect::<std::result::Result<Vec<_>, _>>()?
        };
        for (record_id, position, revision) in &pending {
            let changed = transaction.execute("UPDATE timeline_records SET revision=revision+1, body=json_set(body,'$.resolved',json('true')) WHERE session_id=?1 AND id=?2 AND revision=?3", params![session_id, record_id, revision])?;
            if changed != 1 {
                return Err(Error::Conflict);
            }
            Self::append_event(
                transaction,
                &format!("timeline:{session_id}"),
                "timeline.updated",
                record_id,
                serde_json::json!({"position": position, "revision": revision + 1, "resolved": true}),
            )?;
        }
        Ok(pending.len())
    }

    pub(crate) fn archive_idle_reminder(&mut self, id: &str, cutoff: i64) -> Result<bool> {
        let head = self.session(id)?;
        let run = self.agent_run(id)?;
        if head.lifecycle != SessionLifecycle::Active
            || head.status != SessionStatus::Idle
            || head.updated_at > cutoff
            || !run.active
            || run.turn != 1
            || self.agent_execution_unknown(id)?
            || !self.message_queue(id)?.is_empty()
        {
            return Ok(false);
        }
        let pending: bool = self.connection.query_row(
            "SELECT EXISTS(SELECT 1 FROM timeline_records WHERE session_id=?1
             AND json_extract(body,'$.kind') IN ('permission_request','question')
             AND coalesce(json_extract(body,'$.resolved'),0)=0)",
            [id],
            |row| row.get(0),
        )?;
        if pending {
            return Ok(false);
        }
        let native = head.native_session.map(|mut native| {
            native.native_id = run.native_id.or(native.native_id);
            native.state = "archived".into();
            native
        });
        self.update_session_with_native(id, UpdateSession {
            revision: head.revision, title: None, lifecycle: Some(SessionLifecycle::Archived),
            status: Some(SessionStatus::Completed),
        }, native, |tx| {
            if tx.execute("UPDATE agent_runs SET active=0 WHERE session_id=?1 AND active=1 AND turn=1 AND execution_unknown=0", [id])? != 1 {
                return Err(Error::Conflict);
            }
            Ok(())
        })?;
        Ok(true)
    }

    pub fn archive_agent_session(&mut self, id: &str, failed: bool) -> Result<SessionHead> {
        self.archive_agent_session_inner(id, failed, false)
    }

    pub(crate) fn archive_agent_session_for_stop(
        &mut self,
        id: &str,
        failed: bool,
    ) -> Result<bool> {
        let previous_unknown = self.agent_execution_unknown(id)?;
        self.archive_agent_session_inner(id, failed, true)?;
        Ok(previous_unknown)
    }

    fn archive_agent_session_inner(
        &mut self,
        id: &str,
        failed: bool,
        stop_pending: bool,
    ) -> Result<SessionHead> {
        let head = self.session(id)?;
        let run = self.agent_run(id)?;
        if !run.active {
            if stop_pending {
                self.mark_agent_execution_unknown(id)?;
            }
            return Ok(head);
        }
        self.update_session_with(
            id,
            UpdateSession {
                revision: head.revision,
                title: None,
                lifecycle: Some(SessionLifecycle::Archived),
                status: Some(if failed {
                    SessionStatus::Failed
                } else {
                    SessionStatus::Completed
                }),
            },
            |tx| {
                if stop_pending { Self::mark_agent_execution_unknown_in_transaction(tx, id)?; }
                tx.execute("UPDATE agent_runs SET active=0 WHERE session_id=?", [id])?;
                // Queued text can never be delivered to a dead process, and
                // pending approvals/questions must not survive archiving.
                tx.execute(
                    "UPDATE cross_model_children SET summary_claim_id=NULL,summary_claimed_at=NULL,updated_at=?1 \
                     WHERE summary_delivered=0 AND summary_claim_id IN ( \
                         SELECT cross_model_claim_id FROM agent_message_queue \
                         WHERE session_id=?2 AND cross_model_claim_id IS NOT NULL \
                     )",
                    params![crate::database::now(), id],
                )?;
                tx.execute("DELETE FROM agent_message_queue WHERE session_id=?", [id])?;
                Self::resolve_agent_requests_in_transaction(tx, id)?;
                Ok(())
            },
        )
    }

    /// Enqueue a message to be dispatched after the current turn finishes.
    /// `front=true` inserts before all existing rows (steer fallback / guide).
    pub(crate) fn enqueue_message(
        &mut self,
        session_id: &str,
        row: &QueuedRow,
        front: bool,
    ) -> Result<()> {
        crate::database::validate_id(session_id)?;
        crate::database::validate_id(&row.id)?;
        if row.kind != "queue" && row.kind != "guide" {
            return Err(Error::Invalid("invalid queue kind".into()));
        }
        crate::agent::validate_message(&row.text, &row.attachments)?;
        let transaction = self.connection.transaction()?;
        let count: i64 = transaction.query_row(
            "SELECT count(*) FROM agent_message_queue WHERE session_id=?",
            [session_id],
            |r| r.get(0),
        )?;
        if count >= MAX_MESSAGE_QUEUE {
            return Err(Error::Invalid(format!(
                "消息队列已满（最多 {MAX_MESSAGE_QUEUE} 条）"
            )));
        }
        let run_active: Option<bool> = transaction
            .query_row(
                "SELECT active=1 AND execution_unknown=0 FROM agent_runs WHERE session_id=?",
                [session_id],
                |r| r.get(0),
            )
            .optional()?;
        if !run_active.unwrap_or(false) {
            return Err(Error::Conflict);
        }
        let position: i64 = if front {
            // Minus one keeps a stable FIFO tie-break across multiple
            // front inserts; position is a synthetic ordering key.
            transaction.query_row(
                "SELECT coalesce(min(position)-1,0) FROM agent_message_queue WHERE session_id=?",
                [session_id],
                |r| r.get(0),
            )?
        } else {
            transaction.query_row(
                "SELECT coalesce(max(position)+1,0) FROM agent_message_queue WHERE session_id=?",
                [session_id],
                |r| r.get(0),
            )?
        };
        let attachments = serde_json::to_string(&row.attachments).unwrap_or_else(|_| "[]".into());
        transaction.execute(
            "INSERT INTO agent_message_queue(session_id,queue_id,position,kind,text,created_at,attachments,cross_model_claim_id) \
             VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",
            rusqlite::params![
                session_id,
                row.id,
                position,
                row.kind,
                row.text,
                row.created_at,
                attachments,
                row.cross_model_claim_id,
            ],
        )?;
        transaction.commit()?;
        Ok(())
    }

    /// Read the queue in dispatch order (guide rows first, otherwise FIFO).
    pub(crate) fn message_queue(&self, session_id: &str) -> Result<Vec<QueuedRow>> {
        crate::database::validate_id(session_id)?;
        let mut statement = self.connection.prepare_cached(
            "SELECT queue_id,kind,text,created_at,attachments,cross_model_claim_id FROM agent_message_queue \
             WHERE session_id=?1 ORDER BY position ASC",
        )?;
        let rows = statement.query_map([session_id], |row| {
            Ok(QueuedRow {
                id: row.get(0)?,
                kind: row.get(1)?,
                text: row.get(2)?,
                created_at: row.get(3)?,
                attachments: decode_attachments(&row.get::<_, String>(4)?),
                cross_model_claim_id: row.get(5)?,
            })
        })?;
        Ok(rows.collect::<std::result::Result<Vec<_>, _>>()?)
    }

    /// All non-empty queues across active sessions (desktop list projection).
    /// Attachment bytes are not decoded here — the projection only carries the
    /// count; `message_queue` returns a single session's full rows.
    pub(crate) fn message_queues(&self) -> Result<Vec<(String, Vec<QueuedRow>)>> {
        let mut statement = self.connection.prepare_cached(
            "SELECT q.session_id,q.queue_id,q.kind,q.text,q.created_at,q.attachments,q.cross_model_claim_id \
             FROM agent_message_queue q \
             JOIN session_heads h ON h.id=q.session_id \
             WHERE h.lifecycle='active' \
             ORDER BY q.session_id ASC, q.position ASC",
        )?;
        let rows = statement.query_map([], |row| {
            let attachments_raw: String = row.get(5)?;
            Ok((
                row.get::<_, String>(0)?,
                QueuedRow {
                    id: row.get(1)?,
                    kind: row.get(2)?,
                    text: row.get(3)?,
                    created_at: row.get(4)?,
                    attachments: decode_attachments(&attachments_raw),
                    cross_model_claim_id: row.get(6)?,
                },
            ))
        })?;
        let mut queues: Vec<(String, Vec<QueuedRow>)> = Vec::new();
        for row in rows {
            let (session_id, item) = row?;
            match queues.last_mut() {
                Some(entry) if entry.0 == session_id => entry.1.push(item),
                _ => queues.push((session_id, vec![item])),
            }
        }
        Ok(queues)
    }

    /// Delete a user-authored queued message. Internal fan-in rows are bound to
    /// durable delivery claims and must use redelivery/archive handling.
    pub(crate) fn remove_message(&mut self, session_id: &str, queue_id: &str) -> Result<()> {
        crate::database::validate_id(session_id)?;
        crate::database::validate_id(queue_id)?;
        let transaction = self.connection.transaction()?;
        let claim_id: Option<String> = transaction
            .query_row(
                "SELECT cross_model_claim_id FROM agent_message_queue WHERE session_id=?1 AND queue_id=?2",
                rusqlite::params![session_id, queue_id],
                |row| row.get(0),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        if claim_id.is_some() {
            return Err(Error::Conflict);
        }
        let changed = transaction.execute(
            "DELETE FROM agent_message_queue WHERE session_id=?1 AND queue_id=?2",
            rusqlite::params![session_id, queue_id],
        )?;
        if changed != 1 {
            return Err(Error::NotFound);
        }
        transaction.commit()?;
        Ok(())
    }

    /// Move a queued message to the front and mark it as a guide.
    /// NotFound when no such row exists.
    pub(crate) fn guide_message(&mut self, session_id: &str, queue_id: &str) -> Result<()> {
        crate::database::validate_id(session_id)?;
        crate::database::validate_id(queue_id)?;
        let transaction = self.connection.transaction()?;
        let (text, created_at, attachments, cross_model_claim_id): (
            String,
            i64,
            String,
            Option<String>,
        ) = transaction
            .query_row(
                "SELECT text,created_at,attachments,cross_model_claim_id FROM agent_message_queue \
                 WHERE session_id=?1 AND queue_id=?2",
                rusqlite::params![session_id, queue_id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        transaction.execute(
            "DELETE FROM agent_message_queue WHERE session_id=?1 AND queue_id=?2",
            rusqlite::params![session_id, queue_id],
        )?;
        let front: i64 = transaction.query_row(
            "SELECT coalesce(min(position)-1,0) FROM agent_message_queue WHERE session_id=?",
            [session_id],
            |r| r.get(0),
        )?;
        transaction.execute(
            "INSERT INTO agent_message_queue(session_id,queue_id,position,kind,text,created_at,attachments,cross_model_claim_id) \
             VALUES(?1,?2,?3,'guide',?4,?5,?6,?7)",
            rusqlite::params![session_id, queue_id, front, text, created_at, attachments, cross_model_claim_id],
        )?;
        transaction.commit()?;
        Ok(())
    }

    /// Atomically remove and return the front queued message. Used by the
    /// drain loop when a turn has ended.
    pub(crate) fn pop_message(&mut self, session_id: &str) -> Result<Option<QueuedRow>> {
        crate::database::validate_id(session_id)?;
        let transaction = self.connection.transaction()?;
        loop {
            let row = transaction
                .query_row(
                    "SELECT queue_id,kind,text,created_at,attachments,cross_model_claim_id FROM agent_message_queue \
                     WHERE session_id=?1 ORDER BY position ASC LIMIT 1",
                    [session_id],
                    |row| {
                        Ok(QueuedRow {
                            id: row.get(0)?,
                            kind: row.get(1)?,
                            text: row.get(2)?,
                            created_at: row.get(3)?,
                            attachments: decode_attachments(&row.get::<_, String>(4)?),
                            cross_model_claim_id: row.get(5)?,
                        })
                    },
                )
                .optional()?;
            let Some(row) = row else {
                transaction.commit()?;
                return Ok(None);
            };
            transaction.execute(
                "DELETE FROM agent_message_queue WHERE session_id=?1 AND queue_id=?2",
                rusqlite::params![session_id, row.id],
            )?;
            if let Some(claim_id) = row.cross_model_claim_id.as_deref() {
                let now = crate::database::now();
                let renewed = transaction.execute(
                    "UPDATE cross_model_children SET summary_claimed_at=?1,updated_at=?1 \
                     WHERE parent_session_id=?2 AND summary_claim_id=?3 AND summary_delivered=0",
                    rusqlite::params![now, session_id, claim_id],
                )?;
                if renewed == 0 {
                    continue;
                }
            }
            transaction.commit()?;
            return Ok(Some(row));
        }
    }
}

impl Store {
    pub(crate) fn append_agent_driver_error(
        &mut self,
        session_id: &str,
        turn: i64,
        failure: &super::lifecycle::DriverError,
    ) -> Result<()> {
        crate::database::validate_id(session_id)?;
        if turn <= 0 {
            return Err(Error::Invalid("agent turn must be positive".into()));
        }
        let scope = format!("timeline:{session_id}");
        let event_id = format!("turn{turn}-error");
        let payload = serde_json::to_value(failure)?;
        let encoded = serde_json::to_string(&payload)?;
        let transaction = self.connection.transaction()?;
        let existing = transaction
            .query_row(
                "SELECT payload FROM change_events WHERE scope=?1 AND kind='agent.driver_error' AND entity_id=?2 ORDER BY seq DESC LIMIT 1",
                rusqlite::params![scope, event_id],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        if let Some(existing) = existing {
            if existing != encoded {
                return Err(Error::Conflict);
            }
            transaction.commit()?;
            return Ok(());
        }
        Self::append_event(
            &transaction,
            &scope,
            "agent.driver_error",
            &event_id,
            payload,
        )?;
        transaction.commit()?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{AgentKind, CreateSession, SessionKind};

    fn session(store: &mut Store, title: &str) -> String {
        store
            .create_session(CreateSession {
                agent: AgentKind::Codex,
                kind: SessionKind::Structured,
                title: title.into(),
                workspace: "/synthetic".into(),
            })
            .unwrap()
            .id
    }

    fn active_child_session(store: &mut Store, title: &str) -> String {
        let id = session(store, title);
        store
            .connection
            .execute(
                "INSERT INTO agent_runs(session_id,agent,active,approval_policy,permission_mode,turn,native_id) VALUES(?1,'codex',1,'auto','default',1,'native-child')",
                [&id],
            )
            .unwrap();
        id
    }

    #[test]
    fn agent_metadata_updates_publish_revision_and_event() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let head = store
            .create_agent_session(
                CreateAgentSession {
                    agent: AgentKind::Codex,
                    title: "metadata".into(),
                    workspace: "/synthetic".into(),
                    auto_approve: false,
                    approval_policy: None,
                    mode: None,
                    model: Some("gpt-test".into()),
                    effort: Some("medium".into()),
                    agent_preset: None,
                    account_id: None,
                    resume: None,
                },
                ApprovalPolicy::Standard,
            )
            .unwrap();
        let updated = store.session(&head.id).unwrap();
        store
            .set_approval_policy(&head.id, ApprovalPolicy::Auto)
            .unwrap();
        let approval = store.session(&head.id).unwrap();
        assert_eq!(approval.revision, updated.revision + 1);
        assert_eq!(store.events("sessions", 0, 10).unwrap().latest_seq, 2);
        store
            .set_agent_selection(&head.id, "gpt-next", Some("high"))
            .unwrap();
        let selection = store.session(&head.id).unwrap();
        assert_eq!(selection.revision, approval.revision + 1);
        assert_eq!(store.events("sessions", 0, 10).unwrap().latest_seq, 3);
        let counts_revision: i64 = store
            .connection
            .query_row(
                "SELECT revision FROM session_counts WHERE scope=0 AND workspace=''",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(counts_revision, 3);
    }

    #[test]
    fn approval_policy_tiers_and_legacy_manual_roundtrip() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let head = store
            .create_agent_session(
                CreateAgentSession {
                    agent: AgentKind::Claude,
                    title: "tiered".into(),
                    workspace: "/synthetic".into(),
                    auto_approve: false,
                    approval_policy: Some(TerminalApprovalPolicy::Strict),
                    mode: None,
                    model: None,
                    effort: None,
                    agent_preset: None,
                    account_id: None,
                    resume: None,
                },
                ApprovalPolicy::Strict,
            )
            .unwrap();
        assert_eq!(head.approval_policy, Some(TerminalApprovalPolicy::Strict));
        assert_eq!(
            store.agent_run(&head.id).unwrap().policy,
            ApprovalPolicy::Strict
        );

        store
            .set_approval_policy(&head.id, ApprovalPolicy::Standard)
            .unwrap();
        assert_eq!(
            store.session(&head.id).unwrap().approval_policy,
            Some(TerminalApprovalPolicy::Standard)
        );
        assert_eq!(
            store.agent_run(&head.id).unwrap().policy,
            ApprovalPolicy::Standard
        );

        store
            .set_approval_policy(&head.id, ApprovalPolicy::Auto)
            .unwrap();
        assert_eq!(
            store.session(&head.id).unwrap().approval_policy,
            Some(TerminalApprovalPolicy::Yolo)
        );
        assert_eq!(
            store.agent_run(&head.id).unwrap().policy,
            ApprovalPolicy::Auto
        );

        // Legacy `'manual'` row stored before upgrade must decode cleanly as Standard.
        store
            .connection
            .execute(
                "UPDATE agent_runs SET approval_policy='manual' WHERE session_id=?1",
                [&head.id],
            )
            .unwrap();
        assert_eq!(
            store.agent_run(&head.id).unwrap().policy,
            ApprovalPolicy::Standard
        );
    }

    #[test]
    fn agent_runs_approval_upgrade_prunes_orphaned_rows() {
        let directory = tempfile::tempdir().unwrap();
        let valid_id = {
            let mut store = Store::open(directory.path()).unwrap();
            let head = store
                .create_agent_session(
                    CreateAgentSession {
                        agent: AgentKind::Claude,
                        title: "valid".into(),
                        workspace: "/synthetic".into(),
                        auto_approve: false,
                        approval_policy: Some(TerminalApprovalPolicy::Standard),
                        mode: None,
                        model: None,
                        effort: None,
                        agent_preset: None,
                        account_id: None,
                        resume: None,
                    },
                    ApprovalPolicy::Standard,
                )
                .unwrap();

            // Simulate a legacy DB table lacking `'strict'`/`'standard'` plus a dangling
            // pre-FK orphaned row in `agent_runs`.
            store
                .connection
                .execute_batch(
                    "PRAGMA foreign_keys=OFF;
                    DROP TRIGGER IF EXISTS orch_dispatch_legacy_unknown_insert;
                    DROP TRIGGER IF EXISTS orch_dispatch_legacy_unknown_update;
                    CREATE TABLE agent_runs_legacy (
                        session_id TEXT PRIMARY KEY REFERENCES session_heads(id) ON DELETE CASCADE,
                        agent TEXT NOT NULL CHECK(agent IN ('claude','codex','deepseek','opencode','pi','agy')),
                        active INTEGER NOT NULL CHECK(active IN (0,1)),
                        approval_policy TEXT NOT NULL CHECK(approval_policy IN ('manual','auto')),
                        turn INTEGER NOT NULL DEFAULT 0 CHECK(turn >= 0),
                        native_id TEXT CHECK(native_id IS NULL OR length(native_id) <= 256),
                        permission_mode TEXT NOT NULL DEFAULT 'default' CHECK(permission_mode IN ('default','plan')),
                        model TEXT,
                        effort TEXT,
                        account_id TEXT,
                        agent_preset TEXT,
                        execution_unknown INTEGER NOT NULL DEFAULT 0 CHECK(execution_unknown IN (0,1))
                    ) STRICT;
                    INSERT INTO agent_runs_legacy(
                        session_id,agent,active,approval_policy,turn,native_id,
                        permission_mode,model,effort,account_id,agent_preset,execution_unknown
                    ) VALUES (?1,'claude',1,'manual',0,NULL,'default',NULL,NULL,NULL,NULL,0),
                             ('orphan-missing-head','claude',0,'auto',0,NULL,'default',NULL,NULL,NULL,NULL,0);
                    DROP TABLE agent_runs;
                    ALTER TABLE agent_runs_legacy RENAME TO agent_runs;
                    PRAGMA foreign_keys=ON;"
                        .replace("?1", &format!("'{}'", head.id))
                        .as_str(),
                )
                .unwrap();
            head.id
        };

        let reopened = Store::open(directory.path()).unwrap();
        let upgraded_sql: String = reopened
            .connection
            .query_row(
                "SELECT sql FROM sqlite_schema WHERE type='table' AND name='agent_runs'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert!(upgraded_sql.contains("'strict'"));
        assert!(upgraded_sql.contains("'standard'"));
        assert_eq!(
            reopened.agent_run(&valid_id).unwrap().policy,
            ApprovalPolicy::Standard
        );
        let orphan_count: i64 = reopened
            .connection
            .query_row(
                "SELECT count(*) FROM agent_runs WHERE session_id='orphan-missing-head'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(orphan_count, 0);
    }

    #[test]
    fn agent_metadata_update_rolls_back_with_agent_run_failure() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = active_child_session(&mut store, "rollback");
        store
            .connection
            .execute_batch(
                "CREATE TRIGGER fail_agent_model BEFORE UPDATE OF model ON agent_runs
                 BEGIN SELECT RAISE(ABORT, 'test failure'); END;",
            )
            .unwrap();
        assert!(store.set_agent_selection(&id, "gpt-next", None).is_err());
        let session = store.session(&id).unwrap();
        assert_eq!(session.revision, 1);
        assert_eq!(store.events("sessions", 0, 10).unwrap().latest_seq, 1);
        let model: Option<String> = store
            .connection
            .query_row(
                "SELECT model FROM agent_runs WHERE session_id=?1",
                [&id],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(model, None);
    }

    #[test]
    fn completed_cross_model_child_can_be_reopened_for_a_new_fan_in() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(
                &child,
                &parent,
                "first task",
                "source-b",
                "gemini-route",
                "account-b",
            )
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("first result"))
            .unwrap();

        let first = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(first.report.contains("first task"));
        assert!(first.report.contains("first result"));
        assert!(first.report.contains(&format!("会话 {child}")));
        assert_eq!(first.children, vec![(child.clone(), 1)]);
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_none());

        let (reopened, reactivated) = store
            .reopen_cross_model_child(&parent, &child, "refine the answer")
            .unwrap();
        assert!(!reactivated);
        assert_eq!(reopened.status, "starting");
        assert_eq!(reopened.task, "refine the answer");
        assert!(reopened.result.is_none());
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_none());

        store
            .complete_cross_model_child(&child, 2, "completed", Some("refined result"))
            .unwrap();
        let follow_up = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(!follow_up.report.contains("first task"));
        assert!(!follow_up.report.contains("first result"));
        assert!(follow_up.report.contains("refine the answer"));
        assert!(follow_up.report.contains("refined result"));
        assert_eq!(follow_up.children, vec![(child, 2)]);
    }

    #[test]
    fn terminal_child_fans_in_while_a_sibling_is_still_running() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let first = active_child_session(&mut store, "first child");
        let second = active_child_session(&mut store, "second child");
        for child in [&first, &second] {
            store
                .register_cross_model_child(child, &parent, "task", "source", "route", "account")
                .unwrap();
        }
        store
            .complete_cross_model_child(&first, 1, "completed", Some("first result"))
            .unwrap();

        let incremental = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(incremental.report.contains("增量 fan-in"));
        assert!(incremental.report.contains("仍有 1 个子任务运行中"));
        assert!(incremental.report.contains(&first));
        assert!(!incremental.report.contains(&second));
        assert_eq!(incremental.children, vec![(first, 1)]);

        store
            .complete_cross_model_child(&second, 1, "completed", Some("second result"))
            .unwrap();
        let final_report = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(final_report.report.contains("最终 fan-in"));
        assert!(final_report.report.contains(&second));
        assert_eq!(final_report.children, vec![(second, 1)]);
    }

    #[test]
    fn sidebar_session_page_excludes_cross_model_children() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();

        let query = SessionQuery {
            limit: Some(100),
            ..SessionQuery::default()
        };
        let all = store.sessions(query.clone()).unwrap();
        let sidebar = store.sidebar_sessions(query).unwrap();
        assert!(all.items.iter().any(|session| session.id == child));
        assert!(sidebar.items.iter().any(|session| session.id == parent));
        assert!(!sidebar.items.iter().any(|session| session.id == child));
        assert_eq!(sidebar.total, 1);
        let lookup = store
            .sidebar_lookup_sessions(SessionLookup {
                ids: vec![parent.clone(), child.clone()],
            })
            .unwrap();
        assert_eq!(
            lookup
                .items
                .iter()
                .map(|session| session.id.as_str())
                .collect::<Vec<_>>(),
            vec![parent.as_str()]
        );
        assert_eq!(lookup.missing_ids, vec![child]);
    }

    #[test]
    fn pending_fan_in_retry_pages_past_an_undelivered_parent() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parents = [session(&mut store, "first"), session(&mut store, "second")];
        for (index, parent) in parents.iter().enumerate() {
            let child = active_child_session(&mut store, &format!("child-{index}"));
            store
                .register_cross_model_child(&child, parent, "task", "source", "route", "account")
                .unwrap();
            store
                .complete_cross_model_child(&child, 1, "completed", Some("done"))
                .unwrap();
        }
        let first = store
            .pending_cross_model_fan_in_parents_limit(None, 1)
            .unwrap();
        assert_eq!(first.len(), 1);
        let second = store
            .pending_cross_model_fan_in_parents_limit(Some(&first[0]), 1)
            .unwrap();
        assert_eq!(second.len(), 1);
        assert_ne!(first, second);
        assert!(
            store
                .pending_cross_model_fan_in_parents_limit(Some(&second[0]), 1)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn cross_model_child_delivery_can_be_acknowledged_and_redelivered() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();

        let listed = store
            .list_cross_model_children(Some(&parent), Some("completed"), false)
            .unwrap();
        assert_eq!(listed.len(), 1);
        assert!(!listed[0].summary_delivered);
        assert_eq!(
            store
                .pending_cross_model_fan_in_parents_limit(None, 1)
                .unwrap(),
            vec![parent.clone()]
        );
        let claim = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(
            store
                .pending_cross_model_fan_in_parents_limit(None, 1)
                .unwrap()
                .is_empty()
        );
        let claimed = store.cross_model_child(&child).unwrap();
        assert!(!claimed.summary_delivered);
        assert!(claimed.summary_delivered_at.is_none());
        assert!(matches!(
            store.acknowledge_cross_model_child(&parent, &child),
            Err(Error::Conflict)
        ));
        assert_eq!(
            store
                .mark_cross_model_fan_in_delivered(&parent, &claim.claim_id)
                .unwrap(),
            1
        );
        let delivered = store.cross_model_child(&child).unwrap();
        assert!(delivered.summary_delivered);
        assert!(delivered.summary_delivered_at.is_some());
        assert!(!delivered.summary_acknowledged);
        assert_eq!(
            store
                .list_cross_model_children(Some(&parent), None, true)
                .unwrap()
                .len(),
            1
        );

        let acknowledged = store
            .acknowledge_cross_model_child(&parent, &child)
            .unwrap();
        assert!(acknowledged.summary_acknowledged);
        assert!(acknowledged.summary_acknowledged_at.is_some());
        assert_eq!(
            store
                .list_cross_model_children(Some(&parent), None, true)
                .unwrap()
                .len(),
            0
        );

        store.reset_cross_model_delivery(&parent, &child).unwrap();
        let redeliverable = store.cross_model_child(&child).unwrap();
        assert!(!redeliverable.summary_delivered);
        assert!(!redeliverable.summary_acknowledged);
        let again = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(claim.children, again.children);
    }

    #[test]
    fn cross_model_child_result_reads_final_answer_and_diffs() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .append_agent_records(
                &child,
                vec![
                    TimelineWrite {
                        id: "turn1-user".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::User,
                            final_answer: false,
                            attachments: Vec::new(),
                        },
                        text: "task".into(),
                        replace: false,
                        subagent_id: None,
                    },
                    TimelineWrite {
                        id: "turn1-final".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::Assistant,
                            final_answer: true,
                            attachments: Vec::new(),
                        },
                        text: "full final result".into(),
                        replace: false,
                        subagent_id: None,
                    },
                    TimelineWrite {
                        id: "turn1-end".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::TurnEnd {
                            finish: "completed".into(),
                            diffs: vec![FileDiff {
                                path: "apps/daemon-rs/src/agent/store.rs".into(),
                                patch: "@@ test".into(),
                                additions: 1,
                                deletions: 0,
                                truncated: false,
                            }],
                        },
                        text: String::new(),
                        replace: false,
                        subagent_id: None,
                    },
                ],
            )
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("preview result"))
            .unwrap();

        assert_eq!(
            store.cross_model_child_result(&child).unwrap(),
            "full final result"
        );
        let diffs = store.cross_model_child_diffs(&child).unwrap();
        assert_eq!(diffs.len(), 1);
        assert_eq!(diffs[0].path, "apps/daemon-rs/src/agent/store.rs");
        let (events, _) = store.timeline_events(&child, 20).unwrap();
        assert!(events.iter().any(|event| event["kind"] == "assistant.text"));
        assert!(events.iter().any(|event| event["kind"] == "turn.end"));
    }

    #[test]
    fn cross_model_checks_claim_reclaim_release_and_deliver() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(
                &child,
                &parent,
                "inspect progress",
                "source",
                "route",
                "account",
            )
            .unwrap();
        let check = store.schedule_cross_model_check(&parent, 1).unwrap();
        assert!(store.claim_due_cross_model_check(60_000).unwrap().is_none());
        store
            .connection
            .execute(
                "UPDATE cross_model_checks SET due_at=0 WHERE id=?1",
                [&check.id],
            )
            .unwrap();

        let (claimed, report) = store.claim_due_cross_model_check(60_000).unwrap().unwrap();
        assert_eq!(claimed.id, check.id);
        assert!(report.contains("starting 1"));
        assert!(report.contains(&child));
        assert!(report.contains("generation 1"));
        assert!(store.claim_due_cross_model_check(60_000).unwrap().is_none());

        store.release_cross_model_check(&check.id).unwrap();
        let (retried, _) = store.claim_due_cross_model_check(60_000).unwrap().unwrap();
        assert_eq!(retried.id, check.id);
        store
            .connection
            .execute(
                "UPDATE cross_model_checks SET claimed_at=0 WHERE id=?1",
                [&check.id],
            )
            .unwrap();
        let (reclaimed, _) = store.claim_due_cross_model_check(60_000).unwrap().unwrap();
        assert_eq!(reclaimed.id, check.id);

        store.mark_cross_model_check_delivered(&check.id).unwrap();
        assert!(store.claim_due_cross_model_check(60_000).unwrap().is_none());
        let state: String = store
            .connection
            .query_row(
                "SELECT state FROM cross_model_checks WHERE id=?1",
                [&check.id],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(state, "delivered");
    }

    #[test]
    fn cross_model_check_lists_only_active_children() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let completed = active_child_session(&mut store, "completed child");
        let running = active_child_session(&mut store, "running child");
        store
            .register_cross_model_child(
                &completed,
                &parent,
                &"a".repeat(1_000),
                "source",
                "route",
                "account",
            )
            .unwrap();
        store
            .complete_cross_model_child(&completed, 1, "completed", Some("old delivered result"))
            .unwrap();
        let fan_in = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        store
            .mark_cross_model_fan_in_delivered(&parent, &fan_in.claim_id)
            .unwrap();
        store
            .register_cross_model_child(
                &running,
                &parent,
                "active task",
                "source",
                "route",
                "account",
            )
            .unwrap();
        store.mark_cross_model_child_running(&running).unwrap();

        let check = store.schedule_cross_model_check(&parent, 1).unwrap();
        store
            .connection
            .execute(
                "UPDATE cross_model_checks SET due_at=0 WHERE id=?1",
                [&check.id],
            )
            .unwrap();
        let (_claimed, report) = store.claim_due_cross_model_check(60_000).unwrap().unwrap();
        assert!(report.contains("completed 1"));
        assert!(report.contains("running 1"));
        assert!(report.contains(&running));
        assert!(report.contains("active task"));
        assert!(!report.contains(&completed));
        assert!(!report.contains("old delivered result"));
        assert!(!report.contains(&"a".repeat(120)));
    }

    #[test]
    fn schema_28_is_upgraded_with_cross_model_delivery_columns() {
        let directory = tempfile::tempdir().unwrap();
        {
            let store = Store::open(directory.path()).unwrap();
            store
                .connection
                .execute_batch("PRAGMA foreign_keys=OFF; DROP TABLE IF EXISTS terminal_instance_output; DROP TABLE IF EXISTS terminal_instances; DROP TABLE orch_host_event_cursors; DROP TABLE orch_host_events; DROP TABLE orch_recovery_jobs; DROP TABLE orch_resource_reservations; DROP TABLE orch_result_receipts; DROP TABLE orch_host_commands; DROP TABLE orch_operations_v2; DROP TABLE orch_executions; DROP TABLE orch_host_registry; DROP TABLE orch_exit_proofs; DROP TRIGGER IF EXISTS orch_dispatch_legacy_unknown_insert; DROP TRIGGER IF EXISTS orch_dispatch_legacy_unknown_update; ALTER TABLE agent_runs DROP COLUMN execution_unknown; PRAGMA foreign_keys=ON; DROP INDEX agent_message_queue_cross_model_claim; DROP INDEX cross_model_children_claim; DROP INDEX orch_worker_starts_dispatch_owner; DROP INDEX orch_dispatch_active_session; DROP INDEX cross_model_checks_parent_state; ALTER TABLE agent_message_queue DROP COLUMN cross_model_claim_id; ALTER TABLE cross_model_children DROP COLUMN summary_claim_id; ALTER TABLE cross_model_children DROP COLUMN summary_claimed_at; ALTER TABLE cross_model_children DROP COLUMN summary_delivered_at; ALTER TABLE cross_model_children DROP COLUMN summary_acknowledged; ALTER TABLE cross_model_children DROP COLUMN summary_acknowledged_at; DROP TABLE orch_worker_starts; DROP TABLE timeline_checkpoints; PRAGMA user_version=28;")
                .unwrap();
        }
        let store = Store::open(directory.path()).unwrap();
        let version: i64 = store
            .connection
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap();
        let columns: i64 = store
            .connection
            .query_row(
                "SELECT count(*) FROM pragma_table_info('cross_model_children') WHERE name IN ('summary_delivered_at','summary_acknowledged','summary_acknowledged_at','summary_claim_id','summary_claimed_at')",
                [],
                |row| row.get(0),
            )
            .unwrap();
        let queue_columns: i64 = store
            .connection
            .query_row(
                "SELECT count(*) FROM pragma_table_info('agent_message_queue') WHERE name='cross_model_claim_id'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(version, crate::database::SCHEMA_VERSION);
        assert_eq!(columns, 5);
        assert_eq!(queue_columns, 1);
    }

    #[test]
    fn queued_fan_in_is_delivered_only_after_parent_turn_start() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();

        let claimed = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(!store.cross_model_child(&child).unwrap().summary_delivered);
        let row = QueuedRow {
            id: "fan-in-row".into(),
            kind: "queue".into(),
            text: claimed.report.clone(),
            created_at: crate::database::now(),
            attachments: Vec::new(),
            cross_model_claim_id: Some(claimed.claim_id.clone()),
        };
        store.enqueue_message(&parent, &row, false).unwrap();
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_none());

        let popped = store.pop_message(&parent).unwrap().unwrap();
        assert_eq!(popped.cross_model_claim_id, Some(claimed.claim_id.clone()));
        assert!(!store.cross_model_child(&child).unwrap().summary_delivered);
        assert_eq!(
            store
                .mark_cross_model_fan_in_delivered(&parent, &claimed.claim_id)
                .unwrap(),
            1
        );
        assert!(store.cross_model_child(&child).unwrap().summary_delivered);
    }

    #[test]
    fn failed_parent_launch_rolls_delivery_back_to_the_same_claim() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();
        let fan_in = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        store
            .mark_cross_model_fan_in_delivered(&parent, &fan_in.claim_id)
            .unwrap();
        assert!(store.cross_model_child(&child).unwrap().summary_delivered);

        assert_eq!(
            store
                .rollback_cross_model_fan_in_delivery(&parent, &fan_in.claim_id)
                .unwrap(),
            1
        );
        assert!(!store.cross_model_child(&child).unwrap().summary_delivered);
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_none());
        store
            .release_cross_model_fan_in_claim(&parent, &fan_in.claim_id)
            .unwrap();
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_some());
    }

    #[test]
    fn removing_queued_fan_in_is_rejected_but_redelivery_releases_it() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();

        let first = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        store
            .enqueue_message(
                &parent,
                &QueuedRow {
                    id: "fan-in-row".into(),
                    kind: "queue".into(),
                    text: first.report,
                    created_at: crate::database::now(),
                    attachments: Vec::new(),
                    cross_model_claim_id: Some(first.claim_id.clone()),
                },
                false,
            )
            .unwrap();
        assert!(matches!(
            store.remove_message(&parent, "fan-in-row"),
            Err(Error::Conflict)
        ));
        assert_eq!(store.message_queue(&parent).unwrap().len(), 1);
        store.reset_cross_model_delivery(&parent, &child).unwrap();
        assert!(store.message_queue(&parent).unwrap().is_empty());

        let retried = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(retried.children, vec![(child, 1)]);
        assert_ne!(retried.claim_id, first.claim_id);
    }

    #[test]
    fn archiving_parent_releases_queued_fan_in_claim() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();
        let fan_in = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        store
            .enqueue_message(
                &parent,
                &QueuedRow {
                    id: "fan-in-row".into(),
                    kind: "queue".into(),
                    text: fan_in.report,
                    created_at: crate::database::now(),
                    attachments: Vec::new(),
                    cross_model_claim_id: Some(fan_in.claim_id),
                },
                false,
            )
            .unwrap();

        store.archive_agent_session(&parent, true).unwrap();
        assert!(store.message_queue(&parent).unwrap().is_empty());
        assert!(
            !store
                .pending_cross_model_fan_in_parents()
                .unwrap()
                .contains(&parent)
        );
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_some());
    }

    #[test]
    fn fan_in_can_be_reclaimed_after_full_parent_queue_frees_a_slot() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();
        for index in 0..MAX_MESSAGE_QUEUE {
            store
                .enqueue_message(
                    &parent,
                    &QueuedRow {
                        id: format!("queued-{index}"),
                        kind: "queue".into(),
                        text: format!("message {index}"),
                        created_at: crate::database::now(),
                        attachments: Vec::new(),
                        cross_model_claim_id: None,
                    },
                    false,
                )
                .unwrap();
        }

        let first = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        let fan_in_row = QueuedRow {
            id: "fan-in-row".into(),
            kind: "queue".into(),
            text: first.report,
            created_at: crate::database::now(),
            attachments: Vec::new(),
            cross_model_claim_id: Some(first.claim_id.clone()),
        };
        assert!(store.enqueue_message(&parent, &fan_in_row, false).is_err());
        store
            .release_cross_model_fan_in(&parent, &first.claim_id, &first.children)
            .unwrap();

        store.remove_message(&parent, "queued-0").unwrap();
        let retried = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        let retry_row = QueuedRow {
            cross_model_claim_id: Some(retried.claim_id),
            text: retried.report,
            ..fan_in_row
        };
        store.enqueue_message(&parent, &retry_row, false).unwrap();
        assert_eq!(store.message_queue(&parent).unwrap().len(), 50);
    }

    #[test]
    fn startup_releases_claim_without_a_durable_queue_row() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();
        store.claim_cross_model_fan_in(&parent).unwrap().unwrap();

        assert_eq!(
            store.release_orphaned_cross_model_fan_in_claims().unwrap(),
            1
        );
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_some());
    }

    #[test]
    fn failed_delivery_releases_only_the_claimed_follow_up_batch() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let first = active_child_session(&mut store, "first child");
        let second = active_child_session(&mut store, "second child");
        for (child, task) in [(&first, "first task"), (&second, "second task")] {
            store
                .register_cross_model_child(child, &parent, task, "source", "route", "account")
                .unwrap();
            store
                .complete_cross_model_child(child, 1, "completed", Some("done"))
                .unwrap();
        }
        let original_claim = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();

        let _ = store
            .reopen_cross_model_child(&parent, &first, "follow-up")
            .unwrap();
        store
            .complete_cross_model_child(&first, 2, "completed", Some("new result"))
            .unwrap();
        store
            .release_cross_model_fan_in(&parent, &original_claim.claim_id, &original_claim.children)
            .unwrap();

        let claimed = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(claimed.report.contains("second task"));
        assert!(claimed.report.contains("follow-up"));
        let mut claimed = claimed.children;
        claimed.sort();
        let mut expected = vec![(first, 2), (second, 1)];
        expected.sort();
        assert_eq!(claimed, expected);
    }

    #[test]
    fn archived_completed_child_is_reactivated_with_its_native_context() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "first task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();
        store.archive_agent_session(&child, true).unwrap();

        assert!(
            store
                .cross_model_child_needs_reactivation(&parent, &child)
                .unwrap()
        );
        let (reopened, reactivated) = store
            .reopen_cross_model_child(&parent, &child, "continue")
            .unwrap();
        assert!(reactivated);
        assert_eq!(reopened.status, "starting");
        let head = store.session(&child).unwrap();
        assert_eq!(head.lifecycle, SessionLifecycle::Active);
        assert_eq!(head.status, SessionStatus::Idle);
        let run = store.agent_run(&child).unwrap();
        assert!(run.active);
        assert_eq!(run.native_id.as_deref(), Some("native-child"));
        assert_eq!(run.policy, ApprovalPolicy::Auto);
    }

    #[test]
    fn follow_up_summary_never_reuses_a_previous_turn_answer() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "first", "source", "route", "account")
            .unwrap();
        store
            .append_agent_records(
                &child,
                vec![TimelineWrite {
                    id: "turn1-answer".into(),
                    turn_id: "turn1".into(),
                    expected_revision: 0,
                    body: TimelineBody::Message {
                        role: MessageRole::Assistant,
                        final_answer: true,
                        attachments: Vec::new(),
                    },
                    text: "old answer".into(),
                    replace: false,
                    subagent_id: None,
                }],
            )
            .unwrap();
        assert_eq!(
            store.cross_model_child_summary(&child).unwrap().as_deref(),
            Some("old answer")
        );
        store
            .complete_cross_model_child(&child, 1, "completed", Some("old answer"))
            .unwrap();
        store
            .reopen_cross_model_child(&parent, &child, "follow-up")
            .unwrap();
        assert_eq!(store.cross_model_child_task_turn(&child).unwrap(), 2);
        assert_eq!(store.cross_model_child_summary(&child).unwrap(), None);
    }

    #[test]
    fn stale_completion_cannot_overwrite_a_new_generation() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "first", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("first"))
            .unwrap();
        store
            .reopen_cross_model_child(&parent, &child, "follow-up")
            .unwrap();
        assert!(matches!(
            store.complete_cross_model_child(&child, 1, "failed", Some("stale")),
            Err(Error::Conflict)
        ));
        let current = store.cross_model_child(&child).unwrap();
        assert_eq!(current.status, "starting");
        assert_eq!(current.task, "follow-up");
    }

    #[test]
    fn fan_in_stays_within_the_message_byte_limit_and_names_every_child() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let mut children = Vec::new();
        for index in 0..20 {
            let child = active_child_session(&mut store, &format!("child {index}"));
            store
                .register_cross_model_child(
                    &child,
                    &parent,
                    &"任务".repeat(10_000),
                    "source",
                    "route",
                    "account",
                )
                .unwrap();
            store
                .complete_cross_model_child(&child, 1, "completed", Some(&"结果".repeat(10_000)))
                .unwrap();
            children.push(child);
        }
        let fan_in = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert!(fan_in.report.len() <= CROSS_MODEL_REPORT_BYTES);
        assert_eq!(fan_in.children.len(), children.len());
        assert!(children.iter().all(|child| fan_in.report.contains(child)));
    }

    #[test]
    fn fan_in_collapses_repeated_filler_text() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(
                &child,
                &parent,
                &"a".repeat(1_000),
                "source",
                "route",
                "account",
            )
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some(&"b".repeat(1_000)))
            .unwrap();
        let fan_in = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(fan_in.children, vec![(child.clone(), 1)]);
        assert!(fan_in.report.contains(&child));
        assert!(fan_in.report.contains("连续重复 1000 个 `a`"));
        assert!(fan_in.report.contains("连续重复 1000 个 `b`"));
        assert!(!fan_in.report.contains(&"a".repeat(120)));
        assert!(!fan_in.report.contains(&"b".repeat(120)));
    }

    #[test]
    fn fan_in_claims_only_the_children_in_each_bounded_batch() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        for index in 0..101 {
            let child = active_child_session(&mut store, &format!("child {index}"));
            store
                .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
                .unwrap();
            store
                .complete_cross_model_child(&child, 1, "completed", Some("done"))
                .unwrap();
        }
        let first = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(first.children.len(), 100);
        store
            .mark_cross_model_fan_in_delivered(&parent, &first.claim_id)
            .unwrap();
        let second = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(second.children.len(), 1);
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_none());
    }

    #[test]
    fn card_fields_are_utf8_byte_bounded() {
        assert_eq!(cross_model_card_task(&"中".repeat(8_000)).len(), 3_000);
        assert_eq!(cross_model_card_summary(&"中".repeat(1_000)).len(), 300);
        assert!(
            serde_json::to_vec(&TimelineBody::Subagent {
                subagent_id: "x".repeat(128),
                name: "x".repeat(201),
                role: Some("跨模型子 Agent · YOLO".into()),
                task: Some(cross_model_card_task(&"\"".repeat(65_536))),
                status: "completed".into(),
                can_message: false,
                summary: cross_model_card_summary(&"\"".repeat(65_536)),
                created_at: i64::MAX,
                updated_at: i64::MAX,
            })
            .unwrap()
            .len()
                <= 8_192
        );
    }

    #[test]
    fn unknown_direct_session_and_manual_responsibility_are_atomic() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = active_child_session(&mut store, "legacy unknown");
        store.connection.execute_batch("CREATE TRIGGER reject_legacy_responsibility BEFORE INSERT ON orch_recovery_jobs WHEN NEW.kind='legacy_session' BEGIN SELECT RAISE(ABORT,'injected failure'); END;").unwrap();
        assert!(store.mark_agent_execution_unknown(&id).is_err());
        assert!(!store.agent_execution_unknown(&id).unwrap());
        store
            .connection
            .execute_batch("DROP TRIGGER reject_legacy_responsibility")
            .unwrap();
        store.mark_agent_execution_unknown(&id).unwrap();
        assert!(store.agent_execution_unknown(&id).unwrap());
        let responsibility: (String, String, i64) = store.connection.query_row("SELECT state,owner,next_check_at FROM orch_recovery_jobs WHERE kind='legacy_session' AND object_id=?1", [&id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?))).unwrap();
        assert_eq!(responsibility.0, "manual_required");
        assert_eq!(responsibility.1, "manual-legacy-session-cleanup");
        assert!(responsibility.2 > 0);
        store.clear_agent_execution_unknown(&id).unwrap();
        assert!(!store.agent_execution_unknown(&id).unwrap());
        let state: String = store
            .connection
            .query_row(
                "SELECT state FROM orch_recovery_jobs WHERE kind='legacy_session' AND object_id=?1",
                [&id],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(state, "complete");
    }

    #[test]
    fn stop_archival_keeps_the_execution_fence_until_exit_confirmation() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = active_child_session(&mut store, "stop intent");
        store.connection.execute_batch("CREATE TRIGGER reject_stop_responsibility BEFORE INSERT ON orch_recovery_jobs WHEN NEW.kind='legacy_session' BEGIN SELECT RAISE(ABORT,'injected failure'); END;").unwrap();
        assert!(store.archive_agent_session_for_stop(&id, true).is_err());
        assert!(store.agent_run(&id).unwrap().active);
        assert!(!store.agent_execution_unknown(&id).unwrap());
        assert_eq!(
            store.session(&id).unwrap().lifecycle,
            SessionLifecycle::Active
        );
        store
            .connection
            .execute_batch("DROP TRIGGER reject_stop_responsibility")
            .unwrap();
        assert!(!store.archive_agent_session_for_stop(&id, true).unwrap());
        assert!(!store.agent_run(&id).unwrap().active);
        assert!(store.agent_execution_unknown(&id).unwrap());
        assert!(store.begin_agent_turn(&id).is_err());
        assert!(!store.agent_execution_stopped(&id).unwrap());
        store.clear_agent_execution_unknown(&id).unwrap();
        assert!(store.agent_execution_stopped(&id).unwrap());
        assert!(!store.agent_execution_unknown(&id).unwrap());
    }

    fn seed_shared_pending_requests(store: &mut Store, session_id: &str) {
        for (id, body) in [
            (
                "shared-permission",
                TimelineBody::PermissionRequest {
                    request_id: "permission-request".into(),
                    tool: "Bash".into(),
                    resolved: false,
                    allowed: None,
                    subagent: None,
                },
            ),
            (
                "shared-question",
                TimelineBody::Question {
                    request_id: "question-request".into(),
                    questions: Vec::new(),
                    resolved: false,
                    cancelled: None,
                    subagent: None,
                },
            ),
        ] {
            store
                .write_timeline(
                    session_id,
                    TimelineWrite {
                        id: id.into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body,
                        text: String::new(),
                        replace: false,
                        subagent_id: None,
                    },
                )
                .unwrap();
        }
    }

    #[test]
    fn resolved_request_events_replay_scoped_revisions_for_interrupt_and_archive() {
        for archive in [false, true] {
            let directory = tempfile::tempdir().unwrap();
            let mut store = Store::open(directory.path()).unwrap();
            let target = active_child_session(&mut store, "target");
            let other = active_child_session(&mut store, "other");
            seed_shared_pending_requests(&mut store, &target);
            seed_shared_pending_requests(&mut store, &other);
            let scope = format!("timeline:{target}");
            let other_scope = format!("timeline:{other}");
            let before = store.events(&scope, 0, 40).unwrap().latest_seq;
            let other_before = store.events(&other_scope, 0, 40).unwrap().latest_seq;
            if archive {
                store.archive_agent_session_for_stop(&target, true).unwrap();
            } else {
                assert_eq!(store.resolve_all_agent_requests(&target).unwrap(), 2);
            }
            let events = store.events(&scope, before, 40).unwrap();
            assert_eq!(events.items.len(), 2);
            assert_eq!(events.latest_seq, before + 2);
            let replay = store
                .timeline_lookup(
                    &target,
                    events
                        .items
                        .iter()
                        .map(|event| event.entity_id.clone())
                        .collect(),
                )
                .unwrap();
            assert_eq!(replay.items.len(), 2);
            for event in &events.items {
                assert_eq!(event.kind, "timeline.updated");
                assert_eq!(event.data["resolved"], true);
                let record = replay
                    .items
                    .iter()
                    .find(|record| record.id == event.entity_id)
                    .unwrap();
                assert_eq!(record.revision, 2);
                assert_eq!(event.data["revision"], record.revision);
                assert_eq!(event.data["position"], record.position);
                assert!(matches!(
                    &record.body,
                    TimelineBody::PermissionRequest { resolved: true, .. }
                        | TimelineBody::Question { resolved: true, .. }
                ));
                let untouched = store.timeline_record(&other, &record.id).unwrap();
                assert_eq!(untouched.revision, 1);
                assert!(matches!(
                    &untouched.body,
                    TimelineBody::PermissionRequest {
                        resolved: false,
                        ..
                    } | TimelineBody::Question {
                        resolved: false,
                        ..
                    }
                ));
            }
            assert!(
                store
                    .events(&other_scope, other_before, 40)
                    .unwrap()
                    .items
                    .is_empty()
            );
            assert_eq!(store.resolve_all_agent_requests(&target).unwrap(), 0);
            assert!(
                store
                    .events(&scope, events.latest_seq, 40)
                    .unwrap()
                    .items
                    .is_empty()
            );
        }
    }

    #[test]
    fn request_resolution_event_failure_rolls_back_archive_and_stop_responsibility() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let target = active_child_session(&mut store, "archive atomicity");
        seed_shared_pending_requests(&mut store, &target);
        let scope = format!("timeline:{target}");
        let before = store.events(&scope, 0, 40).unwrap().latest_seq;
        store.connection.execute_batch("CREATE TRIGGER reject_resolved_request_event BEFORE INSERT ON change_events WHEN NEW.kind='timeline.updated' AND json_extract(NEW.payload,'$.resolved')=1 BEGIN SELECT RAISE(ABORT,'injected event failure'); END;").unwrap();
        assert!(store.archive_agent_session_for_stop(&target, true).is_err());
        assert!(store.agent_run(&target).unwrap().active);
        assert!(!store.agent_execution_unknown(&target).unwrap());
        assert_eq!(
            store.session(&target).unwrap().lifecycle,
            SessionLifecycle::Active
        );
        let responsibilities: i64 = store.connection.query_row("SELECT count(*) FROM orch_recovery_jobs WHERE kind='legacy_session' AND object_id=?1", [&target], |row| row.get(0)).unwrap();
        assert_eq!(responsibilities, 0);
        for id in ["shared-permission", "shared-question"] {
            let record = store.timeline_record(&target, id).unwrap();
            assert_eq!(record.revision, 1);
            assert!(matches!(
                record.body,
                TimelineBody::PermissionRequest {
                    resolved: false,
                    ..
                } | TimelineBody::Question {
                    resolved: false,
                    ..
                }
            ));
        }
        assert_eq!(store.events(&scope, before, 40).unwrap().latest_seq, before);
        assert!(store.resolve_all_agent_requests(&target).is_err());
        assert_eq!(
            store
                .timeline_record(&target, "shared-permission")
                .unwrap()
                .revision,
            1
        );
        store
            .connection
            .execute_batch("DROP TRIGGER reject_resolved_request_event")
            .unwrap();
        store.archive_agent_session_for_stop(&target, true).unwrap();
        assert_eq!(store.events(&scope, before, 40).unwrap().items.len(), 2);
        store
            .write_timeline(
                &target,
                TimelineWrite {
                    id: "late-permission".into(),
                    turn_id: "turn1".into(),
                    expected_revision: 0,
                    body: TimelineBody::PermissionRequest {
                        request_id: "late-request".into(),
                        tool: "Bash".into(),
                        resolved: false,
                        allowed: None,
                        subagent: None,
                    },
                    text: String::new(),
                    replace: false,
                    subagent_id: None,
                },
            )
            .unwrap();
        let after_late = store.events(&scope, before, 40).unwrap().latest_seq;
        store.connection.execute_batch("CREATE TRIGGER reject_resolved_request_event BEFORE INSERT ON change_events WHEN NEW.kind='timeline.updated' AND json_extract(NEW.payload,'$.resolved')=1 BEGIN SELECT RAISE(ABORT,'injected event failure'); END;").unwrap();
        assert!(store.clear_agent_execution_unknown(&target).is_err());
        assert!(store.agent_execution_unknown(&target).unwrap());
        assert_eq!(
            store
                .timeline_record(&target, "late-permission")
                .unwrap()
                .revision,
            1
        );
        assert!(
            store
                .events(&scope, after_late, 40)
                .unwrap()
                .items
                .is_empty()
        );
        store
            .connection
            .execute_batch("DROP TRIGGER reject_resolved_request_event")
            .unwrap();
        store.clear_agent_execution_unknown(&target).unwrap();
        assert!(!store.agent_execution_unknown(&target).unwrap());
        let resolved = store.events(&scope, after_late, 40).unwrap();
        assert_eq!(resolved.items.len(), 1);
        assert_eq!(resolved.items[0].entity_id, "late-permission");
        assert_eq!(resolved.items[0].data["revision"], 2);
        assert_eq!(resolved.items[0].data["resolved"], true);
        assert!(matches!(
            store
                .timeline_record(&target, "late-permission")
                .unwrap()
                .body,
            TimelineBody::PermissionRequest { resolved: true, .. }
        ));
    }

    #[test]
    fn expired_fan_in_claim_lease_is_reclaimable_and_cleans_unconsumed_queue_entry() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child = active_child_session(&mut store, "child");
        store
            .register_cross_model_child(&child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .complete_cross_model_child(&child, 1, "completed", Some("done"))
            .unwrap();

        let first = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(first.children, vec![(child.clone(), 1)]);
        assert!(
            store
                .pending_cross_model_fan_in_parents()
                .unwrap()
                .is_empty()
        );
        assert!(store.claim_cross_model_fan_in(&parent).unwrap().is_none());
        assert!(matches!(
            store.acknowledge_cross_model_child(&parent, &child),
            Err(Error::Conflict)
        ));

        store
            .enqueue_message(
                &parent,
                &QueuedRow {
                    id: "queued-fan-in".into(),
                    kind: "queue".into(),
                    text: first.report.clone(),
                    created_at: crate::database::now(),
                    attachments: Vec::new(),
                    cross_model_claim_id: Some(first.claim_id.clone()),
                },
                false,
            )
            .unwrap();
        assert_eq!(store.message_queue(&parent).unwrap().len(), 1);

        let expired_at =
            crate::database::now().saturating_sub(CROSS_MODEL_FAN_IN_CLAIM_LEASE_MILLIS + 1);
        store
            .connection
            .execute(
                "UPDATE cross_model_children SET summary_claimed_at=?1 WHERE child_session_id=?2",
                params![expired_at, child],
            )
            .unwrap();

        assert_eq!(
            store.pending_cross_model_fan_in_parents().unwrap(),
            vec![parent.clone()]
        );
        let reclaimed = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_ne!(reclaimed.claim_id, first.claim_id);
        assert_eq!(reclaimed.children, vec![(child.clone(), 1)]);
        assert!(store.message_queue(&parent).unwrap().is_empty());
    }

    #[test]
    fn idle_reminder_preserves_busy_queued_and_followed_up_sessions() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = active_child_session(&mut store, "reminder");
        store.begin_agent_turn(&id).unwrap();
        store
            .finish_agent_turn_status(&id, SessionStatus::Running)
            .unwrap();
        assert!(!store.archive_idle_reminder(&id, i64::MAX).unwrap());
        store
            .finish_agent_turn_status(&id, SessionStatus::Idle)
            .unwrap();
        let row = QueuedRow {
            id: "follow-up".into(),
            kind: "queue".into(),
            text: "more".into(),
            created_at: crate::database::now(),
            attachments: vec![],
            cross_model_claim_id: None,
        };
        store.enqueue_message(&id, &row, false).unwrap();
        assert!(!store.archive_idle_reminder(&id, i64::MAX).unwrap());
        assert_eq!(store.message_queue(&id).unwrap().len(), 1);
        store.remove_message(&id, &row.id).unwrap();
        store.begin_agent_turn(&id).unwrap();
        assert!(!store.archive_idle_reminder(&id, i64::MAX).unwrap());
        assert!(store.agent_run(&id).unwrap().active);
    }

    #[test]
    fn resume_archived_agent_supports_sessions_without_native_id_or_recovery_job() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let session_id = active_child_session(&mut store, "unbound-turn");
        store.begin_agent_turn(&session_id).unwrap();
        store.archive_agent_session(&session_id, true).unwrap();

        let resumed = store.resume_archived_agent(&session_id).unwrap();
        assert_eq!(resumed.lifecycle, SessionLifecycle::Active);
        assert_eq!(resumed.status, SessionStatus::Idle);
        assert!(store.agent_run(&session_id).unwrap().active);
    }

    #[test]
    fn child_summary_falls_back_to_error_record_and_joins_multi_segment_answers() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = session(&mut store, "parent");
        let failed_child = active_child_session(&mut store, "failed-child");
        store
            .register_cross_model_child(
                &failed_child,
                &parent,
                "task",
                "source",
                "route",
                "account",
            )
            .unwrap();
        store
            .append_agent_records(
                &failed_child,
                vec![TimelineWrite {
                    id: "turn1-error".into(),
                    turn_id: "turn1".into(),
                    expected_revision: 0,
                    body: TimelineBody::Error { driver_error: None },
                    text: "429 Too Many Requests: quota exhausted".into(),
                    replace: false,
                    subagent_id: None,
                }],
            )
            .unwrap();
        assert_eq!(
            store
                .cross_model_child_summary(&failed_child)
                .unwrap()
                .as_deref(),
            Some("429 Too Many Requests: quota exhausted")
        );
        assert_eq!(
            store.cross_model_child_result(&failed_child).unwrap(),
            "429 Too Many Requests: quota exhausted"
        );

        let multi_child = active_child_session(&mut store, "multi-child");
        store
            .register_cross_model_child(&multi_child, &parent, "task", "source", "route", "account")
            .unwrap();
        store
            .append_agent_records(
                &multi_child,
                vec![
                    TimelineWrite {
                        id: "turn1-answer".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::Assistant,
                            final_answer: true,
                            attachments: Vec::new(),
                        },
                        text: "Pre-tool analysis".into(),
                        replace: false,
                        subagent_id: None,
                    },
                    TimelineWrite {
                        id: "turn1-answer-2".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::Assistant,
                            final_answer: true,
                            attachments: Vec::new(),
                        },
                        text: "Post-tool conclusion".into(),
                        replace: false,
                        subagent_id: None,
                    },
                ],
            )
            .unwrap();
        assert_eq!(
            store
                .cross_model_child_summary(&multi_child)
                .unwrap()
                .as_deref(),
            Some("Pre-tool analysis\n\nPost-tool conclusion")
        );
        assert_eq!(
            store.cross_model_child_result(&multi_child).unwrap(),
            "Pre-tool analysis\n\nPost-tool conclusion"
        );
    }

    #[test]
    fn queued_fan_in_coalesces_siblings_and_renews_lease_during_long_parent_turn() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let parent = active_child_session(&mut store, "parent");
        let child_a = active_child_session(&mut store, "child-a");
        let child_b = active_child_session(&mut store, "child-b");
        for (child, task) in [(&child_a, "task A"), (&child_b, "task B")] {
            store
                .register_cross_model_child(child, &parent, task, "source", "route", "account")
                .unwrap();
        }
        store
            .complete_cross_model_child(&child_a, 1, "completed", Some("result A"))
            .unwrap();
        let first = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(first.children, vec![(child_a.clone(), 1)]);
        store
            .enqueue_message(
                &parent,
                &QueuedRow {
                    id: "fan-in-1".into(),
                    kind: "queue".into(),
                    text: first.report.clone(),
                    created_at: crate::database::now(),
                    attachments: Vec::new(),
                    cross_model_claim_id: Some(first.claim_id.clone()),
                },
                false,
            )
            .unwrap();

        // Simulate >60s passing while parent turn is still running, with active heartbeat renewal:
        let near_expired = crate::database::now().saturating_sub(50_000);
        store
            .connection
            .execute(
                "UPDATE cross_model_children SET summary_claimed_at=?1 WHERE child_session_id=?2",
                params![near_expired, child_a],
            )
            .unwrap();
        assert_eq!(store.renew_cross_model_fan_in_claims(&parent).unwrap(), 1);
        assert!(
            store
                .pending_cross_model_fan_in_parents()
                .unwrap()
                .is_empty()
        );

        // Now sibling B completes while A's fan-in is still unpopped in the queue:
        store
            .complete_cross_model_child(&child_b, 1, "completed", Some("result B"))
            .unwrap();
        let combined = store.claim_cross_model_fan_in(&parent).unwrap().unwrap();
        assert_eq!(combined.children.len(), 2);
        assert!(combined.report.contains("result A"));
        assert!(combined.report.contains("result B"));
        // Previous unpopped queue entry was replaced so only one combined turn runs:
        assert!(store.message_queue(&parent).unwrap().is_empty());
    }

    #[test]
    fn agy_agent_controls_enable_model_and_mode_unless_profile_bound() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let native_head = store
            .create_agent_session(
                CreateAgentSession {
                    agent: AgentKind::Agy,
                    title: "agy-native".into(),
                    workspace: "/synthetic".into(),
                    auto_approve: false,
                    approval_policy: Some(TerminalApprovalPolicy::Standard),
                    mode: None,
                    model: Some("gemini-4-neon".into()),
                    effort: Some("medium".into()),
                    agent_preset: None,
                    account_id: None,
                    resume: None,
                },
                ApprovalPolicy::Standard,
            )
            .unwrap();

        let controls = store.agent_controls().unwrap();
        let native_controls = controls
            .iter()
            .find(|item| item.session_id == native_head.id)
            .unwrap();
        assert!(native_controls.model);
        assert!(native_controls.mode);
        assert!(!native_controls.compact);

        let now = crate::database::now();
        store
            .connection
            .execute(
                "INSERT INTO managed_accounts(id,agent,name,is_default,created_at,updated_at,api_profile)
                 VALUES('agy-gateway','agy','AGY Gateway',0,?1,?1,'{\"model\":\"custom-gw\"}')",
                params![now],
            )
            .unwrap();
        let bound_head = store
            .create_agent_session(
                CreateAgentSession {
                    agent: AgentKind::Agy,
                    title: "agy-bound".into(),
                    workspace: "/synthetic".into(),
                    auto_approve: false,
                    approval_policy: Some(TerminalApprovalPolicy::Standard),
                    mode: None,
                    model: Some("custom-gw".into()),
                    effort: None,
                    agent_preset: None,
                    account_id: Some("agy-gateway".into()),
                    resume: None,
                },
                ApprovalPolicy::Standard,
            )
            .unwrap();

        let controls = store.agent_controls().unwrap();
        let bound_controls = controls
            .iter()
            .find(|item| item.session_id == bound_head.id)
            .unwrap();
        assert!(!bound_controls.model);
        assert!(!bound_controls.mode);
    }

    #[test]
    fn switch_agent_model_source_updates_head_and_run_atomically() {
        let directory = tempfile::tempdir().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let now = crate::database::now();
        store
            .connection
            .execute(
                "INSERT INTO managed_accounts(id,agent,name,is_default,created_at,updated_at,api_profile)
                 VALUES('acct-1','claude','Source 1',0,?1,?1,'{\"protocol\":\"anthropic\",\"baseUrl\":\"https://a.invalid\",\"model\":\"claude-old\"}'),
                       ('acct-2','codex','Source 2',0,?1,?1,'{\"protocol\":\"openai_responses\",\"baseUrl\":\"https://b.invalid\",\"model\":\"gpt-new\"}')",
                params![now],
            )
            .unwrap();
        let head = store
            .create_agent_session(
                CreateAgentSession {
                    agent: AgentKind::Claude,
                    title: "api-source-switch".into(),
                    workspace: "/synthetic".into(),
                    auto_approve: false,
                    approval_policy: Some(TerminalApprovalPolicy::Standard),
                    mode: Some("plan".into()),
                    model: Some("claude-old".into()),
                    effort: Some("high".into()),
                    agent_preset: None,
                    account_id: Some("acct-1".into()),
                    resume: None,
                },
                ApprovalPolicy::Standard,
            )
            .unwrap();

        assert!(
            store
                .build_timeline_handoff_context(
                    &head.id,
                    "claude",
                    Some("claude-old"),
                    "codex",
                    "gpt-new",
                )
                .unwrap()
                .is_none()
        );

        let _ = store.begin_agent_turn(&head.id).unwrap();
        store
            .append_agent_records(
                &head.id,
                vec![
                    TimelineWrite {
                        id: "turn1-user".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::User,
                            final_answer: false,
                            attachments: Vec::new(),
                        },
                        text: "Check auth bug".into(),
                        replace: false,
                        subagent_id: None,
                    },
                    TimelineWrite {
                        id: "turn1-assistant".into(),
                        turn_id: "turn1".into(),
                        expected_revision: 0,
                        body: TimelineBody::Message {
                            role: MessageRole::Assistant,
                            final_answer: true,
                            attachments: Vec::new(),
                        },
                        text: "Auth middleware checks wrong header.".into(),
                        replace: false,
                        subagent_id: None,
                    },
                ],
            )
            .unwrap();

        store
            .update_session(
                &head.id,
                UpdateSession {
                    revision: head.revision,
                    title: None,
                    lifecycle: None,
                    status: Some(SessionStatus::Running),
                },
            )
            .unwrap();
        assert!(
            store
                .switch_agent_model_source(
                    &head.id,
                    AgentKind::Codex,
                    "acct-2",
                    "gpt-new",
                    Some("medium"),
                    None,
                    PermissionMode::Plan,
                    Some("handoff"),
                )
                .is_err()
        );

        let current_head = store.session(&head.id).unwrap();
        store
            .update_session(
                &head.id,
                UpdateSession {
                    revision: current_head.revision,
                    title: None,
                    lifecycle: None,
                    status: Some(SessionStatus::Idle),
                },
            )
            .unwrap();

        let handoff = store
            .build_timeline_handoff_context(
                &head.id,
                "claude",
                Some("claude-old"),
                "codex",
                "gpt-new",
            )
            .unwrap()
            .unwrap();
        assert!(handoff.contains("Check auth bug"));
        assert!(handoff.contains("Auth middleware checks wrong header."));

        let updated = store
            .switch_agent_model_source(
                &head.id,
                AgentKind::Codex,
                "acct-2",
                "gpt-new",
                Some("medium"),
                None,
                PermissionMode::Plan,
                Some(&handoff),
            )
            .unwrap();
        assert_eq!(updated.agent, AgentKind::Codex);
        assert_eq!(updated.account_id.as_deref(), Some("acct-2"));
        assert_eq!(updated.model.as_deref(), Some("gpt-new"));
        assert_eq!(updated.effort.as_deref(), Some("medium"));

        let run = store.agent_run(&head.id).unwrap();
        assert_eq!(run.agent, AgentKind::Codex);
        assert_eq!(run.account_id.as_deref(), Some("acct-2"));
        assert_eq!(run.native_id, None);
        assert_eq!(run.handoff_context.as_deref(), Some(handoff.as_str()));

        store.clear_agent_handoff_context(&head.id).unwrap();
        assert_eq!(store.agent_run(&head.id).unwrap().handoff_context, None);
    }
}
