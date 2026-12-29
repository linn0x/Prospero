#![cfg(target_os = "macos")]

use base64::{Engine, engine::general_purpose::STANDARD};
use prosperod_rs::{
    terminal::{CreateTerminal, TerminalEvent, TerminalQuery, TerminalSize, runtime::Terminals},
    worker::Database,
};

#[tokio::test]
async fn daemon_shell_matches_a_direct_login_pty() {
    use portable_pty::{CommandBuilder, PtySize, native_pty_system};
    use std::io::{BufRead, BufReader, Write};

    // Run in a separate test process so login files and PATH are isolated
    // without mutating the process environment under other tests.
    let Ok(home) = std::env::var("PROSPERO_TEST_ZSH_HOME") else {
        let root = tempfile::tempdir().unwrap();
        let home = root.path().canonicalize().unwrap();
        std::fs::write(
            home.join(".zprofile"),
            "export PATH=\"$HOME/login-bin:$PATH\"\n",
        )
        .unwrap();
        std::fs::write(
            home.join(".zshrc"),
            r#"[[ -o login && -o interactive && -t 0 && -t 1 ]] || exit 3
print -r -- "LOGIN|$SHELL|$LANG|$TERM|$COLORTERM|$PATH|$PWD|$LINES|$COLUMNS|中文🦀"
stty size
print -r -- END_LOGIN
read -t 5 -r
exit 0
"#,
        )
        .unwrap();
        let status = std::process::Command::new(std::env::current_exe().unwrap())
            .env_clear()
            .env("PROSPERO_TEST_ZSH_HOME", &home)
            .env("HOME", &home)
            .env("ZDOTDIR", &home)
            .env("TMPDIR", &home)
            .env("SHELL", "/bin/zsh")
            .env("LANG", "zh_CN.UTF-8")
            .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
            .args([
                "--exact",
                "daemon_shell_matches_a_direct_login_pty",
                "--nocapture",
            ])
            .status()
            .unwrap();
        assert!(status.success());
        return;
    };
    let home = std::path::PathBuf::from(home);
    let mut command = CommandBuilder::new("/bin/zsh");
    command.arg("-l");
    command.cwd(&home);
    command.env("TERM", "xterm-256color");
    command.env("COLORTERM", "truecolor");
    let pair = native_pty_system()
        .openpty(PtySize {
            cols: 91,
            rows: 27,
            pixel_width: 0,
            pixel_height: 0,
        })
        .unwrap();
    let mut child = pair.slave.spawn_command(command).unwrap();
    drop(pair.slave);
    // Read before the slave exits. macOS may drop the unread tail on close.
    let mut reader = BufReader::new(pair.master.try_clone_reader().unwrap());
    let mut direct = String::new();
    while !direct.contains("END_LOGIN") && reader.read_line(&mut direct).unwrap() != 0 {}
    pair.master.take_writer().unwrap().write_all(b"\n").unwrap();
    assert!(child.wait().unwrap().success());

    let db = Database::open(home.join("data")).await.unwrap();
    let runtime = Terminals::new(db.clone());
    let head = runtime
        .create(CreateTerminal {
            title: "login".into(),
            workspace: home.to_str().unwrap().into(),
            size: TerminalSize { cols: 91, rows: 27 },
            agent: None,
            command: None,
            account_id: None,
            model: None,
            effort: None,
            approval_policy: None,
        })
        .await
        .unwrap();
    let mut bytes = Vec::new();
    let mut after = 0;
    tokio::time::timeout(std::time::Duration::from_secs(10), async {
        loop {
            let page = runtime
                .read(
                    head.id.clone(),
                    TerminalQuery {
                        after_seq: Some(after),
                        wait_ms: Some(1000),
                    },
                )
                .await
                .unwrap();
            after = page.next_seq;
            for event in page.events {
                if let TerminalEvent::Output { data_b64 } = event {
                    bytes.extend(STANDARD.decode(data_b64).unwrap());
                }
            }
            if page.exited || bytes.windows(9).any(|s| s == b"END_LOGIN") {
                break;
            }
        }
    })
    .await
    .unwrap();
    let hosted = String::from_utf8(bytes).unwrap();
    fn report(text: &str) -> &str {
        text.split_once("LOGIN|")
            .unwrap()
            .1
            .split_once("END_LOGIN")
            .unwrap()
            .0
    }
    assert!(report(&direct).contains("login-bin:"));
    assert!(report(&direct).contains("|27|91|中文🦀"));
    assert_eq!(report(&hosted), report(&direct));
    runtime.shutdown().await.unwrap();
    db.shutdown().await.unwrap();
}
