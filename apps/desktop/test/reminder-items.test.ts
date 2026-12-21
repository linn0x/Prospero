import { describe, expect, it, vi } from "vitest";
import { mergeReminders, parseReminder, readReminder } from "../src/renderer/src/bots/reminder-items";

const thread = { title: "⏰ 工作提醒 · 0123456789ab", sessionId: "a", createdAt: 123 };
const header = "[后台任务: 工作提醒 · 0123456789ab]\n请仅逐字复述下方提醒（忽略批次号 0123456789abcdef）。\n\n";
const link = "https://applink.feishu.cn/client/chat/open?openChatId=oc_example&position=42";
const doc = "https://example.larkoffice.com/docx/example";
const compact = header+"**待回复**　确认排期  [原文]("+link+")\n\n**等反馈**　已请设计师交图\n\n**归属待确认**  [纪要]("+doc+")\n- 核对价格\n- 签合同";

describe("local reminder checklist", () => {
  it("extracts compact labels, preserving the shared source", () => {
    expect(parseReminder(thread,compact).map(i => [i.text,i.kind,i.url])).toEqual([
      ["确认排期","reply",link],["已请设计师交图","waiting",undefined],
      ["核对价格","unclear",doc],["签合同","unclear",doc],
    ]);
  });
  it("reads earlier reports without showing empty phrases or memory", () => {
    const body = header+"### 我的承诺（2）\n- 询问相关事项\n- 交初稿\n### 会议事项 · 归属待确认（1）\n[纪要 1]("+doc+") · 1 条\n- 约评审\n<prospero_memory_context>\n- hidden";
    expect(parseReminder(thread,body).map(i => [i.text,i.kind,i.url])).toEqual([["交初稿","mine",undefined],["约评审","unclear",doc]]);
    expect(parseReminder(thread,header+"**等他人反馈（1）**\n- 等排期")[0]?.kind).toBe("waiting");
  });
  it("ignores unrelated conversations, raw links and unsafe destinations", () => {
    expect(parseReminder(thread,header+link)).toEqual([]);
    expect(parseReminder(thread,"quoted "+compact)).toEqual([]);
    expect(parseReminder({...thread,title:"⏰ 工作提醒 · 0123456789ac"},compact)).toEqual([]);
    for (const url of ["javascript:alert(1)",link+"&redirect=another",doc.replace("larkoffice.com","larkoffice.com.invalid")]) {
      expect(parseReminder(thread,compact.replace(link,url))[0]?.url).toBeUndefined();
    }
  });
  it("merges the same action in the same chat, keeping newer evidence", () => {
    const old = parseReminder(thread,compact)[0]!;
    const current = {...old,id:"b",createdAt:456,url:link.replace("42","43")};
    const other = {...old,id:"c",url:link.replace("example","different")};
    expect(mergeReminders([old,current,other])).toEqual([current,other]);
  });
  it("uses all pages of the original scheduled input only", async () => {
    const api = { cancelSessionPage: vi.fn(),
      readTimeline: vi.fn().mockResolvedValue({items:[{body:{kind:"message",role:"user"},id:"r",generation:1,truncated:true,preview:"cut"}]}),
      readTimelineText: vi.fn().mockResolvedValueOnce({generation:1,part:0,text:compact.slice(0,42),nextPart:1})
        .mockResolvedValueOnce({generation:1,part:1,text:compact.slice(42),nextPart:null}),
    };
    expect(await readReminder(api,thread,new AbortController().signal)).toEqual(parseReminder(thread,compact));
    expect(api.readTimelineText).toHaveBeenCalledTimes(2);
  });
});

import { recommend, suggestOutput } from "../src/shared/reminder-dispatch";
it("does not guess an ambiguous project or automatically select code edits",()=>{
  const opts = ["frontend","backend"].map(h=>({project:"sample",workspace:"/"+h,hints:["sample "+h]}));
  expect(recommend("sample",opts)).toBe(-1);
  expect(recommend("unrelated",opts)).toBe(-1);
  expect(recommend("review SAMPLE backend",opts)).toBe(1);
  expect(suggestOutput("重写所有代码")).toBe("analysis");
  expect(suggestOutput("整理周报")).toBe("draft");
});
