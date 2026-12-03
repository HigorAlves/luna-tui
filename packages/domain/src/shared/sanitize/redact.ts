// The token shapes and `redact`, split out of the evidence markdown (RFC 0016) so that anything printing someone else's text needs no dependency on evidence.
import { TOKEN_SHAPES } from "../findings/index.ts";

/** The token shapes `redact` knows: the shared list, which the frames tool and `screenFindings` use too. */
export const SECRET_SHAPES = TOKEN_SHAPES;

/** Text with every token-shaped string (API keys, GitHub and Slack tokens, AWS key ids, JWTs) replaced by `[redacted]`. */
export function redact(text: string): string {
  return SECRET_SHAPES.reduce((out, shape) => out.replace(shape, "[redacted]"), text);
}
