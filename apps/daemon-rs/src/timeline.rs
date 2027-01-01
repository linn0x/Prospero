use std::collections::HashSet;

use rusqlite::{OptionalExtension, Transaction, params};

use crate::database::{Store, validate_id, validate_text};
use crate::error::{Error, Result};
use crate::protocol::*;

const MAX_POSITION: i64 = 9_007_199_254_740_991;
const MAX_BODY: i64 = 1024 * 1024 * 1024;
const PREVIEW_BYTES: usize = 4096;
/// The most text that an agent's record takes in one write. The runtime cuts
/// its texts to this, so a long answer is kept and does not fail its turn.
pub(crate) const MAX_AGENT_WRITE_BYTES: usize = 512 * 1024;
const MAX_METADATA_BYTES: usize = 8192;
pub(crate) const REMOTE_SNAPSHOT_RECORD_LIMIT: usize = 400;
const REMOTE_SNAPSHOT_MAX_BYTES: usize = 4 * 1024 * 1024;

fn fit_diff_metadata(mut body: TimelineBody) -> Result<TimelineBody> {
    if serde_json::to_vec(&body)?.len() > 1024 * 1024 {
        return Err(Error::Invalid("timeline metadata exceeds limit".into()));
    }
    while serde_json::to_vec(&body)?.len() > MAX_METADATA_BYTES {
        let diff = match &mut body {
            TimelineBody::Tool { diff, .. } => diff.as_mut(),
            TimelineBody::TurnEnd { diffs, .. } => {
                diffs.iter_mut().max_by_key(|diff| diff.patch.len())
            }
            _ => None,
        };
        if let Some(diff) = diff.filter(|diff| !diff.patch.is_empty()) {
            let mut boundary = diff.patch.len() / 2;
            while !diff.patch.is_char_boundary(boundary) {
                boundary -= 1;
            }
            diff.patch.truncate(boundary);
            diff.truncated = true;
            continue;
        }
        break;
    }
    if serde_json::to_vec(&body)?.len() > MAX_METADATA_BYTES {
        if matches!(&body, TimelineBody::TurnEnd { .. }) {
            let mut dropped_files = 0usize;
            let mut dropped_additions = 0_i64;
            let mut dropped_deletions = 0_i64;
            let mut has_summary = false;
            while serde_json::to_vec(&body)?.len() > MAX_METADATA_BYTES {
                let TimelineBody::TurnEnd { diffs, .. } = &mut body else {
                    unreachable!();
                };
                if has_summary {
                    diffs.pop();
                }
                let Some(popped) = diffs.pop() else {
                    return Err(Error::Invalid("timeline metadata exceeds limit".into()));
                };
                dropped_files += 1;
                dropped_additions = dropped_additions.saturating_add(popped.additions);
                dropped_deletions = dropped_deletions.saturating_add(popped.deletions);
                diffs.push(FileDiff {
                    path: format!("... (+{dropped_files} truncated files)"),
                    patch: String::new(),
                    additions: dropped_additions,
                    deletions: dropped_deletions,
                    truncated: true,
                });
                has_summary = true;
                if diffs.len() == 1 && serde_json::to_vec(&body)?.len() > MAX_METADATA_BYTES {
                    return Err(Error::Invalid("timeline metadata exceeds limit".into()));
                }
            }
            return Ok(body);
        }
        return Err(Error::Invalid("timeline metadata exceeds limit".into()));
    }
    Ok(body)
}
const COLUMNS: &str =
    "r.id,r.turn_id,r.position,r.revision,r.generation,r.body,r.preview,c.bytes,r.subagent_id";
const SOURCE: &str =
    "timeline_records r JOIN content_heads c ON c.session_id=r.session_id AND c.id=r.id";
const RECORD_BY_ID_SQL: &str = "SELECT r.id,r.turn_id,r.position,r.revision,r.generation,r.body,r.preview,c.bytes,r.subagent_id FROM timeline_records r JOIN content_heads c ON c.session_id=r.session_id AND c.id=r.id WHERE r.session_id=?1 AND r.id=?2";

fn record(row: &rusqlite::Row<'_>) -> rusqlite::Result<TimelineRecord> {
    let json: String = row.get(5)?;
    let body = serde_json::from_str(&json).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(5, rusqlite::types::Type::Text, Box::new(error))
    })?;
    let preview: String = row.get(6)?;
    let bytes: i64 = row.get(7)?;
    Ok(TimelineRecord {
        id: row.get(0)?,
        turn_id: row.get(1)?,
        position: row.get(2)?,
        revision: row.get(3)?,
        generation: row.get(4)?,
        body,
        truncated: bytes > preview.len() as i64,
        preview,
        bytes,
        subagent_id: row.get(8)?,
    })
}

pub(crate) fn terminal_plain_text(text: &str) -> String {
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum State {
        Ground,
        Escape,
        Csi,
        Osc,
        String,
        StringEscape,
    }
    let mut out = String::with_capacity(text.len());
    let mut state = State::Ground;
    for ch in text.replace("\r\n", "\n").chars() {
        match state {
            State::Ground => match ch {
                '\u{1b}' => state = State::Escape,
                '\r' => {
                    if !out.ends_with('\n') {
                        out.push('\n');
                    }
                }
                '\n' | '\t' => out.push(ch),
                '\u{08}' => {
                    out.pop();
                }
                _ if ch == '\u{0}' || ch.is_control() => {}
                _ => out.push(ch),
            },
            State::Escape => {
                state = match ch {
                    '[' => State::Csi,
                    ']' => State::Osc,
                    'P' | 'X' | '^' | '_' => State::String,
                    '\u{20}'..='\u{2f}' => State::Escape,
                    '\u{30}'..='\u{7e}' => State::Ground,
                    '\u{1b}' => State::Escape,
                    _ => State::Ground,
                };
            }
            State::Csi => {
                if ('\u{40}'..='\u{7e}').contains(&ch) {
                    state = State::Ground;
                } else if ch == '\u{1b}' {
                    state = State::Escape;
                }
            }
            State::Osc => {
                if ch == '\u{07}' {
                    state = State::Ground;
                } else if ch == '\u{1b}' {
                    state = State::StringEscape;
                }
            }
            State::String => {
                if ch == '\u{1b}' {
                    state = State::StringEscape;
                } else if ch == '\u{07}' {
                    state = State::Ground;
                }
            }
            State::StringEscape => {
                state = if ch == '\\' {
                    State::Ground
                } else {
                    State::String
                };
            }
        }
    }
    let mut compact = String::with_capacity(out.len());
    let mut blank_run = 0usize;
    for line in out.lines() {
        let line = line.trim_end();
        if line.is_empty() {
            blank_run += 1;
            if blank_run > 1 {
                continue;
            }
        } else {
            blank_run = 0;
        }
        compact.push_str(line);
        compact.push('\n');
    }
    compact.trim().to_owned()
}

fn preview(text: String) -> String {
    let mut text = terminal_plain_text(&text);
    let mut end = text.len().min(PREVIEW_BYTES);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text.truncate(end);
    text
}

/// Agent-generated record ids carry prefixes (`sub-{id}-…`, permission uuids)
/// and may be longer than the generic 128-char id limit.
pub(crate) fn validate_record_id(id: &str) -> Result<()> {
    if id.is_empty()
        || id.len() > 256
        || !id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
    {
        return Err(Error::Invalid("invalid record id".into()));
    }
    Ok(())
}

impl Store {
    pub fn seed_conversation(&mut self, turns: usize) -> Result<SessionHead> {
        if turns == 0 || turns > 25000 || self.session_summary(None)?.total != 0 {
            return Err(Error::Invalid(
                "conversation seeding requires an empty database and 1..25000 turns".into(),
            ));
        }
        let session = self.create_session(CreateSession {
            agent: AgentKind::Codex,
            kind: SessionKind::Structured,
            title: "Conversation benchmark".into(),
            workspace: "/synthetic".into(),
        })?;
        let transaction = self.connection.transaction()?;
        for index in 0..turns {
            let entries = [
                (
                    TimelineBody::Message {
                        role: MessageRole::User,
                        final_answer: false,
                        attachments: Vec::new(),
                    },
                    format!("Synthetic prompt {index}"),
                ),
                (
                    TimelineBody::Tool {
                        name: "Example tool".into(),
                        state: ToolState::Success,
                        summary: format!("Synthetic tool result {index}"),
                        diff: None,
                        has_more: false,
                    },
                    "Synthetic tool output. 中文 🦀\n".repeat(if index + 1 == turns {
                        5000
                    } else {
                        1
                    }),
                ),
                (
                    TimelineBody::Message {
                        role: MessageRole::Assistant,
                        final_answer: true,
                        attachments: Vec::new(),
                    },
                    format!("Synthetic response {index}. 中文 🦀\n")
                        .repeat(if index + 1 == turns { 5000 } else { 1 }),
                ),
                (
                    TimelineBody::TurnEnd {
                        finish: "completed".into(),
                        diffs: Vec::new(),
                    },
                    String::new(),
                ),
            ];
            for (part, (body, text)) in entries.into_iter().enumerate() {
                let encoded = serde_json::to_string(&body)?;
                Self::write_timeline_transaction(
                    &transaction,
                    &session.id,
                    TimelineWrite {
                        id: format!("record-{:09}", index * 4 + part),
                        turn_id: format!("turn-{index}"),
                        expected_revision: 0,
                        body,
                        text,
                        replace: false,
                        subagent_id: None,
                    },
                    encoded,
                    None,
                )?;
            }
        }
        transaction.commit()?;
        self.update_session(
            &session.id,
            UpdateSession {
                revision: 1,
                title: None,
                lifecycle: Some(SessionLifecycle::Archived),
                status: Some(SessionStatus::Completed),
            },
        )
    }

    pub fn timeline_record(&self, session_id: &str, id: &str) -> Result<TimelineRecord> {
        validate_id(session_id)?;
        validate_id(id)?;
        self.connection
            .prepare_cached(RECORD_BY_ID_SQL)?
            .query_row(params![session_id, id], record)
            .optional()?
            .ok_or(Error::NotFound)
    }

    pub fn write_timeline(
        &mut self,
        session_id: &str,
        mut input: TimelineWrite,
    ) -> Result<TimelineRecord> {
        self.session(session_id)?;
        validate_id(&input.id)?;
        validate_id(&input.turn_id)?;
        if !(0..MAX_POSITION).contains(&input.expected_revision)
            || input.text.len() > CONTENT_CHUNK_BYTES
        {
            return Err(Error::Invalid("invalid timeline write".into()));
        }
        match &input.body {
            TimelineBody::Tool { name, summary, .. } => {
                validate_text(name, 128, false)?;
                if summary.len() > 2048 {
                    return Err(Error::Invalid("tool summary exceeds limit".into()));
                }
            }
            TimelineBody::TurnEnd { finish, .. }
                if !["completed", "failed", "interrupted"].contains(&finish.as_str())
                    || !input.text.is_empty() =>
            {
                return Err(Error::Invalid("invalid turn result".into()));
            }
            _ => {}
        }
        input.body = fit_diff_metadata(input.body)?;
        let body = serde_json::to_string(&input.body)?;
        let previous = match self.timeline_record(session_id, &input.id) {
            Ok(record) => Some(record),
            Err(Error::NotFound) => None,
            Err(error) => return Err(error),
        };
        if previous.as_ref().map_or(0, |record| record.revision) != input.expected_revision {
            return Err(Error::Conflict);
        }
        Self::check_timeline_identity(previous.as_ref(), &input)?;
        let transaction = self.connection.transaction()?;
        let next =
            Self::write_timeline_transaction(&transaction, session_id, input, body, previous)?;
        transaction.commit()?;
        Ok(next)
    }

    fn check_timeline_identity(
        previous: Option<&TimelineRecord>,
        input: &TimelineWrite,
    ) -> Result<()> {
        if let Some(previous) = previous {
            if previous.turn_id != input.turn_id
                || std::mem::discriminant(&previous.body) != std::mem::discriminant(&input.body)
            {
                return Err(Error::Invalid("timeline identity is immutable".into()));
            }
            if let (
                TimelineBody::Message { role: before, .. },
                TimelineBody::Message { role: after, .. },
            ) = (&previous.body, &input.body)
                && before != after
            {
                return Err(Error::Invalid("message role is immutable".into()));
            }
        }
        Ok(())
    }

    /// Append several agent records in one transaction. Streaming deltas reuse
    /// the same record id and carry the revision last seen by the caller.
    pub(crate) fn append_agent_records(
        &mut self,
        session_id: &str,
        writes: Vec<TimelineWrite>,
    ) -> Result<()> {
        if writes.is_empty() {
            return Ok(());
        }
        validate_id(session_id)?;
        self.session(session_id)?;
        let transaction = self.connection.transaction()?;
        for mut input in writes {
            validate_record_id(&input.id)?;
            validate_id(&input.turn_id)?;
            if let Some(subagent) = &input.subagent_id {
                validate_id(subagent)?;
            }
            if input.text.len() > MAX_AGENT_WRITE_BYTES {
                return Err(Error::Invalid("invalid timeline write".into()));
            }
            if let TimelineBody::Tool { name, summary, .. } = &input.body {
                validate_text(name, 128, false)?;
                if summary.len() > 2048 {
                    return Err(Error::Invalid("tool summary exceeds limit".into()));
                }
            }
            if let TimelineBody::Subagent {
                subagent_id,
                name,
                role,
                task,
                status,
                summary,
                ..
            } = &input.body
            {
                if subagent_id != input.subagent_id.as_deref().unwrap_or_default()
                    && input.subagent_id.is_some()
                {
                    return Err(Error::Invalid("subagent identity mismatch".into()));
                }
                validate_text(name, 300, false)?;
                if role.as_deref().is_some_and(|role| role.len() > 300)
                    || task.as_deref().is_some_and(|task| task.len() > 8000)
                    || summary.len() > 1000
                    || !matches!(
                        status.as_str(),
                        "starting" | "running" | "idle" | "completed" | "failed" | "stopped"
                    )
                {
                    return Err(Error::Invalid("invalid subagent card".into()));
                }
            }
            input.body = fit_diff_metadata(input.body)?;
            let body = serde_json::to_string(&input.body)?;
            let previous = transaction
                .prepare_cached(RECORD_BY_ID_SQL)?
                .query_row(params![session_id, input.id], record)
                .optional()?;
            if previous
                .as_ref()
                .map_or(0, |record: &TimelineRecord| record.revision)
                != input.expected_revision
            {
                return Err(Error::Conflict);
            }
            Self::check_timeline_identity(previous.as_ref(), &input)?;
            Self::write_timeline_transaction(&transaction, session_id, input, body, previous)?;
        }
        transaction.commit()?;
        Ok(())
    }

    pub(crate) fn write_timeline_transaction(
        transaction: &Transaction<'_>,
        session_id: &str,
        input: TimelineWrite,
        body: String,
        previous: Option<TimelineRecord>,
    ) -> Result<TimelineRecord> {
        let timestamp = crate::database::now();
        let output = !input.text.is_empty()
            && !matches!(
                &input.body,
                TimelineBody::Message {
                    role: MessageRole::User,
                    ..
                }
            );
        let position = if let Some(previous) = &previous {
            previous.position
        } else {
            transaction
                .prepare_cached(
                    "INSERT INTO timeline_heads(session_id,position) VALUES(?1,0) ON CONFLICT DO NOTHING",
                )?
                .execute([session_id])?;
            transaction
                .prepare_cached("INSERT INTO content_heads(session_id,id,bytes) VALUES(?1,?2,0)")?
                .execute(params![session_id, input.id])?;
            transaction
                .prepare_cached(
                    "UPDATE timeline_heads SET position=position+1 WHERE session_id=?1 RETURNING position",
                )?
                .query_row([session_id], |row| row.get(0))?
        };
        let old_bytes = if input.replace {
            0
        } else {
            previous.as_ref().map_or(0, |record| record.bytes)
        };
        let bytes = old_bytes + input.text.len() as i64;
        if bytes > MAX_BODY {
            return Err(Error::Invalid("timeline body exceeds limit".into()));
        }
        let generation = previous
            .as_ref()
            .map_or(1, |record| record.generation + i64::from(input.replace));
        if input.replace {
            transaction
                .prepare_cached("DELETE FROM content_chunks WHERE session_id=?1 AND content_id=?2")?
                .execute(params![session_id, input.id])?;
        }
        if !input.text.is_empty() {
            let tail_offset = old_bytes / CONTENT_CHUNK_BYTES as i64 * CONTENT_CHUNK_BYTES as i64;
            let mut tail: Vec<u8> = if old_bytes % CONTENT_CHUNK_BYTES as i64 != 0 {
                transaction
                    .prepare_cached(
                        "SELECT body FROM content_chunks WHERE session_id=?1 AND content_id=?2 AND offset=?3",
                    )?
                    .query_row(params![session_id, input.id, tail_offset], |row| row.get(0))?
            } else {
                Vec::new()
            };
            if tail.len() as i64 != old_bytes - tail_offset {
                return Err(Error::Schema);
            }
            tail.extend(input.text.as_bytes());
            let mut upsert_chunk = transaction.prepare_cached(
                "INSERT INTO content_chunks(session_id,content_id,offset,body) VALUES(?1,?2,?3,?4) ON CONFLICT(session_id,content_id,offset) DO UPDATE SET body=excluded.body",
            )?;
            for (index, chunk) in tail.chunks(CONTENT_CHUNK_BYTES).enumerate() {
                upsert_chunk.execute(params![
                    session_id,
                    input.id,
                    tail_offset + (index * CONTENT_CHUNK_BYTES) as i64,
                    chunk
                ])?;
            }
        }
        transaction
            .prepare_cached("UPDATE content_heads SET bytes=?1 WHERE session_id=?2 AND id=?3")?
            .execute(params![bytes, session_id, input.id])?;
        let preview = match &previous {
            Some(previous) if !input.replace && previous.bytes < PREVIEW_BYTES as i64 => {
                // Reparse the bounded raw prefix: a sanitized preview loses trailing
                // spaces and parser state when an escape sequence spans writes.
                let prefix: Vec<u8> = if previous.bytes == 0 {
                    Vec::new()
                } else {
                    transaction
                        .prepare_cached(
                            "SELECT substr(body, 1, ?3) FROM content_chunks WHERE session_id=?1 AND content_id=?2 AND offset=0",
                        )?
                        .query_row(params![session_id, input.id, previous.bytes], |row| {
                            row.get(0)
                        })?
                };
                let prefix = String::from_utf8(prefix).map_err(|_| Error::Schema)?;
                preview(format!("{prefix}{}", input.text))
            }
            Some(previous) if !input.replace => previous.preview.clone(),
            _ => preview(input.text),
        };
        let revision = input.expected_revision + 1;
        let event_seq = Self::append_event(
            transaction,
            &format!("timeline:{session_id}"),
            "timeline.updated",
            &input.id,
            serde_json::json!({"position":position,"revision":revision}),
        )?;
        let max_updated_seq: i64 = transaction
            .prepare_cached(
                "SELECT COALESCE(MAX(updated_seq), 0) FROM timeline_records WHERE session_id=?1",
            )?
            .query_row([session_id], |row| row.get(0))?;
        let step = if matches!(input.body, TimelineBody::Tool { .. }) {
            2
        } else {
            1
        };
        let updated_seq = event_seq.max(max_updated_seq + step);
        transaction
            .prepare_cached(
                "INSERT INTO timeline_records(session_id,id,turn_id,position,revision,generation,body,preview,subagent_id,updated_seq) \
                 VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10) \
                 ON CONFLICT(session_id,id) DO UPDATE SET \
                 revision=excluded.revision,generation=excluded.generation,body=excluded.body,preview=excluded.preview,updated_seq=excluded.updated_seq",
            )?
            .execute(params![
                session_id,
                input.id,
                input.turn_id,
                position,
                revision,
                generation,
                body,
                preview,
                input.subagent_id,
                updated_seq,
            ])?;
        transaction
            .prepare_cached(
                "INSERT INTO timeline_checkpoints(session_id,last_output_at,last_progress_at) VALUES(?1,?2,?3) \
                 ON CONFLICT(session_id) DO UPDATE SET \
                 last_output_at=CASE \
                   WHEN excluded.last_output_at IS NULL THEN timeline_checkpoints.last_output_at \
                   WHEN timeline_checkpoints.last_output_at IS NULL THEN excluded.last_output_at \
                   ELSE max(timeline_checkpoints.last_output_at,excluded.last_output_at) END, \
                 last_progress_at=CASE \
                   WHEN timeline_checkpoints.last_progress_at IS NULL THEN excluded.last_progress_at \
                   ELSE max(timeline_checkpoints.last_progress_at,excluded.last_progress_at) END",
            )?
            .execute(params![session_id, output.then_some(timestamp), timestamp])?;
        if let TimelineBody::Subagent {
            subagent_id,
            name,
            role,
            task,
            status,
            can_message,
            summary,
            created_at,
            updated_at,
        } = &input.body
        {
            // The card doubles as the source of truth for the registry; an
            // empty synthetic name inherits the previous one (or a numbered
            // fallback), matching the legacy adapter.
            let existing_name: Option<String> = transaction
                .query_row(
                    "SELECT name FROM agent_subagents WHERE session_id=?1 AND subagent_id=?2",
                    params![session_id, subagent_id],
                    |row| row.get(0),
                )
                .optional()?;
            let fallback_name = match existing_name {
                Some(name) if !name.is_empty() => name,
                _ => {
                    let count: i64 = transaction.query_row(
                        "SELECT count(*) FROM agent_subagents WHERE session_id=?1",
                        [session_id],
                        |row| row.get(0),
                    )?;
                    format!("Claude 子 Agent {}", count + 1)
                }
            };
            let effective_name = if name.is_empty() {
                fallback_name
            } else {
                name.clone()
            };
            transaction.execute(
                "INSERT INTO agent_subagents(session_id,subagent_id,name,role,task,status,can_message,summary,created_at,updated_at) \
                 VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10) \
                 ON CONFLICT(session_id,subagent_id) DO UPDATE SET \
                 name=excluded.name, role=COALESCE(excluded.role,agent_subagents.role), \
                 task=COALESCE(excluded.task,agent_subagents.task), status=excluded.status, \
                 can_message=excluded.can_message, \
                 summary=CASE WHEN excluded.summary<>'' THEN excluded.summary ELSE agent_subagents.summary END, \
                 updated_at=excluded.updated_at",
                params![session_id, subagent_id, effective_name, role, task, status,
                    i64::from(*can_message), summary, created_at, updated_at],
            )?;
        }
        Ok(TimelineRecord {
            id: input.id,
            turn_id: input.turn_id,
            position,
            revision,
            body: input.body,
            truncated: bytes > preview.len() as i64,
            preview,
            bytes,
            generation,
            subagent_id: input.subagent_id,
        })
    }

    fn timeline_head(&self, session_id: &str) -> Result<(i64, i64)> {
        validate_id(session_id)?;
        let exists: bool = self
            .connection
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM session_heads WHERE id=?)")?
            .query_row([session_id], |row| row.get(0))?;
        if !exists {
            return Err(Error::NotFound);
        }
        let position = self
            .connection
            .prepare_cached("SELECT position FROM timeline_heads WHERE session_id=?")?
            .query_row([session_id], |row| row.get(0))
            .optional()?
            .unwrap_or(0);
        let revision = self
            .connection
            .prepare_cached("SELECT last_seq FROM stream_heads WHERE scope=?")?
            .query_row([format!("timeline:{session_id}")], |row| row.get(0))
            .optional()?
            .unwrap_or(0);
        Ok((position, revision))
    }

    pub fn timeline(&self, session_id: &str, query: TimelineQuery) -> Result<TimelinePage> {
        self.read_snapshot(|| self.timeline_inner(session_id, query))
    }

    fn timeline_inner(&self, session_id: &str, query: TimelineQuery) -> Result<TimelinePage> {
        let (latest_position, revision) = self.timeline_head(session_id)?;
        let limit = query.limit.unwrap_or(40);
        if !(1..=100).contains(&limit)
            || query.before.is_some() && query.after.is_some()
            || query
                .before
                .into_iter()
                .chain(query.after)
                .any(|cursor| !(0..=MAX_POSITION).contains(&cursor))
        {
            return Err(Error::Invalid("invalid timeline page".into()));
        }
        let ascending = query.after.is_some();
        let (operator, order, cursor) = if let Some(after) = query.after {
            (">", "ASC", after)
        } else {
            ("<", "DESC", query.before.unwrap_or(i64::MAX))
        };
        let mut statement = self.connection.prepare_cached(&format!("SELECT {COLUMNS} FROM {SOURCE} WHERE r.session_id=?1 AND r.position {operator} ?2 AND r.subagent_id IS NULL ORDER BY r.position {order} LIMIT ?3"))?;
        let mut items = Vec::new();
        let mut bytes = 0;
        for row in statement.query_map(params![session_id, cursor, limit as i64], record)? {
            let item = row?;
            bytes += serde_json::to_vec(&item)?.len();
            if bytes > MAX_PAGE_BYTES {
                break;
            }
            items.push(item);
        }
        if !ascending {
            items.reverse();
        }
        let older = items
            .first()
            .filter(|item| item.position > 1)
            .map(|item| item.position);
        let newer = items
            .last()
            .filter(|item| item.position < latest_position)
            .map(|item| item.position);
        Ok(TimelinePage {
            items,
            older,
            newer,
            latest_position,
            revision,
        })
    }

    pub fn timeline_lookup(
        &self,
        session_id: &str,
        ids: Vec<String>,
    ) -> Result<TimelineLookupResult> {
        self.read_snapshot(|| self.timeline_lookup_inner(session_id, ids))
    }

    fn timeline_lookup_inner(
        &self,
        session_id: &str,
        ids: Vec<String>,
    ) -> Result<TimelineLookupResult> {
        let (latest_position, revision) = self.timeline_head(session_id)?;
        if ids.len() > 40 {
            return Err(Error::Invalid("timeline lookup limit is 40".into()));
        }
        let mut seen = HashSet::new();
        let mut items = Vec::new();
        for id in ids {
            validate_id(&id)?;
            if !seen.insert(id.clone()) {
                continue;
            }
            match self.timeline_record(session_id, &id) {
                Ok(record) => items.push(record),
                Err(Error::NotFound) => {}
                Err(error) => return Err(error),
            }
        }
        items.sort_by_key(|record| record.position);
        Ok(TimelineLookupResult {
            items,
            latest_position,
            revision,
        })
    }

    pub fn timeline_text(
        &self,
        session_id: &str,
        id: &str,
        query: TimelineTextQuery,
    ) -> Result<TimelineTextPage> {
        self.read_snapshot(|| self.timeline_text_inner(session_id, id, query))
    }

    fn timeline_text_inner(
        &self,
        session_id: &str,
        id: &str,
        query: TimelineTextQuery,
    ) -> Result<TimelineTextPage> {
        let head = self.timeline_record(session_id, id)?;
        if query
            .generation
            .is_some_and(|generation| generation != head.generation)
        {
            return Err(Error::Conflict);
        }
        self.timeline_text_for_record(session_id, &head, query.part.unwrap_or(0))
    }

    // Remote snapshots already have every head. Read the body in the same
    // SQLite snapshot so it cannot belong to a later revision of that head.
    pub(crate) fn timeline_text_for_record(
        &self,
        session_id: &str,
        head: &TimelineRecord,
        part: u32,
    ) -> Result<TimelineTextPage> {
        let id = &head.id;
        let offset = i64::from(part) * CONTENT_CHUNK_BYTES as i64;
        if offset > head.bytes || offset == head.bytes && part != 0 {
            return Err(Error::Invalid("body page is beyond the content".into()));
        }
        let mut statement = self.connection.prepare_cached("SELECT offset,body FROM content_chunks WHERE session_id=?1 AND content_id=?2 AND offset>=?3 ORDER BY offset LIMIT 2")?;
        let mut data = Vec::new();
        let mut expected = offset;
        for row in statement.query_map(params![session_id, id, offset], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, Vec<u8>>(1)?))
        })? {
            let (position, bytes) = row?;
            if position != expected {
                return Err(Error::Schema);
            }
            expected += bytes.len() as i64;
            data.extend(bytes);
        }
        if expected != head.bytes.min(offset + (CONTENT_CHUNK_BYTES * 2) as i64) {
            return Err(Error::Schema);
        }
        let mut start = 0;
        while start < data.len() && data[start] & 0xc0 == 0x80 {
            start += 1;
        }
        let mut end = data.len().min(CONTENT_CHUNK_BYTES);
        while end < data.len() && data[end] & 0xc0 == 0x80 {
            end += 1;
        }
        if start > 3 || end > CONTENT_CHUNK_BYTES + 3 || end < start {
            return Err(Error::Schema);
        }
        let text = std::str::from_utf8(&data[start..end])
            .map_err(|_| Error::Schema)?
            .to_owned();
        Ok(TimelineTextPage {
            text,
            part,
            next_part: (offset + (end as i64) < head.bytes).then_some(part + 1),
            previous_part: part.checked_sub(1),
            total_bytes: head.bytes,
            generation: head.generation,
        })
    }

    pub(crate) fn timeline_events(
        &self,
        session_id: &str,
        limit: usize,
    ) -> Result<(Vec<serde_json::Value>, i64)> {
        let page = self.timeline(
            session_id,
            TimelineQuery {
                before: None,
                after: None,
                limit: Some(limit),
            },
        )?;
        let events = page
            .items
            .iter()
            .filter_map(|record| {
                timeline_chat_event(record, &|id| self.record_full_text(session_id, id))
            })
            .collect();
        Ok((events, page.revision))
    }

    pub(crate) fn remote_timeline_snapshot(
        &self,
        session_id: &str,
        limit: usize,
    ) -> Result<(i64, Vec<(i64, TimelineRecord)>)> {
        self.read_snapshot(|| {
            self.timeline_head(session_id)?;
            let cap = limit.clamp(1, REMOTE_SNAPSHOT_RECORD_LIMIT);
            let latest_updated_seq: i64 = self.connection.query_row(
                "SELECT COALESCE(MAX(updated_seq), 0) FROM timeline_records WHERE session_id=?1 AND subagent_id IS NULL",
                [session_id],
                |row| row.get(0),
            )?;
            let mut stmt = self.connection.prepare_cached(&format!(
                "SELECT {COLUMNS}, r.updated_seq FROM {SOURCE} \
                 WHERE r.session_id=?1 AND r.subagent_id IS NULL \
                 ORDER BY r.position DESC LIMIT ?2"
            ))?;
            let mut items = Vec::new();
            let mut bytes = 0usize;
            for row in stmt.query_map(params![session_id, cap as i64], |row| {
                Ok((row.get::<_, i64>(9)?, record(row)?))
            })? {
                let (seq, item) = row?;
                let estimated = item.bytes.max(item.preview.len() as i64) as usize
                    + serde_json::to_vec(&item.body)?.len()
                    + 128;
                if !items.is_empty() && bytes.saturating_add(estimated) > REMOTE_SNAPSHOT_MAX_BYTES {
                    break;
                }
                bytes = bytes.saturating_add(estimated);
                items.push((seq, item));
            }
            items.reverse();
            Ok((latest_updated_seq, items))
        })
    }

    #[allow(clippy::type_complexity)]
    pub(crate) fn remote_timeline_updates_after(
        &self,
        session_id: &str,
        after_updated_seq: i64,
        limit: usize,
    ) -> Result<(i64, bool, Vec<(i64, TimelineRecord)>)> {
        self.read_snapshot(|| {
            self.timeline_head(session_id)?;
            let latest_updated_seq: i64 = self.connection.query_row(
                "SELECT COALESCE(MAX(updated_seq), 0) FROM timeline_records WHERE session_id=?1 AND subagent_id IS NULL",
                [session_id],
                |row| row.get(0),
            )?;
            if after_updated_seq < 0 || after_updated_seq > latest_updated_seq {
                return Ok((latest_updated_seq, true, Vec::new()));
            }
            if after_updated_seq == latest_updated_seq {
                return Ok((latest_updated_seq, false, Vec::new()));
            }
            let cap = limit.clamp(1, REMOTE_SNAPSHOT_RECORD_LIMIT);
            let mut stmt = self.connection.prepare_cached(&format!(
                "SELECT {COLUMNS}, r.updated_seq FROM {SOURCE} \
                 WHERE r.session_id=?1 AND r.subagent_id IS NULL AND r.updated_seq>?2 \
                 ORDER BY r.updated_seq ASC, r.position ASC LIMIT ?3"
            ))?;
            let mut items = Vec::new();
            for row in stmt.query_map(
                params![session_id, after_updated_seq, (cap + 1) as i64],
                |row| Ok((row.get::<_, i64>(9)?, record(row)?)),
            )? {
                items.push(row?);
            }
            if items.len() > cap {
                return Ok((latest_updated_seq, true, Vec::new()));
            }
            Ok((latest_updated_seq, false, items))
        })
    }

    /// Full persisted text of a timeline record (used by the on-demand
    /// subagent transcript, whose preview may be truncated). Bounded to keep
    /// a single snapshot response small.
    fn record_full_text(&self, session_id: &str, id: &str) -> Result<String> {
        validate_id(session_id)?;
        validate_record_id(id)?;
        let mut statement = self.connection.prepare_cached(
            "SELECT body FROM content_chunks WHERE session_id=?1 AND content_id=?2 ORDER BY offset",
        )?;
        let chunks: Vec<Vec<u8>> = statement
            .query_map(params![session_id, id], |row| row.get::<_, Vec<u8>>(0))?
            .take(32)
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut data = Vec::new();
        for chunk in chunks {
            data.extend(chunk);
        }
        let text = String::from_utf8_lossy(&data).into_owned();
        Ok(text)
    }

    /// List a session's known Task-tool subagents, newest first.
    pub fn list_subagents(&self, session_id: &str) -> Result<Vec<crate::agent::SubagentInfo>> {
        validate_id(session_id)?;
        let mut statement = self.connection.prepare_cached(
            "SELECT subagent_id,name,role,task,status,can_message,created_at,updated_at,summary \
             FROM agent_subagents WHERE session_id=?1 ORDER BY created_at DESC, subagent_id",
        )?;
        let rows = statement.query_map([session_id], |row| {
            let can_message: i64 = row.get(5)?;
            Ok(crate::agent::SubagentInfo {
                id: row.get(0)?,
                name: row.get(1)?,
                role: row.get(2)?,
                task: row.get(3)?,
                status: row.get(4)?,
                can_message: can_message != 0,
                created_at: row.get(6)?,
                updated_at: row.get(7)?,
                preview: row.get::<_, String>(8).ok().filter(|text| !text.is_empty()),
            })
        })?;
        let mut items = Vec::new();
        for row in rows {
            items.push(row?);
        }
        Ok(items)
    }

    /// The "查看执行详情" snapshot: metadata plus legacy-shaped chat events
    /// for everything attributed to the subagent (its own transcript and any
    /// approval cards that rode along in the main timeline).
    pub fn subagent_snapshot(
        &self,
        session_id: &str,
        subagent: &str,
    ) -> Result<crate::agent::SubagentSnapshot> {
        validate_id(session_id)?;
        validate_id(subagent)?;
        let info = self
            .connection
            .query_row(
                "SELECT subagent_id,name,role,task,status,can_message,created_at,updated_at,summary \
                 FROM agent_subagents WHERE session_id=?1 AND subagent_id=?2",
                params![session_id, subagent],
                |row| {
                    let can_message: i64 = row.get(5)?;
                    Ok(crate::agent::SubagentInfo {
                        id: row.get(0)?,
                        name: row.get(1)?,
                        role: row.get(2)?,
                        task: row.get(3)?,
                        status: row.get(4)?,
                        can_message: can_message != 0,
                        created_at: row.get(6)?,
                        updated_at: row.get(7)?,
                        preview: row
                            .get::<_, String>(8)
                            .ok()
                            .filter(|text| !text.is_empty()),
                    })
                },
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        let mut statement = self.connection.prepare_cached(&format!(
            "SELECT {COLUMNS} FROM {SOURCE} WHERE r.session_id=?1 AND (\
             r.subagent_id=?2 OR (\
             r.subagent_id IS NULL AND json_extract(r.body,'$.kind') IN \
             ('permission_request','question') \
             AND json_extract(r.body,'$.subagent')=?2)) \
             ORDER BY r.position ASC LIMIT 1000"
        ))?;
        let records: Vec<TimelineRecord> = statement
            .query_map(params![session_id, subagent], record)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut events = Vec::with_capacity(records.len());
        for item in records {
            if let Some(event) =
                subagent_chat_event(&item, &|id| self.record_full_text(session_id, id))
            {
                events.push(event);
            }
        }
        let (_, ev_seq) = self.timeline_head(session_id)?;
        Ok(crate::agent::SubagentSnapshot {
            subagent: info,
            events,
            ev_seq,
        })
    }
}

/// Map one persisted timeline record into the legacy chat-event shape the
/// renderer's subagent detail pane already understands.
pub(crate) fn timeline_chat_event(
    record: &TimelineRecord,
    full_text: &dyn Fn(&str) -> Result<String>,
) -> Option<serde_json::Value> {
    use serde_json::json;
    let shared = json!({"msgId": record.turn_id, "callId": record.id});
    let text = full_text(&record.id).unwrap_or_else(|_| record.preview.clone());
    let event = match &record.body {
        TimelineBody::Message {
            role: MessageRole::Assistant,
            ..
        } => json!({ "kind": "assistant.text", "text": text }),
        TimelineBody::Message {
            role: MessageRole::User,
            ..
        } => json!({ "kind": "user.message", "text": text }),
        TimelineBody::Reasoning => json!({ "kind": "reasoning", "text": text }),
        TimelineBody::Tool { name, state, .. } => {
            let running = *state == ToolState::Running;
            json!({
                "kind": if running { "tool.start" } else { "tool.end" },
                "tool": name,
                "state": match state {
                    ToolState::Running => "running",
                    ToolState::Success => "success",
                    ToolState::Failed => "failed",
                },
                "summary": text,
            })
        }
        TimelineBody::PermissionRequest {
            request_id,
            tool,
            resolved,
            allowed,
            ..
        } => {
            let mut event = json!({
                "kind": "permission.request",
                "reqId": request_id,
                "tool": tool,
                "summary": record.preview,
                "resolved": resolved,
            });
            if let Some(allowed) = allowed {
                event["allowed"] = json!(allowed);
            }
            event
        }
        TimelineBody::Error { .. } => json!({ "kind": "agent.error", "message": record.preview }),
        // Questions in a subagent transcript render with the same card shape
        // as main-timeline questions.
        TimelineBody::Question {
            request_id,
            questions,
            resolved,
            cancelled,
            ..
        } => {
            let mut event = json!({
                "kind": "question.request",
                "reqId": request_id,
                "questions": questions,
                "resolved": resolved,
            });
            if let Some(cancelled) = cancelled {
                event["cancelled"] = json!(cancelled);
            }
            event
        }
        TimelineBody::TurnEnd { finish, diffs } => json!({
            "kind": "turn.end",
            "finish": finish,
            "diffs": diffs,
        }),
        TimelineBody::Subagent {
            subagent_id,
            name,
            role,
            task,
            status,
            can_message,
            summary,
            created_at,
            updated_at,
        } => json!({
            "kind": "subagent.updated",
            "subagent": {
                "id": subagent_id,
                "name": name,
                "role": role,
                "task": task,
                "status": status,
                "canMessage": can_message,
                "preview": summary,
                "createdAt": created_at,
                "updatedAt": updated_at,
            },
            "summary": summary,
            "status": status,
        }),
    };
    let mut merged = shared;
    if let (Some(base), Some(extra)) = (merged.as_object_mut(), event.as_object()) {
        for (key, value) in extra {
            base.insert(key.clone(), value.clone());
        }
    }
    Some(merged)
}

fn subagent_chat_event(
    record: &TimelineRecord,
    full_text: &dyn Fn(&str) -> Result<String>,
) -> Option<serde_json::Value> {
    match &record.body {
        TimelineBody::Subagent { .. } | TimelineBody::TurnEnd { .. } => None,
        _ => timeline_chat_event(record, full_text),
    }
}

#[cfg(test)]
mod diff_metadata_tests {
    use super::*;
    use tempfile::TempDir;
    fn session(store: &mut Store) -> String {
        store
            .create_session(CreateSession {
                agent: AgentKind::Codex,
                kind: SessionKind::Structured,
                title: "Example".into(),
                workspace: "/synthetic".into(),
            })
            .unwrap()
            .id
    }

    fn write(id: &str, revision: i64, text: &str) -> TimelineWrite {
        TimelineWrite {
            id: id.into(),
            turn_id: "turn".into(),
            expected_revision: revision,
            body: TimelineBody::Message {
                role: MessageRole::Assistant,
                final_answer: true,
                attachments: Vec::new(),
            },
            text: text.into(),
            replace: false,
            subagent_id: None,
        }
    }

    #[test]
    fn large_diff_metadata_survives_single_and_batched_writes() {
        let directory = TempDir::new().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = session(&mut store);
        let diff = FileDiff {
            path: "result.json".into(),
            patch: "\"中\n".repeat(2400),
            additions: 2400,
            deletions: 0,
            truncated: false,
        };
        let mut tool = write("large-tool", 0, "");
        tool.body = TimelineBody::Tool {
            name: "apply_patch".into(),
            state: ToolState::Success,
            summary: "write result".into(),
            diff: Some(diff.clone()),
            has_more: false,
        };
        assert!(serde_json::to_vec(&tool.body).unwrap().len() > 8192);
        let stored = store.write_timeline(&id, tool).unwrap();
        assert!(serde_json::to_vec(&stored.body).unwrap().len() <= 8192);
        assert!(
            matches!(&stored.body, TimelineBody::Tool { diff: Some(value), .. }
            if value.truncated && value.additions == 2400)
        );
        let mut end = write("large-end", 0, "");
        end.body = TimelineBody::TurnEnd {
            finish: "completed".into(),
            diffs: vec![diff.clone(), diff],
        };
        store.append_agent_records(&id, vec![end]).unwrap();
        drop(store);
        let store = Store::open(directory.path()).unwrap();
        assert_eq!(store.timeline_record(&id, "large-tool").unwrap(), stored);
        assert!(
            matches!(store.timeline_record(&id, "large-end").unwrap().body,
        TimelineBody::TurnEnd { ref finish, ref diffs } if finish == "completed" && diffs.len() == 2)
        );
    }

    #[test]
    fn an_agent_text_longer_than_one_chunk_is_kept_and_grows() {
        let directory = TempDir::new().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = session(&mut store);
        // One write of more than a chunk: an answer that arrives whole.
        let long = "长文本 long text. ".repeat(12_000);
        assert!(long.len() > 3 * CONTENT_CHUNK_BYTES && long.len() <= MAX_AGENT_WRITE_BYTES);
        store
            .append_agent_records(&id, vec![write("answer", 0, &long)])
            .unwrap();
        // And what is added to it afterwards.
        let mut more = write("answer", 1, "尾 tail");
        more.replace = false;
        store.append_agent_records(&id, vec![more]).unwrap();
        // The same text once more adds nothing to it.
        let mut same = write("answer", 2, "");
        same.replace = false;
        store.append_agent_records(&id, vec![same]).unwrap();
        let head = store.timeline_record(&id, "answer").unwrap();
        assert_eq!(head.bytes as usize, long.len() + "尾 tail".len());
        assert_eq!(head.generation, 1, "growing is not rewriting");
        let mut text = String::new();
        let mut part = Some(0);
        while let Some(index) = part {
            let page = store.timeline_text_for_record(&id, &head, index).unwrap();
            text.push_str(&page.text);
            part = page.next_part;
        }
        assert_eq!(text, long.clone() + "尾 tail");
        // More than the runtime ever sends is still refused.
        let over = "x".repeat(MAX_AGENT_WRITE_BYTES + 1);
        assert!(
            store
                .append_agent_records(&id, vec![write("over", 0, &over)])
                .is_err()
        );
    }

    #[test]
    fn diff_metadata_remains_bounded() {
        let directory = TempDir::new().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = session(&mut store);
        let mut input = write("oversized", 0, "");
        input.body = TimelineBody::TurnEnd {
            finish: "completed".into(),
            diffs: vec![FileDiff {
                path: "huge".into(),
                patch: "x".repeat(1024 * 1024),
                additions: 1,
                deletions: 0,
                truncated: false,
            }],
        };
        let single = serde_json::from_value(serde_json::to_value(&input).unwrap()).unwrap();
        assert!(store.write_timeline(&id, single).is_err());
        assert!(store.append_agent_records(&id, vec![input]).is_err());
        assert!(store.timeline_record(&id, "oversized").is_err());
    }

    #[test]
    fn turn_end_with_150_files_truncates_file_list_within_metadata_limit() {
        let directory = TempDir::new().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = session(&mut store);
        let diffs: Vec<FileDiff> = (0..150)
            .map(|idx| FileDiff {
                path: format!(
                    "apps/daemon-rs/src/modules/subsystem_{:03}/deeply/nested/component_{:03}.rs",
                    idx / 10,
                    idx
                ),
                patch: format!("@@ -1,2 +1,3 @@\n+line {idx}\n"),
                additions: 3,
                deletions: 1,
                truncated: false,
            })
            .collect();
        let mut end = write("many-files-end", 0, "");
        end.body = TimelineBody::TurnEnd {
            finish: "completed".into(),
            diffs,
        };
        let stored = store.write_timeline(&id, end).unwrap();
        let encoded = serde_json::to_vec(&stored.body).unwrap();
        assert!(encoded.len() <= MAX_METADATA_BYTES);
        match stored.body {
            TimelineBody::TurnEnd { finish, diffs } => {
                assert_eq!(finish, "completed");
                assert!(diffs.len() < 150);
                let total_additions: i64 = diffs.iter().map(|d| d.additions).sum();
                let total_deletions: i64 = diffs.iter().map(|d| d.deletions).sum();
                assert_eq!(total_additions, 150 * 3);
                assert_eq!(total_deletions, 150);
                let last = diffs.last().unwrap();
                assert!(last.truncated);
                assert!(last.path.contains("truncated files"));
            }
            other => panic!("unexpected body: {other:?}"),
        }
    }

    #[test]
    fn remote_timeline_updates_capture_in_place_streaming_and_tool_transitions() {
        let directory = TempDir::new().unwrap();
        let mut store = Store::open(directory.path()).unwrap();
        let id = session(&mut store);

        let mut msg = write("assistant-1", 0, "Hello");
        msg.replace = true;
        store.write_timeline(&id, msg).unwrap();

        let mut tool = write("tool-1", 0, "");
        tool.body = TimelineBody::Tool {
            name: "bash".into(),
            state: ToolState::Running,
            summary: "cargo test".into(),
            diff: None,
            has_more: false,
        };
        store.write_timeline(&id, tool).unwrap();

        let (cursor, snapshot) = store.remote_timeline_snapshot(&id, 400).unwrap();
        assert_eq!(snapshot.len(), 2);

        // Stream a second token into assistant-1 in-place and finish tool-1 in-place.
        let mut msg_delta = write("assistant-1", 1, "Hello, world!");
        msg_delta.replace = true;
        store.write_timeline(&id, msg_delta).unwrap();

        let mut tool_done = write("tool-1", 1, "ok\n");
        tool_done.body = TimelineBody::Tool {
            name: "bash".into(),
            state: ToolState::Success,
            summary: "cargo test".into(),
            diff: None,
            has_more: false,
        };
        store.write_timeline(&id, tool_done).unwrap();

        let (next_cursor, resync, updates) = store
            .remote_timeline_updates_after(&id, cursor, 400)
            .unwrap();
        assert!(!resync);
        assert!(next_cursor > cursor);
        assert_eq!(updates.len(), 2);
        assert_eq!(updates[0].1.id, "assistant-1");
        assert_eq!(updates[0].1.preview, "Hello, world!");
        assert_eq!(updates[1].1.id, "tool-1");
        assert!(matches!(
            updates[1].1.body,
            TimelineBody::Tool {
                state: ToolState::Success,
                ..
            }
        ));
    }
}
