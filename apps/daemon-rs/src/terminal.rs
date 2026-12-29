use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::{Engine, engine::general_purpose::STANDARD};
use tokio::sync::{mpsc, oneshot, watch};

use crate::error::{Error, Result};

pub const RETAINED_BYTES: usize = 1024 * 1024;
pub const RETAINED_EVENTS: usize = 512;
pub const INPUT_BYTES: usize = 8192;
const CODEX_INTERRUPT_BINDING: &str = "tui.keymap.chat.interrupt_turn=[\"esc\",\"ctrl-u\"]";
pub(crate) const STREAM_VIEWER_SLOTS: u32 = 16;
const PAGE_BYTES: usize = 64 * 1024;
const ACTIVITY_IDLE_MS: i64 = 30_000;
const ACTIVITY_TAIL_LINES: usize = 10;
const LIVE_SNAPSHOT_INTERVAL: Duration = Duration::from_secs(2);

pub use prospero_protocol_rs::{
    CreateTerminal, TerminalEvent, TerminalInput, TerminalPage, TerminalQuery, TerminalSize,
    TerminalSnapshot,
};

pub fn validate_size(size: TerminalSize) -> Result<TerminalSize> {
    if !size.is_valid() {
        return Err(Error::Invalid("invalid terminal dimensions".into()));
    }
    Ok(size)
}

pub mod launcher;
mod replay;
pub mod screen;
pub mod session;

/// Explicit state machine for PTY activity and idle-prompt reclamation.
/// Guarantees `Busy`, `IdlePrompt`, and `Exited` are mutually exclusive by construction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PtyActivityPhase {
    Quiet,
    Busy {
        busy_since: i64,
        last_activity_at: i64,
    },
    IdlePrompt {
        since: i64,
    },
    Exited {
        exit_code: Option<u32>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AgentState {
    Working,
    Waiting,
    Finished,
}

impl AgentState {
    fn name(self) -> &'static str {
        match self {
            Self::Working => "working",
            Self::Waiting => "waiting",
            Self::Finished => "finished",
        }
    }
}

pub struct Output {
    screen: screen::Screen,
    initial_size: TerminalSize,
    events: VecDeque<(TerminalEvent, usize)>,
    bytes: usize,
    seq: i64,
    base_seq: i64,
    replay: replay::Replay,
    replay_failed: bool,
    query_carry: Vec<u8>,
    activity_phase: PtyActivityPhase,
    signal: Option<(i64, AgentState, bool)>,
    activity_version: u64,
    last_snapshot_at: Option<std::time::Instant>,
    last_snapshot_seq: i64,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
pub(crate) struct Archive {
    snapshot: Option<TerminalSnapshot>,
    floor: i64,
    start: i64,
    seq: i64,
    #[serde(default)]
    latest_seq: i64,
    events: Vec<TerminalEvent>,
    exit_code: Option<u32>,
}

impl Output {
    #[cfg(test)]
    fn new(size: TerminalSize) -> Result<Self> {
        Self::new_at(size, 0)
    }

    fn new_at(size: TerminalSize, base_seq: i64) -> Result<Self> {
        if base_seq < 0 {
            return Err(Error::Invalid("invalid terminal sequence".into()));
        }
        Ok(Self {
            screen: screen::Screen::new(size),
            initial_size: size,
            replay: replay::Replay::new_at(base_seq)?,
            replay_failed: false,
            events: VecDeque::new(),
            bytes: 0,
            seq: base_seq,
            base_seq,
            query_carry: Vec::new(),
            activity_phase: PtyActivityPhase::Quiet,
            signal: None,
            activity_version: 0,
            last_snapshot_at: None,
            last_snapshot_seq: base_seq,
        })
    }

    const fn is_exited(&self) -> bool {
        matches!(self.activity_phase, PtyActivityPhase::Exited { .. })
    }

    const fn exit_code(&self) -> Option<u32> {
        match self.activity_phase {
            PtyActivityPhase::Exited { exit_code } => exit_code,
            _ => None,
        }
    }

    fn transition_activity(&mut self, next: PtyActivityPhase) {
        if self.activity_phase != next {
            let bump_version = !matches!(
                (self.activity_phase, next),
                (PtyActivityPhase::Quiet, PtyActivityPhase::Exited { .. })
            );
            self.activity_phase = next;
            if bump_version {
                self.activity_version = self.activity_version.wrapping_add(1);
            }
        }
    }

    fn push(&mut self, event: TerminalEvent, bytes: usize) {
        if let TerminalEvent::Resize { size } = &event {
            self.screen.resize(*size);
        }
        self.events.push_back((event, bytes));
        self.bytes += bytes;
        self.seq += 1;
        if !self.replay_failed
            && self
                .replay
                .append(self.seq, &self.events.back().expect("event inserted").0)
                .is_err()
        {
            self.replay_failed = true;
        }
        while self.bytes > RETAINED_BYTES || self.events.len() > RETAINED_EVENTS {
            self.bytes -= self.events.pop_front().expect("retained event").1;
        }
    }

    fn write(&mut self, bytes: &[u8]) -> Vec<Vec<u8>> {
        let responses = self.terminal_query_responses(bytes);
        self.push(
            TerminalEvent::Output {
                data_b64: STANDARD.encode(bytes),
            },
            bytes.len(),
        );
        self.update_output_activity(bytes);
        responses
    }

    fn mark_activity(&mut self, now: i64) {
        let next = match self.activity_phase {
            PtyActivityPhase::Exited { .. } => return,
            PtyActivityPhase::Busy { busy_since, .. } => PtyActivityPhase::Busy {
                busy_since,
                last_activity_at: now,
            },
            PtyActivityPhase::Quiet | PtyActivityPhase::IdlePrompt { .. } => {
                PtyActivityPhase::Busy {
                    busy_since: now,
                    last_activity_at: now,
                }
            }
        };
        self.transition_activity(next);
    }

    fn activity(&mut self, now: i64) -> TerminalActivity {
        if let PtyActivityPhase::Busy {
            last_activity_at, ..
        } = self.activity_phase
            && now.saturating_sub(last_activity_at) >= ACTIVITY_IDLE_MS
        {
            self.clear_activity();
        }
        let (busy_since, last_activity_at, idle_prompt_since, exited) = match self.activity_phase {
            PtyActivityPhase::Quiet => (None, None, None, false),
            PtyActivityPhase::Busy {
                busy_since,
                last_activity_at,
            } => (Some(busy_since), Some(last_activity_at), None, false),
            PtyActivityPhase::IdlePrompt { since } => (None, None, Some(since), false),
            PtyActivityPhase::Exited { .. } => (None, None, None, true),
        };
        TerminalActivity {
            version: self.activity_version,
            busy_since,
            last_activity_at,
            idle_prompt_since,
            signal: self.signal.map(|(at, state, _)| (at, state.name().into())),
            structured: self.signal.is_some_and(|(_, _, structured)| structured),
            exited,
        }
    }

    fn set_exited(&mut self, exit_code: Option<u32>) {
        self.transition_activity(PtyActivityPhase::Exited { exit_code });
    }

    fn update_output_activity(&mut self, bytes: &[u8]) {
        let now = crate::database::now();
        let tail = self.screen.visible_tail_text(ACTIVITY_TAIL_LINES);
        let lower = tail.trim().to_ascii_lowercase();
        let idle = text_looks_idle(&lower);
        // A repaint, spinner tick, or repeated progress value must not stamp
        // the same status again. Only the status transition has a timestamp.
        let previous = self
            .signal
            .map(|(_, state, structured)| (state, structured));
        let next = if let Some(state) = self.screen.take_status() {
            Some((state, true))
        } else if matches!(previous, Some((_, true))) {
            None
        } else {
            let near_cursor;
            let text = if lower.is_empty() {
                near_cursor = self
                    .screen
                    .cursor_tail_text(ACTIVITY_TAIL_LINES)
                    .to_ascii_lowercase();
                near_cursor.as_str()
            } else {
                &lower
            };
            screen_signal(text, previous.is_some()).map(|state| (state, false))
        };
        if let Some((state, structured)) = next
            && previous != next
        {
            self.signal = Some((now, state, structured));
            self.activity_version = self.activity_version.wrapping_add(1);
        }
        // Reclamation continues to require the existing on-screen prompt.
        // Neither a status escape nor silence is evidence of a safe prompt.
        if idle {
            self.mark_idle_prompt(now);
        } else if output_looks_idle(bytes) {
            self.clear_activity();
        } else {
            self.mark_activity(now);
        }
    }

    fn mark_idle_prompt(&mut self, now: i64) {
        let next = match self.activity_phase {
            PtyActivityPhase::Exited { .. } => return,
            PtyActivityPhase::IdlePrompt { since } => PtyActivityPhase::IdlePrompt { since },
            PtyActivityPhase::Quiet | PtyActivityPhase::Busy { .. } => {
                PtyActivityPhase::IdlePrompt { since: now }
            }
        };
        self.transition_activity(next);
    }

    fn clear_activity(&mut self) {
        if !self.is_exited() {
            self.transition_activity(PtyActivityPhase::Quiet);
        }
    }

    fn terminal_query_responses(&mut self, bytes: &[u8]) -> Vec<Vec<u8>> {
        #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
        enum QueryKind {
            CursorPosition { dec: bool },
            Da1,
            Da2,
            XtVersion,
            KittyKeyboard,
            DecRqm(u16),
            OscFg,
            OscBg,
            OscCursor,
        }

        let carry_len = self.query_carry.len();
        if carry_len == 0 && !bytes.contains(&0x1b) {
            self.screen.process(bytes);
            return Vec::new();
        }
        let mut carry = std::mem::take(&mut self.query_carry);
        let text = if carry_len == 0 {
            bytes
        } else {
            carry.extend_from_slice(bytes);
            &carry
        };
        let mut queries = Vec::new();
        // Match normalized numeric parameters, as xterm's public parser hooks
        // do (e.g. CSI 0006 n is still a cursor-position query).
        for start in 0..text.len().saturating_sub(2) {
            if text[start] != 0x1b || !matches!(text[start + 1], b'[' | b']') {
                continue;
            }
            let prefix = match (text[start + 1], text.get(start + 2)) {
                (b'[', Some(&b'?')) => Some(b'?'),
                (b'[', Some(&b'>')) => Some(b'>'),
                _ => None,
            };
            let digits_start = start + 2 + usize::from(prefix.is_some());
            let mut end = digits_start;
            while end < text.len() && text[end].is_ascii_digit() {
                end += 1;
            }
            let has_digits = end > digits_start;
            let parameter = text[digits_start..end]
                .iter()
                .try_fold(0_u32, |value, digit| {
                    value.checked_mul(10)?.checked_add(u32::from(digit - b'0'))
                });
            let kind = match (text[start + 1], prefix, parameter, text.get(end)) {
                (b'[', None, Some(6), Some(b'n')) => {
                    Some((end + 1, QueryKind::CursorPosition { dec: false }))
                }
                (b'[', Some(b'?'), Some(6), Some(b'n')) => {
                    Some((end + 1, QueryKind::CursorPosition { dec: true }))
                }
                (b'[', None, Some(0), Some(b'c')) => Some((end + 1, QueryKind::Da1)),
                (b'[', Some(b'>'), Some(0), Some(b'c')) => Some((end + 1, QueryKind::Da2)),
                (b'[', Some(b'>'), Some(0), Some(b'q')) => Some((end + 1, QueryKind::XtVersion)),
                (b'[', Some(b'?'), Some(0), Some(b'u')) if !has_digits => {
                    Some((end + 1, QueryKind::KittyKeyboard))
                }
                (b'[', Some(b'?'), Some(mode), Some(b'$'))
                    if has_digits
                        && u16::try_from(mode).is_ok()
                        && text.get(end + 1) == Some(&b'p') =>
                {
                    Some((end + 2, QueryKind::DecRqm(mode as u16)))
                }
                (b']', None, Some(10..=12), Some(b';')) if text.get(end + 1) == Some(&b'?') => {
                    Some((
                        end + 2,
                        match parameter {
                            Some(10) => QueryKind::OscFg,
                            Some(11) => QueryKind::OscBg,
                            _ => QueryKind::OscCursor,
                        },
                    ))
                }
                _ => None,
            };
            if let Some((end, kind)) = kind.filter(|(end, _)| *end > carry_len) {
                queries.push((end, kind));
            }
        }
        queries.sort_unstable();
        let mut responses = Vec::new();
        let mut processed = carry_len;
        for (end, kind) in queries {
            let current_end = end.min(text.len());
            if current_end > processed {
                self.screen.process(&text[processed..current_end]);
                processed = current_end;
            }
            responses.push(match kind {
                QueryKind::CursorPosition { dec } => {
                    let (row, col) = self.screen.reported_cursor();
                    if dec {
                        format!("\x1b[?{row};{col}R").into_bytes()
                    } else {
                        format!("\x1b[{row};{col}R").into_bytes()
                    }
                }
                QueryKind::Da1 => b"\x1b[?6c".to_vec(),
                QueryKind::Da2 => b"\x1b[>1;10;0c".to_vec(),
                QueryKind::XtVersion => b"\x1bP>|ghostty 1.3.1\x1b\\".to_vec(),
                QueryKind::KittyKeyboard => {
                    format!("\x1b[?{}u", self.screen.kitty_keyboard_flags()).into_bytes()
                }
                QueryKind::DecRqm(mode) => {
                    let recognized = [
                        1, 6, 7, 9, 12, 25, 47, 1000, 1002, 1003, 1004, 1005, 1006, 1007, 1015,
                        1016, 1034, 1047, 1048, 1049, 2004, 2026, 2027, 2031, 2048,
                    ]
                    .contains(&mode);
                    let pm = if !recognized {
                        0
                    } else if self.screen.mode_enabled(mode) {
                        1
                    } else {
                        2
                    };
                    format!("\x1b[?{mode};{pm}$y").into_bytes()
                }
                QueryKind::OscFg => b"\x1b]10;rgb:c0c0/caca/f5f5\x1b\\".to_vec(),
                QueryKind::OscBg => b"\x1b]11;rgb:1a1a/1b1b/2626\x1b\\".to_vec(),
                QueryKind::OscCursor => b"\x1b]12;rgb:c0c0/caca/f5f5\x1b\\".to_vec(),
            });
        }
        if processed < text.len() {
            self.screen.process(&text[processed..]);
        }
        let tail = text
            .iter()
            .rposition(|byte| *byte == 0x1b)
            .filter(|start| text.len() - start <= 8192)
            .filter(|start| {
                let suffix = &text[*start + 1..];
                match suffix.first() {
                    Some(b'[') => {
                        let rest = suffix[1..]
                            .strip_prefix(b"?")
                            .or_else(|| suffix[1..].strip_prefix(b">"))
                            .unwrap_or(&suffix[1..]);
                        rest.strip_suffix(b"$")
                            .unwrap_or(rest)
                            .iter()
                            .all(u8::is_ascii_digit)
                    }
                    Some(b']') => suffix[1..]
                        .strip_suffix(b";")
                        .unwrap_or(&suffix[1..])
                        .iter()
                        .all(u8::is_ascii_digit),
                    None => true, // ESC at the end of a PTY read
                    _ => false,
                }
            })
            .unwrap_or(text.len());
        self.query_carry.extend_from_slice(&text[tail..]);
        responses
    }

    fn page(&self, after: i64) -> Result<TerminalPage> {
        if after < 0 {
            return Err(Error::Invalid("terminal cursor is ahead of output".into()));
        }
        let ring_floor = self.seq - self.events.len() as i64;
        let replay_floor = if self.replay_failed {
            ring_floor
        } else {
            self.replay.floor()
        };
        let (floor, events) =
            if after < self.base_seq || (!self.replay_failed && after < replay_floor) {
                (replay_floor, Vec::new())
            } else if after < ring_floor {
                if self.replay_failed {
                    return Err(Error::Feature(
                        "terminal_replay_unavailable".into(),
                        "Terminal replay journal is unavailable".into(),
                    ));
                }
                self.replay.page(after, self.seq)?
            } else {
                let mut events = Vec::new();
                let mut bytes = 0;
                for (event, size) in self
                    .events
                    .iter()
                    .skip((after - ring_floor) as usize)
                    .take(64)
                {
                    if !events.is_empty() && bytes + size > PAGE_BYTES {
                        break;
                    }
                    bytes += size;
                    events.push(event.clone());
                }
                (replay_floor, events)
            };
        if after >= floor && after < self.seq && events.is_empty() {
            return Err(Error::Feature(
                "terminal_replay_unavailable".into(),
                "Terminal replay journal is unavailable".into(),
            ));
        }
        Ok(TerminalPage {
            instance_start_seq: Some(self.base_seq),
            initial_size: self.initial_size,
            base_seq: after,
            next_seq: after + events.len() as i64,
            latest_seq: self.seq,
            floor_seq: floor,
            resync_required: after < floor || after > self.seq,
            events,
            exited: self.is_exited(),
            exit_code: self.exit_code(),
        })
    }
}

#[cfg(test)]
mod instance_tests {
    use super::*;

    #[test]
    fn new_instances_preserve_sequence_order_and_reject_old_cursors() {
        let mut output = Output::new_at(TerminalSize { cols: 80, rows: 24 }, 500).unwrap();
        output.write(b"new instance\r\n");
        let old = output.page(499).unwrap();
        assert!(old.resync_required);
        assert!(old.events.is_empty());
        assert_eq!(old.floor_seq, 500);
        for _ in 0..RETAINED_EVENTS + 5 {
            output.write(b"line\r\n");
        }
        let replay = output.page(500).unwrap();
        assert!(!replay.resync_required);
        assert_eq!(replay.floor_seq, 500);
        assert!(!replay.events.is_empty());
    }
}

#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct TerminalActivity {
    version: u64,
    pub busy_since: Option<i64>,
    pub last_activity_at: Option<i64>,
    /// Set only when the rendered screen contains a recognized Agent prompt.
    /// A generic lack of output is deliberately not considered reclaimable.
    #[serde(default)]
    pub idle_prompt_since: Option<i64>,
    /// Omitted by PTY hosts predating terminal agent status support.
    #[serde(default)]
    pub signal: Option<(i64, String)>,
    #[serde(default)]
    pub structured: bool,
    pub exited: bool,
}

fn screen_signal(lower: &str, previously_active: bool) -> Option<AgentState> {
    for line in lower.lines().rev().map(str::trim) {
        if line.starts_with("would you like to run the following command?")
            || line.starts_with("do you want to proceed?")
            || line.starts_with("do you want to allow ")
            || line.contains("waiting for approval")
            || line.contains("waiting for your input")
            || line.starts_with("是否允许")
            || line.contains("等待你的确认")
        {
            return Some(AgentState::Waiting);
        }
        if line.contains("esc to interrupt") || line.contains("esc to cancel") {
            return Some(AgentState::Working);
        }
    }
    (previously_active && text_looks_idle(lower)).then_some(AgentState::Finished)
}

fn text_looks_idle(lower: &str) -> bool {
    if lower.contains("esc to interrupt")
        || lower.contains("ctrl-c to quit")
        || lower.contains("background terminal running")
    {
        return false;
    }
    lower.contains("ask codex to do anything")
        || lower.contains("new task? /clear")
        || lower
            .lines()
            .any(|line| matches!(line.trim(), "\u{276f}" | "\u{203a}"))
}

fn output_looks_idle(bytes: &[u8]) -> bool {
    let text = String::from_utf8_lossy(bytes);
    text_looks_idle(&text.trim().to_ascii_lowercase())
}

enum Control {
    Input(Vec<u8>, oneshot::Sender<Result<()>>),
    Resize(SizeRequest, oneshot::Sender<Result<()>>),
}

enum SizeRequest {
    Mac(TerminalSize),
    Legacy(TerminalSize),
    Take(String, Option<TerminalSize>),
    Fit(String, TerminalSize),
    Renew(String),
    Release(String),
    Reclaim,
}

struct Inner {
    epoch: String,
    sender: mpsc::Sender<Control>,
    output: Arc<Mutex<Output>>,
    notifier: watch::Sender<u64>,
    changed: watch::Receiver<u64>,
    stop: Arc<AtomicBool>,
    wake: native::Wake,
    controller: Mutex<Option<String>>,
    phone_sizing: Arc<AtomicBool>,
    controller_changed: watch::Sender<u64>,
    stream_slots: Arc<tokio::sync::Semaphore>,
}

impl Inner {
    fn wake(&self) {
        self.wake.signal();
    }
}

impl Drop for Inner {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        self.wake();
    }
}

#[derive(Clone)]
pub struct Terminal(Arc<Inner>);

impl Terminal {
    pub fn epoch(&self) -> &str {
        &self.0.epoch
    }
    pub fn controller(&self) -> Result<Option<String>> {
        Ok(self.0.controller.lock().map_err(|_| Error::Closed)?.clone())
    }
    pub fn acquire_controller(&self, client: &str, takeover: bool) -> Result<bool> {
        let mut c = self.0.controller.lock().map_err(|_| Error::Closed)?;
        if c.is_none() || c.as_deref() == Some(client) || takeover {
            if c.as_deref() != Some(client) {
                *c = Some(client.into());
                self.0
                    .controller_changed
                    .send_modify(|value| *value = value.wrapping_add(1));
            }
            Ok(true)
        } else {
            Ok(false)
        }
    }
    pub fn release_controller(&self, client: &str) -> Result<bool> {
        let mut c = self.0.controller.lock().map_err(|_| Error::Closed)?;
        if c.as_deref() == Some(client) {
            *c = None;
            self.0
                .controller_changed
                .send_modify(|value| *value = value.wrapping_add(1));
            Ok(true)
        } else {
            Ok(false)
        }
    }
    pub fn legacy_control_allowed(&self) -> Result<bool> {
        Ok(self
            .0
            .controller
            .lock()
            .map_err(|_| Error::Closed)?
            .is_none())
    }
    pub(crate) fn controller_changes(&self) -> watch::Receiver<u64> {
        self.0.controller_changed.subscribe()
    }
    #[cfg(all(test, unix))]
    pub(crate) fn inject_output_for_test(&self, bytes: &[u8]) {
        if let Ok(mut output) = self.0.output.lock() {
            let _ = output.write(bytes);
        }
        self.0.notifier.send_modify(|v| *v = v.wrapping_add(1));
    }
    pub(crate) fn stream_permit(&self) -> Result<tokio::sync::OwnedSemaphorePermit> {
        self.0
            .stream_slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| Error::Busy)
    }
    /// Hold every viewer slot while the host is shutting down. Upgraded
    /// websocket tasks are detached from Axum's graceful-shutdown tracking;
    /// this keeps their stream sessions alive long enough to send final output
    /// and Exit before the PTY owner is stopped.
    pub(crate) async fn drain_streams(
        &self,
        timeout: Duration,
    ) -> Option<tokio::sync::OwnedSemaphorePermit> {
        tokio::time::timeout(
            timeout,
            self.0
                .stream_slots
                .clone()
                .acquire_many_owned(STREAM_VIEWER_SLOTS),
        )
        .await
        .ok()?
        .ok()
    }
    pub(crate) async fn wait_output(&self, after: i64) {
        let mut changed = self.0.changed.clone();
        loop {
            changed.borrow_and_update();
            if self
                .0
                .output
                .lock()
                .is_ok_and(|output| output.seq != after || output.is_exited())
            {
                return;
            }
            if changed.changed().await.is_err() {
                return;
            }
        }
    }

    pub(crate) fn checkpoint(&self, after: Option<i64>) -> Result<Option<Archive>> {
        let mut output = self.0.output.lock().map_err(|_| Error::Closed)?;
        if after.is_none() && !output.is_exited() {
            return Err(Error::Conflict);
        }
        if after == Some(output.seq) {
            return Ok(None);
        }
        if let Some(after) = after {
            let start = if output.replay_failed {
                after
            } else {
                after.max(output.replay.floor())
            };
            let page = output.page(start)?;
            let should_snapshot = page.next_seq == page.latest_seq
                && (output.is_exited()
                    || !matches!(output.activity_phase, PtyActivityPhase::Busy { .. })
                    || page.latest_seq.saturating_sub(output.last_snapshot_seq)
                        >= store::LIVE_TERMINAL_OUTPUT_CAP
                    || output
                        .last_snapshot_at
                        .is_none_or(|last| last.elapsed() >= LIVE_SNAPSHOT_INTERVAL));
            let snapshot = if should_snapshot {
                let snap = output.screen.snapshot(page.latest_seq).ok();
                if snap.is_some() {
                    output.last_snapshot_at = Some(std::time::Instant::now());
                    output.last_snapshot_seq = page.latest_seq;
                }
                snap
            } else {
                None
            };
            return Ok(Some(Archive {
                snapshot,
                floor: page.floor_seq,
                start: page.base_seq,
                seq: page.next_seq,
                latest_seq: page.latest_seq,
                events: page.events,
                exit_code: output.exit_code(),
            }));
        }
        let floor = output.seq - output.events.len() as i64;
        let start = after.unwrap_or(floor).max(floor).min(output.seq);
        Ok(Some(Archive {
            snapshot: output.screen.snapshot(output.seq).ok(),
            floor,
            start,
            seq: output.seq,
            latest_seq: output.seq,
            events: output
                .events
                .iter()
                .skip((start - floor) as usize)
                .map(|(event, _)| event.clone())
                .collect(),
            exit_code: output.exit_code(),
        }))
    }
    pub fn snapshot(&self) -> Result<Option<TerminalSnapshot>> {
        let output = self.0.output.lock().map_err(|_| Error::Closed)?;
        Ok(output.screen.snapshot(output.seq).ok())
    }
    pub fn size(&self) -> Result<TerminalSize> {
        let output = self.0.output.lock().map_err(|_| Error::Closed)?;
        Ok(output.screen.size())
    }

    pub(crate) fn activity(&self) -> Result<TerminalActivity> {
        Ok(self
            .0
            .output
            .lock()
            .map_err(|_| Error::Closed)?
            .activity(crate::database::now()))
    }

    /// Stops an Agent PTY only if it is still sitting at a recognized idle
    /// prompt. Silent commands never acquire this marker.
    pub(crate) fn reclaim_if_idle_prompt(&self, before: i64) -> Result<bool> {
        let reclaim = self
            .0
            .output
            .lock()
            .map_err(|_| Error::Closed)?
            .activity(crate::database::now())
            .idle_prompt_since
            .is_some_and(|since| since < before);
        if reclaim {
            self.stop();
        }
        Ok(reclaim)
    }

    pub(crate) async fn wait_activity(&self, version: u64, timeout: Duration) {
        let mut changed = self.0.changed.clone();
        loop {
            changed.borrow_and_update();
            if self
                .0
                .output
                .lock()
                .is_ok_and(|output| output.activity_version != version || output.is_exited())
            {
                return;
            }
            match tokio::time::timeout(timeout, changed.changed()).await {
                Ok(Ok(())) => {}
                _ => return,
            }
        }
    }

    pub async fn read(&self, query: TerminalQuery) -> Result<TerminalPage> {
        let after = query.after_seq.unwrap_or(0);
        let wait = query.wait_ms.unwrap_or(0);
        if wait > 5000 {
            return Err(Error::Invalid("terminal wait exceeds limit".into()));
        }
        let mut changed = self.0.changed.clone();
        let deadline = tokio::time::Instant::now() + Duration::from_millis(wait.into());
        loop {
            changed.borrow_and_update();
            let page = self
                .0
                .output
                .lock()
                .map_err(|_| Error::Closed)?
                .page(after)?;
            if page.next_seq != after || page.resync_required || page.exited || wait == 0 {
                return Ok(page);
            }
            // Activity notifications are not output. Keep the same deadline
            // rather than returning an empty page or extending the long poll.
            match tokio::time::timeout_at(deadline, changed.changed()).await {
                Ok(Ok(())) => {}
                _ => return self.0.output.lock().map_err(|_| Error::Closed)?.page(after),
            }
        }
    }

    pub async fn input(&self, input: TerminalInput) -> Result<()> {
        self.input_authorized(input, None, false).await
    }
    pub async fn system_input(&self, input: TerminalInput) -> Result<()> {
        self.input_authorized(input, None, true).await
    }
    pub async fn input_as(&self, client: &str, input: TerminalInput) -> Result<()> {
        self.input_authorized(input, Some(client), false).await
    }
    async fn input_authorized(
        &self,
        input: TerminalInput,
        client: Option<&str>,
        bypass_controller: bool,
    ) -> Result<()> {
        if input.data_b64.len() > INPUT_BYTES.div_ceil(3) * 4 {
            return Err(Error::Invalid("terminal input exceeds limit".into()));
        }
        let bytes = STANDARD
            .decode(input.data_b64)
            .map_err(|_| Error::Invalid("invalid terminal input".into()))?;
        if bytes.is_empty() || bytes.len() > INPUT_BYTES {
            return Err(Error::Invalid("invalid terminal input length".into()));
        }
        let submitted = bytes
            .iter()
            .any(|b| matches!(b, b'\r' | b'\n' | 3))
            .then(crate::database::now);
        let result = self
            .control(
                |reply| Control::Input(bytes, reply),
                None,
                client,
                bypass_controller,
            )
            .await;
        if result.is_ok() {
            if let Ok(mut output) = self.0.output.lock() {
                // Clear the previous turn only on successful submission. A
                // prompt or OSC that raced the PTY write belongs to this turn.
                if let Some(start) = submitted
                    && output.signal.is_some_and(|(at, _, _)| at < start)
                {
                    output.signal = None;
                    output.activity_version = output.activity_version.wrapping_add(1);
                }
                output.mark_activity(crate::database::now());
            }
            self.0.notifier.send_modify(|v| *v = v.wrapping_add(1));
        }
        result
    }

    pub async fn resize(&self, size: TerminalSize) -> Result<()> {
        self.resize_authorized(size, None).await
    }
    pub async fn resize_as(&self, client: &str, size: TerminalSize) -> Result<()> {
        self.resize_authorized(size, Some(client)).await
    }
    async fn resize_authorized(&self, size: TerminalSize, client: Option<&str>) -> Result<()> {
        let size = validate_size(size)?;
        let request = if client.is_some() {
            SizeRequest::Mac(size)
        } else {
            SizeRequest::Legacy(size)
        };
        self.request_size(request, client, false).await
    }

    pub(crate) fn phone_sizing(&self) -> bool {
        self.0.phone_sizing.load(Ordering::Acquire)
    }

    async fn reclaim_size_as(&self, client: &str) -> Result<()> {
        self.request_size(SizeRequest::Reclaim, Some(client), false)
            .await
    }

    pub(crate) async fn phone_size(
        &self,
        owner: &str,
        action: &str,
        size: Option<TerminalSize>,
    ) -> Result<()> {
        if owner.is_empty() || owner.len() > 256 {
            return Err(Error::Invalid("invalid phone size owner".into()));
        }
        let request = match (action, size.map(validate_size).transpose()?) {
            ("take", size) => SizeRequest::Take(owner.into(), size),
            ("fit", Some(size)) => SizeRequest::Fit(owner.into(), size),
            ("renew", None) => SizeRequest::Renew(owner.into()),
            ("release", None) => SizeRequest::Release(owner.into()),
            _ => return Err(Error::Invalid("invalid phone size request".into())),
        };
        // Sizing is independent of the local keyboard controller. The PTY
        // worker checks the phone owner in order with every resize.
        self.request_size(request, None, true).await
    }

    async fn request_size(
        &self,
        request: SizeRequest,
        client: Option<&str>,
        from_phone: bool,
    ) -> Result<()> {
        self.control(
            |reply| Control::Resize(request, reply),
            Some(Duration::from_secs(1)),
            client,
            from_phone,
        )
        .await
    }

    async fn control(
        &self,
        build: impl FnOnce(oneshot::Sender<Result<()>>) -> Control,
        timeout: Option<Duration>,
        client: Option<&str>,
        bypass_controller: bool,
    ) -> Result<()> {
        if self.0.stop.load(Ordering::Acquire) {
            return Err(Error::Closed);
        }
        let (reply, receiver) = oneshot::channel();
        {
            // Ownership check and queue admission share the same lock with
            // takeover. Commands accepted before takeover may finish; stale
            // commands arriving afterwards never enter the PTY queue.
            let owner = self.0.controller.lock().map_err(|_| Error::Closed)?;
            if !bypass_controller && owner.as_deref() != client {
                return Err(Error::Conflict);
            }
            self.0.sender.try_send(build(reply)).map_err(|e| match e {
                mpsc::error::TrySendError::Full(_) => Error::Busy,
                mpsc::error::TrySendError::Closed(_) => Error::Closed,
            })?;
        }
        self.0.wake();
        if let Some(timeout) = timeout {
            tokio::time::timeout(timeout, receiver)
                .await
                .map_err(|_| Error::Timeout)?
                .map_err(|_| Error::Closed)??;
        } else {
            receiver.await.map_err(|_| Error::Closed)??;
        }
        Ok(())
    }

    pub fn stop(&self) {
        self.0.stop.store(true, Ordering::Release);
        self.0.wake();
    }

    pub async fn wait_exited(&self) {
        let mut changed = self.0.changed.clone();
        loop {
            changed.borrow_and_update();
            if self.0.output.lock().is_ok_and(|output| output.is_exited()) {
                return;
            }
            if changed.changed().await.is_err() {
                return;
            }
        }
    }
}

mod native;

#[cfg(unix)]
pub mod guard;

pub use native::spawn;

pub mod runtime;
mod store;
pub mod stream;
pub(crate) mod stream_session;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unicode_and_links_survive_event_and_byte_retention() {
        let size = TerminalSize { cols: 80, rows: 24 };
        let mut output = Output::new(size).unwrap();
        output
            .write("e\u{0301} 👩‍💻 ❤️ \x1b]8;;https://example.com\x07linked\x1b]8;;\x07".as_bytes());
        for _ in 0..RETAINED_EVENTS + 1 {
            output.write(b"\0");
        }
        assert!(!output.page(0).unwrap().resync_required);
        for _ in 0..32 {
            output.write(&vec![0; 65536]);
        }
        assert!(output.bytes <= RETAINED_BYTES);
        let snapshot = output.screen.snapshot(output.seq).unwrap();
        let mut restored = screen::Screen::new(size);
        restored.process(&STANDARD.decode(snapshot.data_b64).unwrap());
        let suffix = "\r\ncontinued e\u{0301}\x1b[6n".as_bytes();
        output.write(suffix);
        restored.process(suffix);
        assert_eq!(restored.cursor_position(), output.screen.cursor_position());
        assert_eq!(
            restored.visible_tail_text(24),
            output.screen.visible_tail_text(24)
        );
        assert!(restored.snapshot(output.seq).is_ok());
    }

    #[test]
    fn split_osc_signals_wake_activity_without_changing_reclamation() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 8 }).unwrap();
        output.write("❯".as_bytes());
        let idle = output.activity(crate::database::now());
        assert!(idle.idle_prompt_since.is_some());
        assert!(idle.signal.is_none());
        let mut version = idle.version;
        for (marker, state) in [
            ("133;C", "working"),
            ("133;D;0", "finished"),
            ("9;4;1;20", "working"),
            ("9;4;4;60", "waiting"),
            ("9;4;0", "finished"),
            ("7501;state=working:app=codex", "working"),
            ("7501;app=codex:state=blocked:kind=permission", "waiting"),
            ("7501;state=idle", "finished"),
            ("2;⠋ Session", "working"),
            ("0;Claude Code: waiting for approval", "waiting"),
            ("2;✳ Session", "finished"),
        ] {
            for byte in format!("\x1b]{marker}\x1b\\").as_bytes() {
                output.write(&[*byte]);
            }
            let activity = output.activity(crate::database::now());
            assert_eq!(activity.idle_prompt_since, idle.idle_prompt_since);
            assert!(activity.structured, "{marker}");
            assert_eq!(activity.signal.unwrap().1, state, "{marker}");
            assert!(activity.version > version);
            version = activity.version;
        }
        output.write(b"\x1b]7501;state=working\x07\x1b]7501;state=done\x07");
        let previous = output.activity(crate::database::now());
        output.write(b"\x1b]7501;state=done\x07");
        assert_eq!(
            output.activity(crate::database::now()).signal,
            previous.signal
        );
        let checkpoint = STANDARD
            .decode(output.screen.snapshot(output.seq).unwrap().data_b64)
            .unwrap();
        assert!(!String::from_utf8_lossy(&checkpoint).contains("7501;"));
    }

    #[test]
    fn ordinary_titles_startup_prompts_and_cancelled_markers_are_not_completions() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        output.write(b"Welcome to zsh\r\n\x1b]2;finished notes\x07\x1b]133;D;0\x07\x1b]133;A\x07");
        output.write(b"\x1b]9;4;0;0\x07\x1b]7501;state=idle\x07\x1b]7501;state=working\x18");
        output.write("❯ ".as_bytes());
        assert!(output.activity(crate::database::now()).signal.is_none());
        output.write(b"\x1b]7501;state=blocked");
        assert!(output.activity(crate::database::now()).signal.is_none());
        output.write(b"\x07");
        assert_eq!(
            output.activity(crate::database::now()).signal.unwrap().1,
            "waiting"
        );
    }

    #[test]
    fn screen_signals_yield_to_completed_osc_and_legacy_activity_deserializes() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        for (line, state) in [
            ("Working 3s (esc to interrupt)", "working"),
            ("Would you like to run the following command?", "waiting"),
            ("›", "finished"),
        ] {
            output.write(format!("\r\x1b[2K{line}").as_bytes());
            let activity = output.activity(crate::database::now());
            assert!(!activity.structured);
            assert_eq!(activity.signal.unwrap().1, state);
        }
        output.write(b"\x1b]7501;state=blocked\x07");
        output.write(b"\r\x1b[2KWorking (esc to interrupt)");
        let activity = output.activity(crate::database::now());
        assert!(activity.structured);
        assert_eq!(activity.signal.unwrap().1, "waiting");
        let legacy: TerminalActivity =
            serde_json::from_str(r#"{"version":3,"exited":false}"#).unwrap();
        assert!(legacy.signal.is_none());
        assert!(!legacy.structured);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn fake_cli_status_updates_are_invisible_and_wake_the_activity_watcher() {
        let mut cli = portable_pty::CommandBuilder::new("/bin/sh");
        cli.args([
            "-c",
            r#"
            stty -echo
            printf 'VISIBLE\033]7501;state=working\007'
            read line
            printf '\033]7501;state=blocked:kind=permission\007'
            read line
            printf '\033]7501;state=done\007'
            read line
        "#,
        ]);
        let terminal = spawn(cli, TerminalSize { cols: 80, rows: 24 }).unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            for expected in ["working", "waiting", "finished"] {
                loop {
                    let activity = terminal.activity().unwrap();
                    assert!(!activity.exited);
                    if activity
                        .signal
                        .as_ref()
                        .is_some_and(|(_, state)| state == expected)
                    {
                        assert!(activity.structured);
                        break;
                    }
                    terminal
                        .wait_activity(activity.version, Duration::from_secs(10))
                        .await;
                }
                let snapshot = terminal.snapshot().unwrap().unwrap();
                let bytes = STANDARD.decode(snapshot.data_b64).unwrap();
                assert!(!String::from_utf8_lossy(&bytes).contains("7501;"));
                let mut restored = screen::Screen::new(snapshot.size);
                restored.process(&bytes);
                assert_eq!(restored.visible_tail_text(24).trim(), "VISIBLE");
                if expected != "finished" {
                    terminal
                        .input(TerminalInput {
                            data_b64: STANDARD.encode(b"\r"),
                        })
                        .await
                        .unwrap();
                }
            }
        })
        .await
        .expect("terminal activity did not wake on an OSC transition");
        terminal.stop();
    }

    #[test]
    fn output_activity_clears_when_prompt_returns() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        output.write(&b"\r\n".repeat(24));
        output.write(b"running");
        assert!(output.activity(crate::database::now()).busy_since.is_some());
        output.write("\r\n\u{276f}\r\n".as_bytes());
        let idle = output.activity(crate::database::now());
        assert_eq!(idle.busy_since, None);
        assert!(idle.idle_prompt_since.is_some());
        output.mark_activity(crate::database::now());
        assert_eq!(
            output.activity(crate::database::now()).idle_prompt_since,
            None
        );
    }

    #[test]
    fn dsr_response_uses_cursor_at_query_position() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        let responses = output.write(b"abc\x1b[6nxyz");
        assert_eq!(responses, vec![b"\x1b[1;4R".to_vec()]);
    }

    #[test]
    fn reports_actual_cursor_wrap_origin_and_visibility_across_split_queries() {
        let mut output = Output::new(TerminalSize { cols: 12, rows: 8 }).unwrap();
        let script = concat!(
            "\x1b[?7$p\x1b[?25$p\x1b[?1$p",
            "123456789012\x1b[6n",
            "\x1b[?1h\x1b[?7l\x1b[?25l\x1b[?1$p\x1b[?7$p\x1b[?25$p",
            "\x1b[3;6r\x1b[?6h\x1b[?6$p\x1b[2;4H\x1b[6n\x1b[?6n",
            "\x1b[?6l\x1b[?6$p"
        );
        let replies = script
            .as_bytes()
            .iter()
            .flat_map(|b| output.write(&[*b]))
            .collect::<Vec<_>>();
        assert_eq!(
            replies.concat(),
            concat!(
                "\x1b[?7;1$y\x1b[?25;1$y\x1b[?1;2$y",
                "\x1b[1;12R",
                "\x1b[?1;1$y\x1b[?7;2$y\x1b[?25;2$y",
                "\x1b[?6;1$y\x1b[2;4R\x1b[?2;4R\x1b[?6;2$y"
            )
            .as_bytes()
        );
    }

    #[test]
    fn unsupported_checkpoint_state_preserves_output_and_cursor_replies() {
        let mut output = Output::new(TerminalSize { cols: 24, rows: 8 }).unwrap();
        let replies = output.write(
            b"\x1b]4;1;rgb:ff/00/00\x07\x1b]8;;https://example.com\x07ABC\x1b]8;;\x07Z\x1b[6n",
        );
        assert_eq!(replies, vec![b"\x1b[1;5R".to_vec()]);
        assert!(output.screen.visible_tail_text(8).contains("ABCZ"));
        assert!(output.screen.snapshot(output.seq).is_err());
    }

    #[test]
    fn journal_replays_beyond_memory_retention_after_snapshot_failure() {
        let mut output = Output::new(TerminalSize { cols: 24, rows: 8 }).unwrap();
        output.write(b"\x1b]4;1;rgb:ff/00/00\x07base");
        for _ in 0..(RETAINED_EVENTS + 64) {
            output.write(b"x");
        }
        for _ in 0..1_100 {
            output.write(&vec![0; 1_024]);
        }
        output.push(
            TerminalEvent::Resize {
                size: TerminalSize { cols: 16, rows: 4 },
            },
            0,
        );
        let latest = output.seq;
        let mut cursor = 0;
        let mut count = 0;
        let mut restored = screen::Screen::new(output.initial_size);
        while cursor < latest {
            let page = output.page(cursor).unwrap();
            assert!(!page.resync_required);
            assert!(page.events.len() <= 64);
            assert!(page.next_seq > cursor);
            count += page.events.len();
            for event in page.events.iter().cloned() {
                match event {
                    TerminalEvent::Output { data_b64 } => {
                        restored.process(&STANDARD.decode(data_b64).unwrap());
                    }
                    TerminalEvent::Resize { size } => restored.resize(size),
                }
            }
            cursor = page.next_seq;
        }
        assert_eq!(cursor, latest);
        assert_eq!(count, latest as usize);
        assert_eq!(output.initial_size, TerminalSize { cols: 24, rows: 8 });
        assert_eq!(restored.cursor_position(), output.screen.cursor_position());
        assert_eq!(
            restored.visible_tail_text(8),
            output.screen.visible_tail_text(8)
        );
    }

    #[test]
    fn failed_journal_keeps_ring_reads_but_rejects_old_cursors() {
        let mut output = Output::new(TerminalSize { cols: 24, rows: 8 }).unwrap();
        output.replay_failed = true;
        for _ in 0..RETAINED_EVENTS + 1 {
            output.write(b"x");
        }
        assert!(!output.page(output.seq - 1).unwrap().resync_required);
        assert!(matches!(
            output.page(0),
            Err(Error::Feature(code, _)) if code == "terminal_replay_unavailable"
        ));
    }

    #[test]
    fn split_terminal_query_is_answered_once() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        assert!(output.write(b"abc\x1b[").is_empty());
        assert_eq!(output.write(b"6n"), vec![b"\x1b[1;4R".to_vec()]);
    }

    #[test]
    fn numeric_query_parameters_match_renderer_normalization_across_chunks() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        let mut responses = Vec::new();
        for byte in b"abc\x1b[00000000000000000006nxyz\x1b[0000000000000000c\x1b]000000000010;?\x07"
        {
            responses.extend(output.write(&[*byte]));
        }
        assert_eq!(
            responses,
            vec![
                b"\x1b[1;4R".to_vec(),
                b"\x1b[?6c".to_vec(),
                b"\x1b]10;rgb:c0c0/caca/f5f5\x1b\\".to_vec()
            ]
        );
    }

    #[test]
    fn normalized_numeric_terminal_queries_are_answered() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        assert_eq!(output.write(b"x\x1b[06n"), vec![b"\x1b[1;2R".to_vec()]);
        assert_eq!(output.write(b"\x1b[00c"), vec![b"\x1b[?6c".to_vec()]);
    }

    #[test]
    fn tui_extended_queries_are_answered_across_chunks() {
        let mut output = Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap();
        let stream = b"\x1b[?2027h\x1b[>q\x1b[>0c\x1b[?2026$p\x1b[?2027$p\x1b[>7u\x1b[?u\x1b[?6n";
        let mut responses = Vec::new();
        for byte in stream {
            responses.extend(output.write(&[*byte]));
        }
        assert_eq!(
            responses,
            vec![
                b"\x1bP>|ghostty 1.3.1\x1b\\".to_vec(),
                b"\x1b[>1;10;0c".to_vec(),
                b"\x1b[?2026;2$y".to_vec(),
                b"\x1b[?2027;1$y".to_vec(),
                b"\x1b[?7u".to_vec(),
                b"\x1b[?1;1R".to_vec(),
            ]
        );
    }

    #[test]
    fn bounded_replay_advances_floor_and_marks_pruned_cursors_for_resync() {
        let mut output = Output::new_at(TerminalSize { cols: 80, rows: 24 }, 100).unwrap();
        for _ in 0..(replay::MAX_REPLAY_EVENTS + 600) {
            output.write(b"chunk\r\n");
        }
        let stale = output.page(100).unwrap();
        assert!(stale.resync_required);
        assert!(stale.events.is_empty());
        assert!(stale.floor_seq > 100);
        let resumed = output.page(stale.floor_seq).unwrap();
        assert!(!resumed.resync_required);
        assert_eq!(resumed.floor_seq, stale.floor_seq);
        assert!(!resumed.events.is_empty());
    }
}

pub mod host;

mod handle;
