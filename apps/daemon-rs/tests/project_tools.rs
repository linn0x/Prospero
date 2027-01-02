use prosperod_rs::project::{
    all_files, git_apply, git_branches, git_diff, git_patch, git_review, git_stage, git_status,
    git_switch, git_sync,
};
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

/// One hunk of a file's patch, as a patch of its own.
fn hunk(patch: &str, which: usize) -> String {
    let at = patch.find("\n@@ ").unwrap() + 1;
    let head = &patch[..at];
    let hunks = patch[at..]
        .split("\n@@ ")
        .enumerate()
        .map(|(n, part)| {
            if n == 0 {
                part.to_owned()
            } else {
                format!("@@ {part}")
            }
        })
        .collect::<Vec<_>>();
    let mut out = format!("{head}{}", hunks[which]);
    if !out.ends_with('\n') {
        out.push('\n');
    }
    out
}

#[tokio::test]
async fn a_review_holds_every_change_and_parts_of_it_are_taken() {
    let folder = repository();
    let top = folder.path();
    let root = top.join("sub");
    let lines = |first: &str, last: &str| {
        let middle = (2..20).map(|n| format!("{n}\n")).collect::<String>();
        format!("{first}\n{middle}{last}\n")
    };
    fs::write(top.join("sub/long.txt"), lines("1", "20")).unwrap();
    git(top, &["add", "."]);
    git(top, &["commit", "-qm", "a long file"]);
    fs::write(top.join("sub/long.txt"), lines("one", "twenty")).unwrap();
    fs::write(top.join("top.txt"), "top\nmore\n").unwrap();
    fs::write(top.join("sub/名字 new.txt"), "new\n").unwrap();

    let (all, cut, base) = git_review(root.clone(), "worktree").await.unwrap();
    assert!(!cut && base.is_none());
    for name in ["sub/long.txt", "top.txt", "sub/名字 new.txt"] {
        assert!(all.contains(&format!("+++ b/{name}")), "{name}: {all}");
    }
    assert_eq!(all.matches("\n@@ ").count(), 4, "{all}");
    assert_eq!(git_review(root.clone(), "staged").await.unwrap().0, "");
    assert!(git_review(root.clone(), "else").await.is_err());

    // The first of the two hunks of one file goes into the index alone.
    let (file, _) = git_patch(root.clone(), "sub/long.txt".into(), false)
        .await
        .unwrap();
    git_apply(root.clone(), hunk(&file, 0), "stage")
        .await
        .unwrap();
    let (staged, _, _) = git_review(root.clone(), "staged").await.unwrap();
    assert!(
        staged.contains("+one") && !staged.contains("+twenty"),
        "{staged}"
    );
    let (left, _, _) = git_review(root.clone(), "worktree").await.unwrap();
    assert!(left.contains("+twenty") && !left.contains("+one"), "{left}");

    // And out of it again; then the other one is undone in the folder.
    git_apply(root.clone(), hunk(&staged, 0), "unstage")
        .await
        .unwrap();
    assert_eq!(git_review(root.clone(), "staged").await.unwrap().0, "");
    git_apply(root.clone(), hunk(&file, 1), "discard")
        .await
        .unwrap();
    assert_eq!(
        fs::read_to_string(top.join("sub/long.txt")).unwrap(),
        lines("one", "20")
    );

    // A patch that no longer fits changes nothing, and a file git does not
    // know is never removed.
    assert!(
        git_apply(root.clone(), hunk(&file, 1), "discard")
            .await
            .is_err()
    );
    let (new, _) = git_patch(root.clone(), "sub/名字 new.txt".into(), false)
        .await
        .unwrap();
    assert!(
        git_apply(root.clone(), new.clone(), "discard")
            .await
            .is_err()
    );
    assert!(top.join("sub/名字 new.txt").exists());
    assert!(
        git_apply(root.clone(), "rm -rf /".into(), "stage")
            .await
            .is_err()
    );
    assert!(git_apply(root.clone(), new, "else").await.is_err());
}

#[tokio::test]
async fn branches_are_listed_made_and_sent() {
    let folder = repository();
    let top = folder.path().to_path_buf();
    let remote = tempfile::tempdir().unwrap();
    git(remote.path(), &["init", "-q", "--bare"]);
    let first = git_branches(top.clone()).await.unwrap();
    let main = first["current"].as_str().unwrap().to_owned();
    assert_eq!(first["branches"].as_array().unwrap().len(), 1);
    assert!(first["web"].is_null() && first["base"].is_null());

    git(
        &top,
        &["remote", "add", "origin", remote.path().to_str().unwrap()],
    );
    let said = git_sync(top.clone(), "push").await.unwrap();
    assert!(!said.is_empty());
    assert_eq!(
        git_status(String::new(), top.clone()).await.unwrap().ahead,
        0
    );

    git_switch(top.clone(), "feature/login".into(), true)
        .await
        .unwrap();
    fs::write(top.join("top.txt"), "top\nfeature\n").unwrap();
    git(&top, &["commit", "-qam", "feature"]);
    fs::write(top.join("sub/a.txt"), "changed\n").unwrap();
    let now = git_branches(top.clone()).await.unwrap();
    assert_eq!(now["current"], "feature/login");
    assert_eq!(now["branches"].as_array().unwrap().len(), 2);
    assert_eq!(now["base"], format!("origin/{main}"));

    // Since the branch left: what was committed on it and what is not yet.
    let (since, _, base) = git_review(top.clone(), "branch").await.unwrap();
    assert_eq!(base.as_deref(), Some(format!("origin/{main}").as_str()));
    assert!(
        since.contains("+feature") && since.contains("+changed"),
        "{since}"
    );

    // Changes that would be lost keep the branch; a name that git refuses is refused.
    assert!(git_switch(top.clone(), "-f".into(), false).await.is_err());
    assert!(git_switch(top.clone(), "a..b".into(), true).await.is_err());
    assert!(
        git_switch(top.clone(), "missing".into(), false)
            .await
            .is_err()
    );
    git(&top, &["checkout", "-q", "--", "sub/a.txt"]);
    git_switch(top.clone(), main.clone(), false).await.unwrap();
    assert_eq!(
        git_branches(top.clone()).await.unwrap()["current"],
        main.as_str()
    );
    assert!(git_sync(top.clone(), "pull").await.is_ok());
    assert!(git_sync(top, "else").await.is_err());
}
