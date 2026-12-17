import { useState } from "react";
import { MoreHorizontal, Plus, Search, Settings, SquarePen } from "lucide-react";
import type { PublicBot } from "../../../shared/types";
import { Input } from "@/components/ui/input";
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from "@/components/ui/dropdown-menu";
import {
  SidebarGroup, SidebarGroupAction, SidebarGroupContent, SidebarGroupLabel, SidebarMenu,
  SidebarMenuAction, SidebarMenuButton, SidebarMenuItem,
} from "@/components/ui/sidebar";
import { useLocale } from "../locale";
import { formatRelativeTime, reminderTitle } from "./bot-helpers";

type BotRosterProps = {
  bots: PublicBot[];
  selectedId: string | undefined;
  select: (id: string) => void;
  create: () => void;
  newThread: (id: string) => void;
  edit: (bot: PublicBot) => void;
};

export function BotRoster({ bots, selectedId, select, create, newThread, edit }: BotRosterProps) {
  const { t } = useLocale();
  const [query, setQuery] = useState("");
  const needle = query.trim().toLowerCase();
  const visible = bots.filter(bot => !needle || [bot.name, bot.model, bot.agent, bot.description]
    .some(value => value?.toLowerCase().includes(needle)));

  return (
    <div className="bot-roster">
      <div className="bot-roster-search">
        <Search aria-hidden="true" />
        <Input type="search" value={query} onChange={event => setQuery(event.target.value)}
          onKeyDown={event => { if (event.key === "Escape") setQuery(""); }}
          placeholder={t("搜索 Bot", "Search bots")} aria-label={t("搜索 Bot", "Search bots")} />
      </div>
      {needle && !visible.length && <p className="px-4 py-3 text-xs text-muted-foreground">{t("未找到 Bot", "No bots found")}</p>}
      {(["master", "sub"] as const).map(kind => {
        const group = visible.filter(bot => bot.kind === kind);
        if (needle && !group.length) return null;
        return (
          <SidebarGroup key={kind} className="workspace-sidebar-group">
            <SidebarGroupLabel>{kind === "master" ? t("主控 Bot", "Personal") : t("子 Bot 团队", "Team")}</SidebarGroupLabel>
            {kind === "sub" && (
              <SidebarGroupAction aria-label={t("新建子 Bot", "New Sub-Bot")} title={t("新建子 Bot", "New Sub-Bot")} onClick={create}>
                <Plus />
              </SidebarGroupAction>
            )}
            <SidebarGroupContent>
              <SidebarMenu>
                {group.map(bot => {
                  const recent = bot.threads.reduce<(typeof bot.threads)[number] | undefined>(
                    (last, item) => !last || item.updatedAt > last.updatedAt ? item : last, undefined,
                  );
                  const detail = recent?.isPrimary ? t("主对话", "Main chat")
                    : recent?.chatName || (recent && reminderTitle(recent.title)) || recent?.title || bot.description || bot.agent;
                  return (
                    <SidebarMenuItem key={bot.id}>
                      <SidebarMenuButton size="lg" className="bot-roster-button" isActive={selectedId === bot.id}
                        tooltip={[bot.name, bot.agent, bot.model].filter(Boolean).join(" · ")}
                        aria-label={bot.name} onClick={() => select(bot.id)}>
                        <span className="bot-roster-row">
                          <span className="bot-roster-avatar" aria-hidden="true">{bot.avatar}</span>
                          <span className="bot-roster-copy">
                            <span className="bot-roster-name-line">
                              <span className="truncate font-medium">{bot.name}</span>
                              {bot.feishu.enabled && <span className="bot-feishu-dot" data-state={bot.feishuStatus.state} />}
                              {bot.unreadProactiveCount > 0
                                ? <span className="bot-unread-pill">{bot.unreadProactiveCount}</span>
                                : recent && <small>{formatRelativeTime(recent.updatedAt, t)}</small>}
                            </span>
                            <span className="bot-roster-meta truncate">{detail}</span>
                          </span>
                        </span>
                      </SidebarMenuButton>
                      <DropdownMenu>
                        <DropdownMenuTrigger render={
                          <SidebarMenuAction showOnHover aria-label={t("Bot 操作", "Bot actions")} title={t("更多操作", "More")}>
                            <MoreHorizontal />
                          </SidebarMenuAction>
                        } />
                        <DropdownMenuContent align="end" side="right">
                          <DropdownMenuItem onClick={() => newThread(bot.id)}><SquarePen />{t("新对话", "New chat")}</DropdownMenuItem>
                          <DropdownMenuItem onClick={() => edit(bot)}><Settings />{t("配置 Bot", "Configure Bot")}</DropdownMenuItem>
                        </DropdownMenuContent>
                      </DropdownMenu>
                    </SidebarMenuItem>
                  );
                })}
                {kind === "sub" && !group.length && (
                  <SidebarMenuItem>
                    <SidebarMenuButton onClick={create}><Plus /><span>{t("创建第一个子 Bot", "Create first Sub-Bot")}</span></SidebarMenuButton>
                  </SidebarMenuItem>
                )}
              </SidebarMenu>
            </SidebarGroupContent>
          </SidebarGroup>
        );
      })}
    </div>
  );
}
