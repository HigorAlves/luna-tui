// The Slack inbox.
import type { Context } from "hono";

import { tapOf } from "../../../application/slack-send.ts";
import { InvalidSince, parseSince } from "../metrics.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, type RouteDeps } from "./kit.ts";
import { addWatchRoute, channelsRoute, deleteWatchRoute, itemsRoute, itemTaskRoute, metricsRoute, patchItemRoute, patchWatchRoute, refreshRoute, relateItemRoute, replyItemRoute, threadRoute, triageRunsRoute, undoRoute, usergroupsRoute, watchesRoute, workspacesRoute } from "./slack.openapi.ts";

/** The keys' table as the Slack writes use it (RFC 0014, Idempotency). `once` runs `work` the first time and answers what it answered after
 *  that; another body under the key, or a first request with no recorded answer, throws (409). `sends`: the row is written before `work`. */
export interface SlackIdempotency {
  once<T>(request: { route: string; key: string; body: Record<string, unknown>; sends: boolean }, work: () => Promise<T>): Promise<T>;
}

export function slackRoutes(deps: Pick<RouteDeps, "slack" | "serialize" | "slackIdempotency">) {
  const { slack, serialize, slackIdempotency } = deps;
  const app = createOpenApiRouter();
  if (slack) {
    /** Runs a write once per `Idempotency-Key`, when the request has one and the machine keeps them. */
    const once = <T>(c: Context, route: string, sends: boolean, body: Record<string, unknown>, work: () => Promise<T>): Promise<T> => {
      const key = c.req.header("idempotency-key");
      if (key === undefined) return work();
      if (key.length < 1 || key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
      return slackIdempotency ? slackIdempotency.once({ route, key, sends, body }, work) : work();
    };
    // The Slack inbox: the snapshot, a poll on demand, your actions on an item, the watches,
    // how fast you answer, and the listings the board's watch popup completes from.
    app.openapi(itemsRoute, (c) => c.json(slack.snapshot, 200));
    app.openapi(workspacesRoute, (c) => c.json({ workspaces: slack.snapshot.workspaces ?? [] }, 200));
    app.openapi(refreshRoute, async (c) => c.json(await slack.pollOnce(true, c.req.valid("query").workspace), 200));
    app.openapi(patchItemRoute, async (c) => c.json(await slack.patch(c.req.param("id"), c.req.valid("json"), tapOf("PATCH /slack/items/:id")), 200));
    app.openapi(undoRoute, async (c) => c.json(await slack.undo(c.req.param("id"), (c.req.valid("json") as { workspace?: string } | undefined)?.workspace), 200));
    app.openapi(threadRoute, async (c) => c.json(await slack.thread(c.req.param("id"), c.req.valid("query").workspace), 200));
    app.openapi(relateItemRoute, async (c) => c.json(await slack.relate(c.req.param("id"), c.req.valid("json")), 200));
    app.openapi(replyItemRoute, async (c) => {
      const id = c.req.param("id");
      const input = c.req.valid("json");
      const { text, nudge, draftId, draftHash, workspace } = input;
      const seen = draftId && draftHash ? { id: draftId, hash: draftHash } : undefined;
      return c.json(await once(c, "POST /slack/items/{id}/reply", true, { id, ...input }, () => slack.reply(id, text, tapOf("POST /slack/items/:id/reply"), nudge ?? false, seen, workspace)), 200);
    });
    app.openapi(itemTaskRoute, async (c) => {
      const id = c.req.param("id");
      const input = c.req.valid("json");
      return c.json(await once(c, "POST /slack/items/{id}/task", false, { id, ...input }, async () => serialize(await slack.toTask(id, input, tapOf("POST /slack/items/:id/task")))), 201);
    });
    app.openapi(watchesRoute, async (c) => c.json(await slack.watches(c.req.valid("query").workspace), 200));
    app.openapi(addWatchRoute, async (c) => {
      const input = c.req.valid("json");
      return c.json(await once(c, "POST /slack/watches", false, { ...input }, () => slack.addWatch(input)), 201);
    });
    app.openapi(patchWatchRoute, async (c) => c.json(await slack.patchWatch(c.req.param("id"), c.req.valid("json")), 200));
    app.openapi(deleteWatchRoute, async (c) => {
      await slack.deleteWatch(c.req.param("id"));
      return c.body(null, 204);
    });
    const sinceOf = (value: string | undefined): Date => {
      try {
        return parseSince(value);
      } catch (error) {
        if (error instanceof InvalidSince) throw new BadRequest(error.message);
        throw error;
      }
    };
    app.openapi(metricsRoute, async (c) => c.json(await slack.metrics(sinceOf(c.req.query("since")), c.req.query("workspace")), 200));
    // What the slack_triage pack cost: one row per container run, items and dollars summed.
    app.openapi(triageRunsRoute, async (c) => c.json(await slack.triageRuns(sinceOf(c.req.query("since"))), 200));
    app.openapi(usergroupsRoute, async (c) => c.json(await slack.usergroups(c.req.valid("query").workspace), 200));
    app.openapi(channelsRoute, async (c) => c.json(await slack.channels(c.req.valid("query").workspace), 200));
  }
  return app;
}
