use std::collections::VecDeque;
use std::io::{Read, Write};
use std::time::Instant;

use portable_pty::{CommandBuilder, MasterPty, PtySize, native_pty_system};
#[cfg(unix)]
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};

use super::*;

pub struct Wake(std::sync::mpsc::SyncSender<ReaderEvent>);

impl Wake {
    pub fn signal(&self) {
        // If full, output already wakes the consumer. Never block input here.
        let _ = self.0.try_send(ReaderEvent::Wake);
    }
}

enum ReaderEvent {
    Wake,
    Output(Vec<u8>),
    Closed,
}

/// Merges queued PTY reads into one event. macOS returns about 1 KiB per read,
/// so unmerged bursts exhaust event-count retention after only a few MiB.
struct OutputQueue {
    receiver: std::sync::mpsc::Receiver<ReaderEvent>,
    held: Option<ReaderEvent>,
}

impl OutputQueue {
    fn try_next(&mut self) -> Option<ReaderEvent> {
        let first = self.held.take().or_else(|| self.receiver.try_recv().ok())?;
        Some(self.merge(first))
    }

    fn next_timeout(
        &mut self,
        timeout: Duration,
    ) -> std::result::Result<ReaderEvent, std::sync::mpsc::RecvTimeoutError> {
        let first = match self.held.take() {
            Some(event) => event,
            None => self.receiver.recv_timeout(timeout)?,
        };
        Ok(self.merge(first))
    }

    fn merge(&mut self, first: ReaderEvent) -> ReaderEvent {
        let ReaderEvent::Output(mut bytes) = first else {
            return first;
        };
        while let Ok(event) = self.receiver.try_recv() {
            match event {
                ReaderEvent::Output(more) if bytes.len() + more.len() <= PTY_READ_BYTES => {
                    bytes.extend_from_slice(&more);
                }
                // The consumer is already awake and handles controls next.
                ReaderEvent::Wake => {}
                event => {
                    self.held = Some(event);
                    break;
                }
            }
        }
        ReaderEvent::Output(bytes)
    }
}

struct PendingWrite {
    bytes: Vec<u8>,
    offset: usize,
    reply: Option<oneshot::Sender<Result<()>>>,
}
const PTY_READ_BYTES: usize = 16 * 1024;
const PENDING_WRITE_BYTES: usize = 1024 * 1024;
const RESPONSE_RESERVE_BYTES: usize = 128 * 1024;
#[cfg(unix)]
const PTY_READ_POLL_TIMEOUT_MS: i32 = 100;

#[cfg(unix)]
fn duplicate_poll_fd(master: &dyn MasterPty) -> Result<OwnedFd> {
    let fd = master.as_raw_fd().ok_or(Error::Closed)?;
    let duplicate = unsafe { libc::fcntl(fd, libc::F_DUPFD_CLOEXEC, 0) };
    if duplicate < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    // Own a descriptor for poll so it cannot be closed and reused while the
    // reader thread waits. It is dropped only after that thread exits.
    Ok(unsafe { OwnedFd::from_raw_fd(duplicate) })
}

#[cfg(unix)]
fn wait_for_pty_readable(fd: RawFd, stop: &AtomicBool) -> std::io::Result<bool> {
    let mut descriptor = libc::pollfd {
        fd,
        events: libc::POLLIN,
        revents: 0,
    };
    loop {
        if stop.load(Ordering::Acquire) {
            return Ok(false);
        }
        descriptor.revents = 0;
        let result = unsafe { libc::poll(&mut descriptor, 1, PTY_READ_POLL_TIMEOUT_MS) };
        if result > 0 {
            if descriptor.revents & libc::POLLNVAL != 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::InvalidInput,
                    "PTY poll descriptor is no longer valid",
                ));
            }
            // Drain buffered bytes before treating a simultaneous hangup as
            // EOF. A bare HUP/ERR ends the reader so a persistent poll flag
            // cannot turn into a busy loop.
            if descriptor.revents & libc::POLLIN != 0 {
                return Ok(true);
            }
            if descriptor.revents & (libc::POLLHUP | libc::POLLERR) != 0 {
                return Ok(false);
            }
            return Err(std::io::Error::other("PTY poll returned no readable event"));
        }
        if result == 0 {
            continue;
        }
        let error = std::io::Error::last_os_error();
        if error.kind() == std::io::ErrorKind::Interrupted {
            continue;
        }
        return Err(error);
    }
}

fn pty_size(size: TerminalSize) -> PtySize {
    PtySize {
        rows: size.rows,
        cols: size.cols,
        pixel_width: 0,
        pixel_height: 0,
    }
}

fn codex_interrupt_remapped(command: &CommandBuilder) -> bool {
    command
        .get_argv()
        .windows(2)
        .any(|pair| pair[0] == "-c" && pair[1] == super::CODEX_INTERRUPT_BINDING)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CodexCtrlCAction {
    Trigger,
    Ignore,
}

fn match_codex_ctrl_c_csi(bytes: &[u8]) -> Option<(usize, CodexCtrlCAction)> {
    if !bytes.starts_with(b"\x1b[") {
        return None;
    }
    let mut index = 2;
    while index < bytes.len() && matches!(bytes[index], b'0'..=b'9' | b':' | b';') {
        index += 1;
    }
    let final_byte = *bytes.get(index)?;
    let params = std::str::from_utf8(&bytes[2..index]).ok()?;
    match final_byte {
        b'u' => {
            let mut fields = params.split(';');
            let key_field = fields.next()?;
            let mod_field = fields.next()?;
            let is_c = key_field.split(':').any(|part| matches!(part, "99" | "67"));
            if !is_c {
                return None;
            }
            let mut mod_parts = mod_field.split(':');
            let modifiers: u32 = mod_parts.next()?.parse().ok()?;
            let mask = modifiers.checked_sub(1)? & !0xc0;
            if mask != 4 {
                return None;
            }
            let action = match mod_parts.next() {
                None | Some("") | Some("1") => CodexCtrlCAction::Trigger,
                Some("2") | Some("3") => CodexCtrlCAction::Ignore,
                Some(_) => return None,
            };
            Some((index + 1, action))
        }
        b'~' => {
            let mut fields = params.split(';');
            if fields.next()? != "27" {
                return None;
            }
            let modifiers: u32 = fields.next()?.parse().ok()?;
            let key = fields.next()?;
            if fields.next().is_some() || !matches!(key, "99" | "67") {
                return None;
            }
            let mask = modifiers.checked_sub(1)? & !0xc0;
            if mask != 4 {
                return None;
            }
            Some((index + 1, CodexCtrlCAction::Trigger))
        }
        _ => None,
    }
}

fn rewrite_codex_ctrl_c(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == 0x03 {
            out.push(0x15);
            index += 1;
            continue;
        }
        if let Some((consumed, action)) = match_codex_ctrl_c_csi(&bytes[index..]) {
            if action == CodexCtrlCAction::Trigger {
                out.push(0x15);
            }
            index += consumed;
            continue;
        }
        out.push(bytes[index]);
        index += 1;
    }
    out
}

pub fn spawn(command: CommandBuilder, size: TerminalSize) -> Result<Terminal> {
    spawn_at(command, size, 0)
}

pub(crate) fn spawn_at(
    command: CommandBuilder,
    size: TerminalSize,
    base_seq: i64,
) -> Result<Terminal> {
    validate_size(size)?;
    let codex_ctrl_c_guard = codex_interrupt_remapped(&command);
    let pair = native_pty_system()
        .openpty(pty_size(size))
        .map_err(|_| Error::Invalid("cannot allocate terminal".into()))?;
    #[cfg(unix)]
    set_nonblocking(pair.master.as_ref())?;
    #[cfg(unix)]
    let reader_poll_fd = duplicate_poll_fd(pair.master.as_ref())?;
    let mut reader = pair.master.try_clone_reader().map_err(|_| Error::Closed)?;
    let mut writer = pair.master.take_writer().map_err(|_| Error::Closed)?;
    let (sender, mut receiver) = mpsc::channel::<Control>(32);
    // At most 1 MiB of reader chunks can await terminal parsing.
    let (output_sender, output_receiver) = std::sync::mpsc::sync_channel::<ReaderEvent>(64);
    let mut output_queue = OutputQueue {
        receiver: output_receiver,
        held: None,
    };
    let wake = Wake(output_sender.clone());
    let output = Arc::new(Mutex::new(Output::new_at(size, base_seq)?));
    let stop = Arc::new(AtomicBool::new(false));
    let (changed, updates) = watch::channel(0);
    let terminal = Terminal(Arc::new(Inner {
        epoch: uuid::Uuid::new_v4().to_string(),
        sender,
        output: output.clone(),
        notifier: changed.clone(),
        changed: updates,
        stop: stop.clone(),
        wake,
        controller: Mutex::new(None),
        phone_sizing: Arc::new(AtomicBool::new(false)),
        controller_changed: watch::channel(0).0,
        stream_slots: Arc::new(tokio::sync::Semaphore::new(
            super::STREAM_VIEWER_SLOTS as usize,
        )),
    }));
    let mut geometry = Geometry::new(&terminal, size);
    let (ready, started) = std::sync::mpsc::sync_channel(1);
    let reader_stop = stop.clone();
    std::thread::Builder::new()
        .name("prospero-pty-reader".into())
        .spawn(move || {
            let mut buffer = [0; PTY_READ_BYTES];
            while !reader_stop.load(Ordering::Acquire) {
                match reader.read(&mut buffer) {
                    Ok(0) => break,
                    Ok(count) => {
                        if output_sender
                            .send(ReaderEvent::Output(buffer[..count].to_vec()))
                            .is_err()
                        {
                            return;
                        }
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {}
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                        #[cfg(unix)]
                        match wait_for_pty_readable(reader_poll_fd.as_raw_fd(), &reader_stop) {
                            Ok(true) => {}
                            Ok(false) | Err(_) => break,
                        }
                        #[cfg(not(unix))]
                        std::thread::sleep(Duration::from_millis(2));
                    }
                    Err(_) => break,
                }
            }
            let _ = output_sender.send(ReaderEvent::Closed);
        })?;
    std::thread::Builder::new()
        .name("prospero-pty".into())
        .spawn(move || {
            let mut child = match pair.slave.spawn_command(command) {
                Ok(child) => child,
                Err(_) => {
                    let _ = ready.send(Err(Error::Invalid("cannot start terminal process".into())));
                    return;
                }
            };
            drop(pair.slave);
            let Some(pid) = child.process_id() else {
                let _ = child.kill();
                let _ = child.wait();
                let _ = ready.send(Err(Error::Closed));
                return;
            };
            if ready.send(Ok(())).is_err() {
                stop.store(true, Ordering::Release);
            }
            let mut ended = None;
            let mut exit_code = None;
            let mut signalled = false;
            let mut output_closed = false;
            let mut pending_input = VecDeque::<PendingWrite>::new();
            #[cfg(target_os = "macos")]
            let mut exit_probe = Instant::now();
            #[cfg(target_os = "macos")]
            let mut exiting = false;
            #[cfg(not(target_os = "macos"))]
            let exiting = false;
            loop {
                if ended.is_none() && stop.load(Ordering::Acquire) && !signalled {
                    terminate(pair.master.as_ref(), pid);
                    // The owned child can move out of the foreground group.
                    // Signal it directly on Unix. portable-pty's kill waits up
                    // to 200 ms after SIGHUP while tty teardown may itself be
                    // waiting for us to drop the master.
                    #[cfg(unix)]
                    {
                        signalled = unsafe { libc::kill(pid as i32, libc::SIGKILL) == 0 };
                    }
                    #[cfg(windows)]
                    {
                        signalled = child.kill().is_ok();
                    }
                    ended = Some(Instant::now());
                }
                if ended.is_none() {
                    match child.try_wait() {
                        Ok(Some(status)) => {
                            terminate(pair.master.as_ref(), pid);
                            exit_code = Some(status.exit_code());
                            ended = Some(Instant::now());
                        }
                        Ok(None) => {}
                        Err(_) => {
                            stop.store(true, Ordering::Release);
                            ended = Some(Instant::now());
                        }
                    }
                }
                let mut read_any = false;
                drain_pending_input(writer.as_mut(), &stop, &mut pending_input);
                if pending_bytes(&pending_input) <= PENDING_WRITE_BYTES - RESPONSE_RESERVE_BYTES {
                    for _ in 0..4 {
                        let Some(event) = output_queue.try_next() else {
                            break;
                        };
                        match event {
                            ReaderEvent::Wake => {
                                read_any = true;
                            }
                            ReaderEvent::Output(bytes) => {
                                read_any = true;
                                accept_output(&output, &changed, &mut pending_input, &bytes);
                            }
                            ReaderEvent::Closed => {
                                output_closed = true;
                                stop.store(true, Ordering::Release);
                            }
                        }
                        if pending_bytes(&pending_input)
                            > PENDING_WRITE_BYTES - RESPONSE_RESERVE_BYTES
                        {
                            break;
                        }
                    }
                }
                #[cfg(target_os = "macos")]
                if ended.is_none() && !read_any && exit_probe.elapsed() >= Duration::from_millis(50)
                {
                    exit_probe = Instant::now();
                    // Darwin may hold a dying process in tty teardown before
                    // waitpid becomes ready. Drain queued output, then close
                    // our master handles so that exit can finish.
                    if process_is_exiting(pid) {
                        terminate_session(pid as i32, Some(pid as i32));
                        exiting = true;
                        ended = Some(Instant::now());
                    }
                }
                if let Some(ended) = ended
                    && (output_closed
                        || (!read_any && ended.elapsed() >= Duration::from_millis(100)))
                {
                    break;
                }
                process_controls_and_drain_input(
                    &mut receiver,
                    pair.master.as_ref(),
                    &mut geometry,
                    &output,
                    &changed,
                    &mut pending_input,
                    writer.as_mut(),
                    &stop,
                    codex_ctrl_c_guard,
                );
                if !read_any
                    && pending_bytes(&pending_input) <= PENDING_WRITE_BYTES - RESPONSE_RESERVE_BYTES
                {
                    // macOS can accept only ~1 KiB per write. Draining stdin
                    // need not produce any output, so retry a partial paste
                    // on the same short interval as backpressured replies.
                    let wait_ms = if pending_input.is_empty() { 20 } else { 2 };
                    match output_queue.next_timeout(Duration::from_millis(wait_ms)) {
                        Ok(ReaderEvent::Wake) => {}
                        Ok(ReaderEvent::Output(bytes)) => {
                            accept_output(&output, &changed, &mut pending_input, &bytes);
                        }
                        Ok(ReaderEvent::Closed) => {
                            output_closed = true;
                            stop.store(true, Ordering::Release);
                        }
                        Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
                        Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                            output_closed = true;
                            stop.store(true, Ordering::Release);
                        }
                    }
                } else if !read_any {
                    // Responses are backpressured as well as user input. Do
                    // not busy-spin while the child temporarily cannot read.
                    std::thread::sleep(Duration::from_millis(2));
                }
            }
            if !signalled && !exiting && child.try_wait().ok().flatten().is_none() {
                let _ = child.kill();
            }
            // Release every master handle before reaping. On macOS a process
            // can remain in tty teardown while a master reader is still open.
            stop.store(true, Ordering::Release);
            drop(output_queue);
            drop(writer);
            drop(pair.master);
            let status = child.wait().ok();
            if exit_code.is_none() {
                exit_code = status.map(|status| status.exit_code());
            }
            if let Ok(mut output) = output.lock() {
                output.set_exited(exit_code);
            }
            changed.send_modify(|v| *v = v.wrapping_add(1));
        })?;
    started.recv().map_err(|_| Error::Closed)??;
    Ok(terminal)
}

fn accept_output(
    output: &Arc<Mutex<Output>>,
    changed: &watch::Sender<u64>,
    pending: &mut VecDeque<PendingWrite>,
    bytes: &[u8],
) {
    let responses = if let Ok(mut output) = output.lock() {
        output.write(bytes)
    } else {
        Vec::new()
    };
    changed.send_modify(|v| *v = v.wrapping_add(1));
    for response in responses {
        pending.push_back(PendingWrite {
            bytes: response,
            offset: 0,
            reply: None,
        });
    }
}

fn pending_bytes(pending: &VecDeque<PendingWrite>) -> usize {
    pending
        .iter()
        .map(|item| item.bytes.len() - item.offset)
        .sum()
}

const PHONE_SIZE_TTL: Duration = Duration::from_secs(30);

/// Only the PTY worker changes geometry. A phone lease overrides the latest
/// Mac request until release, explicit takeover, or loss of its heartbeat.
struct Geometry {
    current: TerminalSize,
    mac: TerminalSize,
    phone: Option<(String, Instant)>,
    phone_sizing: Arc<AtomicBool>,
    controller_changed: watch::Sender<u64>,
}

impl Geometry {
    fn new(terminal: &Terminal, size: TerminalSize) -> Self {
        Self {
            current: size,
            mac: size,
            phone: None,
            phone_sizing: terminal.0.phone_sizing.clone(),
            controller_changed: terminal.0.controller_changed.clone(),
        }
    }

    fn apply(
        &mut self,
        request: SizeRequest,
        master: &dyn MasterPty,
        output: &Arc<Mutex<Output>>,
        changed: &watch::Sender<u64>,
    ) -> Result<()> {
        let owns = |id: &str| self.phone.as_ref().is_some_and(|(owner, _)| owner == id);
        let (size, phone) = match request {
            SizeRequest::Mac(size) if self.phone.is_some() => {
                self.mac = size;
                return Ok(());
            }
            SizeRequest::Legacy(_) if self.phone.is_some() => return Err(Error::Conflict),
            SizeRequest::Mac(size) | SizeRequest::Legacy(size) => (size, None),
            SizeRequest::Take(id, size) => (size.unwrap_or(self.current), Some(id)),
            SizeRequest::Fit(id, size) if owns(&id) => (size, Some(id)),
            SizeRequest::Renew(id) if owns(&id) => (self.current, Some(id)),
            SizeRequest::Release(id) if owns(&id) => (self.mac, None),
            SizeRequest::Reclaim => (self.mac, None),
            _ => return Err(Error::Conflict),
        };
        if size != self.current {
            master.resize(pty_size(size)).map_err(|_| Error::Closed)?;
            self.current = size;
            output
                .lock()
                .map_err(|_| Error::Closed)?
                .push(TerminalEvent::Resize { size }, 0);
            changed.send_modify(|v| *v = v.wrapping_add(1));
        }
        if phone.is_none() {
            self.mac = size;
        }
        let notify = phone.is_some() != self.phone.is_some();
        self.phone = phone.map(|owner| (owner, Instant::now() + PHONE_SIZE_TTL));
        if notify {
            self.phone_sizing
                .store(self.phone.is_some(), Ordering::Release);
            self.controller_changed
                .send_modify(|v| *v = v.wrapping_add(1));
        }
        Ok(())
    }
}

fn handle_control(
    control: Control,
    master: &dyn MasterPty,
    geometry: &mut Geometry,
    output: &Arc<Mutex<Output>>,
    changed: &watch::Sender<u64>,
    pending_input: &mut VecDeque<PendingWrite>,
    codex_ctrl_c_guard: bool,
) {
    match control {
        Control::Input(bytes, reply) => {
            if !reply.is_closed() {
                let bytes = if codex_ctrl_c_guard {
                    rewrite_codex_ctrl_c(&bytes)
                } else {
                    bytes
                };
                if bytes.is_empty() {
                    let _ = reply.send(Ok(()));
                    return;
                }
                let queued = pending_input
                    .iter()
                    .map(|item| item.bytes.len() - item.offset)
                    .sum::<usize>();
                if queued + bytes.len() > PENDING_WRITE_BYTES {
                    let _ = reply.send(Err(Error::Busy));
                } else {
                    pending_input.push_back(PendingWrite {
                        bytes,
                        offset: 0,
                        reply: Some(reply),
                    });
                }
            }
        }
        Control::Resize(request, reply) => {
            if !reply.is_closed() {
                let _ = reply.send(geometry.apply(request, master, output, changed));
            }
        }
    }
}

/// Apply controls and immediately try their PTY writes before any timed wait.
/// Controls may be admitted after the earlier pending-write pass, so leaving
/// them for the next loop could add the full idle timeout to input latency.
#[allow(clippy::too_many_arguments)]
fn process_controls_and_drain_input(
    receiver: &mut mpsc::Receiver<Control>,
    master: &dyn MasterPty,
    geometry: &mut Geometry,
    output: &Arc<Mutex<Output>>,
    changed: &watch::Sender<u64>,
    pending_input: &mut VecDeque<PendingWrite>,
    writer: &mut dyn Write,
    stop: &AtomicBool,
    codex_ctrl_c_guard: bool,
) {
    // This loop also runs while the PTY is idle. No external timer can race
    // a lease renewal or accidentally restore an older phone's dimensions.
    if geometry
        .phone
        .as_ref()
        .is_some_and(|(_, until)| Instant::now() >= *until)
    {
        let _ = geometry.apply(SizeRequest::Reclaim, master, output, changed);
    }
    while let Ok(control) = receiver.try_recv() {
        handle_control(
            control,
            master,
            geometry,
            output,
            changed,
            pending_input,
            codex_ctrl_c_guard,
        );
    }
    drain_pending_input(writer, stop, pending_input);
}

fn drain_pending_input(
    writer: &mut dyn Write,
    stop: &AtomicBool,
    pending: &mut VecDeque<PendingWrite>,
) {
    for _ in 0..8 {
        let Some(item) = pending.front_mut() else {
            return;
        };
        if stop.load(Ordering::Acquire) {
            return;
        }
        match writer.write(&item.bytes[item.offset..]) {
            Ok(0) => {
                stop.store(true, Ordering::Release);
                return;
            }
            Ok(count) => item.offset += count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => return,
            Err(_) => {
                stop.store(true, Ordering::Release);
                return;
            }
        }
        if item.offset == item.bytes.len() {
            if let Some(reply) = item.reply.take() {
                let _ = reply.send(Ok(()));
            }
            pending.pop_front();
        }
    }
}

#[cfg(target_os = "macos")]
fn process_is_exiting(pid: u32) -> bool {
    // PROC_FLAG_INEXIT from the public Darwin sys/proc_info.h ABI.
    const INEXIT: u32 = 4;
    let mut info = unsafe { std::mem::zeroed::<libc::proc_bsdinfo>() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid as i32,
            libc::PROC_PIDTBSDINFO,
            0,
            (&mut info as *mut libc::proc_bsdinfo).cast(),
            size,
        )
    };
    read == size && info.pbi_pid == pid && info.pbi_flags & INEXIT != 0
}

#[cfg(unix)]
fn terminate(master: &dyn MasterPty, pid: u32) {
    let pid = pid as i32;
    terminate_session(pid, None);
    if let Some(group) = master.process_group_leader().filter(|group| *group > 0) {
        unsafe {
            libc::kill(-group, libc::SIGKILL);
        }
    }
    unsafe {
        libc::kill(-pid, libc::SIGKILL);
    }
}

#[cfg(windows)]
fn terminate(_master: &dyn MasterPty, _pid: u32) {}

#[cfg(unix)]
fn set_nonblocking(master: &dyn MasterPty) -> Result<()> {
    let fd = master.as_raw_fd().ok_or(Error::Closed)?;
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(())
}

#[cfg(unix)]
pub(super) fn terminate_session(session: i32, keep: Option<i32>) {
    for process in processes() {
        if process > 0 && Some(process) != keep && unsafe { libc::getsid(process) } == session {
            unsafe {
                libc::kill(process, libc::SIGKILL);
            }
        }
    }
}

#[cfg(unix)]
fn processes() -> Vec<i32> {
    #[cfg(target_os = "macos")]
    {
        let mut pids = vec![0_i32; 65536];
        let count =
            unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), (pids.len() * 4) as i32) };
        pids.truncate((count.max(0) as usize).min(pids.len()));
        pids
    }
    #[cfg(target_os = "linux")]
    {
        std::fs::read_dir("/proc")
            .into_iter()
            .flatten()
            .filter_map(|entry| entry.ok()?.file_name().to_str()?.parse().ok())
            .take(65536)
            .collect()
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct PartialWriter {
        output: Vec<u8>,
        limit: usize,
        blocked: bool,
    }

    impl Write for PartialWriter {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            if self.blocked {
                return Err(std::io::ErrorKind::WouldBlock.into());
            }
            let count = bytes.len().min(self.limit);
            self.output.extend_from_slice(&bytes[..count]);
            self.blocked = true;
            Ok(count)
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    fn fixture() -> Terminal {
        let (sender, _receiver) = mpsc::channel(32);
        let (notifier, changed) = watch::channel(0);
        let (wake_sender, _wake_receiver) = std::sync::mpsc::sync_channel(1);
        Terminal(Arc::new(Inner {
            epoch: "test-epoch".into(),
            sender,
            output: Arc::new(Mutex::new(
                Output::new(TerminalSize { cols: 80, rows: 24 }).unwrap(),
            )),
            notifier,
            changed,
            stop: Arc::new(AtomicBool::new(false)),
            wake: Wake(wake_sender),
            controller: Mutex::new(None),
            phone_sizing: Arc::new(AtomicBool::new(false)),
            controller_changed: watch::channel(0).0,
            stream_slots: Arc::new(tokio::sync::Semaphore::new(
                super::STREAM_VIEWER_SLOTS as usize,
            )),
        }))
    }

    #[test]
    fn queued_reads_merge_in_order_without_exceeding_one_read_or_losing_close() {
        let (sender, receiver) = std::sync::mpsc::sync_channel(64);
        let mut queue = OutputQueue {
            receiver,
            held: None,
        };
        let mut expected = Vec::new();
        for value in 0..40_u8 {
            let chunk = vec![value; 1000];
            expected.extend_from_slice(&chunk);
            sender.send(ReaderEvent::Output(chunk)).unwrap();
            if value == 5 {
                sender.send(ReaderEvent::Wake).unwrap();
            }
        }
        sender.send(ReaderEvent::Closed).unwrap();
        let mut merged = Vec::new();
        let mut events = 0;
        loop {
            match queue.try_next().expect("close must be delivered") {
                ReaderEvent::Output(bytes) => {
                    assert!(bytes.len() <= PTY_READ_BYTES);
                    merged.extend(bytes);
                    events += 1;
                }
                ReaderEvent::Closed => break,
                ReaderEvent::Wake => {}
            }
        }
        assert_eq!(merged, expected);
        assert_eq!(events, 3);
        assert!(queue.try_next().is_none());
    }

    #[tokio::test]
    async fn activity_wakeup_does_not_finish_an_output_long_poll() {
        let terminal = fixture();
        let read = terminal.read(TerminalQuery {
            after_seq: Some(0),
            wait_ms: Some(1000),
        });
        tokio::pin!(read);
        assert!(futures_util::poll!(&mut read).is_pending());
        terminal.0.notifier.send_modify(|v| *v += 1);
        assert!(futures_util::poll!(&mut read).is_pending());
        terminal.0.output.lock().unwrap().write(b"echo");
        terminal.0.notifier.send_modify(|v| *v += 1);
        let page = read.await.unwrap();
        assert_eq!(page.next_seq, 1);
        assert_eq!(page.events.len(), 1);
    }

    #[tokio::test]
    async fn activity_wakeup_preserves_the_original_timeout() {
        let terminal = fixture();
        let start = Instant::now();
        let read = terminal.read(TerminalQuery {
            after_seq: Some(0),
            wait_ms: Some(30),
        });
        tokio::pin!(read);
        assert!(futures_util::poll!(&mut read).is_pending());
        terminal.0.notifier.send_modify(|v| *v += 1);
        let page = tokio::time::timeout(Duration::from_secs(1), read)
            .await
            .unwrap()
            .unwrap();
        assert!(page.events.is_empty());
        assert!(start.elapsed() >= Duration::from_millis(30));
    }

    #[test]
    fn control_wakeup_is_immediate_and_never_blocks_on_a_full_output_queue() {
        let (sender, receiver) = std::sync::mpsc::sync_channel(1);
        let wake = Wake(sender);
        wake.signal();
        wake.signal();
        assert!(matches!(receiver.try_recv(), Ok(ReaderEvent::Wake)));
        assert!(receiver.try_recv().is_err());
    }

    #[cfg(unix)]
    #[test]
    fn pty_reader_wait_wakes_when_data_arrives_and_on_hangup() {
        use std::io::Read;
        use std::os::fd::AsRawFd;
        use std::os::unix::net::UnixStream;

        let (mut reader, mut writer) = UnixStream::pair().unwrap();
        let fd = reader.as_raw_fd();
        let stop = AtomicBool::new(false);
        let signal = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(10));
            writer.write_all(b"ready").unwrap();
        });
        let started = Instant::now();
        assert!(wait_for_pty_readable(fd, &stop).unwrap());
        assert!(started.elapsed() < Duration::from_millis(100));
        signal.join().unwrap();
        let mut ready = [0; 5];
        reader.read_exact(&mut ready).unwrap();
        assert_eq!(&ready, b"ready");

        let (mut reader, mut writer) = UnixStream::pair().unwrap();
        let fd = reader.as_raw_fd();
        // A buffered read wins over a simultaneous hangup so the last bytes
        // are not discarded when a child exits.
        writer.write_all(b"last").unwrap();
        drop(writer);
        assert!(wait_for_pty_readable(fd, &stop).unwrap());
        let mut last = [0; 4];
        reader.read_exact(&mut last).unwrap();
        assert_eq!(&last, b"last");
        // Some Unix poll implementations report EOF as readable plus HUP;
        // either poll result must lead to a clean zero-byte read or stop.
        if wait_for_pty_readable(fd, &stop).unwrap() {
            assert_eq!(reader.read(&mut ready).unwrap(), 0);
        }

        let (reader, writer) = UnixStream::pair().unwrap();
        let fd = reader.as_raw_fd();
        drop(writer);
        if wait_for_pty_readable(fd, &stop).unwrap() {
            let mut reader = reader;
            assert_eq!(reader.read(&mut ready).unwrap(), 0);
        }
    }

    #[cfg(unix)]
    #[test]
    fn pty_reader_wait_observes_stop_with_bounded_latency() {
        use std::os::fd::AsRawFd;
        use std::os::unix::net::UnixStream;

        let (reader, _writer) = UnixStream::pair().unwrap();
        let fd = reader.as_raw_fd();
        let stop = Arc::new(AtomicBool::new(false));
        let (started_sender, started_receiver) = std::sync::mpsc::channel();
        let reader_stop = stop.clone();
        let waiter = std::thread::spawn(move || {
            started_sender.send(()).unwrap();
            wait_for_pty_readable(fd, &reader_stop).unwrap()
        });
        started_receiver.recv().unwrap();
        std::thread::sleep(Duration::from_millis(10));
        let stopped_at = Instant::now();
        stop.store(true, Ordering::Release);
        assert!(!waiter.join().unwrap());
        assert!(stopped_at.elapsed() < Duration::from_millis(250));
    }

    #[test]
    fn idle_worker_restores_mac_geometry_after_a_missing_phone_heartbeat() {
        let terminal = fixture();
        let mac = terminal.size().unwrap();
        let pair = native_pty_system().openpty(pty_size(mac)).unwrap();
        let mut geometry = Geometry::new(&terminal, mac);
        let phone = TerminalSize { cols: 40, rows: 12 };
        geometry
            .apply(
                SizeRequest::Take("a".into(), Some(phone)),
                pair.master.as_ref(),
                &terminal.0.output,
                &terminal.0.notifier,
            )
            .unwrap();
        assert!(terminal.phone_sizing());
        assert_eq!(pair.master.get_size().unwrap().cols, phone.cols);
        geometry.phone.as_mut().unwrap().1 = Instant::now();

        let (_sender, mut receiver) = mpsc::channel(1);
        process_controls_and_drain_input(
            &mut receiver,
            pair.master.as_ref(),
            &mut geometry,
            &terminal.0.output,
            &terminal.0.notifier,
            &mut VecDeque::new(),
            &mut std::io::sink(),
            &terminal.0.stop,
            false,
        );
        assert!(!terminal.phone_sizing());
        assert_eq!(terminal.size().unwrap(), mac);
        assert_eq!(pair.master.get_size().unwrap().cols, mac.cols);
    }

    #[test]
    fn controls_are_written_before_the_worker_enters_its_idle_wait() {
        let terminal = fixture();
        let size = TerminalSize { cols: 80, rows: 24 };
        let pair = native_pty_system().openpty(pty_size(size)).unwrap();
        let (sender, mut receiver) = mpsc::channel(4);
        let (reply, mut response) = oneshot::channel();
        sender
            .try_send(Control::Input(b"wheel-report".to_vec(), reply))
            .unwrap();
        // Simulate the independent Wake having already been consumed by the
        // reader-event loop before this Input is admitted.
        let (wake_sender, wake_receiver) = std::sync::mpsc::sync_channel(1);
        Wake(wake_sender).signal();
        assert!(matches!(wake_receiver.try_recv(), Ok(ReaderEvent::Wake)));

        let mut geometry = Geometry::new(&terminal, size);
        let mut pending = VecDeque::new();
        let stop = AtomicBool::new(false);
        let mut writer = std::io::Cursor::new(Vec::new());
        process_controls_and_drain_input(
            &mut receiver,
            pair.master.as_ref(),
            &mut geometry,
            &terminal.0.output,
            &terminal.0.notifier,
            &mut pending,
            &mut writer,
            &stop,
            false,
        );

        assert_eq!(writer.into_inner(), b"wheel-report");
        assert!(response.try_recv().unwrap().is_ok());
        assert!(pending.is_empty());
    }

    #[test]
    fn codex_ctrl_c_guard_rewrites_press_and_strips_repeat_or_release() {
        let mut command = CommandBuilder::new("prosperod-rs");
        command.args(["agent-terminal", "--agent", "codex", "--"]);
        assert!(!codex_interrupt_remapped(&command));
        command.args(["-c", super::super::CODEX_INTERRUPT_BINDING]);
        assert!(codex_interrupt_remapped(&command));
        assert_eq!(rewrite_codex_ctrl_c(b"\x03"), b"\x15");
        assert_eq!(rewrite_codex_ctrl_c(b"\x1b[99;5u"), b"\x15");
        assert_eq!(rewrite_codex_ctrl_c(b"\x1b[99;5:1u"), b"\x15");
        assert_eq!(rewrite_codex_ctrl_c(b"\x1b[99:67;5:1u"), b"\x15");
        assert_eq!(rewrite_codex_ctrl_c(b"\x1b[99::99;5:1;3u"), b"\x15");
        assert_eq!(rewrite_codex_ctrl_c(b"\x1b[99;69u"), b"\x15");
        assert_eq!(rewrite_codex_ctrl_c(b"\x1b[27;5;99~"), b"\x15");
        assert!(rewrite_codex_ctrl_c(b"\x1b[99;5:2u").is_empty());
        assert!(rewrite_codex_ctrl_c(b"\x1b[99;5:3u").is_empty());
        assert_eq!(
            rewrite_codex_ctrl_c(b"abc\x1b[99;1u\x04"),
            b"abc\x1b[99;1u\x04"
        );
    }

    #[test]
    fn pending_writer_keeps_unwritten_suffix_on_partial_would_block() {
        let stop = AtomicBool::new(false);
        let mut pending = VecDeque::from([PendingWrite {
            bytes: b"abcdef".to_vec(),
            offset: 0,
            reply: None,
        }]);
        let mut writer = PartialWriter {
            output: Vec::new(),
            limit: 2,
            blocked: false,
        };
        drain_pending_input(&mut writer, &stop, &mut pending);
        assert_eq!(writer.output, b"ab");
        assert_eq!(pending.front().map(|item| item.offset), Some(2));
        assert_eq!(pending.front().unwrap().bytes, b"abcdef");
    }
}
