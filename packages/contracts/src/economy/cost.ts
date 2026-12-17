import type { ModelEntry } from "../models.ts";

/** The call's cost at the catalog's price; null without a price or a token count. `inputTokens` counts every input
 *  token, the cached reads too (eve's and the AI SDK's convention); the cached ones are charged at the cached price,
 *  or at the input price when the model has none, and the rest at the input price. */
export function costOf(pricing: ModelEntry["pricing"], inputTokens: number | null, outputTokens: number | null, cachedTokens = 0): number | null {
  if (!pricing || inputTokens === null) return null;
  const cached = Math.min(inputTokens, Math.max(0, cachedTokens));
  // Rounded to 8 decimals, what pack_runs keeps: float noise (0.00003255000000000001) stops there.
  const usd = ((inputTokens - cached) * pricing.inputPerMTokUsd + cached * (pricing.cachedInputPerMTokUsd ?? pricing.inputPerMTokUsd) + (outputTokens ?? 0) * (pricing.outputPerMTokUsd ?? 0)) / 1_000_000;
  return Math.round(usd * 1e8) / 1e8;
}
