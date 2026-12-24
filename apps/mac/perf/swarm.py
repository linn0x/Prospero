#!/usr/bin/env python3
"""Swarms: a team with its board, members and pictures, and a blackboard.
Isolated, with a fake agent. swarm.py [dark|light] [zh|en]"""
import json, subprocess, sys, pathlib, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/hello.txt": "hello\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T; root = str(a.project); act = lambda kind, **more: a.call("/v1/swarms", {"kind": kind, **more})
    git = lambda *args: subprocess.run(["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@example.com", *args], check=True, capture_output=True)
    git("init"); git("add", "."); git("commit", "-m", "start")
    subprocess.run(["sips", "-s", "format", "png", "-z", "600", "900", str(pathlib.Path(__file__).resolve().parent.parent / "Resources/AppIcon-1024.png"), "--out", root + "/login.png"], check=True, capture_output=True)
    tabs = lambda: [i for g in a.prefs()["windows"][0]["groups"].values() for t in g["tabs"] for i in [t["focused"]]]

    a.choose(T("Workspace Actions", "工作区更多操作"), "%" + T("New Swarm…", "新建 Swarm…")); a.offers(T("Start Swarm", "启动 Swarm"))
    a.press(f":{T('Goal', '目标')}={T('Rebuild the login page and test it', '重做登录页并补上测试')}"); a.fill(T("Name", "名称"), T("Login page", "登录页改版"), enter=False); a.shot("form"); a.press(T("Start Swarm", "启动 Swarm"))
    a.sees(T("Goal", "目标"), T("The coordinator is still dividing", "协调者正在拆分"), seconds=20); swarm = a.call("/v1/swarms")["swarms"][0]; sid = swarm["id"]
    a.until(lambda: tabs() == ["swarm:" + sid], f"only the swarm among the tabs"); a.ok("new swarm")

    act("overview_set", swarmId=sid, caller="coordinator", overview={"goalTitle": T("A login that works", "可靠的登录"), "goalLine": T("New page, old addresses, tests", "新页面，保留旧地址，补上测试"), "tasks": {"a1": "Build the form (ui)", "a2": "Session API (backend)"}, "threads": [{"id": "ui", "title": T("Page", "页面"), "goal": T("What people see", "用户看到的部分"), "tasks": ["a1"]}, {"id": "api", "title": "API", "goal": "", "tasks": ["a2"]}]})
    a.sees("Build the form (ui)")
    a.press(T("Add Member", "加成员")); a.fill(T("Name", "名称"), "UI", enter=False); a.press(f":{T('Task', '任务')}=Build the form"); a.shot("member-form"); a.press(T("Add", "添加"))
    a.offers("ui", seconds=25); act("add", swarmId=sid, name="backend", brief="Session API", agent="claude", workspace="branch", addedBy="user")
    a.offers("backend"); a.until(lambda: tabs() == ["swarm:" + sid], "no tabs for members"); assert "[Swarm]" not in a.texts(); a.ok("members")

    # A terminal beside the swarm keeps its size, whichever of the two has the focus.
    a.run("key", a.app.pid, 2, "c"); a.until(lambda: any(s["agent"] == "shell" for s in a.call("/v1/sessions?limit=50")["items"]), "a terminal beside it"); out = a.project / "size"
    a.type(f"trap 'stty size >> {out}' WINCH; stty size > {out}"); a.until(lambda: out.read_text(), "its size"); time.sleep(1); before = out.read_text()
    a.press(T("Board", "留言板")); a.press(T("Overview", "概览")); a.press("~Terminal"); a.press(T("Board", "留言板")); time.sleep(1); assert out.read_text() == before, (before, out.read_text()); a.shot("beside")
    a.press("~Terminal"); a.run("key", a.app.pid, 13, "c"); a.until(lambda: tabs() == ["swarm:" + sid] and "split" not in json.dumps(a.prefs()["windows"][0]["groups"]), "only the swarm again"); a.press(T("Overview", "概览")); a.ok("beside a terminal")

    act("post", swarmId=sid, author="ui", text="@coordinator [done] The **form** is ready.\n\n- keeps `redirect`\n- screenshot: login.png | New login page")
    act("post", swarmId=sid, author="backend", text="Working on the session API.")
    a.press(T("Board", "留言板")); a.sees("Working on the session API."); 
    a.press(f":{T('Message to the board', '留言')}=@backend {T('please keep the old address', '请保留旧地址')}"); a.press(T("Post", "发布"))
    a.until(lambda: any(p["author"] == "user" and p["mentions"] == ["backend"] for p in a.call(f"/v1/swarms/{sid}")["swarm"]["posts"]), "a post of mine"); a.shot("board"); a.press(T("Mention", "提及")); a.offers("@backend"); a.press("@backend"); a.press(T("Open ", "打开 ") + "backend"); a.offers(T("Open in a Tab", "在标签页中打开")); a.sees("Working on the session API."); a.shot("inspector"); a.press(T("Back to the swarm", "返回 Swarm")); a.ok("board")
    a.press(T("Overview", "概览")); a.sees(T("A login that works", "可靠的登录"), "The form is ready."); a.shot("overview"); a.press("New login page"); a.offers(T("Close", "关闭")); a.shot("picture"); a.press(T("Close", "关闭")); a.ok("overview and picture")

    a.press("backend"); a.sees("on it"); a.shot("talk"); act("post", swarmId=sid, author="user", text="@backend ASKME"); a.sees("用哪种方案？", seconds=20); a.sees(T("Needs Attention", "等待处理")); a.shot("question"); a.press(T("Back to the swarm", "返回 Swarm")); a.gone("用哪种方案？"); a.ok("a member's conversation")

    act("kill", swarmId=sid, name="ui"); a.until(lambda: any(m["name"] == "ui" and m["state"] == "killed" for m in a.call(f"/v1/swarms/{sid}")["swarm"]["members"]), "ui ended"); a.ok("an ended member")
    b = act("create", mode="blackboard", goal="Find why sign-in fails", title="Sign-in", workspace=root, agent="claude", origin="Fails only on Mondays", blackboardConfig={"bootstrapEnabled": True, "maxIntentsPerReason": 4, "maxConcurrency": 3, "paused": False})["swarm"]["swarm"]["id"]
    a.press("!Sign-in|" + T("Open", "打开")); a.offers("f001"); a.offers("f003", seconds=60); a.shot("graph"); a.press(T("Show as List", "显示为列表")); a.offers("f001"); a.shot("list"); a.press(T("Show as Graph", "显示为图谱")); assert tabs().count("swarm:" + b) == 1 and len(tabs()) == 2, tabs()
    a.press("f002"); a.sees("found something"); a.fill(T("What to look into from here", "从这条事实出发，探索什么"), "ask the clock", enter=False); a.press(T("Explore", "探索")); a.until(lambda: any(i["description"] == "ask the clock" for i in a.call(f"/v1/swarms/{b}")["swarm"]["blackboard"]["intents"]), "my intent"); a.shot("fact"); a.ok("blackboard")

    a.app.terminate(); a.app.wait(10); a.launch(); a.offers("f001", seconds=20); a.until(lambda: set(tabs()) == {"swarm:" + sid, "swarm:" + b}, "both after a restart"); a.ok("restart")
    finish = T("Finish the Search…", "结束探索…"); board = lambda: a.call(f"/v1/swarms/{b}")["swarm"]; a.press(finish); a.offers(T("Finish", "完成")); a.press(T("Cancel", "取消")); a.offers(finish); assert "cookie expires" not in json.dumps(board())
    a.press(finish); a.fill(T("The answer, in your words", "写下最终结论"), "the cookie expires", enter=False); a.shot("finish"); a.press(T("Finish", "完成")); a.until(lambda: "the cookie expires" in json.dumps(board()), "my answer"); a.sees(T("Finished", "已完成")); a.until(lambda: finish not in a.buttons().split("\n"), "nothing left to finish"); a.shot("finished"); a.ok("finish a search")
    act("archive", swarmId=b); a.sees(T("Archived", "已归档")); act("delete", swarmId=b); a.until(lambda: tabs() == ["swarm:" + sid], "the deleted swarm closed"); a.ok("archive and delete")
    print("all", len(a.done), "passed")
