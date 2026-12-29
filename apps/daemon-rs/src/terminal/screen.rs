use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::Arc;

use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

use super::*;

const MAX_CELLS: usize = 2_048_000;
// Reserve a fixed history budget for the largest supported viewport:
// 500 cols * (2 * 300 rows + 3400 history lines) = 2,000,000 cells.
// This avoids the old width-dependent 10,000-line budget disabling snapshots
// around 204 columns while keeping the screen within MAX_CELLS.
const MAX_SCROLLBACK_LINES: usize = 3_400;
const MAX_PENDING: usize = 8192;
const MAX_SNAPSHOT: usize = 1024 * 1024;
const MAX_GLYPHS: usize = 32_768;
const MAX_GLYPH_BYTES: usize = 4 * 1024 * 1024;
const NARROW_PROXY: u32 = 0xf0000;
const WIDE_PROXY: u32 = 0x20000;
const PROXY_COUNT: u32 = 0xfffe;

#[derive(Clone, PartialEq, Eq, Hash)]
struct Glyph {
    text: Arc<str>,
    link: Option<Arc<str>>,
}

impl Glyph {
    fn bytes(&self) -> usize {
        self.text.len() + self.link.as_ref().map_or(0, |link| link.len())
    }
}

fn is_proxy(ch: char) -> bool {
    let value = u32::from(ch);
    (NARROW_PROXY..NARROW_PROXY + PROXY_COUNT).contains(&value)
        || (WIDE_PROXY..WIDE_PROXY + PROXY_COUNT).contains(&value)
}

fn is_stateless_osc_prefix(sequence: &str) -> bool {
    let Some(rest) = sequence.strip_prefix("\x1b]") else {
        return false;
    };
    let Some((code, _)) = rest.split_once(';') else {
        return false;
    };
    matches!(
        code,
        "0" | "1" | "2" | "7" | "9" | "22" | "52" | "99" | "133" | "633" | "777" | "7501"
    )
}

pub fn width_tables() -> String {
    [0, 2].map(|width| {
        let mut ranges = Vec::<(u32, u32)>::new();
        for value in 0..=0x10ffff {
            if char::from_u32(value).is_some_and(|ch| ch.width().unwrap_or(0) == width) {
                if let Some(last) = ranges.last_mut().filter(|last| last.1 + 1 == value) { last.1 = value; }
                else { ranges.push((value, value)); }
            }
        }
        format!("export const TERMINAL_WIDTH_{width}: readonly (readonly [number, number])[] = {};\n", serde_json::to_string(&ranges).expect("Unicode ranges"))
    }).concat()
}

#[derive(Default, PartialEq)]
enum Escape {
    #[default]
    Ground,
    Start,
    Intermediate,
    Csi,
    String,
}

/// Activity is transient. Observe complete OSCs in parser order and keep
/// the last transition from this read out of the screen checkpoint.
#[derive(Default)]
struct OscStatus {
    pending: Option<AgentState>,
    command: bool,
    progress: bool,
    agent: bool,
    title: bool,
}

impl OscStatus {
    fn observe(&mut self, body: &str) {
        use AgentState::*;
        let Some((code, value)) = body.split_once(';') else {
            return;
        };
        if !matches!(code, "0" | "2" | "9" | "133" | "633" | "7501")
            || value.chars().any(char::is_control)
        {
            return;
        }
        let state = match code {
            "133" | "633" => match value.split(';').next() {
                Some("C") => {
                    self.command = true;
                    Working
                }
                Some("D") if self.command => {
                    self.command = false;
                    Finished
                }
                _ => return,
            },
            "9" => match value.strip_prefix("4;").and_then(|s| s.split(';').next()) {
                Some("1" | "3") => {
                    self.progress = true;
                    Working
                }
                Some("4") => {
                    self.progress = true;
                    Waiting
                }
                Some("0" | "2") if self.progress => {
                    self.progress = false;
                    Finished
                }
                _ => return,
            },
            "7501" if !value.starts_with('?') => {
                let state = value
                    .split(':')
                    .find_map(|part| part.strip_prefix("state="));
                let status = match state {
                    Some("working") => Working,
                    Some("waiting" | "blocked") => Waiting,
                    Some("done" | "error") => Finished,
                    Some("idle") if self.agent => Finished,
                    _ => return,
                };
                self.agent = status != Finished;
                status
            }
            "0" | "2" => {
                let Some(status) = self.title_status(value.trim()) else {
                    return;
                };
                self.title = status != Finished;
                status
            }
            _ => return,
        };
        self.pending = Some(state);
    }

    fn title_status(&self, value: &str) -> Option<AgentState> {
        use AgentState::*;
        let first = value.chars().next()?;
        match first {
            '\u{2801}'..='\u{28ff}' | '◐' | '◑' | '◒' | '◓' | '◴' | '◵' | '◶' | '◷' =>
            {
                return Some(Working);
            }
            '✳' | '✓' | '✔' if self.title => return Some(Finished),
            _ => {}
        }
        // Do not interpret a window title such as "finished notes" or a
        // directory called "working" as an agent's status.
        let lower = value.to_ascii_lowercase();
        let mut parts = lower.split(['|', ':', '—', '-']).map(str::trim);
        if !parts.clone().any(|name| {
            matches!(
                name,
                "codex" | "claude" | "claude code" | "agy" | "antigravity" | "pi"
            )
        }) {
            return None;
        }
        parts.find_map(|part| match part {
            "working" | "thinking" | "running" | "工作中" => Some(Working),
            "waiting"
            | "waiting for input"
            | "needs input"
            | "waiting for approval"
            | "等待输入"
            | "等待确认" => Some(Waiting),
            "done" | "finished" | "completed" | "已完成" => Some(Finished),
            "idle" if self.title => Some(Finished),
            _ => None,
        })
    }
}

pub struct Screen {
    terminal: Option<avt::Vt>,
    size: TerminalSize,
    escape: Escape,
    pending: String,
    pending_overflow: bool,
    osc_clean_overflow: bool,
    prev_was_esc: bool,
    utf8: Vec<u8>,
    compatible: bool,
    modes: BTreeSet<u16>,
    alt_screen: bool,
    keypad: bool,
    modify_other_keys: Option<u8>,
    kitty_keyboard: [Vec<u16>; 2],
    osc: bool,
    cursor_style: String,
    title: Option<String>,
    status: OscStatus,
    cwd: Option<String>,
    glyphs: HashMap<char, Glyph>,
    proxies: HashMap<Glyph, char>,
    glyph_bytes: usize,
    next_proxy: [u32; 2],
    link: Option<Arc<str>>,
    join_width: usize,
    after_joiner: bool,
}

impl Screen {
    fn build_terminal(size: TerminalSize) -> Option<avt::Vt> {
        let cells = usize::from(size.cols) * usize::from(size.rows) * 2;
        (cells <= MAX_CELLS).then(|| {
            avt::Vt::builder()
                .size(size.cols.into(), size.rows.into())
                .scrollback_limit(MAX_SCROLLBACK_LINES)
                .build()
        })
    }

    pub fn new(size: TerminalSize) -> Self {
        Self {
            terminal: Self::build_terminal(size),
            size,
            escape: Escape::Ground,
            pending: String::new(),
            pending_overflow: false,
            osc_clean_overflow: false,
            prev_was_esc: false,
            utf8: Vec::new(),
            compatible: true,
            modes: BTreeSet::new(),
            alt_screen: false,
            keypad: false,
            modify_other_keys: None,
            kitty_keyboard: [Vec::new(), Vec::new()],
            osc: false,
            cursor_style: String::new(),
            title: None,
            status: OscStatus::default(),
            cwd: None,
            glyphs: HashMap::new(),
            proxies: HashMap::new(),
            glyph_bytes: 0,
            next_proxy: [0, 0],
            link: None,
            join_width: 0,
            after_joiner: false,
        }
    }

    pub const fn size(&self) -> TerminalSize {
        self.size
    }

    pub(crate) fn scrollback_len(&self) -> usize {
        self.terminal.as_ref().map_or(0, |t| {
            t.lines()
                .count()
                .saturating_sub(usize::from(self.size.rows))
        })
    }

    pub fn kitty_keyboard_flags(&self) -> u16 {
        self.kitty_keyboard[usize::from(self.alt_screen)]
            .last()
            .copied()
            .unwrap_or(0)
    }

    pub fn mode_enabled(&self, mode: u16) -> bool {
        match mode {
            1 => self
                .terminal
                .as_ref()
                .is_some_and(avt::Vt::cursor_key_app_mode),
            6 => self.terminal.as_ref().is_some_and(avt::Vt::origin_mode),
            7 => self.terminal.as_ref().is_some_and(avt::Vt::auto_wrap_mode),
            25 => self.terminal.as_ref().is_some_and(|vt| vt.cursor().visible),
            47 | 1047 | 1049 => self.alt_screen,
            _ => self.modes.contains(&mode),
        }
    }

    pub fn resize(&mut self, size: TerminalSize) {
        self.size = size;
        let too_large = usize::from(size.cols) * usize::from(size.rows) * 2 > MAX_CELLS;
        if too_large {
            self.terminal = None;
        } else if let Some(terminal) = &mut self.terminal {
            terminal.resize(size.cols.into(), size.rows.into());
        } else {
            // A previous oversized resize is reversible. Recreate the parser
            // when the viewport is small enough again so snapshots recover.
            self.terminal = Self::build_terminal(size);
        }
    }

    pub fn cursor_position(&self) -> (usize, usize) {
        self.terminal
            .as_ref()
            .map(|terminal| {
                let cursor = terminal.cursor();
                (cursor.row, cursor.col)
            })
            .unwrap_or((0, 0))
    }

    /// DSR is relative to the active origin. A pending wrap is still on
    /// the last column, even though avt tracks it one cell beyond the edge.
    pub(crate) fn reported_cursor(&self) -> (usize, usize) {
        let (row, col) = self.cursor_position();
        let origin = self.terminal.as_ref().map_or(0, avt::Vt::cursor_origin);
        (
            row.saturating_sub(origin) + 1,
            (col + 1).min(self.size.cols.into()),
        )
    }

    pub(super) fn take_status(&mut self) -> Option<AgentState> {
        self.status.pending.take()
    }

    pub(super) fn cursor_tail_text(&self, limit: usize) -> String {
        self.tail_text(self.cursor_position().0 + 1, limit)
    }

    pub fn visible_tail_text(&self, limit: usize) -> String {
        self.tail_text(self.size.rows.into(), limit)
    }

    fn tail_text(&self, rows: usize, limit: usize) -> String {
        let Some(terminal) = &self.terminal else {
            return String::new();
        };
        let mut text = String::new();
        for (index, line) in terminal
            .view()
            .take(rows)
            .skip(rows.saturating_sub(limit))
            .enumerate()
        {
            if index > 0 {
                text.push('\n');
            }
            for ch in line.chars() {
                match self.glyphs.get(&ch) {
                    Some(glyph) => text.push_str(&glyph.text),
                    None => text.push(ch),
                }
            }
        }
        text
    }

    pub fn process(&mut self, bytes: &[u8]) {
        // Borrow the PTY read unless it continues a split UTF-8 scalar.
        let mut pending = std::mem::take(&mut self.utf8);
        let bytes = if pending.is_empty() {
            bytes
        } else {
            pending.extend_from_slice(bytes);
            &pending
        };
        let mut offset = 0;
        while offset < bytes.len() {
            let remaining = &bytes[offset..];
            match std::str::from_utf8(remaining) {
                Ok(text) => {
                    self.text(text);
                    break;
                }
                Err(error) => {
                    let prefix = std::str::from_utf8(&remaining[..error.valid_up_to()])
                        .expect("valid UTF-8 prefix");
                    self.text(prefix);
                    if let Some(length) = error.error_len() {
                        self.character('\u{fffd}');
                        offset += error.valid_up_to() + length;
                    } else {
                        self.utf8
                            .extend_from_slice(&remaining[error.valid_up_to()..]);
                        break;
                    }
                }
            }
        }
        if let Some(terminal) = &mut self.terminal {
            terminal.trim();
        }
    }

    fn text(&mut self, mut text: &str) {
        while let Some(ch) = text.chars().next() {
            if self.escape == Escape::Ground && self.link.is_none() {
                let run = text
                    .bytes()
                    .take_while(|byte| (0x20..0x7f).contains(byte))
                    .count();
                if run > 0 {
                    self.print_ascii(&text.as_bytes()[..run]);
                    text = &text[run..];
                    continue;
                }
            }
            self.character(ch);
            text = &text[ch.len_utf8()..];
        }
    }

    fn print_ascii(&mut self, run: &[u8]) {
        if let Some(terminal) = &mut self.terminal {
            if self.join_width == 0 {
                terminal.begin_print();
            }
            terminal.feed_ascii(run);
        }
        self.join_width = 1;
        self.after_joiner = false;
    }

    fn character(&mut self, ch: char) {
        if self.escape == Escape::Ground {
            if ch == '\x1b' {
                self.pending.push(ch);
                self.pending_overflow = false;
                self.osc_clean_overflow = false;
                self.prev_was_esc = true;
                self.escape = Escape::Start;
            } else {
                if ch.is_control() {
                    if ('\u{80}'..='\u{9f}').contains(&ch) {
                        self.compatible = false;
                    }
                    if ch != '\x7f' {
                        self.join_width = 0;
                    }
                    self.feed(ch);
                } else {
                    self.print(ch);
                }
            }
            return;
        }
        let was_esc = self.prev_was_esc;
        self.prev_was_esc = ch == '\x1b';
        if !self.pending_overflow && self.pending.len() + ch.len_utf8() <= MAX_PENDING {
            self.pending.push(ch);
        } else if !self.pending_overflow {
            self.pending_overflow = true;
            self.osc_clean_overflow = self.escape == Escape::String
                && self.osc
                && !matches!(ch, '\x18' | '\x1a' | '\x1b');
        } else if matches!(ch, '\x18' | '\x1a') || (was_esc && ch != '\\') {
            self.osc_clean_overflow = false;
        }
        if matches!(ch, '\x18' | '\x1a') {
            self.escape = Escape::Ground;
        } else {
            self.escape = match (&self.escape, ch) {
                (Escape::Start, '[') => Escape::Csi,
                (Escape::Start, ']') => {
                    self.osc = true;
                    Escape::String
                }
                (Escape::Start, 'P' | 'X' | '^' | '_') => {
                    self.osc = false;
                    Escape::String
                }
                (Escape::Start | Escape::Intermediate, '\x20'..='\x2f') => Escape::Intermediate,
                (Escape::Start | Escape::Intermediate, '\x30'..='\x7e') => Escape::Ground,
                (Escape::Csi, '\x40'..='\x7e') => Escape::Ground,
                (Escape::String, '\x07') if self.osc => Escape::Ground,
                (_, '\x1b') => Escape::Start,
                _ => return,
            };
        }
        if self.escape == Escape::Ground {
            let mut sequence = std::mem::take(&mut self.pending);
            let overflowed = std::mem::replace(&mut self.pending_overflow, false);
            let osc_clean_overflow = std::mem::replace(&mut self.osc_clean_overflow, false);
            self.prev_was_esc = false;
            if (was_esc && ch == 'c') || (!overflowed && sequence.ends_with("\x1bc")) {
                *self = Self::new(self.size);
                return;
            }
            self.join_width = 0;
            if overflowed {
                if !(osc_clean_overflow && is_stateless_osc_prefix(&sequence)) {
                    self.compatible = false;
                } else if sequence.starts_with("\x1b]0;") || sequence.starts_with("\x1b]2;") {
                    self.title = None;
                } else if sequence.starts_with("\x1b]7;") {
                    self.cwd = None;
                }
                return;
            }
            self.input_modes(&sequence);
            for ch in sequence.chars() {
                self.feed(ch);
            }
            if let Some(terminal) = &mut self.terminal {
                terminal.trim();
            }
            sequence.clear();
            self.pending = sequence;
        }
    }

    fn feed(&mut self, ch: char) {
        if let Some(terminal) = &mut self.terminal {
            terminal.feed(ch);
            if matches!(ch, '\n' | '\x0b' | '\x0c') {
                terminal.trim();
            }
        }
    }

    fn print(&mut self, ch: char) {
        let width = ch.width().unwrap_or(1);
        let after_joiner = self.after_joiner;
        self.after_joiner = ch == '\u{200d}';
        // A skin tone or the second half of a joined emoji has a nonzero
        // width in isolation, but shares the preceding glyph's cells.
        if (width == 0 || after_joiner || matches!(ch, '\u{1f3fb}'..='\u{1f3ff}'))
            && self.extend_glyph(ch, width)
        {
            return;
        }
        if self.join_width == 0
            && let Some(terminal) = &mut self.terminal
        {
            terminal.begin_print();
        }
        self.join_width = width;
        if self.link.is_some() || is_proxy(ch) {
            let ch = self
                .terminal
                .as_ref()
                .map_or(ch, |terminal| terminal.translate_character(ch));
            let glyph = Glyph {
                text: Arc::from(ch.to_string()),
                link: self.link.clone(),
            };
            if let Some(proxy) = self.proxy(glyph, width) {
                self.feed(proxy);
            } else {
                self.feed(ch);
            }
        } else {
            self.feed(ch);
        }
    }

    fn extend_glyph(&mut self, ch: char, width: usize) -> bool {
        let Some(terminal) = &self.terminal else {
            return false;
        };
        let cursor = terminal.cursor();
        if self.join_width == 0 || cursor.col < self.join_width || !terminal.last_print_succeeded()
        {
            // A standalone combining mark has no cell to attach to.
            if width == 0 {
                self.compatible = false;
            }
            return width == 0;
        }
        let col = cursor.col - self.join_width;
        let previous = terminal.line(cursor.row)[col].char();
        let (text, link) = match self.glyphs.get(&previous) {
            Some(glyph) => (format!("{}{ch}", glyph.text), glyph.link.clone()),
            None => (format!("{previous}{ch}"), None),
        };
        let cells = if width == 0 && ch != '\u{fe0f}' {
            self.join_width
        } else {
            let combined = text.width();
            if combined > 2 || (width != 0 && combined >= self.join_width + width) {
                return false;
            }
            self.join_width.max(combined)
        };
        let glyph = Glyph {
            text: Arc::from(text),
            link,
        };
        if let Some(proxy) = self.proxy(glyph, cells)
            && let Some(terminal) = &mut self.terminal
        {
            terminal.replace_character(col, cursor.row, proxy);
            self.join_width = cells;
        }
        true
    }

    fn proxy(&mut self, glyph: Glyph, width: usize) -> Option<char> {
        if let Some(proxy) = self.proxies.get(&glyph) {
            return Some(*proxy);
        }
        let bytes = glyph.bytes();
        if bytes > MAX_PENDING || !self.compatible {
            self.compatible = false;
            return None;
        }
        if self.glyphs.len() >= MAX_GLYPHS || self.glyph_bytes + bytes > MAX_GLYPH_BYTES {
            let used: HashSet<_> = self
                .terminal
                .as_ref()
                .into_iter()
                .flat_map(|terminal| terminal.all_cells())
                .map(|cell| cell.char())
                .collect();
            self.glyphs.retain(|proxy, _| used.contains(proxy));
            self.proxies.retain(|_, proxy| used.contains(proxy));
            self.glyph_bytes = self.glyphs.values().map(Glyph::bytes).sum();
        }
        if self.glyphs.len() >= MAX_GLYPHS || self.glyph_bytes + bytes > MAX_GLYPH_BYTES {
            self.compatible = false;
            return None;
        }
        let slot = usize::from(width == 2);
        let base = if slot == 1 { WIDE_PROXY } else { NARROW_PROXY };
        loop {
            let proxy = char::from_u32(base + self.next_proxy[slot]).expect("proxy scalar");
            self.next_proxy[slot] = (self.next_proxy[slot] + 1) % PROXY_COUNT;
            if !self.glyphs.contains_key(&proxy) {
                self.glyph_bytes += bytes;
                self.proxies.insert(glyph.clone(), proxy);
                self.glyphs.insert(proxy, glyph);
                return Some(proxy);
            }
        }
    }

    fn expand_dump(&self, source: &str, mut link: Option<Arc<str>>) -> Result<String> {
        let mut parser = avt::parser::Parser::new();
        let mut output = String::with_capacity(source.len().min(MAX_SNAPSHOT));
        for ch in source.chars() {
            if matches!(parser.feed(ch), Some(avt::parser::Function::Print(_))) {
                let glyph = self.glyphs.get(&ch);
                let next_link = glyph.and_then(|glyph| glyph.link.clone());
                if link != next_link {
                    output.push_str(next_link.as_deref().unwrap_or("\x1b]8;;\x1b\\"));
                    link = next_link;
                }
                if let Some(glyph) = glyph {
                    output.push_str(&glyph.text);
                } else {
                    output.push(ch);
                }
            } else {
                output.push(ch);
            }
            if output.len() > MAX_SNAPSHOT {
                return Err(Error::Invalid("terminal checkpoint exceeds limit".into()));
            }
        }
        if link != self.link {
            output.push_str(self.link.as_deref().unwrap_or("\x1b]8;;\x1b\\"));
        }
        Ok(output)
    }

    fn input_modes(&mut self, sequence: &str) {
        // Colors and cursor movement: plain numeric CSI never changes a mode.
        if let Some([params @ .., _]) = sequence.as_bytes().strip_prefix(b"\x1b[")
            && params
                .iter()
                .all(|byte| matches!(byte, b'0'..=b'9' | b';' | b':'))
        {
            return;
        }
        if sequence == "\x1b[!p" {
            self.link = None;
            self.modify_other_keys = None;
            self.kitty_keyboard[usize::from(self.alt_screen)].clear();
        }
        if let Some(value) = sequence.strip_prefix("\x1b]8;").and_then(|value| {
            value
                .strip_suffix('\x07')
                .or_else(|| value.strip_suffix("\x1b\\"))
        }) && let Some((_, uri)) = value.split_once(';')
        {
            self.link = (!uri.is_empty()).then(|| Arc::from(format!("\x1b]8;{value}\x1b\\")));
        }
        // avt retains protected cells, but its dump does not restore DECSCA or
        // selective erase semantics in xterm. Refuse a misleading checkpoint.
        if sequence.starts_with("\x1b[")
            && ((sequence.ends_with("\"q") && sequence[2..].contains('"'))
                || (sequence.starts_with("\x1b[?")
                    && (sequence.ends_with('J') || sequence.ends_with('K'))))
        {
            self.compatible = false;
        }
        if let Some(value) = sequence.strip_prefix("\x1b]") {
            let Some(body) = value
                .strip_suffix('\x07')
                .or_else(|| value.strip_suffix("\x1b\\"))
            else {
                return;
            };
            self.status.observe(body);
            let code = body.split(';').next().unwrap_or("");
            // Only retain completed title and directory changes. Never replay
            // side effects such as clipboard writes, notifications or bells.
            if let Some((code @ ("0" | "2" | "7"), value)) = body.split_once(';')
                && !value.chars().any(char::is_control)
            {
                if code == "7" {
                    self.cwd = Some(value.to_owned());
                } else {
                    self.title = Some(value.to_owned());
                }
            }
            let color_query =
                matches!(body, "10;?" | "11;?" | "12;?") || (code == "4" && body.ends_with(";?"));
            // Transient metadata, notifications, progress bars, pointer shapes,
            // clipboard writes, dynamic-color resets to default, shell markers,
            // and agent activity markers do not mutate persistent cell/input
            // state beyond defaults, so they must not permanently disable
            // checkpoints and force full-history replay.
            if !color_query
                && ![
                    "0", "1", "2", "7", "8", "9", "22", "52", "99", "110", "111", "112", "133",
                    "633", "777", "7501",
                ]
                .contains(&code)
            {
                self.compatible = false;
            }
        }
        let sequence = &sequence[sequence.rfind('\x1b').unwrap_or(0)..];
        if sequence.starts_with("\x1b[") && sequence.ends_with(" q") {
            self.cursor_style = sequence.to_owned();
        }
        if sequence == "\x1b=" {
            self.keypad = true;
        }
        if sequence == "\x1b>" {
            self.keypad = false;
        }
        if let Some(level) = sequence
            .strip_prefix("\x1b[>4")
            .and_then(|rest| rest.strip_suffix('m'))
        {
            match level {
                "" | ";0" => self.modify_other_keys = None,
                ";1" => self.modify_other_keys = Some(1),
                ";2" => self.modify_other_keys = Some(2),
                _ => {}
            }
        }
        if let Some(rest) = sequence
            .strip_prefix("\x1b[>")
            .and_then(|rest| rest.strip_suffix('u'))
        {
            let flags = if rest.is_empty() {
                Some(0_u16)
            } else {
                rest.parse::<u16>().ok()
            };
            if let Some(flags) = flags {
                let stack = &mut self.kitty_keyboard[usize::from(self.alt_screen)];
                if stack.len() >= 16 {
                    stack.remove(0);
                }
                stack.push(flags & 0x1f);
            }
        } else if let Some(rest) = sequence
            .strip_prefix("\x1b[<")
            .and_then(|rest| rest.strip_suffix('u'))
        {
            let count = if rest.is_empty() {
                Some(1_usize)
            } else {
                rest.parse::<usize>().ok()
            };
            if let Some(count) = count {
                let stack = &mut self.kitty_keyboard[usize::from(self.alt_screen)];
                let next_len = stack.len().saturating_sub(count.max(1));
                stack.truncate(next_len);
            }
        } else if let Some(rest) = sequence
            .strip_prefix("\x1b[=")
            .and_then(|rest| rest.strip_suffix('u'))
        {
            let mut parts = rest.split(';');
            let flags_part = parts.next().unwrap_or("");
            let mode_part = parts.next().unwrap_or("1");
            if parts.next().is_none()
                && let (Ok(flags), Ok(mode)) = (
                    if flags_part.is_empty() {
                        Ok(0_u16)
                    } else {
                        flags_part.parse::<u16>()
                    },
                    mode_part.parse::<u8>(),
                )
            {
                let masked = flags & 0x1f;
                let stack = &mut self.kitty_keyboard[usize::from(self.alt_screen)];
                let current = stack.last().copied().unwrap_or(0);
                let next = match mode {
                    1 => Some(masked),
                    2 => Some(current | masked),
                    3 => Some(current & !masked),
                    _ => None,
                };
                if let Some(next) = next {
                    if let Some(top) = stack.last_mut() {
                        *top = next;
                    } else {
                        stack.push(next);
                    }
                }
            }
        }
        if let Some(sequence) = sequence.strip_prefix("\x1b[?") {
            let enabled = sequence.ends_with('h');
            if !enabled && !sequence.ends_with('l') {
                return;
            }
            for code in sequence[..sequence.len() - 1]
                .split(';')
                .filter_map(|value| value.parse::<u16>().ok())
            {
                if [47, 1047, 1049].contains(&code) {
                    self.alt_screen = enabled;
                }
                if [
                    9, 12, 1000, 1002, 1003, 1004, 1005, 1006, 1007, 1015, 1016, 1034, 2004, 2026,
                    2027, 2031, 2048,
                ]
                .contains(&code)
                {
                    if enabled {
                        if [9, 1000, 1002, 1003].contains(&code) {
                            for mode in [9, 1000, 1002, 1003] {
                                self.modes.remove(&mode);
                            }
                        }
                        if [1005, 1006, 1015, 1016].contains(&code) {
                            for mode in [1005, 1006, 1015, 1016] {
                                self.modes.remove(&mode);
                            }
                        }
                        self.modes.insert(code);
                    } else {
                        self.modes.remove(&code);
                    }
                } else if ![
                    1, 6, 7, 12, 25, 47, 1047, 1048, 1049, 2026, 2027, 2031, 2048,
                ]
                .contains(&code)
                {
                    self.compatible = false;
                }
            }
        }
    }

    /// Legacy owners already have an authoritative viewport. Compare the
    /// complete state without history, including cursor, modes and metadata.
    pub(crate) fn same_viewport(&self, other: &Self) -> bool {
        let viewport = |s: &Self| {
            let vt = s
                .terminal
                .as_ref()
                .filter(|_| s.compatible && !s.pending_overflow)?;
            s.snapshot_with_scrollback_limit(vt, 0, Some(0)).ok()
        };
        matches!((viewport(self), viewport(other)),
            (Some(a), Some(b)) if a.size == b.size && a.data_b64 == b.data_b64)
    }

    pub fn snapshot(&self, seq: i64) -> Result<TerminalSnapshot> {
        let terminal = self
            .terminal
            .as_ref()
            .filter(|_| self.compatible && !self.pending_overflow)
            .ok_or_else(|| Error::Invalid("terminal state cannot be checkpointed yet".into()))?;
        let cursor = terminal.cursor();
        if self.join_width > 0 && !terminal.last_print_succeeded() && cursor.col > 0 {
            let previous = &terminal.line(cursor.row)[cursor.col - 1];
            if previous.char() == ' ' && previous.width() == 1 {
                return Err(Error::Invalid(
                    "terminal state cannot be checkpointed yet".into(),
                ));
            }
        }
        let mut last_error = None;
        for limit in [None, Some(1000), Some(250), Some(0)] {
            match self.snapshot_with_scrollback_limit(terminal, seq, limit) {
                Ok(snapshot) => return Ok(snapshot),
                Err(error) => last_error = Some(error),
            }
        }
        Err(last_error
            .unwrap_or_else(|| Error::Invalid("terminal checkpoint exceeds limit".into())))
    }

    fn snapshot_with_scrollback_limit(
        &self,
        terminal: &avt::Vt,
        seq: i64,
        max_scrollback: Option<usize>,
    ) -> Result<TerminalSnapshot> {
        let mut ansi = String::new();
        if let Some(title) = &self.title {
            ansi.push_str(&format!("\x1b]2;{title}\x1b\\"));
        }
        if let Some(cwd) = &self.cwd {
            ansi.push_str(&format!("\x1b]7;{cwd}\x1b\\"));
        }
        // Nested programs pop back to their parent's mode on exit. A zero
        // still occupies a stack frame and must survive a reconnect.
        for flags in &self.kitty_keyboard[0] {
            ansi.push_str(&format!("\x1b[>{flags}u"));
        }
        ansi.push_str(&self.expand_dump(
            &normalize_xterm_dump(&terminal.dump_with_scrollback(max_scrollback)),
            None,
        )?);
        for mode in &self.modes {
            ansi.push_str(&format!("\x1b[?{mode}h"));
        }
        if self.keypad {
            ansi.push_str("\x1b=");
        }
        if let Some(level) = self.modify_other_keys {
            ansi.push_str(&format!("\x1b[>4;{level}m"));
        }
        if self.alt_screen {
            for flags in &self.kitty_keyboard[1] {
                ansi.push_str(&format!("\x1b[>{flags}u"));
            }
        }
        ansi.push_str(&self.cursor_style);
        ansi.push_str(
            &self.expand_dump(&terminal.reprint_last(self.join_width), self.link.clone())?,
        );
        ansi.push_str(&self.pending);
        if ansi.len() + self.utf8.len() > MAX_SNAPSHOT {
            return Err(Error::Invalid("terminal checkpoint exceeds limit".into()));
        }
        let mut bytes = ansi.into_bytes();
        bytes.extend_from_slice(&self.utf8);
        Ok(TerminalSnapshot {
            seq,
            size: self.size,
            data_b64: STANDARD.encode(bytes),
        })
    }
}

/// avt emits colon truecolor without the optional colour-space field and CTC
/// tab controls. These dump forms are not replayed correctly by xterm.
/// Parse only complete CSI controls emitted by a dump; ordinary text is never
/// rewritten.
fn normalize_xterm_dump(source: &str) -> String {
    let bytes = source.as_bytes();
    let mut out = String::with_capacity(source.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index..].starts_with(b"\x1b[") {
            let start = index;
            index += 2;
            while index < bytes.len()
                && (bytes[index].is_ascii_digit() || bytes[index] == b';' || bytes[index] == b':')
            {
                index += 1;
            }
            if index < bytes.len() {
                let final_byte = bytes[index];
                let params = &source[start + 2..index];
                if !(0x40..=0x7e).contains(&final_byte) {
                    // Unknown intermediates/pending text are not a complete
                    // control we can normalize. Keep UTF-8 boundaries intact.
                    out.push_str(&source[start..index]);
                    continue;
                }
                index += 1;
                if final_byte == b'm' {
                    let fixed = params
                        .split(';')
                        .map(|part| {
                            let fields: Vec<_> = part.split(':').collect();
                            if fields.len() == 5
                                && matches!(fields[0], "38" | "48")
                                && fields[1] == "2"
                                && fields[2..].iter().all(|v| v.parse::<u8>().is_ok())
                            {
                                format!("{};2;{};{};{}", fields[0], fields[2], fields[3], fields[4])
                            } else {
                                part.to_owned()
                            }
                        })
                        .collect::<Vec<_>>()
                        .join(";");
                    out.push_str("\x1b[");
                    out.push_str(&fixed);
                    out.push('m');
                    continue;
                }
                if final_byte == b'W' {
                    match params {
                        "0" | "" => out.push_str("\x1bH"),
                        "2" => out.push_str("\x1b[0g"),
                        "5" => out.push_str("\x1b[3g"),
                        _ => {
                            out.push_str(&source[start..index]);
                        }
                    }
                    continue;
                }
                out.push_str(&source[start..index]);
                continue;
            }
            out.push_str(&source[start..]);
            break;
        }
        let next = source[index..].chars().next().expect("valid UTF-8");
        out.push(next);
        index += next.len_utf8();
    }
    out
}

#[cfg(test)]
mod dump_tests {
    use super::*;

    #[test]
    fn glyph_storage_is_reclaimed_across_buffers_and_long_link_streams() {
        let mut screen = Screen::new(TerminalSize { cols: 24, rows: 8 });
        screen.process("e\u{0301} 👩‍💻 \u{f0000}\u{20000}\x1b[?1049h".as_bytes());
        for index in 0..70_000 {
            screen.process(
                format!("\r\x1b]8;id={index};https://example.com/{index}\x07x\x1b]8;;\x07")
                    .as_bytes(),
            );
            assert!(screen.glyphs.len() <= MAX_GLYPHS);
            assert!(screen.glyph_bytes <= MAX_GLYPH_BYTES);
        }
        screen.process(b"\x1b[?1049l");
        assert!(screen.snapshot(1).is_ok());
        assert!(
            screen
                .visible_tail_text(8)
                .contains("e\u{0301} 👩‍💻 \u{f0000}\u{20000}")
        );
    }

    #[test]
    fn failed_combining_proxy_does_not_advance_cursor() {
        let mut screen = Screen::new(TerminalSize { cols: 24, rows: 8 });
        screen.compatible = false;
        screen.process("e\u{0301}".as_bytes());
        assert_eq!(screen.terminal.as_ref().unwrap().cursor().col, 1);
    }

    #[test]
    fn combining_after_an_ignored_wide_glyph_never_invents_a_checkpoint() {
        let mut screen = Screen::new(TerminalSize { cols: 24, rows: 8 });
        screen.process(format!("\x1b[?7l{}\x1b[1;24H界", "a".repeat(24)).as_bytes());
        assert!(screen.snapshot(1).is_ok());
        screen.process("\u{0301}".as_bytes());
        assert_eq!(screen.cursor_position(), (0, 23));
        assert!(screen.snapshot(2).is_err());
    }

    #[test]
    fn ignored_wide_glyph_after_an_ambiguous_blank_keeps_raw_replay() {
        for before in [
            format!("\x1b[?7l{}中X\x1b[1;24H界", "a".repeat(22)),
            format!("\x1b[?7l{} 界", "a".repeat(22)),
        ] {
            let mut screen = Screen::new(TerminalSize { cols: 24, rows: 8 });
            screen.process(before.as_bytes());
            assert_eq!(screen.cursor_position(), (0, 23));
            assert!(screen.snapshot(1).is_err());
            screen.process(b"Z");
            assert!(screen.snapshot(2).is_ok());
        }
    }

    #[test]
    fn only_complete_dump_controls_are_rewritten() {
        assert_eq!(
            normalize_xterm_dump("x\x1b[38:2:10:20:30my"),
            "x\x1b[38;2;10;20;30my"
        );
        assert_eq!(
            normalize_xterm_dump("\x1b[2W\x1b[5W\x1b[0W"),
            "\x1b[0g\x1b[3g\x1bH"
        );
        assert_eq!(
            normalize_xterm_dump("text 38:2:10:20:30 and \x1b[9W"),
            "text 38:2:10:20:30 and \x1b[9W"
        );
    }

    #[test]
    fn snapshot_leaves_out_the_blanks_at_the_end_of_lines() {
        let text = |screen: &Screen| {
            let data = screen.snapshot(1).unwrap().data_b64;
            String::from_utf8(STANDARD.decode(data).unwrap()).unwrap()
        };
        let size = TerminalSize { cols: 40, rows: 6 };
        let mut screen = Screen::new(size);
        // Short lines, one that wraps to a second row, and a coloured one.
        screen.process(b"one\r\ntwo\r\n");
        screen.process("w".repeat(45).as_bytes());
        screen.process(b"\r\n\x1b[41mred\x1b[0m\r\nend");
        let dump = text(&screen);
        assert!(dump.contains("one\r\ntwo\r\n"), "{dump:?}");
        assert!(!dump.contains("     "), "{dump:?}");

        let mut again = Screen::new(size);
        again.process(dump.as_bytes());
        let lines = |screen: &Screen| -> Vec<String> {
            let terminal = screen.terminal.as_ref().unwrap();
            (0..6).map(|row| terminal.line(row).text()).collect()
        };
        assert_eq!(lines(&screen), lines(&again));
        assert_eq!(dump, text(&again));
    }

    #[test]
    fn snapshot_keeps_a_wrapped_line_whose_second_row_is_blank() {
        let size = TerminalSize { cols: 10, rows: 5 };
        let mut screen = Screen::new(size);
        screen.process(b"0123456789 \r\nnext");
        let data = STANDARD
            .decode(screen.snapshot(1).unwrap().data_b64)
            .unwrap();
        let mut again = Screen::new(size);
        again.process(&data);
        let terminal = again.terminal.as_ref().unwrap();
        assert_eq!(terminal.line(2).text().trim_end(), "next");
    }

    #[test]
    fn snapshot_preserves_and_resets_modify_other_keys() {
        let mut screen = Screen::new(TerminalSize { cols: 24, rows: 8 });
        screen.process(b"\x1b[>4;2mprompt");
        let enabled = STANDARD
            .decode(screen.snapshot(1).unwrap().data_b64)
            .unwrap();
        assert!(String::from_utf8_lossy(&enabled).contains("\x1b[>4;2m"));

        screen.process(b"\x1b[>4;0m");
        let disabled = STANDARD
            .decode(screen.snapshot(2).unwrap().data_b64)
            .unwrap();
        assert!(!String::from_utf8_lossy(&disabled).contains("\x1b[>4;"));
    }
}
