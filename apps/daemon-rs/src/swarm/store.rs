use std::collections::{BTreeSet, HashMap, HashSet};

use rusqlite::{OptionalExtension, Transaction, params};

use crate::database::{Store, label, now, validate_id, validate_text};
use crate::error::{Error, Result};
use crate::orchestration::WorktreeAsset;
use crate::protocol::{AgentKind, MessageRole, TimelineBody, TimelineTextQuery};
use crate::swarm::types::*;

const MAX_POST_BODY_BYTES: usize = 65_536;

pub fn normalize_channel_name(raw: &str) -> Result<String> {
    let trimmed = raw.trim().trim_start_matches('#').to_ascii_lowercase();
    if trimmed.is_empty()
        || trimmed.len() > 64
        || !trimmed
            .bytes()
            .next()
            .is_some_and(|b| b.is_ascii_alphanumeric())
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(Error::Invalid(format!("invalid swarm channel name: {raw}")));
    }
    Ok(trimmed)
}

pub fn normalize_member_name(raw: &str, allow_reserved_coordinator: bool) -> Result<String> {
    let trimmed = raw.trim().trim_start_matches('@').to_ascii_lowercase();
    if trimmed.is_empty()
        || trimmed.len() > 64
        || !trimmed
            .bytes()
            .next()
            .is_some_and(|b| b.is_ascii_alphanumeric())
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(Error::Invalid(format!("invalid swarm member name: {raw}")));
    }
    if trimmed == "all" || trimmed == "user" || trimmed == "system" {
        return Err(Error::Invalid(format!(
            "reserved swarm member name: {trimmed}"
        )));
    }
    if !allow_reserved_coordinator
        && (trimmed == "coordinator" || trimmed.starts_with("coordinator-"))
    {
        return Err(Error::Invalid(format!(
            "reserved swarm member name: {trimmed}"
        )));
    }
    Ok(trimmed)
}

pub fn normalize_author_name(raw: &str) -> Result<String> {
    let trimmed = raw.trim().trim_start_matches('@').to_ascii_lowercase();
    if trimmed.is_empty()
        || trimmed.len() > 64
        || !trimmed
            .bytes()
            .next()
            .is_some_and(|b| b.is_ascii_alphanumeric())
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(Error::Invalid(format!("invalid swarm post author: {raw}")));
    }
    Ok(trimmed)
}

pub fn parse_mentions(text: &str) -> Vec<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'@' {
            let prev_ok = i == 0
                || !matches!(
                    bytes[i - 1],
                    b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'_' | b'.' | b'/'
                );
            if prev_ok && i + 1 < bytes.len() {
                let mut start = i + 1;
                let is_channel = bytes[start] == b'#';
                if is_channel {
                    start += 1;
                }
                if start < bytes.len() && bytes[start].is_ascii_alphanumeric() {
                    let mut end = start;
                    while end < bytes.len()
                        && (bytes[end].is_ascii_alphanumeric()
                            || bytes[end] == b'-'
                            || bytes[end] == b'_')
                    {
                        end += 1;
                    }
                    // Avoid false positives on scoped npm packages like @prospero/desktop
                    let next_is_slash_or_dot = end < bytes.len()
                        && matches!(bytes[end], b'/' | b'.')
                        && end + 1 < bytes.len()
                        && bytes[end + 1].is_ascii_alphanumeric();
                    if !next_is_slash_or_dot && end - start <= 64 {
                        let token = if is_channel {
                            format!("#{}", text[start..end].to_ascii_lowercase())
                        } else {
                            text[start..end].to_ascii_lowercase()
                        };
                        if seen.insert(token.clone()) {
                            out.push(token);
                        }
                    }
                    i = end;
                    continue;
                }
            }
        }
        i += 1;
    }
    out
}

pub fn extract_screenshots(text: &str) -> Vec<SwarmPostScreenshot> {
    let mut out = Vec::new();
    for raw_line in text.lines() {
        let line = raw_line.trim();
        let line = line
            .strip_prefix("- ")
            .or_else(|| line.strip_prefix("* "))
            .unwrap_or(line)
            .trim();
        // Not by index alone: byte 11 may be inside a character.
        let Some((head, rest)) = line.split_at_checked(11) else {
            continue;
        };
        if !head.eq_ignore_ascii_case("screenshot:") {
            continue;
        }
        let (path_raw, caption_raw) = match rest.split_once('|') {
            Some((left, right)) => (left, right),
            None => (rest, ""),
        };
        let path = path_raw.trim().trim_matches('`').trim();
        let caption = caption_raw.trim();
        if !path.is_empty() && path.len() <= 4096 {
            out.push(SwarmPostScreenshot {
                path: path.to_owned(),
                caption: caption.chars().take(512).collect(),
            });
        }
    }
    out
}

pub fn detect_post_kind(text: &str) -> SwarmPostKind {
    for line in text.lines() {
        let mut rest = line.trim();
        if rest.is_empty() {
            continue;
        }
        // Skip leading @mentions on the first non-empty line
        loop {
            if let Some(after_at) = rest.strip_prefix('@') {
                let len = after_at
                    .bytes()
                    .take_while(|b| {
                        b.is_ascii_alphanumeric() || *b == b'-' || *b == b'_' || *b == b'#'
                    })
                    .count();
                if len > 0 {
                    rest = after_at[len..].trim_start_matches(|c: char| {
                        c.is_whitespace() || c == ',' || c == ';' || c == ':'
                    });
                    continue;
                }
            }
            break;
        }
        let lower = rest.to_ascii_lowercase();
        if lower.starts_with("[done]") {
            return SwarmPostKind::Done;
        }
        if lower.starts_with("[status]") {
            return SwarmPostKind::Status;
        }
        break;
    }
    SwarmPostKind::Post
}

pub fn member_matches_post(member: &SwarmMember, post: &SwarmPost) -> bool {
    if member.killed_at.is_some() || member.name == post.author {
        return false;
    }
    if post.mentions.iter().any(|m| m == "all") {
        return true;
    }
    if post.mentions.iter().any(|m| m == &member.name) {
        return true;
    }
    if let Some(group) = member.group_name.as_deref()
        && post.mentions.iter().any(|m| m == group)
    {
        return true;
    }
    for mention in &post.mentions {
        if let Some(ch) = mention.strip_prefix('#')
            && (ch == "main" || member.channels.iter().any(|sub| sub == ch))
        {
            return true;
        }
    }
    if post.author == "user"
        && post.mentions.is_empty()
        && member.role == SwarmMemberRole::Coordinator
    {
        return true;
    }
    if member.wake_mode == SwarmWakeMode::Anything
        && post.seq > member.parked_since_seq
        && (post.channel == "main" || member.channels.iter().any(|sub| sub == &post.channel))
    {
        return true;
    }
    false
}

pub fn post_visible_to_member(member: &SwarmMember, post: &SwarmPost) -> bool {
    if post.channel == "main" || member.channels.iter().any(|ch| ch == &post.channel) {
        return true;
    }
    member_matches_post(member, post)
}

#[derive(Debug, Clone)]
pub struct CreateSwarmRow {
    pub id: String,
    pub title: String,
    pub goal: String,
    pub workspace: String,
    pub coordinator_session_id: String,
    pub agent: AgentKind,
    pub account_id: Option<String>,
    pub model: Option<String>,
    pub effort: Option<String>,
    pub mode: SwarmMode,
    pub origin: Option<String>,
    pub monitor_enabled: bool,
    pub blackboard_config: BlackboardConfig,
    pub initial_hints: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct AddSwarmMemberRow {
    pub swarm_id: String,
    pub name: String,
    pub added_by: String,
    pub group_name: Option<String>,
    pub session_id: String,
    pub agent: AgentKind,
    pub account_id: Option<String>,
    pub model: Option<String>,
    pub effort: Option<String>,
    pub workspace_mode: SwarmWorkspaceMode,
    pub workspace_path: String,
    pub worktree_asset_id: Option<String>,
    pub channels: Vec<String>,
    pub last_seen_seq: i64,
}

impl Store {
    fn map_swarm_post(row: &rusqlite::Row<'_>) -> rusqlite::Result<SwarmPost> {
        let kind_raw: String = row.get(4)?;
        let mentions_json: String = row.get(6)?;
        let screenshots_json: String = row.get(7)?;
        Ok(SwarmPost {
            swarm_id: row.get(0)?,
            seq: row.get(1)?,
            channel: row.get(2)?,
            author: row.get(3)?,
            kind: SwarmPostKind::from_db(&kind_raw).unwrap_or(SwarmPostKind::Post),
            body: row.get(5)?,
            mentions: serde_json::from_str(&mentions_json).unwrap_or_default(),
            screenshots: serde_json::from_str(&screenshots_json).unwrap_or_default(),
            created_at: row.get(8)?,
        })
    }

    fn resolve_live_member_status(
        &self,
        session_id: &str,
        stored_state: SwarmMemberState,
        killed_at: Option<i64>,
    ) -> Result<(SwarmMemberState, Option<usize>, Option<usize>)> {
        if killed_at.is_some() || stored_state == SwarmMemberState::Killed {
            return Ok((SwarmMemberState::Killed, None, None));
        }
        let session_row: Option<(String, Option<String>, Option<i64>)> = self
            .connection
            .query_row(
                "SELECT s.lifecycle, json_extract(s.payload, '$.status'), a.active \
                 FROM session_heads s \
                 LEFT JOIN agent_runs a ON a.session_id = s.id \
                 WHERE s.id = ?1",
                [session_id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?;
        let Some((lifecycle, status, active)) = session_row else {
            return Ok((SwarmMemberState::Stopped, None, None));
        };
        if lifecycle == "archived" || active == Some(0) {
            return Ok((SwarmMemberState::Stopped, None, None));
        }
        let state = match status.as_deref() {
            Some("starting" | "running" | "waiting_permission" | "waiting_input") => {
                SwarmMemberState::Working
            }
            Some("idle" | "completed") => SwarmMemberState::Waiting,
            Some("failed") => SwarmMemberState::Stopped,
            _ => stored_state,
        };
        let (mut perms, mut quests): (i64, i64) = self
            .connection
            .query_row(
                "SELECT \
                 COALESCE(SUM(CASE WHEN json_extract(body,'$.kind')='permission_request' THEN 1 ELSE 0 END), 0), \
                 COALESCE(SUM(CASE WHEN json_extract(body,'$.kind')='question' THEN 1 ELSE 0 END), 0) \
                 FROM timeline_records \
                 WHERE session_id=?1 \
                   AND json_extract(body,'$.kind') IN ('permission_request','question') \
                   AND coalesce(json_extract(body,'$.resolved'),0)=0",
                [session_id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap_or((0, 0));
        if perms == 0 && status.as_deref() == Some("waiting_permission") {
            perms = 1;
        }
        if quests == 0 && status.as_deref() == Some("waiting_input") {
            quests = 1;
        }
        Ok((
            state,
            (perms > 0).then_some(perms as usize),
            (quests > 0).then_some(quests as usize),
        ))
    }

    pub fn list_swarm_members(&self, swarm_id: &str) -> Result<Vec<SwarmMember>> {
        validate_id(swarm_id)?;
        let mut post_stats: HashMap<String, (i64, i64)> = HashMap::new();
        {
            let mut stats_stmt = self.connection.prepare(
                "SELECT author, MAX(seq), MAX(created_at) FROM swarm_posts WHERE swarm_id=?1 GROUP BY author",
            )?;
            let mapped = stats_stmt
                .query_map([swarm_id], |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, i64>(1)?,
                        r.get::<_, i64>(2)?,
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            for (author, seq, ts) in mapped {
                post_stats.insert(author, (seq, ts));
            }
        }
        let mut stmt = self.connection.prepare(
            "SELECT swarm_id,name,role,added_by,group_name,session_id,agent,account_id,model,effort,\
             workspace_mode,workspace_path,worktree_asset_id,channels_json,state,wake_mode,parked_since_seq,last_seen_seq,\
             created_at,updated_at,killed_at \
             FROM swarm_members WHERE swarm_id=?1 ORDER BY (role='coordinator') DESC, created_at ASC, name ASC",
        )?;
        let raw_rows = stmt
            .query_map([swarm_id], |row| {
                let name: String = row.get(1)?;
                let role_raw: String = row.get(2)?;
                let ws_mode_raw: String = row.get(10)?;
                let channels_json: String = row.get(13)?;
                let state_raw: String = row.get(14)?;
                let wake_mode_raw: String = row.get(15)?;
                let (last_post_seq, last_post_at) = post_stats
                    .get(&name)
                    .map_or((None, None), |(seq, ts)| (Some(*seq), Some(*ts)));
                Ok((SwarmMember {
                    swarm_id: row.get(0)?,
                    name,
                    role: SwarmMemberRole::from_db(&role_raw).unwrap_or(SwarmMemberRole::Worker),
                    added_by: row.get(3)?,
                    group_name: row.get(4)?,
                    session_id: row.get(5)?,
                    agent: row.get(6)?,
                    account_id: row.get(7)?,
                    model: row.get(8)?,
                    effort: row.get(9)?,
                    workspace_mode: SwarmWorkspaceMode::from_db(&ws_mode_raw)
                        .unwrap_or(SwarmWorkspaceMode::Inherit),
                    workspace_path: row.get(11)?,
                    worktree_asset_id: row.get(12)?,
                    channels: serde_json::from_str(&channels_json)
                        .unwrap_or_else(|_| vec!["main".into()]),
                    state: SwarmMemberState::from_db(&state_raw)
                        .unwrap_or(SwarmMemberState::Waiting),
                    wake_mode: SwarmWakeMode::from_db(&wake_mode_raw)
                        .unwrap_or(SwarmWakeMode::Mentions),
                    parked_since_seq: row.get(16)?,
                    last_seen_seq: row.get(17)?,
                    last_post_seq,
                    last_post_at,
                    pending_permissions: None,
                    pending_questions: None,
                    created_at: row.get(18)?,
                    updated_at: row.get(19)?,
                    killed_at: row.get(20)?,
                },))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;

        let mut members = Vec::with_capacity(raw_rows.len());
        for (mut member,) in raw_rows {
            let (live_state, perms, quests) = self.resolve_live_member_status(
                &member.session_id,
                member.state,
                member.killed_at,
            )?;
            member.state = live_state;
            member.pending_permissions = perms;
            member.pending_questions = quests;
            members.push(member);
        }
        Ok(members)
    }

    pub fn swarm_member(&self, swarm_id: &str, name: &str) -> Result<SwarmMember> {
        validate_id(swarm_id)?;
        let normalized = name.trim().trim_start_matches('@').to_ascii_lowercase();
        let members = self.list_swarm_members(swarm_id)?;
        members
            .into_iter()
            .find(|m| m.name == normalized)
            .ok_or(Error::NotFound)
    }

    pub fn list_swarm_channels(&self, swarm_id: &str) -> Result<Vec<SwarmChannel>> {
        validate_id(swarm_id)?;
        let members = self.list_swarm_members(swarm_id)?;
        let mut stmt = self.connection.prepare(
            "SELECT swarm_id,name,topic,created_by,archived,created_at \
             FROM swarm_channels WHERE swarm_id=?1 ORDER BY (name='main') DESC, created_at ASC, name ASC",
        )?;
        let channels = stmt
            .query_map([swarm_id], |row| {
                let name: String = row.get(1)?;
                let archived_i: i64 = row.get(4)?;
                let subscriber_count = members
                    .iter()
                    .filter(|m| m.killed_at.is_none() && m.channels.iter().any(|c| c == &name))
                    .count();
                Ok(SwarmChannel {
                    swarm_id: row.get(0)?,
                    name,
                    topic: row.get(2)?,
                    created_by: row.get(3)?,
                    archived: archived_i != 0,
                    subscriber_count,
                    created_at: row.get(5)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(channels)
    }

    fn build_summary(&self, id: &str) -> Result<SwarmSummary> {
        let row: (String, String, String, String, String, String, String, i64, i64, i64) = self
            .connection
            .query_row(
                "SELECT id,title,goal,workspace,status,mode,coordinator_session_id,monitor_enabled,created_at,updated_at \
                 FROM swarms WHERE id=?1",
                [id],
                |r| {
                    Ok((
                        r.get(0)?,
                        r.get(1)?,
                        r.get(2)?,
                        r.get(3)?,
                        r.get(4)?,
                        r.get(5)?,
                        r.get(6)?,
                        r.get(7)?,
                        r.get(8)?,
                        r.get(9)?,
                    ))
                },
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        let mode = SwarmMode::from_db(&row.5).unwrap_or_default();
        let members = self.list_swarm_members(id)?;
        let member_count = members.iter().filter(|m| m.killed_at.is_none()).count();
        let working_count = members
            .iter()
            .filter(|m| m.state == SwarmMemberState::Working)
            .count();
        let waiting_count = members
            .iter()
            .filter(|m| m.state == SwarmMemberState::Waiting)
            .count();
        let post_count: i64 = self.connection.query_row(
            "SELECT count(*) FROM swarm_posts WHERE swarm_id=?1",
            [id],
            |r| r.get(0),
        )?;
        let (fact_count, open_intent_count, running_intent_count, hint_count): (
            i64,
            i64,
            i64,
            i64,
        ) = if mode == SwarmMode::Blackboard {
            let facts: i64 = self.connection.query_row(
                "SELECT count(*) FROM swarm_facts WHERE swarm_id=?1",
                [id],
                |r| r.get(0),
            )?;
            let (open_i, run_i): (i64, i64) = self.connection.query_row(
                "SELECT \
                     COALESCE(SUM(CASE WHEN status='open' THEN 1 ELSE 0 END), 0), \
                     COALESCE(SUM(CASE WHEN status='running' THEN 1 ELSE 0 END), 0) \
                     FROM swarm_intents WHERE swarm_id=?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            let hints: i64 = self.connection.query_row(
                "SELECT count(*) FROM swarm_hints WHERE swarm_id=?1",
                [id],
                |r| r.get(0),
            )?;
            (facts, open_i, run_i, hints)
        } else {
            (0, 0, 0, 0)
        };
        let mut session_ids: Vec<String> = if mode == SwarmMode::Blackboard {
            self.connection
                .prepare(
                    "SELECT session_id FROM swarm_intents WHERE swarm_id=?1 AND session_id IS NOT NULL \
                     UNION SELECT session_id FROM swarm_reason_runs WHERE swarm_id=?1 AND session_id IS NOT NULL",
                )?
                .query_map([id], |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?
        } else {
            Vec::new()
        };
        session_ids.extend(members.iter().map(|m| m.session_id.clone()));
        let latest_post_preview: Option<String> = self
            .connection
            .query_row(
                "SELECT author, body FROM swarm_posts WHERE swarm_id=?1 ORDER BY seq DESC LIMIT 1",
                [id],
                |r| {
                    let author: String = r.get(0)?;
                    let body: String = r.get(1)?;
                    let first_line = body.lines().next().unwrap_or("").trim();
                    let preview: String = format!("{author}: {first_line}")
                        .chars()
                        .take(140)
                        .collect();
                    Ok(preview)
                },
            )
            .optional()?;
        Ok(SwarmSummary {
            id: row.0,
            title: row.1,
            goal: row.2,
            workspace: row.3,
            status: SwarmStatus::from_db(&row.4).unwrap_or(SwarmStatus::Active),
            mode,
            monitor_enabled: row.7 != 0,
            coordinator_session_id: row.6,
            member_count,
            working_count,
            waiting_count,
            post_count: post_count.max(0) as usize,
            fact_count: fact_count.max(0) as usize,
            open_intent_count: open_intent_count.max(0) as usize,
            running_intent_count: running_intent_count.max(0) as usize,
            hint_count: hint_count.max(0) as usize,
            latest_post_preview,
            session_ids,
            created_at: row.8,
            updated_at: row.9,
        })
    }

    pub fn list_swarms(&self) -> Result<Vec<SwarmSummary>> {
        let mut stmt = self
            .connection
            .prepare("SELECT id FROM swarms ORDER BY updated_at DESC, id DESC")?;
        let ids = stmt
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut out = Vec::with_capacity(ids.len());
        for id in ids {
            out.push(self.build_summary(&id)?);
        }
        Ok(out)
    }

    pub fn get_swarm(&self, swarm_id: &str, since_seq: Option<i64>) -> Result<SwarmDetail> {
        validate_id(swarm_id)?;
        let summary = self.build_summary(swarm_id)?;
        let overview_json: String = self.connection.query_row(
            "SELECT overview_json FROM swarms WHERE id=?1",
            [swarm_id],
            |r| r.get(0),
        )?;
        let overview: SwarmOverview = serde_json::from_str(&overview_json).unwrap_or_default();
        let channels = self.list_swarm_channels(swarm_id)?;
        let members = self.list_swarm_members(swarm_id)?;
        let posts = self.read_swarm_posts(swarm_id, None, since_seq, None)?;
        let screenshots = self.list_swarm_screenshots(swarm_id)?;
        let blackboard = if summary.mode == SwarmMode::Blackboard {
            Some(self.get_blackboard(swarm_id)?)
        } else {
            None
        };
        Ok(SwarmDetail {
            swarm: summary,
            overview,
            channels,
            members,
            posts,
            screenshots,
            blackboard,
        })
    }

    pub fn list_swarm_screenshots(&self, swarm_id: &str) -> Result<Vec<SwarmScreenshot>> {
        validate_id(swarm_id)?;
        let mut stmt = self.connection.prepare(
            "SELECT seq, author, screenshots_json, created_at \
             FROM swarm_posts WHERE swarm_id=?1 AND screenshots_json != '[]' ORDER BY seq ASC",
        )?;
        let rows = stmt
            .query_map([swarm_id], |r| {
                let seq: i64 = r.get(0)?;
                let author: String = r.get(1)?;
                let raw: String = r.get(2)?;
                let created_at: i64 = r.get(3)?;
                let items: Vec<SwarmPostScreenshot> =
                    serde_json::from_str(&raw).unwrap_or_default();
                Ok((seq, author, created_at, items))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut out = Vec::new();
        for (seq, author, created_at, items) in rows {
            for item in items {
                out.push(SwarmScreenshot {
                    path: item.path,
                    caption: item.caption,
                    author: author.clone(),
                    seq,
                    created_at,
                });
            }
        }
        Ok(out)
    }

    pub fn create_swarm(&mut self, input: CreateSwarmRow) -> Result<SwarmDetail> {
        validate_id(&input.id)?;
        validate_text(&input.title, 512, false)?;
        validate_text(&input.workspace, 4096, false)?;
        let goal_trimmed = input.goal.trim();
        if goal_trimmed.is_empty() || goal_trimmed.len() > 8192 {
            return Err(Error::Invalid("invalid swarm goal".into()));
        }
        let origin_text = input
            .origin
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(goal_trimmed)
            .to_owned();
        if origin_text.len() > 16_384 {
            return Err(Error::Invalid("invalid swarm origin".into()));
        }
        let timestamp = now();
        let agent_str = label(input.agent)?;
        let config = input.blackboard_config.clone().clamped();
        let config_json = serde_json::to_string(&config)?;
        let overview = SwarmOverview {
            goal_title: input.title.clone(),
            goal_line: goal_trimmed.to_owned(),
            tasks: Default::default(),
            threads: Vec::new(),
        };
        let overview_json = serde_json::to_string(&overview)?;
        let tx = self.connection.transaction()?;
        tx.execute(
            "INSERT INTO swarms \
             (id,title,goal,workspace,status,mode,origin,blackboard_config_json,monitor_enabled,\
              coordinator_session_id,overview_json,next_seq,created_at,updated_at) \
             VALUES (?1,?2,?3,?4,'active',?5,?6,?7,?8,?9,?10,0,?11,?11)",
            params![
                input.id,
                input.title.trim(),
                goal_trimmed,
                input.workspace.trim(),
                input.mode.as_str(),
                origin_text,
                config_json,
                i64::from(input.monitor_enabled),
                input.coordinator_session_id,
                overview_json,
                timestamp,
            ],
        )?;
        tx.execute(
            "INSERT INTO swarm_channels (swarm_id,name,topic,created_by,archived,created_at) \
             VALUES (?1,'main','General swarm coordination','coordinator',0,?2)",
            params![input.id, timestamp],
        )?;
        if input.mode == SwarmMode::Collaborative {
            tx.execute(
                "INSERT INTO swarm_members \
                 (swarm_id,name,role,added_by,group_name,session_id,agent,account_id,model,effort,\
                  workspace_mode,workspace_path,worktree_asset_id,channels_json,state,wake_mode,parked_since_seq,last_seen_seq,\
                  created_at,updated_at,killed_at) \
                 VALUES (?1,'coordinator','coordinator','user',NULL,?2,?3,?4,?5,?6,'inherit',?7,NULL,'[\"main\"]','waiting','mentions',0,0,?8,?8,NULL)",
                params![
                    input.id,
                    input.coordinator_session_id,
                    agent_str,
                    input.account_id,
                    input.model,
                    input.effort,
                    input.workspace.trim(),
                    timestamp,
                ],
            )?;
        } else {
            tx.execute(
                "INSERT INTO swarm_facts (swarm_id,id,description,creator,created_at) \
                 VALUES (?1,'f001',?2,'user',?3)",
                params![input.id, origin_text, timestamp],
            )?;
            for (idx, hint) in input
                .initial_hints
                .iter()
                .map(|s| s.trim())
                .filter(|s| !s.is_empty())
                .enumerate()
            {
                let hid = format!("h{:03}", idx + 1);
                tx.execute(
                    "INSERT INTO swarm_hints (swarm_id,id,content,creator,created_at) \
                     VALUES (?1,?2,?3,'user',?4)",
                    params![input.id, hid, hint, timestamp],
                )?;
            }
            if config.bootstrap_enabled {
                let from_json = serde_json::to_string(&vec!["f001"])?;
                let bootstrap_desc = format!("Bootstrap solve goal directly: {goal_trimmed}");
                tx.execute(
                    "INSERT INTO swarm_intents \
                     (swarm_id,id,from_facts_json,to_fact_id,description,kind,status,creator,worker_name,session_id,created_at,started_at,concluded_at) \
                     VALUES (?1,'i001',?2,NULL,?3,'bootstrap','open','dispatcher.bootstrap',NULL,NULL,?4,NULL,NULL)",
                    params![input.id, from_json, bootstrap_desc, timestamp],
                )?;
            }
        }
        Self::insert_post_in_tx(
            &tx,
            &input.id,
            "main",
            "system",
            SwarmPostKind::System,
            &format!("Swarm initialized: {goal_trimmed}"),
            timestamp,
        )?;
        tx.commit()?;
        self.get_swarm(&input.id, None)
    }

    pub fn set_swarm_title(&mut self, swarm_id: &str, title: &str) -> Result<SwarmDetail> {
        validate_id(swarm_id)?;
        validate_text(title, 512, false)?;
        let timestamp = now();
        let changed = self.connection.execute(
            "UPDATE swarms SET title=?1, updated_at=?2 WHERE id=?3",
            params![title.trim(), timestamp, swarm_id],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.get_swarm(swarm_id, None)
    }

    pub fn set_swarm_overview(
        &mut self,
        swarm_id: &str,
        overview: &SwarmOverview,
    ) -> Result<SwarmDetail> {
        validate_id(swarm_id)?;
        let json = serde_json::to_string(overview)?;
        let timestamp = now();
        let changed = self.connection.execute(
            "UPDATE swarms SET overview_json=?1, updated_at=?2 WHERE id=?3",
            params![json, timestamp, swarm_id],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.get_swarm(swarm_id, None)
    }

    pub fn add_swarm_member(&mut self, input: AddSwarmMemberRow) -> Result<SwarmMember> {
        validate_id(&input.swarm_id)?;
        let timestamp = now();
        let agent_str = label(input.agent)?;
        let mut channels = BTreeSet::new();
        channels.insert("main".to_owned());
        for ch in input.channels {
            channels.insert(normalize_channel_name(&ch)?);
        }
        let channels_vec: Vec<String> = channels.into_iter().collect();
        let channels_json = serde_json::to_string(&channels_vec)?;
        let tx = self.connection.transaction()?;
        for ch in &channels_vec {
            let exists: i64 = tx.query_row(
                "SELECT count(*) FROM swarm_channels WHERE swarm_id=?1 AND name=?2 AND archived=0",
                params![input.swarm_id, ch],
                |r| r.get(0),
            )?;
            if exists == 0 {
                return Err(Error::Invalid(format!(
                    "channel #{ch} does not exist or is archived"
                )));
            }
        }
        let dup: i64 = tx.query_row(
            "SELECT count(*) FROM swarm_members WHERE swarm_id=?1 AND name=?2",
            params![input.swarm_id, input.name],
            |r| r.get(0),
        )?;
        if dup > 0 {
            return Err(Error::Invalid(format!(
                "swarm member '{}' already exists",
                input.name
            )));
        }
        tx.execute(
            "INSERT INTO swarm_members \
             (swarm_id,name,role,added_by,group_name,session_id,agent,account_id,model,effort,\
              workspace_mode,workspace_path,worktree_asset_id,channels_json,state,last_seen_seq,\
              created_at,updated_at,killed_at) \
             VALUES (?1,?2,'worker',?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,'waiting',?14,?15,?15,NULL)",
            params![
                input.swarm_id,
                input.name,
                input.added_by,
                input.group_name,
                input.session_id,
                agent_str,
                input.account_id,
                input.model,
                input.effort,
                input.workspace_mode.as_str(),
                input.workspace_path,
                input.worktree_asset_id,
                channels_json,
                input.last_seen_seq,
                timestamp,
            ],
        )?;
        tx.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, input.swarm_id],
        )?;
        tx.commit()?;
        self.swarm_member(&input.swarm_id, &input.name)
    }

    pub fn update_swarm_member_last_seen(
        &mut self,
        swarm_id: &str,
        name: &str,
        last_seen_seq: i64,
    ) -> Result<()> {
        validate_id(swarm_id)?;
        self.connection.execute(
            "UPDATE swarm_members SET last_seen_seq = MAX(last_seen_seq, ?1), wake_mode = 'mentions', updated_at = ?2 \
             WHERE swarm_id = ?3 AND name = ?4",
            params![last_seen_seq, now(), swarm_id, name],
        )?;
        Ok(())
    }

    pub fn update_swarm_member_model(
        &mut self,
        swarm_id: &str,
        name: &str,
        model: &str,
        effort: Option<&str>,
    ) -> Result<()> {
        validate_id(swarm_id)?;
        let changed = self.connection.execute(
            "UPDATE swarm_members SET model=?1, effort=?2, updated_at=?3 WHERE swarm_id=?4 AND name=?5",
            params![model, effort, now(), swarm_id, name],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    pub fn update_swarm_member_session(
        &mut self,
        swarm_id: &str,
        name: &str,
        session_id: &str,
        agent: AgentKind,
        account_id: Option<&str>,
        model: Option<&str>,
        effort: Option<&str>,
    ) -> Result<()> {
        validate_id(swarm_id)?;
        let agent_str = label(agent)?;
        let changed = self.connection.execute(
            "UPDATE swarm_members SET session_id=?1, agent=?2, account_id=?3, model=?4, effort=?5, \
             state='waiting', updated_at=?6 WHERE swarm_id=?7 AND name=?8",
            params![
                session_id,
                agent_str,
                account_id,
                model,
                effort,
                now(),
                swarm_id,
                name
            ],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        Ok(())
    }

    pub fn mark_swarm_member_killed(
        &mut self,
        swarm_id: &str,
        name: &str,
        killed_at: i64,
    ) -> Result<()> {
        validate_id(swarm_id)?;
        let changed = self.connection.execute(
            "UPDATE swarm_members SET state='killed', killed_at=?1, updated_at=?1 WHERE swarm_id=?2 AND name=?3",
            params![killed_at, swarm_id, name],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.connection.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![killed_at, swarm_id],
        )?;
        Ok(())
    }

    pub fn mark_swarm_archived(&mut self, swarm_id: &str) -> Result<SwarmDetail> {
        validate_id(swarm_id)?;
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let changed = tx.execute(
            "UPDATE swarms SET status='archived', updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        tx.execute(
            "UPDATE swarm_members SET state='stopped', updated_at=?1 WHERE swarm_id=?2 AND killed_at IS NULL",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        self.get_swarm(swarm_id, None)
    }

    pub fn delete_swarm(&mut self, swarm_id: &str) -> Result<()> {
        validate_id(swarm_id)?;
        let changed = self
            .connection
            .execute("DELETE FROM swarms WHERE id=?1", [swarm_id])?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        Ok(())
    }

    fn insert_post_in_tx(
        tx: &Transaction<'_>,
        swarm_id: &str,
        channel: &str,
        author: &str,
        kind: SwarmPostKind,
        body: &str,
        timestamp: i64,
    ) -> Result<SwarmPost> {
        let ch_exists: i64 = tx.query_row(
            "SELECT count(*) FROM swarm_channels WHERE swarm_id=?1 AND name=?2 AND archived=0",
            params![swarm_id, channel],
            |r| r.get(0),
        )?;
        if ch_exists == 0 {
            return Err(Error::Invalid(format!(
                "channel #{channel} does not exist or is archived"
            )));
        }
        let body = body.trim();
        if body.is_empty() || body.len() > MAX_POST_BODY_BYTES {
            return Err(Error::Invalid("invalid swarm post body".into()));
        }
        let mentions = parse_mentions(body);
        let screenshots = extract_screenshots(body);
        let mentions_json = serde_json::to_string(&mentions)?;
        let screenshots_json = serde_json::to_string(&screenshots)?;
        let next_seq: i64 = tx
            .query_row(
                "UPDATE swarms SET next_seq = next_seq + 1, updated_at = ?1 WHERE id = ?2 RETURNING next_seq",
                params![timestamp, swarm_id],
                |r| r.get(0),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        tx.execute(
            "INSERT INTO swarm_posts (swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at) \
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
            params![
                swarm_id,
                next_seq,
                channel,
                author,
                kind.as_str(),
                body,
                mentions_json,
                screenshots_json,
                timestamp,
            ],
        )?;
        Ok(SwarmPost {
            swarm_id: swarm_id.to_owned(),
            seq: next_seq,
            channel: channel.to_owned(),
            author: author.to_owned(),
            kind,
            body: body.to_owned(),
            mentions,
            screenshots,
            created_at: timestamp,
        })
    }

    pub fn insert_swarm_post(
        &mut self,
        swarm_id: &str,
        channel: &str,
        author: &str,
        kind: SwarmPostKind,
        body: &str,
    ) -> Result<SwarmPost> {
        validate_id(swarm_id)?;
        let channel = normalize_channel_name(channel)?;
        let author = normalize_author_name(author)?;
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let post =
            Self::insert_post_in_tx(&tx, swarm_id, &channel, &author, kind, body, timestamp)?;
        tx.commit()?;
        Ok(post)
    }

    pub fn read_swarm_posts(
        &self,
        swarm_id: &str,
        channel: Option<&str>,
        since_seq: Option<i64>,
        limit: Option<usize>,
    ) -> Result<Vec<SwarmPost>> {
        validate_id(swarm_id)?;
        let exists: i64 = self.connection.query_row(
            "SELECT count(*) FROM swarms WHERE id=?1",
            [swarm_id],
            |r| r.get(0),
        )?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let channel_norm = channel.map(normalize_channel_name).transpose()?;
        let since = since_seq.unwrap_or(0);
        let limit_val = limit.map(|l| l.clamp(1, 500) as i64);
        match (channel_norm, since_seq, limit_val) {
            (Some(ch), None, Some(lim)) => {
                let mut stmt = self.connection.prepare(
                    "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
                     FROM (SELECT * FROM swarm_posts WHERE swarm_id=?1 AND channel=?2 ORDER BY seq DESC LIMIT ?3) \
                     ORDER BY seq ASC",
                )?;
                let rows = stmt
                    .query_map(params![swarm_id, ch, lim], Self::map_swarm_post)?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                Ok(rows)
            }
            (None, None, Some(lim)) => {
                let mut stmt = self.connection.prepare(
                    "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
                     FROM (SELECT * FROM swarm_posts WHERE swarm_id=?1 ORDER BY seq DESC LIMIT ?2) \
                     ORDER BY seq ASC",
                )?;
                let rows = stmt
                    .query_map(params![swarm_id, lim], Self::map_swarm_post)?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                Ok(rows)
            }
            (Some(ch), _, Some(lim)) => {
                let mut stmt = self.connection.prepare(
                    "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
                     FROM swarm_posts WHERE swarm_id=?1 AND channel=?2 AND seq>?3 ORDER BY seq ASC LIMIT ?4",
                )?;
                let rows = stmt
                    .query_map(params![swarm_id, ch, since, lim], Self::map_swarm_post)?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                Ok(rows)
            }
            (Some(ch), _, None) => {
                let mut stmt = self.connection.prepare(
                    "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
                     FROM swarm_posts WHERE swarm_id=?1 AND channel=?2 AND seq>?3 ORDER BY seq ASC",
                )?;
                let rows = stmt
                    .query_map(params![swarm_id, ch, since], Self::map_swarm_post)?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                Ok(rows)
            }
            (None, _, Some(lim)) => {
                let mut stmt = self.connection.prepare(
                    "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
                     FROM swarm_posts WHERE swarm_id=?1 AND seq>?2 ORDER BY seq ASC LIMIT ?3",
                )?;
                let rows = stmt
                    .query_map(params![swarm_id, since, lim], Self::map_swarm_post)?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                Ok(rows)
            }
            (None, _, None) => {
                let mut stmt = self.connection.prepare(
                    "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
                     FROM swarm_posts WHERE swarm_id=?1 AND seq>?2 ORDER BY seq ASC",
                )?;
                let rows = stmt
                    .query_map(params![swarm_id, since], Self::map_swarm_post)?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                Ok(rows)
            }
        }
    }

    pub fn unread_swarm_posts_for_member(
        &self,
        swarm_id: &str,
        member: &SwarmMember,
    ) -> Result<Vec<SwarmPost>> {
        let posts = self.read_swarm_posts(swarm_id, None, Some(member.last_seen_seq), None)?;
        Ok(posts
            .into_iter()
            .filter(|post| post.author != member.name && post_visible_to_member(member, post))
            .collect())
    }

    pub fn create_swarm_channel(
        &mut self,
        swarm_id: &str,
        channel: &str,
        topic: &str,
        created_by: &str,
    ) -> Result<Vec<SwarmChannel>> {
        validate_id(swarm_id)?;
        let channel = normalize_channel_name(channel)?;
        let created_by = normalize_author_name(created_by)?;
        validate_text(topic, 1024, true)?;
        let exists: i64 = self.connection.query_row(
            "SELECT count(*) FROM swarms WHERE id=?1",
            [swarm_id],
            |r| r.get(0),
        )?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let timestamp = now();
        let dup: i64 = self.connection.query_row(
            "SELECT count(*) FROM swarm_channels WHERE swarm_id=?1 AND name=?2",
            params![swarm_id, channel],
            |r| r.get(0),
        )?;
        if dup > 0 {
            return Err(Error::Invalid(format!("channel #{channel} already exists")));
        }
        self.connection.execute(
            "INSERT INTO swarm_channels (swarm_id,name,topic,created_by,archived,created_at) \
             VALUES (?1,?2,?3,?4,0,?5)",
            params![swarm_id, channel, topic.trim(), created_by, timestamp],
        )?;
        self.list_swarm_channels(swarm_id)
    }

    pub fn subscribe_swarm_channel(
        &mut self,
        swarm_id: &str,
        channel: &str,
        member_name: &str,
    ) -> Result<(Vec<SwarmChannel>, Vec<SwarmMember>)> {
        validate_id(swarm_id)?;
        let channel = normalize_channel_name(channel)?;
        let member_name = normalize_author_name(member_name)?;
        let archived: Option<i64> = self
            .connection
            .query_row(
                "SELECT archived FROM swarm_channels WHERE swarm_id=?1 AND name=?2",
                params![swarm_id, channel],
                |r| r.get(0),
            )
            .optional()?;
        match archived {
            None => return Err(Error::NotFound),
            Some(1) => return Err(Error::Invalid(format!("channel #{channel} is archived"))),
            Some(_) => {}
        }
        let mut member = self.swarm_member(swarm_id, &member_name)?;
        if member.killed_at.is_some() {
            return Err(Error::Invalid("cannot subscribe a killed member".into()));
        }
        if !member.channels.iter().any(|c| c == &channel) {
            member.channels.push(channel);
            let json = serde_json::to_string(&member.channels)?;
            self.connection.execute(
                "UPDATE swarm_members SET channels_json=?1, updated_at=?2 WHERE swarm_id=?3 AND name=?4",
                params![json, now(), swarm_id, member_name],
            )?;
        }
        Ok((
            self.list_swarm_channels(swarm_id)?,
            self.list_swarm_members(swarm_id)?,
        ))
    }

    pub fn unsubscribe_swarm_channel(
        &mut self,
        swarm_id: &str,
        channel: &str,
        member_name: &str,
    ) -> Result<(Vec<SwarmChannel>, Vec<SwarmMember>)> {
        validate_id(swarm_id)?;
        let channel = normalize_channel_name(channel)?;
        if channel == "main" {
            return Err(Error::Invalid("cannot unsubscribe from #main".into()));
        }
        let member_name = normalize_author_name(member_name)?;
        let mut member = self.swarm_member(swarm_id, &member_name)?;
        member.channels.retain(|c| c != &channel);
        if !member.channels.iter().any(|c| c == "main") {
            member.channels.insert(0, "main".into());
        }
        let json = serde_json::to_string(&member.channels)?;
        self.connection.execute(
            "UPDATE swarm_members SET channels_json=?1, updated_at=?2 WHERE swarm_id=?3 AND name=?4",
            params![json, now(), swarm_id, member_name],
        )?;
        Ok((
            self.list_swarm_channels(swarm_id)?,
            self.list_swarm_members(swarm_id)?,
        ))
    }

    pub fn archive_swarm_channel(
        &mut self,
        swarm_id: &str,
        channel: &str,
    ) -> Result<Vec<SwarmChannel>> {
        validate_id(swarm_id)?;
        let channel = normalize_channel_name(channel)?;
        if channel == "main" {
            return Err(Error::Invalid("cannot archive #main".into()));
        }
        let changed = self.connection.execute(
            "UPDATE swarm_channels SET archived=1 WHERE swarm_id=?1 AND name=?2",
            params![swarm_id, channel],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.list_swarm_channels(swarm_id)
    }

    pub fn register_swarm_worktree_asset(
        &mut self,
        swarm_id: &str,
        member_name: &str,
        repo: &str,
        path: &str,
        branch: Option<&str>,
    ) -> Result<WorktreeAsset> {
        validate_id(swarm_id)?;
        validate_text(repo, 4096, false)?;
        validate_text(path, 4096, false)?;
        if let Some(branch) = branch {
            validate_text(branch, 256, false)?;
        }
        let id = format!("wt-{}", uuid::Uuid::new_v4().simple());
        let timestamp = now();
        self.connection.execute(
            "INSERT INTO orch_worktree_assets \
             (id,kind,run_id,task_id,dispatch_id,repo,path,branch,state,created_at,updated_at,run_deleted_at,last_inspection,cleanup,last_error) \
             VALUES (?1,'worker',?2,?3,NULL,?4,?5,?6,'active',?7,?7,NULL,NULL,NULL,NULL)",
            params![id, swarm_id, member_name, repo.trim(), path.trim(), branch, timestamp],
        )?;
        self.worktree_asset(&id)
    }

    pub fn list_active_swarm_member_sessions(&self) -> Result<Vec<(String, String, String)>> {
        let mut stmt = self.connection.prepare(
            "SELECT m.session_id, m.swarm_id, m.name \
             FROM swarm_members m \
             JOIN swarms s ON s.id = m.swarm_id \
             WHERE m.killed_at IS NULL AND s.status = 'active'",
        )?;
        let rows = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    }

    pub fn read_swarm_posts_by_seqs(&self, swarm_id: &str, seqs: &[i64]) -> Result<Vec<SwarmPost>> {
        validate_id(swarm_id)?;
        let exists: i64 = self.connection.query_row(
            "SELECT count(*) FROM swarms WHERE id=?1",
            [swarm_id],
            |r| r.get(0),
        )?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let mut unique: Vec<i64> = seqs.iter().copied().filter(|&s| s > 0).collect();
        unique.sort_unstable();
        unique.dedup();
        let mut out = Vec::with_capacity(unique.len().min(500));
        let mut stmt = self.connection.prepare(
            "SELECT swarm_id,seq,channel,author,kind,body,mentions_json,screenshots_json,created_at \
             FROM swarm_posts WHERE swarm_id=?1 AND seq=?2",
        )?;
        for seq in unique.into_iter().take(500) {
            if let Some(post) = stmt
                .query_row(params![swarm_id, seq], Self::map_swarm_post)
                .optional()?
            {
                out.push(post);
            }
        }
        Ok(out)
    }

    pub fn set_member_wait(
        &mut self,
        swarm_id: &str,
        name: &str,
        wake_mode: SwarmWakeMode,
        parked_since_seq: i64,
    ) -> Result<SwarmMember> {
        validate_id(swarm_id)?;
        let normalized = normalize_author_name(name)?;
        let changed = self.connection.execute(
            "UPDATE swarm_members \
             SET wake_mode=?1, parked_since_seq=?2, last_seen_seq=MAX(last_seen_seq, ?2), updated_at=?3 \
             WHERE swarm_id=?4 AND name=?5 AND killed_at IS NULL",
            params![
                wake_mode.as_str(),
                parked_since_seq.max(0),
                now(),
                swarm_id,
                normalized
            ],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.swarm_member(swarm_id, &normalized)
    }

    pub fn latest_assistant_message(&self, session_id: &str) -> Result<Option<String>> {
        validate_id(session_id)?;
        let rows: Vec<(String, String)> = {
            let mut stmt = self.connection.prepare_cached(
                "SELECT id, body FROM timeline_records \
                 WHERE session_id=?1 AND subagent_id IS NULL \
                 ORDER BY position DESC LIMIT 32",
            )?;
            stmt.query_map([session_id], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?
        };
        for (record_id, body_json) in rows {
            let Ok(TimelineBody::Message {
                role: MessageRole::Assistant,
                ..
            }) = serde_json::from_str::<TimelineBody>(&body_json)
            else {
                continue;
            };
            let page = self.timeline_text(session_id, &record_id, TimelineTextQuery::default())?;
            let trimmed = page.text.trim();
            if !trimmed.is_empty() {
                return Ok(Some(trimmed.to_owned()));
            }
        }
        Ok(None)
    }

    pub fn session_status_and_error(
        &self,
        session_id: &str,
    ) -> Result<(Option<String>, Option<String>)> {
        validate_id(session_id)?;
        let row: Option<(Option<String>, Option<String>)> = self
            .connection
            .query_row(
                "SELECT json_extract(payload, '$.status'), json_extract(payload, '$.lastError') \
                 FROM session_heads WHERE id = ?1",
                [session_id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        Ok(row.unwrap_or((None, None)))
    }

    fn next_blackboard_seq_id(
        tx: &Transaction<'_>,
        table: &str,
        prefix: &str,
        swarm_id: &str,
    ) -> Result<String> {
        let mut stmt = tx.prepare(&format!("SELECT id FROM {table} WHERE swarm_id=?1"))?;
        let existing = stmt
            .query_map([swarm_id], |r| r.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let max_num = existing
            .into_iter()
            .filter_map(|id| id.strip_prefix(prefix)?.parse::<usize>().ok())
            .max()
            .unwrap_or(0);
        Ok(format!("{prefix}{:03}", max_num + 1))
    }

    pub fn get_blackboard(&self, swarm_id: &str) -> Result<SwarmBlackboard> {
        validate_id(swarm_id)?;
        let (origin, goal, cfg_json): (String, String, String) = self
            .connection
            .query_row(
                "SELECT origin, goal, blackboard_config_json FROM swarms WHERE id=?1",
                [swarm_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        let config = serde_json::from_str::<BlackboardConfig>(&cfg_json)
            .unwrap_or_default()
            .clamped();
        let facts = {
            let mut stmt = self.connection.prepare(
                "SELECT swarm_id,id,description,creator,created_at \
                 FROM swarm_facts WHERE swarm_id=?1 ORDER BY created_at ASC, id ASC",
            )?;
            stmt.query_map([swarm_id], |r| {
                Ok(SwarmFact {
                    swarm_id: r.get(0)?,
                    id: r.get(1)?,
                    description: r.get(2)?,
                    creator: r.get(3)?,
                    created_at: r.get(4)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?
        };
        let intents = {
            let mut stmt = self.connection.prepare(
                "SELECT swarm_id,id,from_facts_json,to_fact_id,description,kind,status,creator,\
                 worker_name,session_id,created_at,started_at,concluded_at \
                 FROM swarm_intents WHERE swarm_id=?1 ORDER BY created_at ASC, id ASC",
            )?;
            stmt.query_map([swarm_id], |r| {
                let from_json: String = r.get(2)?;
                let kind_raw: String = r.get(5)?;
                let status_raw: String = r.get(6)?;
                Ok(SwarmIntent {
                    swarm_id: r.get(0)?,
                    id: r.get(1)?,
                    from: serde_json::from_str(&from_json).unwrap_or_default(),
                    to_fact_id: r.get(3)?,
                    description: r.get(4)?,
                    kind: SwarmIntentKind::from_db(&kind_raw).unwrap_or(SwarmIntentKind::Explore),
                    status: SwarmIntentStatus::from_db(&status_raw)
                        .unwrap_or(SwarmIntentStatus::Open),
                    creator: r.get(7)?,
                    worker_name: r.get(8)?,
                    session_id: r.get(9)?,
                    created_at: r.get(10)?,
                    started_at: r.get(11)?,
                    concluded_at: r.get(12)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?
        };
        let hints = {
            let mut stmt = self.connection.prepare(
                "SELECT swarm_id,id,content,creator,created_at \
                 FROM swarm_hints WHERE swarm_id=?1 ORDER BY created_at ASC, id ASC",
            )?;
            stmt.query_map([swarm_id], |r| {
                Ok(SwarmHint {
                    swarm_id: r.get(0)?,
                    id: r.get(1)?,
                    content: r.get(2)?,
                    creator: r.get(3)?,
                    created_at: r.get(4)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?
        };
        let reasons = {
            let mut stmt = self.connection.prepare(
                "SELECT swarm_id,id,trigger_reason,status,session_id,summary,created_at,finished_at \
                 FROM swarm_reason_runs WHERE swarm_id=?1 ORDER BY created_at ASC, id ASC",
            )?;
            stmt.query_map([swarm_id], |r| {
                let status_raw: String = r.get(3)?;
                Ok(SwarmReasonRun {
                    swarm_id: r.get(0)?,
                    id: r.get(1)?,
                    trigger_reason: r.get(2)?,
                    status: SwarmReasonStatus::from_db(&status_raw)
                        .unwrap_or(SwarmReasonStatus::Running),
                    session_id: r.get(4)?,
                    summary: r.get(5)?,
                    created_at: r.get(6)?,
                    finished_at: r.get(7)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?
        };
        let active_reason = reasons
            .iter()
            .rfind(|r| r.status == SwarmReasonStatus::Running)
            .cloned();
        let origin_display = if origin.trim().is_empty() {
            goal.clone()
        } else {
            origin
        };
        Ok(SwarmBlackboard {
            origin: origin_display,
            goal,
            config,
            facts,
            intents,
            hints,
            reasons,
            active_reason,
        })
    }

    pub fn add_blackboard_hint(
        &mut self,
        swarm_id: &str,
        content: &str,
        creator: &str,
    ) -> Result<(SwarmHint, SwarmBlackboard)> {
        validate_id(swarm_id)?;
        let content = content.trim();
        if content.is_empty() || content.len() > 16_384 {
            return Err(Error::Invalid("invalid blackboard hint".into()));
        }
        let creator = normalize_author_name(creator)?;
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let exists: i64 =
            tx.query_row("SELECT count(*) FROM swarms WHERE id=?1", [swarm_id], |r| {
                r.get(0)
            })?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let id = Self::next_blackboard_seq_id(&tx, "swarm_hints", "h", swarm_id)?;
        tx.execute(
            "INSERT INTO swarm_hints (swarm_id,id,content,creator,created_at) VALUES (?1,?2,?3,?4,?5)",
            params![swarm_id, id, content, creator, timestamp],
        )?;
        tx.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        let board = self.get_blackboard(swarm_id)?;
        let hint = board
            .hints
            .iter()
            .find(|h| h.id == id)
            .cloned()
            .ok_or(Error::NotFound)?;
        Ok((hint, board))
    }

    pub fn add_blackboard_fact(
        &mut self,
        swarm_id: &str,
        description: &str,
        creator: &str,
    ) -> Result<(SwarmFact, SwarmBlackboard)> {
        validate_id(swarm_id)?;
        let description = description.trim();
        if description.is_empty() || description.len() > 16_384 {
            return Err(Error::Invalid("invalid blackboard fact".into()));
        }
        let creator = normalize_author_name(creator)?;
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let exists: i64 =
            tx.query_row("SELECT count(*) FROM swarms WHERE id=?1", [swarm_id], |r| {
                r.get(0)
            })?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let id = Self::next_blackboard_seq_id(&tx, "swarm_facts", "f", swarm_id)?;
        tx.execute(
            "INSERT INTO swarm_facts (swarm_id,id,description,creator,created_at) VALUES (?1,?2,?3,?4,?5)",
            params![swarm_id, id, description, creator, timestamp],
        )?;
        tx.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        let board = self.get_blackboard(swarm_id)?;
        let fact = board
            .facts
            .iter()
            .find(|f| f.id == id)
            .cloned()
            .ok_or(Error::NotFound)?;
        Ok((fact, board))
    }

    pub fn create_blackboard_intent(
        &mut self,
        swarm_id: &str,
        from_facts: &[String],
        description: &str,
        kind: SwarmIntentKind,
        creator: &str,
    ) -> Result<(SwarmIntent, SwarmBlackboard)> {
        validate_id(swarm_id)?;
        let description = description.trim();
        if description.is_empty() || description.len() > 16_384 || from_facts.is_empty() {
            return Err(Error::Invalid("invalid blackboard intent".into()));
        }
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let exists: i64 =
            tx.query_row("SELECT count(*) FROM swarms WHERE id=?1", [swarm_id], |r| {
                r.get(0)
            })?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let mut cleaned_from = Vec::with_capacity(from_facts.len());
        for fid in from_facts {
            let trimmed = fid.trim();
            if trimmed.is_empty() || trimmed == "goal" {
                return Err(Error::Invalid(format!("invalid source fact: {fid}")));
            }
            let ok: i64 = tx.query_row(
                "SELECT count(*) FROM swarm_facts WHERE swarm_id=?1 AND id=?2",
                params![swarm_id, trimmed],
                |r| r.get(0),
            )?;
            if ok == 0 {
                return Err(Error::Invalid(format!("source fact {trimmed} not found")));
            }
            if !cleaned_from.iter().any(|existing| existing == trimmed) {
                cleaned_from.push(trimmed.to_owned());
            }
        }
        let id = Self::next_blackboard_seq_id(&tx, "swarm_intents", "i", swarm_id)?;
        let from_json = serde_json::to_string(&cleaned_from)?;
        tx.execute(
            "INSERT INTO swarm_intents \
             (swarm_id,id,from_facts_json,to_fact_id,description,kind,status,creator,worker_name,session_id,created_at,started_at,concluded_at) \
             VALUES (?1,?2,?3,NULL,?4,?5,'open',?6,NULL,NULL,?7,NULL,NULL)",
            params![
                swarm_id,
                id,
                from_json,
                description,
                kind.as_str(),
                creator.trim(),
                timestamp,
            ],
        )?;
        tx.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        let board = self.get_blackboard(swarm_id)?;
        let intent = board
            .intents
            .iter()
            .find(|i| i.id == id)
            .cloned()
            .ok_or(Error::NotFound)?;
        Ok((intent, board))
    }

    pub fn claim_blackboard_intent(
        &mut self,
        swarm_id: &str,
        intent_id: &str,
        worker_name: &str,
        session_id: &str,
    ) -> Result<SwarmIntent> {
        validate_id(swarm_id)?;
        let timestamp = now();
        let changed = self.connection.execute(
            "UPDATE swarm_intents SET status='running', worker_name=?1, session_id=?2, started_at=?3 \
             WHERE swarm_id=?4 AND id=?5 AND status='open'",
            params![worker_name, session_id, timestamp, swarm_id, intent_id],
        )?;
        if changed == 0 {
            return Err(Error::Conflict);
        }
        self.connection.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        let board = self.get_blackboard(swarm_id)?;
        board
            .intents
            .into_iter()
            .find(|i| i.id == intent_id)
            .ok_or(Error::NotFound)
    }

    pub fn conclude_blackboard_intent(
        &mut self,
        swarm_id: &str,
        intent_id: &str,
        description: &str,
        creator: &str,
    ) -> Result<(Option<SwarmFact>, SwarmBlackboard)> {
        validate_id(swarm_id)?;
        let description = description.trim();
        if description.is_empty() || description.len() > 16_384 {
            return Err(Error::Invalid("invalid conclusion description".into()));
        }
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let status: Option<String> = tx
            .query_row(
                "SELECT status FROM swarm_intents WHERE swarm_id=?1 AND id=?2",
                params![swarm_id, intent_id],
                |r| r.get(0),
            )
            .optional()?;
        let Some(status) = status else {
            return Err(Error::NotFound);
        };
        if status == "concluded" || status == "abandoned" {
            return Err(Error::Conflict);
        }
        let fact_id = Self::next_blackboard_seq_id(&tx, "swarm_facts", "f", swarm_id)?;
        tx.execute(
            "INSERT INTO swarm_facts (swarm_id,id,description,creator,created_at) VALUES (?1,?2,?3,?4,?5)",
            params![swarm_id, fact_id, description, creator.trim(), timestamp],
        )?;
        tx.execute(
            "UPDATE swarm_intents SET status='concluded', to_fact_id=?1, concluded_at=?2 \
             WHERE swarm_id=?3 AND id=?4",
            params![fact_id, timestamp, swarm_id, intent_id],
        )?;
        tx.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        let board = self.get_blackboard(swarm_id)?;
        let fact = board.facts.iter().find(|f| f.id == fact_id).cloned();
        Ok((fact, board))
    }

    pub fn fail_blackboard_intent(
        &mut self,
        swarm_id: &str,
        intent_id: &str,
    ) -> Result<SwarmBlackboard> {
        validate_id(swarm_id)?;
        let timestamp = now();
        let changed = self.connection.execute(
            "UPDATE swarm_intents SET status='failed', concluded_at=?1 \
             WHERE swarm_id=?2 AND id=?3 AND status IN ('open','running')",
            params![timestamp, swarm_id, intent_id],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.connection.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        self.get_blackboard(swarm_id)
    }

    pub fn abandon_blackboard_intent(
        &mut self,
        swarm_id: &str,
        intent_id: &str,
        _reason: Option<&str>,
    ) -> Result<SwarmBlackboard> {
        validate_id(swarm_id)?;
        let timestamp = now();
        let changed = self.connection.execute(
            "UPDATE swarm_intents SET status='abandoned', concluded_at=?1 \
             WHERE swarm_id=?2 AND id=?3 AND status IN ('open','running')",
            params![timestamp, swarm_id, intent_id],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.connection.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        self.get_blackboard(swarm_id)
    }

    pub fn complete_blackboard(
        &mut self,
        swarm_id: &str,
        from_facts: &[String],
        description: &str,
        creator: &str,
        conclude_intent_id: Option<&str>,
    ) -> Result<SwarmDetail> {
        validate_id(swarm_id)?;
        let description = description.trim();
        if description.is_empty() || description.len() > 16_384 || from_facts.is_empty() {
            return Err(Error::Invalid("invalid blackboard completion".into()));
        }
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let exists: i64 =
            tx.query_row("SELECT count(*) FROM swarms WHERE id=?1", [swarm_id], |r| {
                r.get(0)
            })?;
        if exists == 0 {
            return Err(Error::NotFound);
        }
        let mut cleaned_from = Vec::with_capacity(from_facts.len());
        for fid in from_facts {
            let trimmed = fid.trim();
            if trimmed.is_empty() || trimmed == "goal" {
                continue;
            }
            let ok: i64 = tx.query_row(
                "SELECT count(*) FROM swarm_facts WHERE swarm_id=?1 AND id=?2",
                params![swarm_id, trimmed],
                |r| r.get(0),
            )?;
            if ok > 0 && !cleaned_from.iter().any(|existing| existing == trimmed) {
                cleaned_from.push(trimmed.to_owned());
            }
        }
        if cleaned_from.is_empty() {
            cleaned_from.push("f001".to_owned());
        }
        if let Some(iid) = conclude_intent_id {
            let mid_fact = Self::next_blackboard_seq_id(&tx, "swarm_facts", "f", swarm_id)?;
            tx.execute(
                "INSERT INTO swarm_facts (swarm_id,id,description,creator,created_at) VALUES (?1,?2,?3,?4,?5)",
                params![swarm_id, mid_fact, description, creator.trim(), timestamp],
            )?;
            tx.execute(
                "UPDATE swarm_intents SET status='concluded', to_fact_id=?1, concluded_at=?2 WHERE swarm_id=?3 AND id=?4",
                params![mid_fact, timestamp, swarm_id, iid],
            )?;
            if !cleaned_from.iter().any(|f| f == &mid_fact) {
                cleaned_from = vec![mid_fact];
            }
        }
        tx.execute(
            "INSERT OR REPLACE INTO swarm_facts (swarm_id,id,description,creator,created_at) \
             VALUES (?1,'goal',?2,?3,?4)",
            params![swarm_id, description, creator.trim(), timestamp],
        )?;
        let intent_id = Self::next_blackboard_seq_id(&tx, "swarm_intents", "i", swarm_id)?;
        let from_json = serde_json::to_string(&cleaned_from)?;
        tx.execute(
            "INSERT INTO swarm_intents \
             (swarm_id,id,from_facts_json,to_fact_id,description,kind,status,creator,worker_name,session_id,created_at,started_at,concluded_at) \
             VALUES (?1,?2,?3,'goal',?4,'complete','concluded',?5,?5,NULL,?6,?6,?6)",
            params![swarm_id, intent_id, from_json, description, creator.trim(), timestamp],
        )?;
        tx.execute(
            "UPDATE swarms SET status='completed', updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        self.get_swarm(swarm_id, None)
    }

    pub fn start_reason_run(
        &mut self,
        swarm_id: &str,
        trigger_reason: &str,
        session_id: &str,
    ) -> Result<SwarmReasonRun> {
        validate_id(swarm_id)?;
        let timestamp = now();
        let tx = self.connection.transaction()?;
        let active: i64 = tx.query_row(
            "SELECT count(*) FROM swarm_reason_runs WHERE swarm_id=?1 AND status='running'",
            [swarm_id],
            |r| r.get(0),
        )?;
        if active > 0 {
            return Err(Error::Conflict);
        }
        let id = Self::next_blackboard_seq_id(&tx, "swarm_reason_runs", "r", swarm_id)?;
        tx.execute(
            "INSERT INTO swarm_reason_runs (swarm_id,id,trigger_reason,status,session_id,summary,created_at,finished_at) \
             VALUES (?1,?2,?3,'running',?4,NULL,?5,NULL)",
            params![swarm_id, id, trigger_reason.trim(), session_id, timestamp],
        )?;
        tx.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        tx.commit()?;
        let board = self.get_blackboard(swarm_id)?;
        board
            .reasons
            .into_iter()
            .find(|r| r.id == id)
            .ok_or(Error::NotFound)
    }

    pub fn finish_reason_run(
        &mut self,
        swarm_id: &str,
        reason_id: &str,
        status: SwarmReasonStatus,
        summary: Option<&str>,
    ) -> Result<()> {
        validate_id(swarm_id)?;
        let timestamp = now();
        self.connection.execute(
            "UPDATE swarm_reason_runs SET status=?1, summary=?2, finished_at=?3 \
             WHERE swarm_id=?4 AND id=?5",
            params![status.as_str(), summary, timestamp, swarm_id, reason_id],
        )?;
        self.connection.execute(
            "UPDATE swarms SET updated_at=?1 WHERE id=?2",
            params![timestamp, swarm_id],
        )?;
        Ok(())
    }

    pub fn update_blackboard_config(
        &mut self,
        swarm_id: &str,
        config: &BlackboardConfig,
    ) -> Result<SwarmDetail> {
        validate_id(swarm_id)?;
        let clamped = config.clone().clamped();
        let json = serde_json::to_string(&clamped)?;
        let changed = self.connection.execute(
            "UPDATE swarms SET blackboard_config_json=?1, updated_at=?2 WHERE id=?3",
            params![json, now(), swarm_id],
        )?;
        if changed == 0 {
            return Err(Error::NotFound);
        }
        self.get_swarm(swarm_id, None)
    }

    pub fn list_active_blackboard_swarm_ids(&self) -> Result<Vec<String>> {
        let mut stmt = self.connection.prepare(
            "SELECT id FROM swarms WHERE status='active' AND mode='blackboard' ORDER BY updated_at DESC",
        )?;
        let ids = stmt
            .query_map([], |r| r.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(ids)
    }

    pub fn list_active_collaborative_monitored_swarm_ids(&self) -> Result<Vec<String>> {
        let mut stmt = self.connection.prepare(
            "SELECT id FROM swarms WHERE status='active' AND mode='collaborative' AND monitor_enabled=1 ORDER BY updated_at DESC",
        )?;
        let ids = stmt
            .query_map([], |r| r.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(ids)
    }
}

pub fn render_blackboard_yaml(board: &SwarmBlackboard) -> String {
    fn yaml_quote(raw: &str) -> String {
        let cleaned = raw.replace('\r', "").replace('\n', " ");
        let escaped = cleaned.replace('\\', "\\\\").replace('"', "\\\"");
        format!("\"{escaped}\"")
    }

    let mut lines = Vec::new();
    lines.push(format!("origin: {}", yaml_quote(&board.origin)));
    lines.push(format!("goal: {}", yaml_quote(&board.goal)));
    if board.hints.is_empty() {
        lines.push("hints: []".into());
    } else {
        lines.push("hints:".into());
        for hint in &board.hints {
            lines.push(format!(
                "  - id: {} creator: {} content: {}",
                hint.id,
                hint.creator,
                yaml_quote(&hint.content)
            ));
        }
    }
    lines.push("facts:".into());
    for fact in &board.facts {
        lines.push(format!(
            "  - id: {} description: {}",
            fact.id,
            yaml_quote(&fact.description)
        ));
    }
    if board.intents.is_empty() {
        lines.push("intents: []".into());
    } else {
        lines.push("intents:".into());
        for intent in &board.intents {
            let from_list = intent.from.join(", ");
            let to = intent.to_fact_id.as_deref().unwrap_or("null");
            lines.push(format!(
                "  - id: {} kind: {} status: {} from: [{}] to: {} description: {}",
                intent.id,
                intent.kind.as_str(),
                intent.status.as_str(),
                from_list,
                to,
                yaml_quote(&intent.description)
            ));
        }
    }
    lines.join("\n")
}
