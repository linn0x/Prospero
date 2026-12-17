import type { BotThread } from "@prospero/protocol";
import type { PickedImage } from "./attach";

export type Draft = { text: string; images: PickedImage[] };
export const EMPTY_DRAFT: Draft = { text: "", images: [] };

// The primary thread might only be created on the first send.
export function draftKeyFor(host?: string, bot?: string, thread?: Pick<BotThread, "id" | "isPrimary">) {
  return JSON.stringify([host, bot, thread?.isPrimary ? null : thread?.id]);
}

export function editDraft(all: Record<string, Draft>, key: string, edit: (prev: Draft) => Draft) {
  const next = edit(all[key] ?? EMPTY_DRAFT);
  const result = { ...all };
  if (!next.text && !next.images.length) delete result[key];
  else result[key] = next;
  return result;
}
