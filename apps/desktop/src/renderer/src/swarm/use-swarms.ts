import { useCallback, useEffect, useRef, useState } from "react";
import type {
  SwarmAction,
  SwarmActionResult,
  SwarmDetail,
  SwarmPost,
  SwarmScreenshot,
  SwarmSummary,
} from "../../../shared/types";
import { displayError } from "../state";

const DEFAULT_SWARMS_POLL_MS = 3_000;
const DEFAULT_SWARM_DETAIL_POLL_MS = 2_000;

export async function runSwarmAction(action: SwarmAction): Promise<SwarmActionResult> {
  if (typeof window.prospero?.swarmAction !== "function") {
    throw new Error("当前运行环境暂不支持 Swarm 模式");
  }
  const result = await window.prospero.swarmAction(action);
  if (!result.ok) {
    throw new Error(result.error?.message ?? "Swarm 操作失败");
  }
  return result;
}

export async function readSwarmScreenshot(path: string, swarmId?: string): Promise<string | undefined> {
  if (typeof window.prospero?.readSwarmScreenshot !== "function") {
    return undefined;
  }
  try {
    const result = await window.prospero.readSwarmScreenshot(path, swarmId);
    return result.ok && result.dataUrl ? result.dataUrl : undefined;
  } catch {
    return undefined;
  }
}

export type SwarmsCatalogState =
  | { phase: "disabled"; swarms: SwarmSummary[] }
  | { phase: "loading_initial"; swarms: SwarmSummary[] }
  | { phase: "ready"; swarms: SwarmSummary[] }
  | { phase: "revalidating"; swarms: SwarmSummary[]; previousError?: string }
  | { phase: "stale_error"; swarms: SwarmSummary[]; error: string }
  | { phase: "failed"; swarms: SwarmSummary[]; error: string };

export function reduceSwarmsCatalog(
  current: SwarmsCatalogState,
  event:
    | { type: "disable" }
    | { type: "start_request"; background?: boolean }
    | { type: "resolve"; swarms: SwarmSummary[] }
    | { type: "reject"; error: string },
): SwarmsCatalogState {
  switch (event.type) {
    case "disable":
      return { phase: "disabled", swarms: current.swarms };
    case "start_request":
      if (current.swarms.length > 0) {
        return {
          phase: "revalidating",
          swarms: current.swarms,
          ...(event.background && (current.phase === "stale_error" || current.phase === "failed")
            ? { previousError: current.error }
            : {}),
        };
      }
      return { phase: "loading_initial", swarms: [] };
    case "resolve":
      return { phase: "ready", swarms: event.swarms };
    case "reject":
      if (current.swarms.length > 0) {
        return {
          phase: "stale_error",
          swarms: current.swarms,
          error: event.error,
        };
      }
      return { phase: "failed", swarms: [], error: event.error };
  }
}

export type UseSwarmsOptions = {
  active?: boolean;
  pollIntervalMs?: number;
  sessionSignature?: string;
};

function normalizeOptions(
  optionsOrSignature?: string | boolean | UseSwarmsOptions,
  defaultPollMs = DEFAULT_SWARMS_POLL_MS,
): { active: boolean; pollIntervalMs: number; sessionSignature: string | undefined } {
  if (typeof optionsOrSignature === "string") {
    return { active: true, pollIntervalMs: defaultPollMs, sessionSignature: optionsOrSignature };
  }
  if (typeof optionsOrSignature === "boolean") {
    return { active: optionsOrSignature, pollIntervalMs: defaultPollMs, sessionSignature: undefined };
  }
  return {
    active: optionsOrSignature?.active ?? true,
    pollIntervalMs: optionsOrSignature?.pollIntervalMs ?? defaultPollMs,
    sessionSignature: optionsOrSignature?.sessionSignature,
  };
}

export function useSwarms(
  supported: boolean,
  optionsOrSignature?: string | boolean | UseSwarmsOptions,
) {
  const { active, pollIntervalMs, sessionSignature } = normalizeOptions(
    optionsOrSignature,
    DEFAULT_SWARMS_POLL_MS,
  );
  const [catalog, setCatalog] = useState<SwarmsCatalogState>(() =>
    supported ? { phase: "loading_initial", swarms: [] } : { phase: "disabled", swarms: [] },
  );
  const generation = useRef(0);
  const inFlight = useRef(false);

  const applySwarms = useCallback((next: SwarmSummary[]) => {
    generation.current++;
    setCatalog((current) => reduceSwarmsCatalog(current, { type: "resolve", swarms: next }));
  }, []);

  const refresh = useCallback(
    async (background = false) => {
      if (!supported || typeof window.prospero?.swarmAction !== "function") return;
      if (background && inFlight.current) return;
      const token = ++generation.current;
      inFlight.current = true;
      setCatalog((current) => reduceSwarmsCatalog(current, { type: "start_request", background }));
      try {
        const result = await runSwarmAction({ kind: "list" });
        if (generation.current === token) {
          setCatalog((current) =>
            reduceSwarmsCatalog(current, { type: "resolve", swarms: result.swarms ?? [] }),
          );
        }
      } catch (reason) {
        if (generation.current === token) {
          setCatalog((current) =>
            reduceSwarmsCatalog(current, { type: "reject", error: displayError(reason) }),
          );
        }
      } finally {
        if (generation.current === token) {
          inFlight.current = false;
        }
      }
    },
    [supported],
  );

  useEffect(() => {
    if (!supported) {
      generation.current++;
      inFlight.current = false;
      setCatalog((current) => reduceSwarmsCatalog(current, { type: "disable" }));
      return;
    }
    void refresh(false);
    const unsubscribe =
      typeof window.prospero?.onSwarmsChanged === "function"
        ? window.prospero.onSwarmsChanged((event) => {
            if (event?.swarms) {
              applySwarms(event.swarms);
            } else {
              void refresh(true);
            }
          })
        : () => {};
    const onFocus = () => {
      void refresh(true);
    };
    window.addEventListener("focus", onFocus);
    const timer =
      active && pollIntervalMs > 0
        ? window.setInterval(() => {
            void refresh(true);
          }, pollIntervalMs)
        : undefined;
    return () => {
      generation.current++;
      inFlight.current = false;
      unsubscribe();
      window.removeEventListener("focus", onFocus);
      if (timer !== undefined) window.clearInterval(timer);
    };
  }, [active, applySwarms, pollIntervalMs, refresh, supported]);

  useEffect(() => {
    if (!supported || !sessionSignature) return;
    void refresh(true);
  }, [refresh, sessionSignature, supported]);

  return {
    phase: catalog.phase,
    swarms: catalog.swarms,
    loading: catalog.phase === "loading_initial",
    revalidating: catalog.phase === "revalidating",
    error: catalog.phase === "failed" || catalog.phase === "stale_error" ? catalog.error : undefined,
    refresh: () => refresh(false),
    applySwarms,
  };
}

export type SwarmDetailState =
  | { phase: "idle"; swarmId: undefined; detail: undefined }
  | { phase: "disabled"; swarmId: string; detail: SwarmDetail | undefined }
  | { phase: "loading_initial"; swarmId: string; detail: undefined }
  | { phase: "ready"; swarmId: string; detail: SwarmDetail }
  | { phase: "revalidating"; swarmId: string; detail: SwarmDetail; previousError?: string }
  | { phase: "stale_error"; swarmId: string; detail: SwarmDetail; error: string }
  | { phase: "failed"; swarmId: string; detail: undefined; error: string };

export function mergeSwarmDetail(
  previous: SwarmDetail | undefined,
  incoming: SwarmDetail,
  incremental: boolean,
): SwarmDetail {
  if (!previous || previous.swarm.id !== incoming.swarm.id || !incremental) {
    return incoming;
  }

  const postsBySeq = new Map<number, SwarmPost>();
  for (const post of previous.posts) {
    postsBySeq.set(post.seq, post);
  }
  for (const post of incoming.posts) {
    postsBySeq.set(post.seq, post);
  }
  const posts = Array.from(postsBySeq.values()).sort((a, b) => a.seq - b.seq);

  const shotsByKey = new Map<string, SwarmScreenshot>();
  for (const shot of previous.screenshots) {
    shotsByKey.set(`${shot.seq}:${shot.path}`, shot);
  }
  for (const shot of incoming.screenshots) {
    shotsByKey.set(`${shot.seq}:${shot.path}`, shot);
  }
  const screenshots = Array.from(shotsByKey.values()).sort((a, b) => a.seq - b.seq);

  return {
    swarm: incoming.swarm,
    overview: incoming.overview,
    channels: incoming.channels,
    members: incoming.members,
    posts,
    screenshots,
  };
}

export function reduceSwarmDetail(
  current: SwarmDetailState,
  event:
    | { type: "clear" }
    | { type: "disable"; swarmId: string }
    | { type: "start_request"; swarmId: string; background?: boolean }
    | { type: "resolve"; detail: SwarmDetail; incremental: boolean }
    | { type: "reject"; swarmId: string; error: string },
): SwarmDetailState {
  switch (event.type) {
    case "clear":
      return { phase: "idle", swarmId: undefined, detail: undefined };
    case "disable":
      return {
        phase: "disabled",
        swarmId: event.swarmId,
        detail: current.swarmId === event.swarmId ? current.detail : undefined,
      };
    case "start_request":
      if (current.swarmId === event.swarmId && current.detail) {
        return {
          phase: "revalidating",
          swarmId: event.swarmId,
          detail: current.detail,
          ...(event.background && current.phase === "stale_error"
            ? { previousError: current.error }
            : {}),
        };
      }
      return { phase: "loading_initial", swarmId: event.swarmId, detail: undefined };
    case "resolve": {
      const base = current.swarmId === event.detail.swarm.id ? current.detail : undefined;
      const merged = mergeSwarmDetail(base, event.detail, event.incremental);
      return {
        phase: "ready",
        swarmId: merged.swarm.id,
        detail: merged,
      };
    }
    case "reject":
      if (current.swarmId === event.swarmId && current.detail) {
        return {
          phase: "stale_error",
          swarmId: event.swarmId,
          detail: current.detail,
          error: event.error,
        };
      }
      return { phase: "failed", swarmId: event.swarmId, detail: undefined, error: event.error };
  }
}

export type UseSwarmDetailOptions = UseSwarmsOptions;

export function useSwarmDetail(
  swarmId: string | undefined | null,
  supported = true,
  optionsOrSignature?: string | boolean | UseSwarmDetailOptions,
) {
  const targetId = swarmId?.trim() ? swarmId.trim() : undefined;
  const { active, pollIntervalMs, sessionSignature } = normalizeOptions(
    optionsOrSignature,
    DEFAULT_SWARM_DETAIL_POLL_MS,
  );
  const [state, setState] = useState<SwarmDetailState>(() => {
    if (!targetId) return { phase: "idle", swarmId: undefined, detail: undefined };
    return supported
      ? { phase: "loading_initial", swarmId: targetId, detail: undefined }
      : { phase: "disabled", swarmId: targetId, detail: undefined };
  });
  const generation = useRef(0);
  const inFlight = useRef(false);
  const lastSeqRef = useRef<number>(0);

  useEffect(() => {
    lastSeqRef.current = 0;
  }, [targetId]);

  const applyDetail = useCallback((next: SwarmDetail, incremental = false) => {
    generation.current++;
    const maxSeq = next.posts.reduce((max, post) => Math.max(max, post.seq), 0);
    if (maxSeq > lastSeqRef.current || !incremental) {
      lastSeqRef.current = Math.max(incremental ? lastSeqRef.current : 0, maxSeq);
    }
    setState((current) => reduceSwarmDetail(current, { type: "resolve", detail: next, incremental }));
  }, []);

  const refresh = useCallback(
    async (background = false) => {
      if (!targetId) {
        setState({ phase: "idle", swarmId: undefined, detail: undefined });
        return;
      }
      if (!supported || typeof window.prospero?.swarmAction !== "function") return;
      if (background && inFlight.current) return;
      const token = ++generation.current;
      inFlight.current = true;
      const sinceSeq = background && lastSeqRef.current > 0 ? lastSeqRef.current : undefined;
      setState((current) =>
        reduceSwarmDetail(current, { type: "start_request", swarmId: targetId, background }),
      );
      try {
        const result = await runSwarmAction({
          kind: "get",
          swarmId: targetId,
          ...(sinceSeq !== undefined ? { sinceSeq } : {}),
        });
        if (generation.current === token) {
          if (!result.swarm) {
            throw new Error("未返回 Swarm 详情");
          }
          const incoming = result.swarm;
          const incremental = sinceSeq !== undefined;
          const maxSeq = incoming.posts.reduce((max, post) => Math.max(max, post.seq), lastSeqRef.current);
          lastSeqRef.current = incremental ? maxSeq : incoming.posts.reduce((max, post) => Math.max(max, post.seq), 0);
          setState((current) =>
            reduceSwarmDetail(current, {
              type: "resolve",
              detail: incoming,
              incremental,
            }),
          );
        }
      } catch (reason) {
        if (generation.current === token) {
          setState((current) =>
            reduceSwarmDetail(current, {
              type: "reject",
              swarmId: targetId,
              error: displayError(reason),
            }),
          );
        }
      } finally {
        if (generation.current === token) {
          inFlight.current = false;
        }
      }
    },
    [supported, targetId],
  );

  useEffect(() => {
    if (!targetId) {
      generation.current++;
      inFlight.current = false;
      setState({ phase: "idle", swarmId: undefined, detail: undefined });
      return;
    }
    if (!supported) {
      generation.current++;
      inFlight.current = false;
      setState((current) => reduceSwarmDetail(current, { type: "disable", swarmId: targetId }));
      return;
    }
    void refresh(false);
    const unsubscribe =
      typeof window.prospero?.onSwarmsChanged === "function"
        ? window.prospero.onSwarmsChanged((event) => {
            if (event?.swarm && event.swarm.swarm.id === targetId) {
              applyDetail(event.swarm, false);
              return;
            }
            if (!event?.swarmId || event.swarmId === targetId) {
              void refresh(true);
            }
          })
        : () => {};
    const onFocus = () => {
      void refresh(true);
    };
    window.addEventListener("focus", onFocus);
    const timer =
      active && pollIntervalMs > 0
        ? window.setInterval(() => {
            void refresh(true);
          }, pollIntervalMs)
        : undefined;
    return () => {
      generation.current++;
      inFlight.current = false;
      unsubscribe();
      window.removeEventListener("focus", onFocus);
      if (timer !== undefined) window.clearInterval(timer);
    };
  }, [active, applyDetail, pollIntervalMs, refresh, supported, targetId]);

  useEffect(() => {
    if (!targetId || !supported || !sessionSignature) return;
    void refresh(true);
  }, [refresh, sessionSignature, supported, targetId]);

  return {
    phase: state.phase,
    detail: state.detail,
    swarm: state.detail?.swarm,
    overview: state.detail?.overview,
    channels: state.detail?.channels ?? [],
    members: state.detail?.members ?? [],
    posts: state.detail?.posts ?? [],
    screenshots: state.detail?.screenshots ?? [],
    loading: state.phase === "loading_initial",
    revalidating: state.phase === "revalidating",
    error: state.phase === "failed" || state.phase === "stale_error" ? state.error : undefined,
    refresh: () => refresh(false),
    applyDetail,
  };
}
