#!/usr/bin/env python3
"""The requests that the master Bot works on side by side, asked of the daemon
directly: order, stopping, restarts and who may ask. Isolated, with a fake agent."""
import base64, json, os, pathlib, signal, sys, time, urllib.error, urllib.request
from ui import App, opener
fake = pathlib.Path(__file__).with_name("fake-claude.py")

def bot(a, **action):
    r = a.call("/v1/bots", {"type": "bot.action", "requestId": "t", "action": action}); assert r["ok"], r; return r
def use_claude(a):
    m = bot(a, kind="list")["bots"][0]
    keys = ("name", "avatar", "description", "systemPrompt", "allowCrossWorkspace", "autoMemory", "proactiveNotifications")
    return bot(a, kind="update", botId="master", input={**{k: m[k] for k in keys}, "agent": "claude"})["bot"]
def refused(call, *codes):
    try: call()
    except urllib.error.HTTPError as e: assert e.code in codes, (e.code, e.read()); return e
    raise SystemExit("FAIL not refused")

if __name__ == "__main__":
    with App("dark", "en", env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
        use_claude(a); chat = bot(a, kind="thread.ensure_primary", botId="master")["sessionId"]
        work = lambda parent=chat: a.call(f"/v1/bots/work?parent={parent}")
        do = lambda parent=chat, **c: a.call("/v1/bots/work", {"parent": parent, "command": c})
        jobs = lambda: {j["prompt"]: j for j in work()["jobs"]}
        until = lambda prompt, state, seconds=20: a.until(lambda: jobs()[prompt]["state"] == state, f"{prompt!r} is {state}, now {jobs().get(prompt, {}).get('state')}", seconds)
        session = lambda id: a.call(f"/v1/sessions/{id}")

        for text in ("one", "two", "three"): do(kind="submit", prompt=text, anchor="x")
        for text in ("one", "two", "three"): until(text, "done")
        for text in ("one", "two", "three"): assert text in jobs()[text]["result"], jobs()[text]
        head = session(jobs()["one"]["worker"]); assert head["approvalPolicy"] == "strict" and head["title"] == "[Bot] one", head
        a.until(lambda: all(session(j["worker"])["lifecycle"] == "archived" for j in jobs().values()), "workers are archived"); a.ok("side by side")

        for n in range(7): do(kind="submit", prompt=f"wait {n}")
        for n in range(5): until(f"wait {n}", "running")
        assert [jobs()[f"wait {n}"]["state"] for n in (5, 6)] == ["queued"] * 2
        do(kind="cancel", id=jobs()["wait 6"]["id"]); assert jobs()["wait 6"]["state"] == "cancelled"
        do(kind="cancel", id=jobs()["wait 0"]["id"]); until("wait 0", "cancelled"); until("wait 5", "running")
        do(kind="pause", id=jobs()["wait 1"]["id"]); until("wait 1", "paused"); before = jobs()["wait 1"]["worker"]
        do(kind="resume", id=jobs()["wait 1"]["id"]); until("wait 1", "running"); assert jobs()["wait 1"]["worker"] != before
        refused(lambda: do(kind="resume", id=jobs()["wait 1"]["id"]), 409); a.ok("slots, pause and cancel")

        do(kind="cancel", id=jobs()["wait 2"]["id"]); do(kind="cancel", id=jobs()["wait 3"]["id"]); until("wait 2", "cancelled"); until("wait 3", "cancelled")
        do(kind="submit", prompt="follow", after=jobs()["one"]["id"]); until("follow", "done")
        assert "上一段对话" in jobs()["follow"]["result"] and '"request":"one"' in jobs()["follow"]["result"].replace(" ", ""), jobs()["follow"]["result"]
        do(kind="submit", prompt="after a cancelled one", after=jobs()["wait 0"]["id"]); until("after a cancelled one", "failed"); a.ok("follow up")

        do(kind="submit", prompt="fail please"); until("fail please", "failed"); do(kind="retry", id=jobs()["fail please"]["id"]); a.until(lambda: jobs()["fail please"]["state"] != "failed", "retried"); until("fail please", "failed")
        do(kind="submit", prompt="approve it"); until("approve it", "waiting"); worker = jobs()["approve it"]["worker"]
        ask = next(r["body"]["requestId"] for r in a.call(f"/v1/sessions/{worker}/timeline?limit=50")["items"] if r["body"]["kind"] == "permission_request")
        a.call(f"/v1/agent-sessions/{worker}/permission", {"requestId": ask, "allow": True}); until("approve it", "done"); assert jobs()["approve it"]["result"] == "allowed"; a.ok("failure and approval")

        # Stopped at any moment of its start.
        for n, delay in enumerate((0, .02, .05, .1, .2, .4, .8, 1.2)):
            job = do(kind="submit", prompt=f"wait early {n}")["jobs"][-1]; time.sleep(delay); do(kind="cancel", id=job["id"])
        for n in range(8): until(f"wait early {n}", "cancelled")
        a.until(lambda: all(session(w)["lifecycle"] == "archived" for n in range(8) for w in [jobs()[f"wait early {n}"].get("worker")] if w), "no worker is left"); a.ok("cancelled while starting")

        picture = {"mimeType": "image/png", "dataB64": base64.b64encode(b"\x89PNG\r\n\x1a\n" + bytes(5_000_000)).decode()}
        do(kind="submit", prompt="look", attachments=[picture, picture]); until("look", "done", 40); assert "+2 pictures" in jobs()["look"]["result"], jobs()["look"]["result"][-80:]
        assert not list(a.data.glob("bot-work/jobs/*/attachments.json")); assert (a.data / "bot-work/work.json").stat().st_size < 60_000
        refused(lambda: do(kind="submit", prompt="x", attachments=[{**picture, "mimeType": "image/gif"}]), 400); a.ok("pictures")

        for body in ({"parent": "nobody", "command": {"kind": "submit", "prompt": "x"}},): refused(lambda: a.call("/v1/bots/work", body), 409)
        c = json.loads((a.data / "connection.json").read_text())
        request = urllib.request.Request(c["baseUrl"] + "/v1/bots/work", json.dumps({"parent": chat, "command": {"kind": "submit", "prompt": "x"}}).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json", "x-prospero-session-id": jobs()["one"]["worker"]})
        refused(lambda: opener.open(request, timeout=10), 403); a.ok("who may ask")

        # A reminder of the scheduler, handed over.
        name = "工作提醒 · 0123456789ab"; task = bot(a, kind="task.create", botId="master", input={"name": name, "prompt": "remind", "kind": "one_shot", "runAt": int(time.time() * 1000) + 3_600_000, "delivery": "new_side_chat"})["task"]
        bot(a, kind="task.run", botId="master", taskId=task["id"])
        thread = lambda: next(t for t in bot(a, kind="list")["bots"][0]["threads"] if t["title"] == "⏰ " + name)
        a.until(lambda: thread().get("lastProactiveAt"), "the reminder arrives", 30); notice = thread()["sessionId"]
        give = lambda n, **more: do(notice, kind="delegate", dispatch={"item": f"{notice}/{n}", "project": "", "workspace": str(a.project), "deliverable": "code", "summary": "wait here", "instruction": "do it", **more})
        first = give(1)["jobs"][-1]; refused(lambda: give(1), 409); give(2); refused(lambda: give(3, workspace=str(a.home)) and give(3, workspace="/"), 400, 409)
        states = lambda: [j["state"] for j in work(notice)["jobs"]]
        a.until(lambda: states() == ["running", "queued"], "one at a time in a folder"); assert session(work(notice)["jobs"][0]["worker"])["workspace"] == str(a.project)
        refused(lambda: do(chat, kind="cancel", id=first["id"]), 404); do(notice, kind="cancel", id=first["id"]); a.until(lambda: states() == ["cancelled", "running"], "then the next"); a.ok("delegate")

        do(kind="submit", prompt="wait paused"); until("wait paused", "running"); do(kind="pause", id=jobs()["wait paused"]["id"]); until("wait paused", "paused")
        running = [p for p, j in jobs().items() if j["state"] == "running"]; assert running
        pid = lambda: json.loads((a.data / "connection.json").read_text())["pid"]; old = pid(); os.kill(old, signal.SIGKILL)
        a.until(lambda: pid() != old and a.call("/v1/health")["status"] and work(), "the daemon again", 30)
        for p in running: until(p, "failed", 30)
        assert jobs()["one"]["result"] and jobs()["wait paused"]["state"] == "paused"; do(kind="resume", id=jobs()["wait paused"]["id"]); until("wait paused", "running")
        do(kind="submit", prompt="after the restart"); until("after the restart", "done"); a.ok("restart")

        side = bot(a, kind="thread.create", botId="master", title="side")["thread"]; do(side["sessionId"], kind="submit", prompt="wait side")
        a.until(lambda: work(side["sessionId"])["jobs"][0]["state"] == "running", "side"); bot(a, kind="thread.archive", botId="master", threadId=side["id"])
        a.until(lambda: work(side["sessionId"])["jobs"][0]["state"] == "cancelled", "the request ends with its chat"); a.ok("archived chat")
        print("all", len(a.done), "passed")
