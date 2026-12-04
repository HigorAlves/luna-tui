// The Slack inbox.
import { tapOf } from "@hardness/application/slack";
import { InvalidSince, parseSince } from "../../metrics.ts";
import { idempotent } from "../../idempotency.ts";
import { createOpenApiRouter } from "../../openapi/router.ts";
import { BadRequest, type RouteDeps } from "../kit.ts";
import { addWatchRoute, channelsRoute, deleteWatchRoute, itemsRoute, itemTaskRoute, metricsRoute, patchItemRoute, patchWatchRoute, refreshRoute, relateItemRoute, replyItemRoute, threadRoute, triageRunsRoute, undoRoute, usergroupsRoute, watchesRoute, workspacesRoute } from "./slack.openapi.ts";

export function slackRoutes(deps: Pick<RouteDeps, "slack" | "serialize" | "idempotency">) {
  const { slack, serialize, idempotency } = deps;
  const app = createOpenApiRouter();
  if (slack) {
    // The key is optional, as it was before there was one; with it a retry makes or sends nothing twice. A reply goes out to Slack, the others only write rows.
    if (idempotency) {
      app.on("POST", "/slack/items/:id/reply", idempotent(idempotency, "POST /slack/items/{id}/reply"));
      app.on("POST", "/slack/items/:id/task", idempotent(idempotency, "POST /slack/items/{id}/task", { sends: false }));
      app.on("POST", "/slack/watches", idempotent(idempotency, "POST /slack/watches", { sends: false }));
    }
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
      return c.json(await slack.reply(id, text, tapOf("POST /slack/items/:id/reply"), nudge ?? false, seen, workspace), 200);
    });
    app.openapi(itemTaskRoute, async (c) => {
      const id = c.req.param("id");
      const input = c.req.valid("json");
      return c.json(await serialize(await slack.toTask(id, input, tapOf("POST /slack/items/:id/task"))), 201);
    });
    app.openapi(watchesRoute, async (c) => c.json(await slack.watches(c.req.valid("query").workspace), 200));
    app.openapi(addWatchRoute, async (c) => {
      const input = c.req.valid("json");
      return c.json(await slack.addWatch(input), 201);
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
