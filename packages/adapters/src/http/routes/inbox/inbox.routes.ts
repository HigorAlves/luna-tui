// The inbox, the digest and the notices.
import type { Context } from "hono";

import { type Inbox, NoInboxItemError, StaleInboxRevError } from "@hardness/application/inbox";
import { createOpenApiRouter } from "../../openapi/router.ts";
import { NOTICES_MAX, approveAllRoute, digestRoute, digestSeenRoute, inboxPatchRoute, inboxRoute, noticesRoute, noticesSeenRoute } from "./inbox.openapi.ts";
import { BadRequest, fail } from "../kit.ts";

function sinceOf(given: string | undefined): Date | null {
  if (given === undefined || given === "") return null;
  const at = new Date(given);
  if (Number.isNaN(at.getTime())) throw new BadRequest("since must be an ISO time");
  return at;
}

export function inboxRoutes({ inbox }: { inbox: Inbox }) {
  const app = createOpenApiRouter();
  app.openapi(inboxRoute, async (c) => {
    const { split } = c.req.valid("query");
    return c.json(await inbox.view(split === "all" ? undefined : split), 200);
  });
  app.openapi(inboxPatchRoute, async (c) => {
    const rev = c.req.header("if-match")?.trim();
    if (rev === undefined || rev === "") return fail(c, 428, "precondition_required", "send the item's rev: If-Match: <rev>");
    if (!/^\d{1,9}$/.test(rev)) throw new BadRequest("If-Match must be the rev, as a bare number");
    return c.json(await inbox.patch(c.req.valid("param").key, c.req.valid("json"), Number(rev)), 200);
  });
  app.openapi(approveAllRoute, async (c) => {
    const { split, gates } = c.req.valid("json");
    return c.json({ results: await inbox.approveAll(split, gates) }, 200);
  });
  app.openapi(digestRoute, async (c) => c.json(await inbox.digest(sinceOf(c.req.valid("query").since)), 200));
  app.openapi(digestSeenRoute, async (c) => {
    await inbox.digestSeen(new Date(c.req.valid("json").at));
    return c.body(null, 204);
  });
  app.openapi(noticesRoute, async (c) => {
    const { since, after } = c.req.valid("query");
    const at = sinceOf(since);
    if (at === null && after !== undefined) throw new BadRequest("after needs since: the last notice's `at` and its `id`");
    return c.json({ notices: await inbox.notices(at && { at, id: after ?? null }, NOTICES_MAX) }, 200);
  });
  app.openapi(noticesSeenRoute, async (c) => {
    await inbox.noticesSeen(c.req.valid("json").ids);
    return c.body(null, 204);
  });
  return app;
}

/** The area's own errors. */
export function inboxErrors(error: Error, c: Context): Response | null {
  if (error instanceof StaleInboxRevError) return fail(c, 409, "stale_rev", error.message, { current: error.current });
  if (error instanceof NoInboxItemError) return fail(c, 404, "not_found", error.message);
  return null;
}
