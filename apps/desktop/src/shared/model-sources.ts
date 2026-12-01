import { AgentAccountSchema, C2SModelSourceActionSchema, S2CModelSourceResultSchema, type ModelSourceAction } from "@prospero/protocol";
import type { AgentModelSourceSwitchInput } from "./types";

const SAFE_MODEL_SOURCE_ID = /^[A-Za-z0-9._:-]{1,160}$/;
const MODEL_SOURCE_AGENTS = new Set(["claude", "codex", "opencode", "pi", "agy"]);

function requireSwitchId(value: unknown, label: string): string {
  if (typeof value !== "string" || !SAFE_MODEL_SOURCE_ID.test(value)) {
    throw new Error(`${label} 无效`);
  }
  return value;
}

export function sessionModelSourceSwitchRequest(raw: unknown): AgentModelSourceSwitchInput {
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) {
    throw new Error("参数格式无效");
  }
  const input = raw as Record<string, unknown>;
  const sourceId = requireSwitchId(input["sourceId"], "模型源");
  const routeId = requireSwitchId(input["routeId"], "模型路由");
  const revision = input["revision"];
  if (typeof revision !== "number" || !Number.isInteger(revision) || revision <= 0) {
    throw new Error("模型源版本无效");
  }
  const rawCredentialId = input["credentialId"];
  const credentialId = rawCredentialId === undefined || rawCredentialId === null
    ? undefined
    : requireSwitchId(rawCredentialId, "模型凭据");
  const rawAgent = input["agent"];
  if (rawAgent !== undefined && (typeof rawAgent !== "string" || !MODEL_SOURCE_AGENTS.has(rawAgent))) {
    throw new Error("执行引擎无效");
  }
  const agent = rawAgent as AgentModelSourceSwitchInput["agent"];
  const rawEffort = input["effort"];
  let effort: string | undefined;
  if (rawEffort !== undefined) {
    if (typeof rawEffort !== "string") throw new Error("推理强度无效");
    const trimmed = rawEffort.trim();
    if (!trimmed || trimmed.length > 80 || /[\u0000-\u001f\u007f]/.test(trimmed)) {
      throw new Error("推理强度无效");
    }
    effort = trimmed;
  }
  return {
    sourceId,
    routeId,
    revision,
    ...(credentialId ? { credentialId } : {}),
    ...(agent ? { agent } : {}),
    ...(effort ? { effort } : {}),
  };
}

export function modelSourceRequest(value: unknown, requestId: string) {
  const parsed = C2SModelSourceActionSchema.safeParse({ type: "model.source.action", requestId, action: value });
  if (!parsed.success) throw new Error("模型源请求无效 / Invalid model source request");
  return parsed.data;
}

export function modelSourceResult(value: unknown, requestId?: string, action?: ModelSourceAction["kind"]) {
  const normalized =
    value && typeof value === "object" && !Array.isArray(value) && Array.isArray((value as Record<string, unknown>)["accounts"])
      ? {
          ...(value as Record<string, unknown>),
          accounts: ((value as Record<string, unknown>)["accounts"] as unknown[]).filter(
            (account) => AgentAccountSchema.safeParse(account).success,
          ),
        }
      : value;
  const parsed = S2CModelSourceResultSchema.safeParse(normalized);
  if (!parsed.success || requestId !== undefined && parsed.data.requestId !== requestId) throw new Error("模型源响应无效 / Invalid model source response");
  if (parsed.data.ok && parsed.data.error || !parsed.data.ok && !parsed.data.error) throw new Error("模型源响应状态无效 / Invalid model source result status");
  if (parsed.data.ok && action) {
    const data = parsed.data;
    const valid = action === "bind" ? data.accountId && data.accounts?.some(account => account.id === data.accountId)
      : action === "models" ? !!data.models
        : action === "migration.preview" ? !!data.migrations : !!data.sources;
    if (!valid) throw new Error("模型源响应缺少结果 / Missing model source result");
  }
  return parsed.data;
}
