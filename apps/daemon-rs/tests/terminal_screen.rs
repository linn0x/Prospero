use base64::{Engine, engine::general_purpose::STANDARD};
use prosperod_rs::terminal::{TerminalSize, screen::Screen};

#[test]
fn reconnect_restores_latest_title_and_cwd_without_replaying_side_effects() {
    let mut screen = Screen::new(TerminalSize { cols: 80, rows: 24 });
    for byte in concat!(
        "\x1b]0;old\x07\x1b]2;中文; editor\x1b\\",
        "\x1b]7;file:///old\x1b\\\x1b]7;file:///work%20tree\x07",
        "\x1b]9;notify\x07\x1b]52;c;YQ==\x07\x07",
    )
    .bytes()
    {
        screen.process(&[byte]);
    }
    let snapshot = |screen: &Screen| {
        String::from_utf8(
            STANDARD
                .decode(screen.snapshot(1).unwrap().data_b64)
                .unwrap(),
        )
        .unwrap()
    };
    let ansi = snapshot(&screen);
    assert!(ansi.contains("\x1b]2;中文; editor\x1b\\"));
    assert!(ansi.contains("\x1b]7;file:///work%20tree\x1b\\"));
    for stale in ["old", "notify", "YQ==", "\x07"] {
        assert!(!ansi.contains(stale));
    }
    screen.process(b"\x1b]0;\x07");
    assert!(snapshot(&screen).contains("\x1b]2;\x1b\\"));
    screen.process(b"\x1bc");
    let reset = snapshot(&screen);
    assert!(!reset.contains("\x1b]2;") && !reset.contains("\x1b]7;"));
}

#[test]
fn reconnect_restores_nested_keyboard_modes_in_both_buffers() {
    let size = TerminalSize { cols: 80, rows: 24 };
    let mut screen = Screen::new(size);
    screen.process(b"\x1b[>1u\x1b[>5u\x1b[?1049h\x1b[>7u\x1b[>0u");
    let mut restored = Screen::new(size);
    restored.process(
        &STANDARD
            .decode(screen.snapshot(1).unwrap().data_b64)
            .unwrap(),
    );
    assert_eq!(restored.kitty_keyboard_flags(), 0);
    for (sequence, expected) in [
        ("\x1b[<u", 7),
        ("\x1b[?1049l", 5),
        ("\x1b[<u", 1),
        ("\x1b[<u", 0),
    ] {
        restored.process(sequence.as_bytes());
        assert_eq!(restored.kitty_keyboard_flags(), expected);
    }
}

#[test]
fn emoji_sequences_keep_native_cell_width_after_split_reads_and_restore() {
    let size = TerminalSize { cols: 32, rows: 6 };
    for (text, width) in [
        ("中文", 4),
        ("👩‍💻", 2),
        ("👍🏻", 2),
        ("❤️", 2),
        ("é", 1),
        ("🇨🇳", 2),
    ] {
        let mut screen = Screen::new(size);
        for byte in text.as_bytes() {
            screen.process(&[*byte]);
        }
        assert_eq!(screen.cursor_position(), (0, width), "{text}");
        let mut restored = Screen::new(size);
        restored.process(
            &STANDARD
                .decode(screen.snapshot(1).unwrap().data_b64)
                .unwrap(),
        );
        restored.process(b"!");
        assert_eq!(restored.cursor_position(), (0, width + 1), "{text}");
        assert!(
            restored
                .visible_tail_text(6)
                .starts_with(&format!("{text}!"))
        );
    }
}

#[test]
fn codex_activity_markers_preserve_checkpoint_and_cursor() {
    for terminator in ["\x07", "\x1b\\"] {
        let size = TerminalSize { cols: 80, rows: 24 };
        let mut screen = Screen::new(size);
        screen.process(b"previous\r\n");
        // Markers can be split across PTY reads.
        screen.process(b"\x1b]7501;state=work");
        screen.process(format!("ing:app=codex{terminator}latest").as_bytes());
        screen.process(format!("\x1b]7501;state=idle:app=codex{terminator}").as_bytes());
        let snapshot = screen.snapshot(42).unwrap();
        let bytes = STANDARD.decode(snapshot.data_b64).unwrap();
        assert!(!String::from_utf8_lossy(&bytes).contains("7501"));
        let mut restored = Screen::new(size);
        restored.process(&bytes);
        assert_eq!(restored.visible_tail_text(24), screen.visible_tail_text(24));
        assert_eq!(restored.cursor_position(), screen.cursor_position());
        // Unsupported palette changes must still require lossless replay.
        screen.process(b"\x1b]4;1;rgb:ff/00/00\x07");
        assert!(screen.snapshot(43).is_err());
    }
}

#[test]
fn bounded_scrollback_and_pending_controls_do_not_grow_with_stream_length() {
    let mut screen = Screen::new(TerminalSize { cols: 80, rows: 24 });
    for _ in 0..1000 {
        screen.process(b"line\r\nline\r\nline\r\n");
    }
    let snapshot = screen.snapshot(3000).unwrap();
    assert!(snapshot.data_b64.len() < 1_000_000);
    screen.process(b"\x1b]0;");
    screen.process(&vec![b'x'; 65536]);
    assert!(screen.snapshot(3001).is_err());
    screen.process(b"\x07\x1bcreset");
    assert!(
        String::from_utf8(
            STANDARD
                .decode(screen.snapshot(3002).unwrap().data_b64)
                .unwrap()
        )
        .unwrap()
        .contains("reset")
    );
}

#[test]
fn malformed_utf8_is_processed_and_oversized_screens_are_refused() {
    let mut screen = Screen::new(TerminalSize { cols: 80, rows: 24 });
    screen.process(&vec![0xff; 16384]);
    assert!(screen.snapshot(1).is_ok());
    screen.resize(TerminalSize {
        cols: 3000,
        rows: 1000,
    });
    assert!(screen.snapshot(2).is_err());
}

#[test]
fn legal_wide_resize_keeps_snapshot_content() {
    let mut screen = Screen::new(TerminalSize { cols: 80, rows: 24 });
    screen.process(b"before");
    screen.resize(TerminalSize {
        cols: 500,
        rows: 300,
    });
    screen.process(b"wide");
    let snapshot = screen.snapshot(2).unwrap();
    let restored = String::from_utf8(STANDARD.decode(snapshot.data_b64).unwrap()).unwrap();
    assert!(restored.contains("before"));
    assert!(restored.contains("wide"));
}

#[test]
fn snapshot_normalizes_truecolor_and_tab_controls_for_xterm() {
    let mut screen = Screen::new(TerminalSize { cols: 16, rows: 2 });
    screen.process(b"\x1b[38:2:10:20:30mred\x1b[0m\x1b[3g\x1b[5G\x1bH\x1b[1G");
    let ansi = String::from_utf8(
        STANDARD
            .decode(screen.snapshot(7).unwrap().data_b64)
            .unwrap(),
    )
    .unwrap();
    assert!(ansi.contains("\x1b[38;2;10;20;30m"), "{ansi:?}");
    assert!(!ansi.contains("38:2:10:20:30"), "{ansi:?}");
    assert!(ansi.contains("\x1bH"), "{ansi:?}");
    assert!(!ansi.contains('W'), "{ansi:?}");
}

#[test]
fn protected_cells_and_selective_erase_refuse_snapshot() {
    let mut protected = Screen::new(TerminalSize { cols: 16, rows: 2 });
    protected.process(b"\x1b[1\"qprotected");
    assert!(protected.snapshot(8).is_err());

    let mut selective = Screen::new(TerminalSize { cols: 16, rows: 2 });
    selective.process(b"text\x1b[?2K");
    assert!(selective.snapshot(9).is_err());
}

#[test]
fn grapheme_clustering_and_kitty_keyboard_modes_preserve_checkpoint() {
    let size = TerminalSize { cols: 80, rows: 24 };
    let mut screen = Screen::new(size);
    screen.process(b"\x1b[?2027h\x1b[>5uprimary\r\n\x1b[?1049h\x1b[>7ualternate");
    assert_eq!(screen.kitty_keyboard_flags(), 7);
    assert!(screen.mode_enabled(2027));
    assert!(screen.mode_enabled(1049));

    let snapshot = screen.snapshot(10).unwrap();
    let bytes = STANDARD.decode(snapshot.data_b64).unwrap();
    let ansi = String::from_utf8_lossy(&bytes);
    assert!(ansi.contains("\x1b[?2027h"), "{ansi:?}");
    assert!(ansi.contains("\x1b[>7u"), "{ansi:?}");

    let mut restored = Screen::new(size);
    restored.process(&bytes);
    assert_eq!(restored.kitty_keyboard_flags(), 7);
    assert!(restored.mode_enabled(2027));
    assert!(restored.mode_enabled(1049));
    assert_eq!(restored.visible_tail_text(24), screen.visible_tail_text(24));

    // Popping alt-screen Kitty keyboard and leaving alt-screen restores primary Kitty flags (5).
    restored.process(b"\x1b[<u\x1b[?1049l");
    assert_eq!(restored.kitty_keyboard_flags(), 5);
}

#[test]
fn agent_tui_notifications_progress_pointer_and_large_clipboard_preserve_checkpoints() {
    for terminator in ["\x07", "\x1b\\"] {
        let size = TerminalSize { cols: 80, rows: 24 };
        let mut screen = Screen::new(size);
        screen.process(b"agent prompt\r\n");
        for osc in [
            "9;4;3",
            "9;4;1;50",
            "9;4;0",
            "9;Turn finished",
            "22;pointer",
            "22;default",
            "99;i=1:d=0;Done",
            "777;notify;Codex;Completed",
            "12;?",
            "4;1;?",
            "110",
            "111",
            "112",
        ] {
            screen.process(format!("\x1b]{osc}{terminator}").as_bytes());
        }
        // Oversized OSC 52 clipboard copy (> 8 KiB) refuses checkpoint mid-sequence,
        // then recovers once terminated.
        screen.process(b"\x1b]52;c;");
        screen.process(&vec![b'A'; 24_000]);
        assert!(screen.snapshot(11).is_err());
        screen.process(terminator.as_bytes());
        screen.process(b"after copy");

        let snapshot = screen.snapshot(12).expect("checkpoint remains compatible");
        let bytes = STANDARD.decode(snapshot.data_b64).unwrap();
        let mut restored = Screen::new(size);
        restored.process(&bytes);
        assert_eq!(restored.visible_tail_text(24), screen.visible_tail_text(24));
        assert_eq!(restored.cursor_position(), screen.cursor_position());
    }
}
