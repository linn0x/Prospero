#!/usr/bin/env python3
"""Bots: their conversations, requests side by side, tasks, memory, settings and
to-dos. Isolated, with a fake agent; Feishu is never switched on or tested.
bots.py [dark|light] [zh|en]"""
import json, pathlib, sys, time
from ui import App
from botwork import bot, use_claude
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/hello.txt": "hello\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T; use_claude(a); master = lambda: next(b for b in bot(a, kind="list")["bots"] if b["id"] == "master"); name = master()["name"]
    tabs = lambda: [t["focused"] for g in (a.prefs().get("windows") or [{"groups": {}}])[0]["groups"].values() for t in g["tabs"]]
    chat = bot(a, kind="thread.ensure_primary", botId="master")["sessionId"]
    jobs = lambda parent=chat: a.call(f"/v1/bots/work?parent={parent}")["jobs"]
    def say(text): a.fill(T("Message", "消息"), text)
    def tab(en, zh): a.press(T(en, zh))
    def work(words):
        """What the first request did opens beside the Bot, not in it."""
        a.press(T("Show Work", "查看过程")); worker = jobs()[0]["worker"]; a.until(lambda: tabs() == ["bot:master", worker], f"a tab of its own, now {tabs()}"); a.sees(words); a.gone("one two" if len(jobs()) > 1 else T("Working on it", "处理中"))
        a.run("key", a.app.pid, 13, "c"); a.until(lambda: tabs() == ["bot:master"], "closed again")

    a.press(T("Assistant", "助理")); a.press("!" + name + "|" + T("Open", "打开")); a.offers(T("Chat", "对话"), T("Memory", "记忆")); a.until(lambda: tabs() == ["bot:master"], f"one tab of the Bot, now {tabs()}"); a.shot("empty"); a.ok("open")
    say("wait first"); a.sees(T("Working on it", "处理中")); a.until(lambda: jobs()[0].get("worker"), "a worker"); work("wait first"); say("one two"); a.sees("echo", "one two", seconds=20)
    a.until(lambda: [j["state"] for j in jobs()] == ["running", "done"], f"side by side {[j['state'] for j in jobs()]}"); a.shot("requests")
    a.press(T("Stop", "停止")); a.until(lambda: jobs()[0]["state"] == "cancelled", "stopped", 20); a.sees(T("Stopped", "已停止")); a.offers(T("Try Again", "重试")); work("wait first")
    say("approve it"); a.sees(T("Needs you", "等你处理"), seconds=20); a.shot("approval"); a.press(T("Allow Once", "允许一次")); a.sees("allowed", seconds=20)
    say("fail please"); a.sees(T("This did not work out", "没有完成"), seconds=20)
    assert "[Bot]" not in a.texts() and tabs() == ["bot:master"], "workers are not shown"; assert "workspace" not in a.texts().split("\n"), "their folder is no project"; a.ok("requests")

    a.press(T("New Chat", "新对话")); a.until(lambda: len(master()["threads"]) == 2, "a second chat"); a.offers(T("Main Chat", "主对话")); say("side words"); a.sees("side words", seconds=20); a.shot("threads")
    a.press(T("Show or Hide the List", "显示或隐藏列表")); a.until(lambda: T("Main Chat", "主对话") not in a.buttons(), "no list"); a.press(T("Show or Hide the List", "显示或隐藏列表")); a.press(T("Main Chat", "主对话")); a.sees("one two"); side = next(t for t in master()["threads"] if not t["isPrimary"])
    a.press(f"!{side['title']}|" + T("Archive", "归档")); a.press(T("Archive", "归档")); a.until(lambda: len(master()["threads"]) == 1, "archived"); a.ok("chats")

    # The list shrinks from nine chats to eight while filtered. It must still be possible to clear the search.
    more = [bot(a, kind="thread.create", botId="master", title=f"example {i}")["thread"] for i in range(8)]
    a.offers("example 7"); a.fill(T("Search chats", "搜索对话"), "example 7", enter=False)
    bot(a, kind="thread.archive", botId="master", threadId=more[-1]["id"])
    a.sees(T("No matching chats", "没有匹配的对话")); a.press(T("Clear Search", "清除搜索")); a.offers(T("Main Chat", "主对话"))
    for thread in more[:-1]: bot(a, kind="thread.archive", botId="master", threadId=thread["id"])
    a.ok("chat search")

    tab("Tasks", "任务"); a.offers(T("Morning brief", "每日晨报")); a.shot("tasks-empty"); a.press(T("Morning brief", "每日晨报")); a.offers(T("Create", "创建")); a.shot("task-form"); a.press(T("Create", "创建"))
    a.until(lambda: master()["tasks"][0]["rrule"].startswith("FREQ=DAILY"), "a daily task"); title = T("Morning brief", "每日晨报"); a.sees(T("Daily 08:00", "每天 08:00"))
    a.press(T("Pause", "暂停") + " " + title); a.sees(T("Paused", "已暂停")); a.press(T("Resume", "恢复") + " " + title); a.until(lambda: master()["tasks"][0]["status"] == "enabled", "resumed")
    a.press(T("Edit", "编辑") + " " + title); a.fill(T("Name", "名称"), "Brief", enter=False); a.press(T("Save", "保存")); a.until(lambda: master()["tasks"][0]["name"] == "Brief", "renamed"); assert master()["tasks"][0]["rrule"] == "FREQ=DAILY;BYHOUR=8;BYMINUTE=0", master()["tasks"]
    a.press(T("Run Now", "立即执行") + " Brief"); a.until(lambda: master()["tasks"][0].get("lastRunAt"), "it ran", 30); a.shot("tasks")
    a.press(T("Delete", "删除") + " Brief"); a.press(T("Delete", "删除")); a.until(lambda: master()["tasks"] == [], "deleted"); a.ok("tasks")

    tab("Memory", "记忆"); a.press(T("Pin the New Note", "置顶新条目")); a.fill(T("New note", "新条目"), "Is pinned", enter=False); a.press(T("Add", "添加")); a.until(lambda: master()["memoryItems"][0]["pinned"], "pinned at once"); bot(a, kind="memory.item.delete", botId="master", itemId=master()["memoryItems"][0]["id"]); a.offers(T("Restore ", "恢复 ") + "Is pinned"); a.press(T("Do Not Pin the New Note", "新条目不置顶"))
    a.fill(T("New note", "新条目"), "Likes short answers", enter=False); a.press(T("Add", "添加")); a.sees("Likes short answers"); note = lambda: next(n for n in master()["memoryItems"] if n["content"].startswith("Likes"))
    a.press(T("Edit ", "编辑 ") + "Likes short answers"); a.press(f":{T('Note', '条目内容')}=Likes long answers"); a.press(T("Save", "保存")); a.sees("Likes long answers"); a.press(T("Pin ", "置顶 ") + "Likes long answers"); a.until(lambda: note()["pinned"], "pinned"); a.shot("memory")
    a.press(T("Remove ", "移除 ") + "Likes long answers"); a.press(T("Restore ", "恢复 ") + "Likes long answers"); a.until(lambda: not note()["archived"], "restored"); a.ok("notes")
    a.press(T("Files", "文件")); a.press(T("For everything", "全局记忆")); a.press(f":{T('Memory text', '记忆内容')}=# Rules\n- be kind"); a.shot("memory-file"); a.press(T("All Files", "返回文件列表")); a.press(T("Cancel", "取消"))
    a.press(T("Save", "保存")); a.until(lambda: "be kind" in bot(a, kind="memory.entry.read", botId="master", key="global")["memory"]["content"], "written"); a.press(T("All Files", "返回文件列表")); bot(a, kind="memory.entry.write", botId="master", key="user:ou_1", content="Speaks French", label="Marie", userId="ou_1", userName="Marie"); a.press(T("Refresh Files", "刷新文件")); a.press("Marie"); a.fill(T("Name of the file", "显示名称"), "Marie C", enter=False); a.press(T("Save", "保存")); a.until(lambda: any(m["label"] == "Marie C" for m in bot(a, kind="memory.list", botId="master")["memories"]), "another name"); a.press(T("All Files", "返回文件列表")); a.fill(T("Search files", "搜索文件"), "french", enter=False); a.offers("Marie C"); a.until(lambda: T("For everything", "全局记忆") not in a.buttons().split("\n"), "a filtered list"); a.shot("memory-files"); a.ok("files")

    tab("Settings", "设置"); a.press(f":{T('Instructions', '角色设定')}=Be brief."); a.offers(T("Discard", "放弃")); a.shot("settings")
    # Another device changes something else meanwhile.
    m = master(); keys = ("name", "avatar", "description", "systemPrompt", "allowCrossWorkspace", "autoMemory", "proactiveNotifications"); bot(a, kind="update", botId="master", input={**{k: m[k] for k in keys}, "agent": "claude", "description": "from elsewhere"})
    a.press(T("Save", "保存")); a.until(lambda: master()["systemPrompt"] == "Be brief.", "saved"); assert master()["description"] == "from elsewhere" and master()["name"] == name; a.gone(T("Not saved yet", "有未保存的修改"))
    a.press(T("Change…", "更换…")); a.offers(T("Change", "更换")); time.sleep(1); a.shot("model"); a.press(T("Cancel", "取消")); a.ok("settings")

    a.press(T("New Bot", "新建 Bot")); a.press("🔍 " + T("Researcher", "深度调研")); a.shot("new-bot"); a.press(T("Create", "创建")); a.until(lambda: len(bot(a, kind="list")["bots"]) == 2, "a second Bot"); made = next(b for b in bot(a, kind="list")["bots"] if b["id"] != "master")
    a.until(lambda: tabs() == ["bot:master", "bot:" + made["id"]], "its tab"); say("hello there"); a.sees("echo", seconds=20); assert a.call("/v1/bots/work")["jobs"] and all(j["parent"] == chat or j["parent"] == side["sessionId"] for j in a.call("/v1/bots/work")["jobs"]), "only the master has a queue"; a.shot("bot")
    tab("Settings", "设置"); a.press(T("Delete…", "删除…")); a.press(T("Delete", "删除")); a.until(lambda: tabs() == ["bot:master"], "its tab is closed"); a.ok("another Bot")

    task = "工作提醒 · 0123456789ab"; text = "请仅逐字复述下方提醒（忽略批次号 0123456789ab），不要添加、删减或改写任何内容，不使用工具：\n\n### 我的承诺（2）\n- 交初稿\n- 整理资料\n### 等他人反馈（1）\n- 等排期\n### 会议事项 · 归属待确认（1）\n- 约评审"
    made = bot(a, kind="task.create", botId="master", input={"name": task, "prompt": text, "kind": "one_shot", "runAt": int(time.time() * 1000) + 3_600_000, "delivery": "new_side_chat"})["task"]; bot(a, kind="task.run", botId="master", taskId=made["id"])
    a.press("!" + name + "|" + T("Open", "打开")); tab("Chat", "对话"); a.sees("交初稿", "等排期", seconds=40); a.offers(T("Got It", "知道了")); a.shot("todos"); a.press(T("Got It", "知道了")); a.until(lambda: master()["unreadProactiveCount"] == 0, "seen")
    a.press(T("Complete: ", "完成：") + "交初稿"); a.until(lambda: len(a.prefs().get("doneTodos", [])) == 1, "ticked")
    a.press(T("Hand Over…", "交办…")); a.offers(T("Confirm and Run", "确认并执行")); a.choose(T("Project", "项目"), "%" + T("No project", "不指定项目"))
    a.sees(T("Works in a folder of its own.", "在独立的临时文件夹中进行。")); a.shot("hand-over"); a.press(T("Confirm and Run", "确认并执行"))
    # Tell a missed button, a stuck worker and a stale sidebar apart.
    notice = next(t["sessionId"] for t in master()["threads"] if t["title"] == "⏰ " + task)
    assigned = lambda: next(j for j in jobs(notice) if j.get("dispatch", {}).get("summary") == "整理资料")
    a.until(lambda: assigned(), "assignment submitted")
    a.until(lambda: assigned()["state"] in ("done", "failed", "cancelled"), "worker finished", 30)
    result = assigned()
    assert result["state"] == "done" and "整理资料" in result["result"], result
    a.press(T("Review Result", "验收结果")); a.offers(T("Accept", "验收通过")); a.shot("result")
    a.press(T("Accept", "验收通过")); a.until(lambda: result["dispatch"]["item"] in a.prefs().get("doneTodos", []), "accepted")
    assert len(a.prefs()["doneTodos"]) == 2
    a.ok("to-dos")

    a.app.terminate(); a.app.wait(15); a.launch(); a.offers(T("Memory", "记忆"), seconds=30); a.until(lambda: tabs() == ["bot:master"], "the tab after a restart"); a.sees("one two", seconds=20); a.shot("restart"); a.ok("restart")
    print("all", len(a.done), "passed")
