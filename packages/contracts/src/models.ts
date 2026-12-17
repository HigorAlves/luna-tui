// The model catalog: the only file in the repo that names a provider's model ID. Engines
// (./engines.ts) name a catalog key; a pinned ID only changes here, so a model never drifts
// under an alias and an upgrade is one reviewed line. See RFC 0003.

import { z } from "zod";

/** The harness that runs a model, one per vendor SDK: apps/factory/src/runtimes/<runtime>/. */
export type RuntimeId = "claude" | "eve" | "jev";

/** How hard the model thinks: the pack asks for one, the model must support it. */
export type Effort = "low" | "medium" | "high";

/** The zod twin of `Effort`: what a run's input or a repo's luna.yaml may name. */
export const EffortId = z.enum(["low", "medium", "high"]);

export interface ModelEntry {
  runtime: RuntimeId;
  /** The exact ID the vendor SDK takes. */
  id: string;
  /** The name a person reads ("Opus 5.5"). */
  label: string;
  status: "preview" | "ga" | "deprecated";
  /** A deprecated model may still run until this date (YYYY-MM-DD), not after. */
  retireAfter?: string;
  /** The same model on the Vercel AI Gateway, when it is served there: the ID the AI SDK takes. */
  gatewayId?: string;
  /** What a call costs, when the vendor reports no cost of its own; the only place a price lives. */
  pricing?: { inputPerMTokUsd: number; /** The price of an input token served from the cache; the input price when absent. */ cachedInputPerMTokUsd?: number; outputPerMTokUsd?: number };
  caps: {
    /** It can call tools, so it can run an agent pack. */
    tools: boolean;
    /** It can answer through a JSON schema. */
    structured: boolean;
    effort: Effort[];
    /** It reads an image a tool returns (a file read from /design or /evidence): a pack that needs vision runs only on such a model (RFC 0013). */
    vision: boolean;
  };
}

const ALL_EFFORTS: Effort[] = ["low", "medium", "high"];
const AGENT = { tools: true, structured: true, effort: ALL_EFFORTS };
/** An agent model that reads images, and one that does not or is not yet known to on its route (the Codex backend: RFC 0013's probe). */
const SEES = { ...AGENT, vision: true };
const BLIND = { ...AGENT, vision: false };

// OpenAI prices: https://developers.openai.com/api/docs/pricing.md, read 2026-12-17, USD per 1M tokens, short context
// (up to 272K input tokens; the long-context rates are not applied). gpt-5.6-terra and gpt-6-sol use the standard tier.
// gpt-6-luna uses the Fast tier (priority processing, which the catalog's "-fast" id is); its standard tier is
// 0.10 input, 0.01 cached, 0.50 output. A Codex (ChatGPT) login is not billed per token: the figure is the API price
// of the same tokens, an estimate.
const CATALOG = {
  "anthropic/opus-5.5": { runtime: "claude", id: "claude-opus-5-5", label: "Opus 5.5", status: "ga", caps: SEES },
  "anthropic/sonnet-5.5": { runtime: "claude", id: "claude-sonnet-5-5", label: "Sonnet 5.5", status: "ga", caps: SEES },
  "anthropic/haiku-5.5": { runtime: "claude", id: "claude-haiku-5-5", label: "Haiku 5.5", status: "ga", caps: SEES },
  "openai/gpt-6-sol": { runtime: "eve", id: "gpt-6-sol", label: "GPT-6 Sol", status: "preview", pricing: { inputPerMTokUsd: 2, cachedInputPerMTokUsd: 0.2, outputPerMTokUsd: 10 }, caps: BLIND },
  "openai/gpt-6-luna": { runtime: "eve", id: "gpt-6-luna-fast", label: "GPT-6 Luna", status: "preview", pricing: { inputPerMTokUsd: 0.2, cachedInputPerMTokUsd: 0.02, outputPerMTokUsd: 1 }, caps: SEES },
  // What a ChatGPT (Codex) login serves for the stronger engine: gpt-6-sol is API-only on it.
  "openai/gpt-5.6-terra": { runtime: "eve", id: "gpt-5.6-terra", label: "GPT-5.6 Terra", status: "preview", pricing: { inputPerMTokUsd: 2, cachedInputPerMTokUsd: 0.2, outputPerMTokUsd: 12 }, caps: SEES },
  // A decision model: typed answers to typed questions, no tools and no effort setting. Billed per
  // input token only, through TypeSafe's API or the Vercel AI Gateway alike.
  "typesafe/jev": {
    runtime: "jev",
    id: "jev-latest",
    label: "Jev",
    gatewayId: "typesafe-ai/jev",
    pricing: { inputPerMTokUsd: 0.042 },
    status: "preview",
    caps: { tools: false, structured: true, effort: [], vision: false },
  },
} as const satisfies Record<string, ModelEntry>;
export type ModelKey = keyof typeof CATALOG;
export const MODELS: Record<ModelKey, ModelEntry> = CATALOG;

/** Whether a model is past its retirement on `today` (YYYY-MM-DD): deprecated, and after retireAfter. */
export function retired(model: ModelEntry, today: string): boolean {
  return model.status === "deprecated" && model.retireAfter !== undefined && today > model.retireAfter;
}
