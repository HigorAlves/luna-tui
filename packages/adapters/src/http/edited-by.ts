// Who writes a ticket (RFC 0015, Sessions): a client that edits for a session says so, with `editedBy` in the body of `PATCH /tasks/{id}` or, on the routes
// whose body is something else, with `X-Luna-By: session`. The machine cannot see it otherwise; with neither the edit is a person's.
import type { EditedBy } from "@hardness/contracts";
import { z } from "@hono/zod-openapi";
import type { Context } from "hono";

import type { Pipeline } from "@hardness/application/pipeline";
import { BadRequest } from "./routes/kit.ts";

export const ByHeader = z.object({ "x-luna-by": z.string().optional().openapi({ example: "session", description: "`session` for an edit made through a session's tool: no clock then answers the ticket's gates until a person edits those fields or approves (`editedBySession`). Absent: a person" }) });

export function sessionWrites(c: Context, editedBy?: EditedBy): boolean {
  const by = c.req.header("x-luna-by")?.trim().toLowerCase();
  if (by !== undefined && by !== "session" && by !== "person") throw new BadRequest("X-Luna-By must be session or person");
  return by === "session" || editedBy !== undefined;
}

/** Runs an edit of a ticket's `fields` (as `editedBySession` names them). `theirs`: whether a person's edit of this kind makes them theirs again. */
export async function edited<T>(
  c: Context,
  pipeline: Pick<Pipeline, "get" | "noteSessionEdit" | "notePersonEdit">,
  id: string,
  fields: readonly string[],
  edit: () => Promise<T>,
  { theirs = true, editedBy }: { theirs?: boolean; editedBy?: EditedBy | undefined } = {},
): Promise<T> {
  if (sessionWrites(c, editedBy)) {
    // Marked first, so no clock answers between the two: an edit that is refused after leaves the ticket to a person, which is the safe side.
    if (fields.length > 0) await pipeline.noteSessionEdit(id, fields, editedBy?.sessionId ?? null);
    return edit();
  }
  const seen = theirs ? (await pipeline.get(id)).editedBySession : null;
  const out = await edit();
  if (seen && fields.some((field) => field in seen)) await pipeline.notePersonEdit(id, fields, seen);
  return out;
}
