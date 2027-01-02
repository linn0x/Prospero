#!/usr/bin/env python3
"""Subscriptions and model sources, which must never be mixed up; a new session
on each; changing the model of a session. The provider and the agent are fakes.
Needs no focus and never sees the user's data. providers.py [dark|light] [zh|en]"""
import http.server, json, sys, threading, time
from ui import App, here
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
KEY = "sk-test-0123456789abcdefghij"; seen = []
class Provider(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        good = KEY in (self.headers.get("x-api-key"), (self.headers.get("authorization") or "")[7:]); seen.append(self.path)
        body = json.dumps({"data": [{"id": f"model-{n}", "display_name": f"Model {n}"} for n in range(12)], "has_more": False} if good else {"error": "no"}).encode()
        self.send_response(200 if good else 401); self.send_header("content-type", "application/json"); self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Provider); threading.Thread(target=server.serve_forever, daemon=True).start(); address = f"http://127.0.0.1:{server.server_port}"
fakes = {"PROSPERO_CLAUDE_BIN": str(here / "fake-claude.py"), **{f"PROSPERO_{a}_BIN": "/usr/bin/false" for a in ("CODEX", "PI", "AGY", "OPENCODE", "DEEPSEEK")}}
with App(theme, language, env=fakes) as a:
    T = a.T; n = [0]
    def ask(path, kind, **more): n[0] += 1; return a.call(path, {"type": kind, "requestId": f"t{n[0]}", **more})
    def accounts(): return ask("/v1/accounts", "agent.accounts.list")["accounts"]
    def sources(): return ask("/v1/model-sources", "model.source.action", action={"kind": "list"})["sources"]
    def named(name): return next(x for x in accounts() if x["name"] == name)
    ACCOUNTS, SOURCES = T("Accounts", "账号"), T("Model Sources", "模型源"); more = lambda name: T("More for ", "更多操作：") + name
    a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(ACCOUNTS); a.sees(T("This Mac’s sign-in", "本机登录"), T("Signed in", "已登录"), seconds=30); a.shot("accounts")

    # A second subscription: its own sign-in opens in a terminal.
    a.press(T("Add Subscription", "添加订阅")); a.shot("account-new"); a.fill(T("Account name", "账号名称"), "Team", enter=False); a.press(T("Create and Sign In", "创建并登录"))
    a.until(lambda: named("Team")["managed"], "the account"); a.until(lambda: any(s["title"].startswith("Team") for s in a.call("/v1/sessions/sidebar?limit=9")["items"]), "a sign-in terminal"); time.sleep(1); a.shot("account-login")
    a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(ACCOUNTS); a.sees("Team"); a.ok("add a subscription")
    native = lambda: next(x for x in accounts() if x["id"] == "native-claude"); assert named("Team")["isDefault"]
    a.choose(more("Claude"), T("Use as Default", "设为默认")); a.until(lambda: native()["isDefault"] and not named("Team")["isDefault"], "back to this Mac's sign-in")
    a.choose(more("Team"), T("Rename", "重命名")); naming = lambda: a.run("press", a.app.pid, "~" + T("New name", "新名称")).returncode == 0; a.until(naming, "a field for the name"); a.run("key", a.app.pid, 53, ""); a.until(lambda: not naming(), "Esc ends renaming"); a.choose(more("Team"), T("Rename", "重命名")); a.fill(T("New name", "新名称"), "Office"); a.until(lambda: named("Office"), "renamed"); a.offers(T("Dismiss", "关闭提示")); assert T("Try Again", "重试") not in a.buttons().split("\n"), "nothing to try again"; a.shot("accounts-two"); a.ok("default and name")
    def config(): return ask("/v1/accounts", "agent.account.config.get", accountId=named("Office")["id"])["config"]
    a.choose(more("Office"), T("Advanced…", "高级设置…")); a.fill(T("Proxy address", "代理地址"), "http://127.0.0.1:7890"); a.press("~" + T("Environment variables", "环境变量")); a.press(":" + T("Environment variables", "环境变量") + "=A=1"); a.shot("account-settings"); a.press(T("Save", "保存"))
    a.until(lambda: config().get("proxyUrl") == "http://127.0.0.1:7890" and config()["env"] == {"A": "1"}, "saved"); a.fill(T("Proxy address", "代理地址"), ""); a.press(T("Save", "保存")); a.until(lambda: "proxyUrl" not in config() and config()["env"] == {"A": "1"}, "only the proxy is cleared")
    # Someone else saves first: nothing of theirs is overwritten, and mine goes only when I say so.
    a.fill(T("Proxy address", "代理地址"), "http://127.0.0.1:1111", enter=False); doc = config()["documents"][0]; ask("/v1/accounts", "agent.account.config.set", accountId=named("Office")["id"], documentId=doc["id"], revision=doc["revision"], proxyUrl="http://127.0.0.1:2222")
    drop = T("Load Them and Drop My Changes", "重新载入并放弃当前改动"); a.press(T("Save", "保存")); a.offers(drop); assert config()["proxyUrl"].endswith("2222"), "theirs stays"; assert a.run("press", a.app.pid, "~" + T("Proxy address", "代理地址")).returncode == 0; a.shot("account-conflict"); a.press(drop); a.until(lambda: drop not in a.buttons().split("\n"), "theirs is shown")
    a.fill(T("Proxy address", "代理地址"), ""); a.press(T("Save", "保存")); a.until(lambda: "proxyUrl" not in config(), "saved over theirs, once seen"); a.press(ACCOUNTS); a.ok("advanced settings")

    # A provider with a key.
    a.press(SOURCES); a.sees(T("No model sources yet", "还没有模型源")); a.shot("sources-empty"); a.press(T("Add Source", "添加模型源"))
    a.fill(T("Source name", "模型源名称"), "Test Provider", enter=False); a.fill(T("Address for ", "地址 ") + "Anthropic Messages", "nonsense", enter=False); a.sees(T("Enter a complete", "请输入完整的"))
    a.fill(T("Address for ", "地址 ") + "Anthropic Messages", address, enter=False); a.fill("API Key", "sk-wrong-0123456789", enter=False); a.press(T("Connect and Read Models", "连接并读取模型")); a.sees(T("refused the key", "拒绝了这个密钥"), seconds=20)
    a.fill("API Key", KEY, enter=False); a.press(T("Connect and Read Models", "连接并读取模型")); a.offers("model-11", seconds=20); assert KEY not in a.texts()
    a.press("model-1"); a.press("model-2"); a.sees(T("2 chosen", "已选 2 个")); a.fill(T("Add a model by its ID", "输入模型 ID 添加"), "typed-one", enter=False); a.press(T("Add Model", "添加模型")); a.sees(T("3 chosen", "已选 3 个")); a.shot("source-new"); a.press(T("Add", "添加")); a.until(lambda: {r["model"] for r in sources()[0]["routes"]} == {"model-1", "model-2", "typed-one"}, "the source")
    a.choose(more("typed-one"), T("Remove…", "移除…")); a.press(T("Remove", "移除")); a.until(lambda: len(sources()[0]["routes"]) == 2, "one less")
    a.sees("Model 1", "Model 2", T("Connection", "连接")); a.shot("source"); a.ok("add a source")
    a.press(T("Choose from the List", "从列表选择")); a.offers("model-5", seconds=20); a.press("model-5"); a.shot("source-list"); a.press(T("Add 1 Model", "添加 1 个模型")); a.until(lambda: len(sources()[0]["routes"]) == 3, "another model")
    a.press(T("Add by Hand", "手动添加")); a.fill(T("Model ID", "模型 ID"), "by-hand", enter=False); a.fill(T("Context window", "上下文窗口"), "1000", enter=False); a.fill(T("Longest answer", "最大输出"), "2000", enter=False); a.press(T("Save Model", "保存模型")); a.sees(T("cannot exceed", "不能大于"))
    a.fill(T("Longest answer", "最大输出"), "500", enter=False); a.press("low"); a.press("high"); a.shot("route"); a.press(T("Save Model", "保存模型")); route = lambda name: next(r for r in sources()[0]["routes"] if r["model"] == name)
    a.until(lambda: route("by-hand")["modelCapabilities"] == {"contextWindow": 1000, "maxOutputTokens": 500, "supportedEfforts": ["low", "high"]}, "a model by hand"); a.press(T("Use ", "启用 ") + "Model 5"); a.until(lambda: not route("model-5")["enabled"], "a model turned off")
    a.choose(more("by-hand"), T("Use as Default", "设为默认")); a.until(lambda: sources()[0]["defaultRouteId"] == route("by-hand")["id"], "the default"); a.ok("models")
    a.press(T("Add Key", "添加密钥")); a.fill(T("Key name", "密钥名称"), "Second", enter=False); a.fill("API Key", KEY + "2", enter=False); a.press(T("Save Key", "保存密钥")); a.until(lambda: len(sources()[0]["credentials"]) == 2, "a second key")
    a.press(T("Change key ", "修改密钥 ") + "Second"); a.fill("API Key", "half", enter=False); a.press(T("Cancel", "取消")); a.sees(T("Discard your changes?", "放弃未保存的修改？")); a.press(T("Discard", "放弃修改")); a.gone(T("Discard your changes?", "放弃未保存的修改？")); a.ok("keys")

    # A session on it, chosen from the model.
    before = {s["id"] for s in a.call("/v1/sessions/sidebar?limit=50")["items"]}; new = lambda: next(a.call("/v1/sessions/" + s["id"]) for s in a.call("/v1/sessions/sidebar?limit=50")["items"] if s["id"] not in before)
    a.choose(more("Model 2"), T("New Session with It…", "用它新建会话…")); a.offers("Model 2", T("Workspace", "工作区")); time.sleep(.5); a.shot("new-api"); a.press("~" + T("Message", "消息")); a.run("type", a.app.pid, "hello"); a.until(new, "a session", 20)
    session = new(); bound = next(x for x in accounts() if x["id"] == session["accountId"]); assert bound["modelSource"]["routeName"] == "Model 2" and not bound["isDefault"], bound; assert native()["isDefault"]; a.ok("a session on a model source")
    time.sleep(1); chip = lambda: new().get("model") or T("Model", "模型"); a.press(chip()); time.sleep(1); a.shot("switch"); a.choose(chip(), "Model 1"); a.until(lambda: next(x for x in accounts() if x["id"] == new()["accountId"])["modelSource"]["routeName"] == "Model 1", "another model", 20); time.sleep(2.5); a.choose(chip(), "Second"); a.until(lambda: next(x for x in accounts() if x["id"] == new()["accountId"])["modelSource"]["credentialName"] == "Second", "another key", 20); a.ok("change the model of a session")

    a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(ACCOUNTS); a.sees("Office"); time.sleep(1); assert "Test Provider" not in a.texts() and "Model 2" not in a.texts(), "an API connection among the subscriptions"; a.ok("accounts show subscriptions only")
    a.press(SOURCES); a.press(T("Open ", "打开 ") + "Test Provider"); a.choose(more("Test Provider"), T("Delete Source…", "删除模型源…")); a.press(T("Delete", "删除")); a.sees(T("Sessions use this", "已有会话在用它")); a.press(T("Use this source", "启用模型源")); a.until(lambda: not sources()[0]["enabled"], "turned off"); a.ok("a source in use")
    login = next(s["id"] for s in a.call("/v1/sessions/sidebar?limit=9")["items"] if s["title"].startswith("Team")); a.call(f"/v1/sessions/{login}/archive", {}); a.until(lambda: named("Office")["activeSessions"] == 0, "its terminal ends", 20)
    a.press(ACCOUNTS); time.sleep(1); a.press(T("Refresh accounts", "刷新账号")); time.sleep(2)
    a.choose(more("Office"), T("Delete…", "删除…")); a.press(T("Cancel", "取消")); assert named("Office")
    a.choose(more("Office"), T("Delete…", "删除…")); a.press(T("Delete Account", "删除账号")); a.until(lambda: all(x["name"] != "Office" for x in accounts()), "deleted"); a.ok("delete a subscription")

    # What older versions made: one connection as an account.
    ask("/v1/accounts", "agent.account.api.create", agent="claude", name="Old", provider="anthropic_compatible", protocol="anthropic", baseUrl=address, model="model-3", apiKey=KEY)
    a.press(SOURCES); a.press(T("Refresh model sources", "刷新模型源")); a.sees("Old", T("not tested", "未测试"), seconds=20); a.choose(more("Old"), T("Test the Connection", "测试连接")); a.sees(T("Connection failed", "连接未通过"), T("tools", "工具调用"), seconds=40); a.shot("profile-tested")
    a.choose(more("Old"), T("Edit…", "编辑…")); a.press(T("Read Models", "读取模型")); a.offers(T("Models of the provider", "服务商的模型"), seconds=20); a.choose(T("Models of the provider", "服务商的模型"), "Model 7"); a.fill(T("Context window", "上下文窗口"), "9000", enter=False); a.shot("profile"); a.press(T("Save", "保存"))
    a.until(lambda: named("Old")["apiProfile"]["model"] == "model-7" and named("Old")["apiProfile"]["modelCapabilities"]["contextWindow"] == 9000, "an older profile edited"); a.ok("older profiles")
    a.press(T("Terminal", "终端")); a.shot("terminal-sample"); a.press(T("Service", "后台服务")); a.sees("PID ", "127.0.0.1:"); a.shot("service"); a.ok("sample and process")
    print("all", len(a.done), "passed")
