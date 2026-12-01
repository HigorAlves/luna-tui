// An error that carries its own answer, so a route module can refuse with a code of its own without a line
// in app.ts: `{ error, message }` and, for a conflict, `current` (RFC 0014, "Errors").
import type { ApiError } from "@hardness/contracts";
import type { Context } from "hono";
import type { ContentfulStatusCode } from "hono/utils/http-status";

export class HttpProblem extends Error {
  constructor(
    readonly status: ContentfulStatusCode,
    readonly error: string,
    message: string,
    /** More fields of the body: `current`, the item as the server has it now. */
    readonly extra: Record<string, unknown> = {},
  ) {
    super(message);
    this.name = "HttpProblem";
  }
}

export const problemOf = (c: Context, problem: HttpProblem) => c.json<ApiError>({ error: problem.error, message: problem.message, ...problem.extra }, problem.status);
