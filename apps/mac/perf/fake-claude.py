#!/usr/bin/env python3
"""Stands in for the claude command in tests: no account, no network.
What it does depends on words in the message it gets."""
import json, os, sys, time

if sys.argv[1:] == ["--version"]: print("1.2.3-fake"); sys.exit()
if sys.argv[1:4] == ["auth", "status", "--json"]: print('{"loggedIn":true}'); sys.exit()
if sys.argv[1:] == ["setup-token"]: print("fake sign-in", flush=True); time.sleep(600); sys.exit()
def emit(value): sys.stdout.write(json.dumps(value) + "\n"); sys.stdout.flush()
def event(value): emit({"type": "stream_event", "event": value})
count = 0
def block(kind, text, step=0, pause=0.0):
    global count
    index = count; count += 1
    field = "thinking" if kind == "thinking" else "text"
    event({"type": "content_block_start", "index": index, "content_block": {"type": kind, field: ""}})
    for at in range(0, len(text), step or max(1, len(text))):
        event({"type": "content_block_delta", "index": index, "delta": {"type": field + "_delta", field: text[at:at + (step or len(text))]}})
        if pause: time.sleep(pause)
    event({"type": "content_block_stop", "index": index})
def use(id, name, input): emit({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": id, "name": name, "input": input}]}})
def answer(id, text, bad=False): emit({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": id, "is_error": bad, "content": text}]}})
def ask(id, name, input):
    emit({"type": "control_request", "request_id": id, "request": {"subtype": "can_use_tool", "tool_name": name, "input": input}})
    while True:
        line = sys.stdin.readline()
        if not line: sys.exit(0)
        frame = json.loads(line)
        if frame.get("type") == "control_response": return frame["response"]["response"]
        if '"interrupt"' in line: return None
def done(**more): emit({"type": "result", "subtype": "success", "is_error": False, "usage": {"input_tokens": 12, "output_tokens": 340}, **more})

GUIDE = """## 登录跳转已修复

问题出在 `redirectAfterLogin()`：它在会话写入**之前**就跳转了。现在先等写入完成，再跳到原来的页面。

- 保留原来的查询参数
- 只允许跳转到本站地址，参见 [说明](https://example.com/docs)
- 过期的会话会回到登录页

```ts
export async function redirectAfterLogin(target: string) {
  await session.save(); // 先保存
  const url = new URL(target, location.origin);
  return url.origin === location.origin ? url.pathname : "/";
}
```

1. 运行 `npm test`
2. 检查登录页面

| 场景 | 之前 | 现在 |
|---|---|---|
| 正常登录 | 偶尔回到首页 | 回到原页面 |
| 外部地址 | 直接跳转 | 回到首页 |

> 旧链接仍然可用，不需要迁移。
"""
RICH = r"""质能关系 $E = mc^2$ 只需 $5，也不贵 :rocket:。看 [结果](src/hello.txt) 和 ![图](chart.png)，以及 [外面](../../etc/passwd)[^1]

$$
x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}
$$

<div align="center">居中<br>两行 <kbd>⌘K</kbd></div>

类型 Vec<String> 保留，代码 `$HOME :rocket:` 不动。

| 名称 | 第一列的说明文字很长很长 | 第二列的说明文字很长很长 | 第三列的说明文字很长很长 | 第四列的说明文字很长很长 | 第五列的说明文字很长很长 |
|---|---|---|---|---|---|
| 甲 | 一段需要换行才能读完的说明文字 | 一段需要换行才能读完的说明文字 | 一段需要换行才能读完的说明文字 | 一段需要换行才能读完的说明文字 | 宽表末尾 |

[^1]: 这是脚注的内容
""".replace("\\\\", "\\")
def long(parts): return "\n\n".join(f"## 第 {i + 1} 节\n\n" + "会话在重新连接后恢复历史记录，while the terminal keeps its own screen。" * 4 + (f"\n\n```swift\nlet value{i} = compute({i}, name: \"item\") // a comment\nprint(value{i})\n```" if i % 2 else "\n\n- one item\n- `another` item\n- **third**") for i in range(parts))

emit({"type": "system", "subtype": "init", "session_id": next((a.split("=", 1)[1] for a in sys.argv if a.startswith("--resume=")), f"native-{os.getpid()}")})
turn = os.getpid() * 1000
while True:
    line = sys.stdin.readline()
    if not line: break
    frame = json.loads(line)
    if frame.get("type") == "control_request":
        if frame["request"].get("subtype") == "initialize":
            emit({"type": "control_response", "response": {"subtype": "success", "request_id": frame["request_id"], "response": {"models": [{"value": "opus", "displayName": "Opus", "supportedEffortLevels": ["low", "high"]}]}}}); sys.exit(0)
        emit({"type": "control_response", "response": {"subtype": "success", "request_id": frame["request_id"], "response": {}}}); continue
    if frame.get("type") != "user": continue
    content = frame["message"]["content"]
    turn += 1
    text = content if isinstance(content, str) else " ".join(p.get("text", "") for p in content)
    pictures = 0 if isinstance(content, str) else sum(p.get("type") == "image" for p in content)
    if "ASKME" in text:
        q = {"questions": [{"header": "方案", "question": "用哪种方案？", "multiSelect": False, "options": [{"label": "方案 A", "description": "更快"}, {"label": "方案 B", "description": "更稳"}]}]}
        use(f"ask{turn}", "AskUserQuestion", q); ask(f"asked{turn}", "AskUserQuestion", q); answer(f"ask{turn}", "answered"); block("text", "thanks"); done()
    # A worker of an orchestrated run: hands its task in, or fails it when the task asks for that.
    elif "prospero task done --id " in text:
        import pathlib, subprocess
        task = text.split("prospero task done --id ")[1].split()[0]; bad = "要求:\nfail" in text
        if "slowly" in text: time.sleep(14)
        block("text", "working on the task")
        tool = pathlib.Path(__file__).resolve().parents[3] / "target/release/prospero"
        out = subprocess.run([str(tool), "task", "fail" if bad else "done", "--id", task, "--body", "could not do it" if bad else "已完成并验证：12 passed"], capture_output=True, text=True)
        block("text", "handed in" if out.returncode == 0 else "hand-in failed: " + (out.stderr or out.stdout)[-400:]); done()
    # The steps of a blackboard, and the members of a swarm.
    elif "Reason step of a Blackboard" in text:
        facts = [w.strip(" ,") for w in text.split("## Valid Fact IDs")[1].split("```")[1].split()]
        block("text", json.dumps({"accepted": True, "data": {"intents": [{"from": [facts[-1]], "description": f"look further than {facts[-1]}"}, {"from": [facts[0]], "description": f"another way {len(facts)}"}]} if len(facts) < 5 else {}})); done()
    elif "Explore worker task" in text or "Bootstrap phase" in text: time.sleep(.5); block("text", json.dumps({"accepted": True, "data": {"fact": {"description": f"found something in {turn}"}}})); done()
    elif "Prospero Swarm" in text or "[swarm:" in text: block("text", "on it"); done()
    elif "subagent" in text:
        # A Task tool call that starts a sub-agent: its own thinking, tool call and answer carry the parent's id.
        tid, held = f"task{turn}", 150 if "subagent-long" in text else 6
        def child(value): emit({**value, "parent_tool_use_id": tid})
        def say(index, words):
            child({"type": "stream_event", "event": {"type": "content_block_start", "index": index, "content_block": {"type": "text", "text": ""}}})
            child({"type": "stream_event", "event": {"type": "content_block_delta", "index": index, "delta": {"type": "text_delta", "text": words}}})
            child({"type": "stream_event", "event": {"type": "content_block_stop", "index": index}})
        block("text", "交给子 Agent 去查。")
        use(tid, "Task", {"description": "查找登录跳转", "prompt": "找出 redirectAfterLogin 的所有调用处", "subagent_type": "Explore"})
        emit({"type": "system", "subtype": "task_started", "task_id": f"native-{tid}", "tool_use_id": tid, "subagent_type": "Explore", "task_type": "local_agent", "description": "查找登录跳转", "prompt": "找出 redirectAfterLogin 的所有调用处"})
        say(100, "先搜索一下调用处。")
        child({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": f"grep{turn}", "name": "Grep", "input": {"pattern": "redirectAfterLogin", "path": "src"}}]}})
        child({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": f"grep{turn}", "is_error": False, "content": "src/login.ts:1\nsrc/app.ts:14\n"}]}})
        emit({"type": "system", "subtype": "task_progress", "task_id": f"native-{tid}", "tool_use_id": tid, "description": "正在阅读 src/app.ts", "summary": "正在阅读 src/app.ts"})
        time.sleep(held)
        say(101, "一共两处调用：`src/login.ts` 和 `src/app.ts`。")
        emit({"type": "system", "subtype": "task_notification", "task_id": f"native-{tid}", "tool_use_id": tid, "status": "completed", "summary": "找到两处调用"})
        answer(tid, "两处调用：src/login.ts:1、src/app.ts:14")
        block("text", "子 Agent 找到了两处调用。"); done()
    elif "guide" in text:
        block("thinking", "先看看跳转发生在哪里，再确认会话写入的顺序。")
        use(f"read{turn}", "Read", {"file_path": "src/login.ts"}); answer(f"read{turn}", "export function redirectAfterLogin() {}\n" * 3)
        use(f"test{turn}", "Bash", {"command": "npm test"}); answer(f"test{turn}", "12 passed\n")
        block("text", GUIDE); done()
    elif "explore" in text:
        # What an agent does most: looks around, then changes one file several times.
        for n, name in enumerate(("src/login.ts", "src/app.ts", "src/session.ts")): use(f"look{turn}-{n}", "Read", {"file_path": name}); answer(f"look{turn}-{n}", "export {}\n")
        for n, word in enumerate(("redirect", "session.save")): use(f"grep{turn}-{n}", "Grep", {"pattern": word, "path": "src"}); answer(f"grep{turn}-{n}", "src/login.ts:1\n")
        use(f"test{turn}", "Bash", {"command": "npm test"}); answer(f"test{turn}", "1 failed\n")
        for n in range(3): use(f"edit{turn}-{n}", "Edit", {"file_path": "src/login.ts", "old_string": f"a{n}", "new_string": f"b{n}"}); answer(f"edit{turn}-{n}", "ok")
        use(f"other{turn}", "Edit", {"file_path": "src/app.ts", "old_string": "x", "new_string": "y"}); answer(f"other{turn}", "ok")
        block("text", "explored"); done()
    elif "formulas" in text: block("text", RICH, 40, 0.01); done()
    elif "slowly" in text: block("thinking", "hm"); use(f"slow{turn}", "Bash", {"command": "sleep 4"}); time.sleep(4); answer(f"slow{turn}", "ok"); block("text", "slept"); done()
    elif "nothing" in text: use(f"none{turn}", "Bash", {"command": "true"}); answer(f"none{turn}", "ok"); done()
    elif "colors" in text: block("text", "\x1b[31mred words\x1b[0m\n\n![the plan](https://example.com/plan.png)"); done()
    elif "stream" in text: block("text", long(40), 60, 0.03); done()
    # Parts that end in white space, further apart than the store is written.
    elif "paragraphs" in text: block("text", "One.\n\nTwo.\n\nThree.", 6, 1.6); done()
    elif "twice" in text: block("text", "first half"); block("thinking", "pause"); block("text", "second half"); done()
    elif "flood" in text: block("text", (long(400))[:50000], 15, 0.005); done()
    elif "turns" in text: block("text", long(4)); done()
    elif "approve" in text:
        use(f"call{turn}", "Bash", {"command": "rm -rf build"}); reply = ask(f"permit{turn}", "Bash", {"command": "rm -rf build"})
        allowed = bool(reply) and reply.get("behavior") == "allow"
        answer(f"call{turn}", "removed" if allowed else "denied", not allowed); block("text", "allowed" if allowed else "refused"); done()
    elif "question" in text:
        q = {"questions": [{"header": "方案", "question": "用哪种方案？", "multiSelect": False, "options": [{"label": "方案 A", "description": "改动小，更快"}, {"label": "方案 B", "description": "改动大，更稳"}]},
            {"header": "补充", "question": "还要做什么？", "multiSelect": True, "options": [{"label": "测试", "description": "补上单元测试"}, {"label": "文档", "description": "更新说明"}]}]}
        use(f"ask{turn}", "AskUserQuestion", q); reply = ask(f"asked{turn}", "AskUserQuestion", q); answer(f"ask{turn}", "answered")
        block("text", "answers " + json.dumps((reply or {}).get("updatedInput", {}).get("answers", {}), ensure_ascii=False) if reply and reply.get("behavior") == "allow" else "cancelled"); done()
    elif "wait" in text:
        block("text", "working")
        while True:
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            if '"interrupt"' in line: done(terminal_reason="aborted_streaming"); break
    elif "fail" in text: emit({"type": "result", "subtype": "success", "is_error": True, "errors": ["boom"]})
    else: block("text", f"echo {text}" + (f" +{pictures} pictures" if pictures else "")); done()
