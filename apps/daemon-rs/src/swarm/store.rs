use std::collections::{BTreeSet, HashSet};

use rusqlite::{OptionalExtension, Transaction, params};

use crate::database::{Store, label, now, validate_id, validate_text};
use crate::error::{Error, Result};
use crate::orchestration::WorktreeAsset;
use crate::protocol::AgentKind;
use crate::swarm::types::*;

const MAX_POST_BODY_BYTES: usize = 65_536;

pub fn normalize_channel_name(raw: &str) -> Result<String> {
    let trimmed = raw.trim().trim_start_matches('#').to_ascii_lowercase();
    if trimmed.is_empty()
        || trimmed.len() > 64
        || !trimmed.bytes().next().is_some_and(|b| b.is_ascii_alphanumeric())
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(Error::Invalid(format!(
            "invalid swarm channel name: {raw}"
        )));
    }
    Ok(trimmed)
}

pub fn normalize_member_name(raw: &str, allow_reserved_coordinator: bool) -> Result<String> {
    let trimmed = raw.trim().trim_start_matches('@').to_ascii_lowercase();
    if trimmed.is_empty()
        || trimmed.len() > 64
        || !trimmed.bytes().next().is_some_and(|b| b.is_ascii_alphanumeric())
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(Error::Invalid(format!(
            "invalid swarm member name: {raw}"
        )));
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
        || !trimmed.bytes().next().is_some_and(|b| b.is_ascii_alphanumeric())
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
    {
        return Err(Error::Invalid(format!(
            "invalid swarm post author: {raw}"
        )));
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
        let rest = if line.len() >= 11 && line[..11].eq_ignore_ascii_case("screenshot:") {
            &line[11..]
        } else {
            continue;
        };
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
    if post.author == "user" && post.mentions.is_empty() && member.role == SwarmMemberRole::Coordinator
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
        let mut stmt = self.connection.prepare(
            "SELECT swarm_id,name,role,added_by,group_name,session_id,agent,account_id,model,effort,\
             workspace_mode,workspace_path,worktree_asset_id,channels_json,state,last_seen_seq,\
             created_at,updated_at,killed_at \
             FROM swarm_members WHERE swarm_id=?1 ORDER BY (role='coordinator') DESC, created_at ASC, name ASC",
        )?;
        let raw_rows = stmt
            .query_map([swarm_id], |row| {
                let role_raw: String = row.get(2)?;
                let ws_mode_raw: String = row.get(10)?;
                let channels_json: String = row.get(13)?;
                let state_raw: String = row.get(14)?;
                Ok((
                    SwarmMember {
                        swarm_id: row.get(0)?,
                        name: row.get(1)?,
                        role: SwarmMemberRole::from_db(&role_raw)
                            .unwrap_or(SwarmMemberRole::Worker),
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
                        last_seen_seq: row.get(15)?,
                        pending_permissions: None,
                        pending_questions: None,
                        created_at: row.get(16)?,
                        updated_at: row.get(17)?,
                        killed_at: row.get(18)?,
                    },
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;

        let mut members = Vec::with_capacity(raw_rows.len());
        for (mut member,) in raw_rows {
            let (live_state, perms, quests) =
                self.resolve_live_member_status(&member.session_id, member.state, member.killed_at)?;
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
        let row: (String, String, String, String, String, String, i64, i64) = self
            .connection
            .query_row(
                "SELECT id,title,goal,workspace,status,coordinator_session_id,created_at,updated_at \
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
                    ))
                },
            )
            .optional()?
            .ok_or(Error::NotFound)?;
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
            coordinator_session_id: row.5,
            member_count,
            working_count,
            waiting_count,
            post_count: post_count.max(0) as usize,
            latest_post_preview,
            created_at: row.6,
            updated_at: row.7,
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
        Ok(SwarmDetail {
            swarm: summary,
            overview,
            channels,
            members,
            posts,
            screenshots,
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
        if input.goal.trim().is_empty() || input.goal.len() > 8192 {
            return Err(Error::Invalid("invalid swarm goal".into()));
        }
        let timestamp = now();
        let agent_str = label(input.agent)?;
        let overview = SwarmOverview {
            goal_title: input.title.clone(),
            goal_line: input.goal.clone(),
            tasks: Default::default(),
            threads: Vec::new(),
        };
        let overview_json = serde_json::to_string(&overview)?;
        let tx = self.connection.transaction()?;
        tx.execute(
            "INSERT INTO swarms (id,title,goal,workspace,status,coordinator_session_id,overview_json,next_seq,created_at,updated_at) \
             VALUES (?1,?2,?3,?4,'active',?5,?6,0,?7,?7)",
            params![
                input.id,
                input.title.trim(),
                input.goal.trim(),
                input.workspace.trim(),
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
        tx.execute(
            "INSERT INTO swarm_members \
             (swarm_id,name,role,added_by,group_name,session_id,agent,account_id,model,effort,\
              workspace_mode,workspace_path,worktree_asset_id,channels_json,state,last_seen_seq,\
              created_at,updated_at,killed_at) \
             VALUES (?1,'coordinator','coordinator','user',NULL,?2,?3,?4,?5,?6,'inherit',?7,NULL,'[\"main\"]','waiting',0,?8,?8,NULL)",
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
        Self::insert_post_in_tx(
            &tx,
            &input.id,
            "main",
            "system",
            SwarmPostKind::System,
            &format!("Swarm initialized: {}", input.goal.trim()),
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
            "UPDATE swarm_members SET last_seen_seq = MAX(last_seen_seq, ?1), updated_at = ?2 \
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
        let post = Self::insert_post_in_tx(&tx, swarm_id, &channel, &author, kind, body, timestamp)?;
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
            return Err(Error::Invalid(format!(
                "channel #{channel} already exists"
            )));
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
}
