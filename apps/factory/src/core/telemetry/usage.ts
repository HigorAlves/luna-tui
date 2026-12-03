// What a runtime's own usage numbers mean as Build's token count: see `Tokens` in packages/contracts/src/economy/economy.ts. A runtime that gave no numbers gives null.
import { sumTokens, type Tokens } from "@hardness/contracts";

export { sumTokens };
export type { Tokens };

const num = (value: unknown): number | null => (typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : null);

export function claudeTokens(
  usage: { input_tokens?: number; output_tokens?: number; cache_creation_input_tokens?: number; cache_read_input_tokens?: number; cache_creation?: { ephemeral_5m_input_tokens?: number; ephemeral_1h_input_tokens?: number } | null } | undefined,
): Tokens | null {
  const input = num(usage?.input_tokens);
  const output = num(usage?.output_tokens);
  if (input === null || output === null) return null;
  const created = num(usage?.cache_creation_input_tokens) ?? 0;
  // The SDK splits the writes by lifetime when it can; when it does not, every write is priced as the common five-minute one.
  const write5m = num(usage?.cache_creation?.ephemeral_5m_input_tokens);
  const write1h = num(usage?.cache_creation?.ephemeral_1h_input_tokens);
  const tokens: Tokens = { input: input + created, output, cached: num(usage?.cache_read_input_tokens) ?? 0 };
  if (write5m !== null || write1h !== null) {
    tokens.cacheWrite5m = write5m ?? 0;
    tokens.cacheWrite1h = write1h ?? 0;
  } else if (created > 0) tokens.cacheWrite5m = created;
  return tokens;
}

/** eve's `Usage` (`usage.recorded`): `inputTokens` is every input token, `cacheReadTokens` the part of it served from the cache. */
export function eveTokens(usage: { inputTokens?: number; outputTokens?: number; cacheReadTokens?: number } | undefined): Tokens | null {
  const input = num(usage?.inputTokens);
  const output = num(usage?.outputTokens);
  if (input === null || output === null) return null;
  const cached = Math.min(input, num(usage?.cacheReadTokens) ?? 0);
  return { input: input - cached, output, cached };
}
