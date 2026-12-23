use prosperod_rs::project::{all_files, git_diff, git_patch, git_stage, git_status};
use std::{fs, path::Path, process::Command};

fn git(root: &Path, args: &[&str]) {
    let output = Command::new("git")
        .args(["-c", "user.name=test", "-c", "user.email=test@example.com"])
        .args(args)
        .current_dir(root)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
}

fn repository() -> tempfile::TempDir {
    let folder = tempfile::tempdir().unwrap();
    let root = folder.path();
    git(root, &["init", "-q"]);
    fs::create_dir(root.join("sub")).unwrap();
    fs::write(root.join("top.txt"), "top\n").unwrap();
    fs::write(root.join("sub/a.txt"), "one\n-- two\nthree\n").unwrap();
    fs::write(root.join("sub/old.txt"), "1\n2\n3\n4\n5\n6\n7\n8\n").unwrap();
    git(root, &["add", "."]);
    git(root, &["commit", "-qm", "initial"]);
    folder
}

/// The project may be the repository or a folder inside it.
#[tokio::test]
async fn patches_and_staging_work_from_the_top_and_from_a_folder() {
    for inside in ["", "sub"] {
        let folder = repository();
        let top = folder.path();
        let root = top.join(inside);
        fs::write(top.join("sub/a.txt"), "one\nthree\n").unwrap();
        fs::write(top.join("sub/new.txt"), "new\n").unwrap();
        let patch = |path: &str, staged| git_patch(root.clone(), path.into(), staged);

        let (text, cut) = patch("sub/a.txt", false).await.unwrap();
        assert!(!cut);
        assert!(text.contains("@@ -1,3 +1,2 @@"), "{text}");
        assert!(text.contains("\n--- two\n"), "{text}");
        assert_eq!(patch("sub/a.txt", true).await.unwrap().0, "");
        let (text, _) = patch("sub/new.txt", false).await.unwrap();
        assert!(text.contains("@@ -0,0 +1 @@\n+new"), "{text}");
        let short = git_diff("s".into(), root.clone(), "sub/a.txt".into(), false)
            .await
            .unwrap();
        assert!(!short.patch.contains("@@ -1"), "{}", short.patch);

        git_stage(root.clone(), vec!["sub/a.txt".into()], false)
            .await
            .unwrap();
        assert!(
            patch("sub/a.txt", true)
                .await
                .unwrap()
                .0
                .contains("--- two")
        );
        git_stage(root.clone(), vec!["sub/a.txt".into()], true)
            .await
            .unwrap();
        assert_eq!(patch("sub/a.txt", true).await.unwrap().0, "");
    }
}

#[tokio::test]
async fn a_staged_rename_can_be_staged_again_and_unstaged() {
    let folder = repository();
    let root = folder.path().to_path_buf();
    git(&root, &["mv", "sub/old.txt", "sub/ren.txt"]);
    fs::write(root.join("sub/ren.txt"), "1\n2\n3\n4\n5\n6\n7\n8\n9\n").unwrap();
    let both = vec!["sub/ren.txt".to_owned(), "sub/old.txt".to_owned()];
    let (text, _) = git_patch(root.clone(), "sub/ren.txt".into(), true)
        .await
        .unwrap();
    assert!(text.contains("rename from sub/old.txt"), "{text}");
    let (text, _) = git_patch(root.clone(), "sub/ren.txt".into(), false)
        .await
        .unwrap();
    assert!(text.contains("+9"), "{text}");
    git_stage(root.clone(), both.clone(), false).await.unwrap();
    let status = git_status(String::new(), root.clone()).await.unwrap();
    assert_eq!(status.files.len(), 1);
    assert_eq!(status.files[0].index, "R");
    assert_eq!(status.files[0].worktree, " ");
    git_stage(root.clone(), both, true).await.unwrap();
    assert!(!git_status(String::new(), root).await.unwrap().staged);
}

#[tokio::test]
async fn file_names_come_from_git_or_from_the_folder() {
    let folder = repository();
    let root = folder.path();
    fs::write(root.join(".gitignore"), "hidden.txt\n").unwrap();
    fs::write(root.join("hidden.txt"), "x").unwrap();
    fs::write(root.join("sub/new.txt"), "x").unwrap();
    let (names, cut) = all_files(root.to_path_buf()).await.unwrap();
    assert!(!cut);
    assert_eq!(
        names,
        [
            ".gitignore",
            "sub/a.txt",
            "sub/new.txt",
            "sub/old.txt",
            "top.txt"
        ]
    );

    let plain = tempfile::tempdir().unwrap();
    fs::create_dir_all(plain.path().join("deep/er")).unwrap();
    fs::create_dir_all(plain.path().join("node_modules")).unwrap();
    fs::write(plain.path().join("deep/er/b.txt"), "x").unwrap();
    fs::write(plain.path().join("node_modules/c.txt"), "x").unwrap();
    fs::write(plain.path().join("a.txt"), "x").unwrap();
    let (names, cut) = all_files(plain.path().to_path_buf()).await.unwrap();
    assert!(!cut);
    assert_eq!(names, ["a.txt", "deep/er/b.txt"]);
}
