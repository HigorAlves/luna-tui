// Engines: the names packs, luna.yaml and the boards use for "what runs this". An engine is a
// catalog model (./models.ts) plus how it is paid for; its runtime is the catalog entry's.
// Effort is not here: the pack sets it, and a run or a repo may override it (`effortProblem`, ./packs.ts). See RFC 0002.
import { z } from "zod";

import { MODELS, type ModelEntry, type ModelKey, type RuntimeId } from "../models.ts";

export interface Engine {
  model: ModelKey;
  /** The credential the run needs; absent means the runtime's own (Claude: the subscription token first). */
  auth?: "subscription" | "chatgpt" | "api-key";
}

export const ENGINES = {
  "claude:opus": { model: "anthropic/opus-5.5" },
  "claude:sonnet": { model: "anthropic/sonnet-5.5" },
  "claude:haiku": { model: "anthropic/haiku-5.5" },
  // The same OpenAI models twice: on the Codex (ChatGPT) login, and on an OpenAI API key.
  "codex:sol": { model: "openai/gpt-5.6-terra", auth: "chatgpt" },
  "codex:luna": { model: "openai/gpt-6-luna", auth: "chatgpt" },
  "openai:sol": { model: "openai/gpt-6-sol", auth: "api-key" },
  "openai:luna": { model: "openai/gpt-6-luna", auth: "api-key" },
  jev: { model: "typesafe/jev" },
} as const satisfies Record<string, Engine>;

export const EngineId = z.enum(Object.keys(ENGINES) as [keyof typeof ENGINES, ...(keyof typeof ENGINES)[]]);
export type EngineId = z.infer<typeof EngineId>;

/** The next engine up from each, for the one shot a task gets after a `too_complex` escalation. */
export const STRONGER: Partial<Record<EngineId, EngineId>> = { "claude:haiku": "claude:sonnet", "claude:sonnet": "claude:opus", "codex:luna": "codex:sol" };

/** The engine a pack's default steps up to, when the pack allows it; null otherwise. */
export function stronger(pack: { engines: { default: EngineId; allowed: readonly EngineId[] } }): EngineId | null {
  const next = STRONGER[pack.engines.default];
  return next && pack.engines.allowed.includes(next) ? next : null;
}

/** The engine of the other family that takes over a pack when `engine`'s family reaches its usage limit, best first, by tier
 *  (haiku, sonnet: luna; opus: sol). This is not `allowed`: `allowed` lists what a person may choose as the normal engine,
 *  while a stand-in runs only after a limit. Metered engines (`openai:*`, `jev`) are never stand-ins. */
export function standIns(engine: EngineId, kind: "decision" | "agent"): EngineId[] {
  switch (engine) {
    case "claude:haiku":
    case "claude:sonnet":
      return ["codex:luna"];
    case "claude:opus":
      return ["codex:sol"];
    case "codex:luna":
      return kind === "decision" ? ["claude:haiku"] : ["claude:sonnet", "claude:haiku"];
    case "codex:sol":
      return ["claude:opus", "claude:sonnet"];
    default:
      return [];
  }
}

export interface ResolvedEngine {
  id: EngineId;
  runtime: RuntimeId;
  /** The pinned ID the runtime passes to its SDK. */
  modelId: string;
  /** The model's ID on the Vercel AI Gateway, when it is served there. */
  gatewayId?: string;
  pricing?: ModelEntry["pricing"];
  caps: ModelEntry["caps"];
}

export function resolveEngine(id: EngineId): ResolvedEngine {
  const model = MODELS[ENGINES[id].model];
  return { id, runtime: model.runtime, modelId: model.id, ...(model.gatewayId && { gatewayId: model.gatewayId }), ...(model.pricing && { pricing: model.pricing }), caps: model.caps };
}

/** Whose credential an engine spends, and so whose usage window it shares: a ChatGPT limit on
 *  the Codex login never stops a Claude stage, nor the other way round. */
export type CredentialOwner = "claude" | "codex" | "openai" | "typesafe";

export function credentialOwner(id: EngineId): CredentialOwner {
  const { runtime } = resolveEngine(id);
  if (runtime === "claude") return "claude";
  if (runtime === "jev") return "typesafe";
  return (ENGINES[id] as Engine).auth === "chatgpt" ? "codex" : "openai";
}

const METERED_OWNERS: readonly CredentialOwner[] = ["codex", "openai", "typesafe"];

/** Why `key` cannot name a monthly cap (MACHINE_ENGINE_BUDGETS, luna.yaml `budget.engines`), or
 *  null: a cap names an engine or a credential, whose engines it then counts together. Claude has
 *  none: every pack's default runs on it, so a spent cap would leave no engine to run. */
export function engineBudgetKeyProblem(key: string): string | null {
  if (key === "claude" || key.startsWith("claude:")) return `${key}: no monthly cap on Claude, every pack's default runs on it (use policy.monthly_budget_usd or MACHINE_DAILY_BUDGET_USD)`;
  if (key in ENGINES || (METERED_OWNERS as string[]).includes(key)) return null;
  return `${key}: not an engine or a credential (${METERED_OWNERS.join(", ")})`;
}

/** Monthly caps in USD by engine (`openai:sol`) or credential (`openai`); 0 holds an engine once it has cost anything. */
export const EngineBudgets = z.record(z.string(), z.number().nonnegative()).superRefine((caps, ctx) => {
  for (const key of Object.keys(caps)) {
    const problem = engineBudgetKeyProblem(key);
    if (problem) ctx.addIssue({ code: "custom", path: [key], message: problem });
  }
});
export type EngineBudgets = z.infer<typeof EngineBudgets>;
