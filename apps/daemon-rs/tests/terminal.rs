#![cfg(unix)]

use std::time::{Duration, Instant};

use base64::{Engine, engine::general_purpose::STANDARD};
use portable_pty::CommandBuilder;
use prosperod_rs::terminal::{
    Terminal, TerminalEvent, TerminalInput, TerminalQuery, TerminalSize, spawn,
};

fn start(script: &str) -> Terminal {
    let mut command = CommandBuilder::new("/bin/sh");
    command.args(["-c", script]);
    spawn(command, TerminalSize { cols: 80, rows: 24 }).unwrap()
}

async fn wait(terminal: &Terminal) {
    tokio::time::timeout(Duration::from_secs(15), terminal.wait_exited())
        .await
        .unwrap();
}

async fn output(terminal: &Terminal) -> Vec<u8> {
    let mut after = 0;
    let mut output = Vec::new();
    loop {
        let page = terminal
            .read(TerminalQuery {
                after_seq: Some(after),
                wait_ms: Some(100),
            })
            .await
            .unwrap();
        assert!(!page.resync_required);
        for event in page.events {
            if let TerminalEvent::Output { data_b64 } = event {
                output.extend(STANDARD.decode(data_b64).unwrap());
            }
        }
        after = page.next_seq;
        if after == page.latest_seq && page.exited {
            return output;
        }
    }
}

#[tokio::test]
async fn real_pty_preserves_split_unicode_ansi_and_exit_code() {
    let terminal = start(
        r"printf '\033[31m\344'; sleep 0.03; printf '\270\255\360\237\246\200\033[0m'; exit 7",
    );
    wait(&terminal).await;
    assert_eq!(output(&terminal).await, "\x1b[31m中🦀\x1b[0m".as_bytes());
    assert_eq!(
        terminal
            .read(TerminalQuery::default())
            .await
            .unwrap()
            .exit_code,
        Some(7)
    );
}

#[tokio::test]
async fn answers_terminal_queries_after_screen_consumes_split_output() {
    let terminal = start(
        r#"python3 -c 'exec("import os, select, termios, time\nattrs = termios.tcgetattr(0)\nattrs[3] &= ~(termios.ECHO | termios.ICANON)\ntermios.tcsetattr(0, termios.TCSANOW, attrs)\nos.write(1, b\"ab\\x1b[6\")\ntime.sleep(0.03)\nos.write(1, b\"n\\x1b[c\\x1b[0c\\x1b]10;?\\x1b]11;?\")\ndeadline = time.time() + 2\nresponse = b\"\"\nwhile time.time() < deadline and len(response) < 80:\n    ready, _, _ = select.select([0], [], [], max(0, deadline - time.time()))\n    if not ready:\n        break\n    chunk = os.read(0, 1024)\n    if not chunk:\n        break\n    response += chunk\nos.write(1, b\"\\nRESP:\" + response + b\"\\n\")")'"#,
    );
    wait(&terminal).await;
    let bytes = output(&terminal).await;
    let expected = b"\x1b[1;3R\x1b[?6c\x1b[?6c\x1b]10;rgb:c0c0/caca/f5f5\x1b\\\x1b]11;rgb:1a1a/1b1b/2626\x1b\\";
    assert!(
        bytes
            .windows(expected.len())
            .any(|window| window == expected),
        "missing terminal query response in {:?}",
        String::from_utf8_lossy(&bytes)
    );
}

#[tokio::test]
async fn input_is_not_duplicated_and_resize_is_ordered() {
    let terminal =
        start("stty -echo; printf READY; read value; stty size; printf '<%s>' \"$value\"");
    let page = terminal
        .read(TerminalQuery {
            after_seq: Some(0),
            wait_ms: Some(1000),
        })
        .await
        .unwrap();
    assert!(!page.events.is_empty());
    let size = TerminalSize {
        cols: 100,
        rows: 30,
    };
    terminal.resize(size).await.unwrap();
    terminal.resize(size).await.unwrap();
    terminal
        .input(TerminalInput {
            data_b64: STANDARD.encode("中文🦀\n"),
        })
        .await
        .unwrap();
    wait(&terminal).await;
    assert_eq!(
        String::from_utf8(output(&terminal).await).unwrap(),
        "READY30 100\r\n<中文🦀>"
    );
    let page = terminal.read(TerminalQuery::default()).await.unwrap();
    assert_eq!(
        page.events
            .iter()
            .filter(|event| matches!(event, TerminalEvent::Resize { .. }))
            .count(),
        1
    );
}

#[tokio::test]
async fn excess_output_replays_from_disk_and_queries_stay_bounded() {
    let terminal = start("dd if=/dev/zero bs=65536 count=48 2>/dev/null");
    wait(&terminal).await;
    let page = terminal.read(TerminalQuery::default()).await.unwrap();
    assert!(!page.resync_required);
    assert!(!page.events.is_empty());
    assert_eq!(page.floor_seq, 0);
    let mut after = page.floor_seq;
    let mut bytes = 0;
    while after < page.latest_seq {
        let next = terminal
            .read(TerminalQuery {
                after_seq: Some(after),
                wait_ms: None,
            })
            .await
            .unwrap();
        assert!(next.events.len() <= 64);
        let mut page_bytes = 0;
        for event in next.events {
            if let TerminalEvent::Output { data_b64 } = event {
                page_bytes += STANDARD.decode(data_b64).unwrap().len();
            }
        }
        assert!(page_bytes <= 65536);
        bytes += page_bytes;
        assert!(next.next_seq > after);
        after = next.next_seq;
    }
    assert_eq!(bytes, 65536 * 48);
    assert!(
        terminal
            .read(TerminalQuery {
                after_seq: Some(after + 1),
                wait_ms: None
            })
            .await
            .unwrap()
            .resync_required
    );
    assert!(
        terminal
            .read(TerminalQuery {
                after_seq: Some(-1),
                wait_ms: None
            })
            .await
            .is_err()
    );
}

#[tokio::test]
async fn close_wakes_readers_and_cleans_background_and_foreground_jobs() {
    let terminal = start("sleep 60 & echo $!; sleep 60 & echo $!; wait");
    let mut pids = Vec::new();
    let mut after = 0;
    let mut bytes = Vec::new();
    for _ in 0..20 {
        let page = terminal
            .read(TerminalQuery {
                after_seq: Some(after),
                wait_ms: Some(100),
            })
            .await
            .unwrap();
        after = page.next_seq;
        for event in page.events {
            if let TerminalEvent::Output { data_b64 } = event {
                bytes.extend(STANDARD.decode(data_b64).unwrap());
            }
        }
        pids = String::from_utf8_lossy(&bytes)
            .split_whitespace()
            .filter_map(|value| value.parse::<i32>().ok())
            .collect();
        if pids.len() == 2 {
            break;
        }
    }
    assert_eq!(pids.len(), 2);
    let reader = terminal.clone();
    let reading = tokio::spawn(async move {
        let mut cursor = after;
        loop {
            let page = reader
                .read(TerminalQuery {
                    after_seq: Some(cursor),
                    wait_ms: Some(5000),
                })
                .await
                .unwrap();
            if page.exited {
                return page;
            }
            cursor = page.next_seq;
        }
    });
    let started = Instant::now();
    terminal.stop();
    wait(&terminal).await;
    assert!(reading.await.unwrap().exited);
    assert!(started.elapsed() < Duration::from_millis(500));
    for pid in pids {
        for _ in 0..100 {
            if unsafe { libc::kill(pid, 0) } != 0 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert_ne!(unsafe { libc::kill(pid, 0) }, 0, "child {pid} survived");
    }
}

#[tokio::test]
async fn rejects_invalid_input_and_dimensions() {
    let terminal = start("sleep 60");
    assert!(
        terminal
            .input(TerminalInput {
                data_b64: "!".into()
            })
            .await
            .is_err()
    );
    assert!(
        terminal
            .input(TerminalInput {
                data_b64: STANDARD.encode(vec![b'x'; 8193])
            })
            .await
            .is_err()
    );
    assert!(
        terminal
            .resize(TerminalSize { cols: 0, rows: 24 })
            .await
            .is_err()
    );
    terminal.stop();
    wait(&terminal).await;
    assert!(
        terminal
            .input(TerminalInput {
                data_b64: STANDARD.encode("x")
            })
            .await
            .is_err()
    );
}

#[tokio::test]
async fn backpressure_stops_the_session_and_never_recommends_replaying_partial_input() {
    let terminal = start("stty raw -echo; printf READY; sleep 60");
    let page = terminal
        .read(TerminalQuery {
            after_seq: Some(0),
            wait_ms: Some(1000),
        })
        .await
        .unwrap();
    assert!(!page.events.is_empty());
    let input_terminal = terminal.clone();
    let input = tokio::spawn(async move {
        input_terminal
            .input(TerminalInput {
                data_b64: STANDARD.encode(vec![b'x'; 8192]),
            })
            .await
    });
    tokio::time::sleep(Duration::from_millis(100)).await;
    terminal.stop();
    wait(&terminal).await;
    let result = tokio::time::timeout(Duration::from_secs(2), input)
        .await
        .unwrap()
        .unwrap();
    assert!(result.is_err());
}

#[tokio::test]
async fn dropping_the_last_handle_terminates_the_owned_process() {
    let terminal = start("echo $$; sleep 60");
    let page = terminal
        .read(TerminalQuery {
            after_seq: Some(0),
            wait_ms: Some(1000),
        })
        .await
        .unwrap();
    let bytes: Vec<_> = page
        .events
        .into_iter()
        .filter_map(|event| match event {
            TerminalEvent::Output { data_b64 } => Some(STANDARD.decode(data_b64).unwrap()),
            _ => None,
        })
        .flatten()
        .collect();
    let pid: i32 = String::from_utf8(bytes).unwrap().trim().parse().unwrap();
    drop(terminal);
    for _ in 0..100 {
        if unsafe { libc::kill(pid, 0) } != 0 {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("owned terminal process survived handle disposal");
}

#[tokio::test]
async fn live_pty_recovers_unicode_and_links_after_history_is_trimmed() {
    let terminal = start(
        r#"stty -echo; printf 'é 👩‍💻 ❤️ \033]8;;https://example.com\007link\033]8;;\007'; dd if=/dev/zero bs=65536 count=24 2>/dev/null; printf '\r\nREADY'; read value; printf '\r\ncontinued:%s' "$value""#,
    );
    let snapshot = tokio::time::timeout(Duration::from_secs(15), async {
        loop {
            if let Some(snapshot) = terminal.snapshot().unwrap() {
                let bytes = STANDARD.decode(&snapshot.data_b64).unwrap();
                if bytes.windows(5).any(|part| part == b"READY") {
                    break snapshot;
                }
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    let page = terminal.read(TerminalQuery::default()).await.unwrap();
    assert!(!page.resync_required);
    assert_eq!(page.floor_seq, 0);
    assert!(!page.exited);
    let mut restored = prosperod_rs::terminal::screen::Screen::new(snapshot.size);
    restored.process(&STANDARD.decode(&snapshot.data_b64).unwrap());
    assert!(restored.visible_tail_text(24).contains("é 👩‍💻 ❤️ link"));
    terminal
        .input(TerminalInput {
            data_b64: STANDARD.encode("恢复\n"),
        })
        .await
        .unwrap();
    wait(&terminal).await;
    let tail = terminal
        .read(TerminalQuery {
            after_seq: Some(snapshot.seq),
            wait_ms: None,
        })
        .await
        .unwrap();
    assert!(!tail.resync_required);
    for event in tail.events {
        if let TerminalEvent::Output { data_b64 } = event {
            restored.process(&STANDARD.decode(data_b64).unwrap());
        }
    }
    assert!(restored.visible_tail_text(24).contains("continued:恢复"));
    let latest = terminal.snapshot().unwrap().unwrap();
    let mut expected = prosperod_rs::terminal::screen::Screen::new(latest.size);
    expected.process(&STANDARD.decode(latest.data_b64).unwrap());
    assert_eq!(
        restored.visible_tail_text(24),
        expected.visible_tail_text(24)
    );
    assert_eq!(restored.cursor_position(), expected.cursor_position());
}

#[tokio::test]
async fn raw_codex_input_matches_the_bytes_sent_by_the_terminal() {
    // The launcher name alone must not install a key remapping. Use a raw
    // reader so the line discipline can't consume Ctrl-C or edit pasted text.
    let input = [
        "\x03",
        "\x15",
        "\x1b[99;5u",
        "\x1b[200~粘贴 👩‍💻\x1b[201~",
        "\x1b[1;3D",
        "\x1b[<0;3;4M",
    ];
    let expected = input.concat();
    let mut command = CommandBuilder::new("python3");
    command.args([
        "-B",
        "-c",
        r#"import os, signal, sys, tty
signal.alarm(8)
tty.setraw(0)
os.write(1, b'READY')
data = b''
while len(data) < int(sys.argv[1]):
    data += os.read(0, 1024)
os.write(1, data.hex().encode())
"#,
        &expected.len().to_string(),
        "--agent",
        "codex",
    ]);
    let terminal = spawn(command, TerminalSize { cols: 80, rows: 24 }).unwrap();
    let page = terminal
        .read(TerminalQuery {
            after_seq: Some(0),
            wait_ms: Some(5000),
        })
        .await
        .unwrap();
    assert!(!page.events.is_empty() && !page.exited);
    for piece in input {
        terminal
            .input(TerminalInput {
                data_b64: STANDARD.encode(piece),
            })
            .await
            .unwrap();
    }
    wait(&terminal).await;
    let hex = expected
        .bytes()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();
    assert_eq!(output(&terminal).await, format!("READY{hex}").as_bytes());
}
