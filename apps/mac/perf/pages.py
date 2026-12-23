#!/usr/bin/env python3
"""Settings, relay, paired devices, skills and diagnostics. Needs no focus and
never sees the user's data. pages.py [dark|light] [zh|en]"""
import base64, json, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
skill = lambda name, about: f"---\nname: {name}\ndescription: {about}\n---\n# {name}\n"
files = {f"website/.agents/skills/part-{n}/SKILL.md": skill(f"part-{n}", f"Skill number {n}") for n in range(70)} | {"home/.agents/skills/mine/SKILL.md": skill("mine", "My own skill")}
with App(theme, language, files) as a:
    T = a.T
    def config(): return json.loads((a.data / "config.json").read_text())["relay"]
    a.shot("empty"); a.press(T("Search sessions", "搜索会话")); a.shot("search"); a.press(T("Search sessions", "搜索会话"))
    a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.sees(T("Open at login", "开机启动")); a.shot("general"); a.press(T("Appearance", "外观")); a.sees(T("Frosted glass", "毛玻璃")); a.shot("appearance")
    a.press(T("Frosted glass", "毛玻璃")); a.until(lambda: a.prefs()["glass"] is False, "glass off"); a.shot("matte"); a.press(T("Frosted glass", "毛玻璃")); a.until(lambda: a.prefs()["glass"], "glass on")
    a.fill(T("Interface font", "界面字体"), "No Such Font"); a.sees(T("is not installed", "未安装")); assert a.prefs()["interfaceFont"] == ""
    a.fill(T("Interface font", "界面字体"), "Avenir Next"); a.until(lambda: a.prefs()["interfaceFont"] == "Avenir Next", "the font"); time.sleep(.5); a.shot("font")
    a.fill(T("Interface font", "界面字体"), ""); a.until(lambda: a.prefs()["interfaceFont"] == "", "the system font"); a.ok("appearance")
    a.press(T("Terminal", "终端")); a.fill(T("Font", "字体"), "Courier New, Menlo"); a.until(lambda: a.prefs()["terminalFont"] == "Courier New, Menlo", "the terminal font"); a.ok("terminal font")

    a.press(T("Phones", "手机")); a.sees(T("No devices are paired yet.", "还没有已配对设备。")); a.shot("phones")
    a.fill(T("Relay address", "中继地址"), "https://nowhere.example"); a.sees(T("Use a wss://", "请输入有效的 wss://"))
    a.fill(T("Relay address", "中继地址"), "wss://127.0.0.1:9/relay"); a.press(T("Use a relay", "使用中继")); a.until(lambda: a.call("/v1/relay")["runtime"]["enabled"], "relay on"); a.sees(T("Relay enabled", "中继已启用"))
    key = config()["hostSecret"]; change = T("Change…", "轮换…")
    a.press(change); a.press(T("Cancel", "取消")); assert config()["hostSecret"] == key
    a.press(change); a.press(T("Change Key", "轮换密钥")); a.until(lambda: config()["hostSecret"] != key, "a new key"); a.sees(T("Relay key changed", "密钥已轮换")); a.ok("relay")

    a.press(T("Add Device", "添加设备")); a.shot("add-device"); a.fill(T("Device name", "设备名称"), "Test phone", enter=False); a.press(T("Create QR Code", "生成二维码")); a.press(T("Copy Pairing Code", "复制配对串"))
    a.until(lambda: a.clipboard().startswith("prospero://pair?d="), "the code"); code = a.clipboard().split("d=")[1]; payload = json.loads(base64.urlsafe_b64decode(code + "=" * (-len(code) % 4))); assert payload["port"] == a.port and payload["token"] and payload["relay"]["url"] == "wss://127.0.0.1:9/relay", payload.keys()
    a.sees("Test phone", T("Waiting for its first connection", "等待首次连接")); a.shot("paired"); device = a.call("/v1/devices")["items"][0]; assert device["allowShell"] and device["allowOrchestration"]
    a.press(T("Done", "完成")); a.press(T("Revoke Test phone", "撤销设备 Test phone")); a.press(T("Revoke", "撤销")); a.until(lambda: a.call("/v1/devices")["items"] == [], "revoked"); a.sees(T("No devices are paired yet.", "还没有已配对设备。"))
    a.press(T("Add Device", "添加设备")); a.press(T("Allow terminals and agent sessions", "允许终端与 Agent 会话")); a.press(T("Create QR Code", "生成二维码")); a.until(lambda: len(a.call("/v1/devices")["items"]) == 1, "a read-only device"); device = a.call("/v1/devices")["items"][0]; assert not device["allowShell"] and not device["allowOrchestration"]; a.sees(T("Read only", "只读")); a.press(T("Done", "完成")); a.shot("devices"); a.ok("devices")
    a.press(T("Use a relay", "使用中继")); a.until(lambda: not a.call("/v1/relay")["runtime"]["enabled"], "relay off")

    a.press(T("Skills", "技能")); a.sees("part-0"); a.shot("skills"); a.press(T("Show 11 more", "再显示 11 个"))
    a.fill(T("Search skills", "搜索技能"), "My own"); a.sees("mine"); a.gone("part-0"); a.ok("skills")

    service = T("Service", "后台服务"); a.press(service); a.sees(T("Version", "版本")); (a.data / "app-launch.log").open("a").write("hello\nAuthorization: Bearer abcdefghijklmnop\n"); a.sees("hello"); assert "abcdefghijklmnop" not in a.texts(); a.shot("service")
    clear = T("Clear the log", "清空日志"); a.press(clear); a.press(T("Cancel", "取消")); a.sees("hello"); a.press(clear); a.press(T("Clear", "清空")); a.gone("hello"); a.ok("log")
    a.press(T("Stop", "停止")); a.until(lambda: T("Start", "启动") in a.buttons().split("\n"), "stopped"); time.sleep(4); a.shot("stopped")
    try: a.call("/v1/health"); raise SystemExit("FAIL the service came back by itself")
    except OSError: pass
    a.press(T("Start", "启动")); a.until(lambda: a.call("/v1/health"), "started again", 20); a.ok("stop and start"); print("all", len(a.done), "passed")
