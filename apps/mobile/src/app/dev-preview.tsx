import { useMemo, useState } from "react";
import { View } from "react-native";
import { Redirect, Stack } from "expo-router";
import type { PublicBot } from "@prospero/protocol";
import { BotComposerBar } from "@/components/bots/BotComposerBar";
import { BotListPage } from "@/components/bots/BotListPage";
import { BotProfilePage } from "@/components/bots/BotProfilePage";
import { useBotWorkbenchStyles } from "@/components/bots/styles";
import { ModeSwitch } from "@/components/ModeSwitch";
import { ModeTabBar } from "@/components/ModeTabBar";
import { assistantPalette, type HomeMode } from "@/lib/mode-theme";
import { MobileThemeContext, useMobileTheme } from "@/lib/theme";

/**
 * 仅开发构建可见的界面预览：用假数据渲染助理的资料页和输入栏，不需要配对电脑。
 * 打开方式：prospero://dev-preview
 */
export default function DevPreview() {
  const theme = useMobileTheme();
  const [mode, setMode] = useState<HomeMode>("bot");
  const [draft, setDraft] = useState("");
  const [page, setPage] = useState<"list" | "profile">("list");
  const botStyles = useBotWorkbenchStyles();
  const assistant = useMemo(
    () => ({ scheme: theme.scheme, palette: assistantPalette(theme.palette, theme.scheme) }),
    [theme],
  );
  const [now] = useState(() => Date.now());
  const bot = useMemo(
    () =>
      ({
        id: "master",
        name: "Prospero",
        avatar: "⚡",
        description: "你的个人助理：记事、提醒、给电脑派活。",
        agent: "claude",
        tasks: [
          { id: "r1", botId: "master", name: "给相机后背换卷，下午去拍", kind: "one_shot", status: "enabled", runAt: now + 50 * 60_000 },
          { id: "c1", botId: "master", name: "NAS 下载巡检", kind: "cron", status: "enabled", rrule: "FREQ=HOURLY;INTERVAL=6", nextRunAt: now + 2 * 3_600_000 },
          { id: "c2", botId: "master", name: "整理本周拍摄清单", kind: "cron", status: "paused", rrule: "FREQ=WEEKLY;BYDAY=FR;BYHOUR=20;BYMINUTE=0" },
        ],
        notices: [
          { id: "n1", botId: "master", threadId: "t1", title: "NAS 下载巡检", summary: "队列剩 4 个模型，磁盘还有 1.2 TB，夜间没有失败项。", createdAt: now - 3 * 3_600_000, read: false },
        ],
        threads: [
          { id: "t2", botId: "master", sessionId: "s2", title: "跑一遍移动端测试", channel: "desktop", isPrimary: false, unreadCount: 0, messageCount: 4, lastMessagePreview: "151 个测试全部通过", createdAt: now, updatedAt: now - 40 * 60_000 },
        ],
        memoryItems: [
          { id: "m1", category: "preference", content: "回测报告只看夏普和最大回撤", archived: false },
          { id: "m2", category: "habit", content: "本地 Mac 构建都用自己的开发证书签名", archived: false },
        ],
      }) as unknown as PublicBot,
    [now],
  );
  const noop = () => undefined;
  if (!__DEV__) return <Redirect href="/" />;
  return (
    <View style={{ flex: 1, backgroundColor: theme.palette.bg }}>
      <Stack.Screen
        options={{
          title: "",
          headerTitleAlign: "left",
          headerTitle: () => <ModeSwitch mode={mode} assistantUnread onChange={setMode} />,
        }}
      />
      {mode === "bot" ? (
        <MobileThemeContext.Provider value={assistant}>
          {page === "list" ? (
            <BotListPage
              bots={[
                { ...bot, unreadProactiveCount: 1, latestProactiveNotice: bot.notices[0], kind: "master", updatedAt: now - 3 * 3_600_000 },
                { ...bot, id: "b2", name: "调研助手", avatar: "🔍", kind: "sub", description: "信息搜集、技术对比与结构化简报", threads: [{ ...bot.threads[0], isPrimary: true, lastMessagePreview: "三家向量数据库的对比表整理好了，结论在最上面。", updatedAt: now - 26 * 3_600_000 }], unreadProactiveCount: 0, notices: [], updatedAt: 0 },
                { ...bot, id: "b3", name: "量化复核", avatar: "📊", kind: "sub", description: "回测结果复核与指标解读", threads: [], unreadProactiveCount: 0, notices: [], updatedAt: 0 },
              ] as unknown as PublicBot[]}
              sessions={{}}
              nowMs={now}
              bottomInset={30}
              onOpenBot={() => setPage("profile")}
              onNewBot={noop}
            />
          ) : (
          <>
          <View style={{ flex: 1 }}>
            <BotProfilePage
              bot={bot}
              botCount={2}
              sessions={{}}
              nowMs={now}
              modelLabel="默认"
              onBack={() => setPage("list")}
              onOpenTasks={noop}
              onOpenTask={noop}
              onAddTask={noop}
              onToggleTask={noop}
              onOpenMemory={noop}
              onOpenThreads={noop}
              onOpenHarness={noop}
              onOpenModels={noop}
              onOpenCapabilities={noop}
              onOpenBots={noop}
              onOpenNotice={noop}
              onOpenThread={noop}
              onCompleteReminder={noop}
              onSnoozeReminder={noop}
            />
          </View>
          <BotComposerBar
            styles={botStyles}
            placeholder="给 Prospero 发消息"
            draft={draft}
            onChangeDraft={setDraft}
            imageUris={[]}
            onRemoveImage={noop}
            onPickImage={noop}
            sending={false}
            onSend={() => setDraft("")}
            quickPhrases={["提醒我", "记住：", "让电脑"]}
            bottomPadding={30}
          />
          </>
          )}
        </MobileThemeContext.Provider>
      ) : (
        <>
          <View style={{ flex: 1 }} />
          <ModeTabBar
            items={[
              { key: "sessions", label: "会话", icon: "square.stack.3d.up" },
              { key: "terminals", label: "终端", icon: "terminal", dot: true },
              { key: "orchestration", label: "编排", icon: "point.3.connected.trianglepath.dotted" },
              { key: "create", label: "新建", icon: "plus" },
            ]}
            activeKey="sessions"
            onSelect={noop}
          />
        </>
      )}
    </View>
  );
}
