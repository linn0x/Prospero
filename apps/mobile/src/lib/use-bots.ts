import { useCallback, useEffect, useRef, useState } from "react";
import type { BotAction, BotActionResult, PublicBot } from "@prospero/protocol";
import type { HostConnection } from "./connection";
import type { ConnStatus } from "./store";

const EMPTY_BOTS: PublicBot[] = [];

export function useMobileBots(
  conn: HostConnection | null,
  status: ConnStatus,
  hostCapabilities?: readonly string[] | null,
) {
  const [bots, setBots] = useState<PublicBot[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const generationRef = useRef(0);

  const hasBotCapability = hostCapabilities
    ? hostCapabilities.includes("bots.v1")
    : Boolean(conn?.supportsBots);
  const supported = Boolean(conn && status === "connected" && hasBotCapability);

  const refresh = useCallback(async () => {
    if (!conn || status !== "connected" || !hasBotCapability) return;
    const gen = generationRef.current;
    setLoading(true);
    setError(null);
    try {
      const res = await conn.botAction({ kind: "list" });
      if (gen !== generationRef.current) return;
      if (res.bots) setBots(res.bots);
    } catch (err) {
      if (gen !== generationRef.current) return;
      setError(err instanceof Error ? err.message : "加载个人 Bot 失败");
    } finally {
      if (gen === generationRef.current) {
        setLoading(false);
      }
    }
  }, [conn, hasBotCapability, status]);

  useEffect(() => {
    generationRef.current += 1;
    const gen = generationRef.current;
    if (!supported || !conn) {
      return;
    }
    let cancelled = false;
    void (async () => {
      await Promise.resolve();
      if (cancelled || gen !== generationRef.current) return;
      setLoading(true);
      setError(null);
      try {
        const res = await conn.botAction({ kind: "list" });
        if (cancelled || gen !== generationRef.current) return;
        if (res.bots) setBots(res.bots);
      } catch (err) {
        if (cancelled || gen !== generationRef.current) return;
        setError(err instanceof Error ? err.message : "加载个人 Bot 失败");
      } finally {
        if (!cancelled && gen === generationRef.current) {
          setLoading(false);
        }
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [conn, supported]);

  useEffect(() => {
    if (!conn) return;
    const gen = generationRef.current;
    return conn.events.on("botsChanged", (msg) => {
      if (gen !== generationRef.current) return;
      if (Array.isArray(msg.bots)) {
        setBots(msg.bots as PublicBot[]);
      }
    });
  }, [conn]);

  const runAction = useCallback(
    async (action: BotAction): Promise<BotActionResult> => {
      if (!conn) throw new Error("主机未连接");
      const gen = generationRef.current;
      const res = await conn.botAction(action);
      if (gen === generationRef.current && res.bots) {
        setBots(res.bots);
      }
      return res;
    },
    [conn],
  );

  return {
    supported,
    bots: supported ? bots : EMPTY_BOTS,
    loading: supported ? loading : false,
    error: supported ? error : null,
    refresh,
    runAction,
  };
}
