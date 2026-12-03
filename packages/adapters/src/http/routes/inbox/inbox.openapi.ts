// OpenAPI route definitions of the inbox, the digest and the notices (RFC 0015, B4).
import { ApproveAllInput, ApproveAllResult, Digest, InboxItem, InboxPatch, InboxSplit, InboxView, Notice } from "@hardness/contracts";
import { createRoute, z } from "@hono/zod-openapi";

import { errorResponses, jsonBody, jsonContent } from "../../openapi/schemas.ts";

const TAGS = ["Inbox"];

export const InboxItemSchema = z.object(InboxItem.shape).openapi("InboxItem");
const InboxViewSchema = z.object({ ...InboxView.shape, items: z.array(InboxItemSchema) }).openapi("Inbox");
export const NoticeSchema = z.object(Notice.shape).openapi("Notice");
const DigestSchema = z.object(Digest.shape).openapi("Digest");

/** A list a client reads on its own clock. */
const Since = (what: string) => z.object({ since: z.string().optional().openapi({ description: `An ISO time: only ${what} after it`, example: "2026-12-01T09:00:00.000Z" }) });

export const inboxRoute = createRoute({
  operationId: "getInbox",
  method: "get",
  path: "/inbox",
  tags: TAGS,
  summary: "What needs a person",
  description:
    "Every item that waits, oldest first: tickets at a gate, escalated, silent or paused; PRs, Slack items and drafts that wait on you; and what the machine itself waits for (a base image, a budget, a Jira transition, an MCP login). `split` keeps one split; `counts` are of everything. " +
    "`taskId` is null for an item that is about no ticket. A ticket that a session holds is in no split. `gate.auto` says when the machine answers the gate by itself. Items a person snoozed or marked done are left out until they are something else (a new gate, a thread that moved). " +
    "The client merges in what only it knows: the requests of its own local sessions, and Teams. Neither is here. `inbox.changed` on the stream says when to read it again.",
  request: { query: z.object({ split: z.enum(["all", ...InboxSplit.options]).optional().openapi({ description: "One split; `all` and nothing are every item" }) }) },
  responses: { 200: jsonContent(InboxViewSchema, "The items, the counts and the stream's last `seq`"), ...errorResponses(400) },
});

export const inboxPatchRoute = createRoute({
  operationId: "patchInboxItem",
  method: "patch",
  path: "/inbox/{key}",
  tags: TAGS,
  summary: "Snooze an item, mark it done or seen",
  description: "`If-Match` is the item's `rev` (0 before any mark). Without it: 428 `precondition_required`. A stale one: 409 `stale_rev` with `current`. A mark holds for the item as it stands (its gate, its last message); it answers nothing at the service the item came from.",
  request: {
    params: z.object({ key: z.string().openapi({ param: { name: "key", in: "path" }, description: "The item's `key`, percent-encoded" }) }),
    headers: z.object({ "if-match": z.string().optional().openapi({ description: "The item's `rev`, a bare decimal", example: "0" }) }),
    ...jsonBody(InboxPatch),
  },
  responses: { 200: jsonContent(InboxItemSchema, "The item with its marks"), ...errorResponses(400, 404, 409, 428) },
});

export const approveAllRoute = createRoute({
  operationId: "approveInboxGates",
  method: "post",
  path: "/inbox/approve-all",
  tags: TAGS,
  summary: "Approve several gates",
  description:
    "Each gate is approved in turn if it is still the open one, its ticket is in `split` and a plain yes answers it (`gate.together`: a plan, a split, a ship, a release, a design). Approving a release merges its PR: the client says so first. " +
    "A row that is not approved says why: `not_in_split`, `stale_gate`, `not_together`, or the code `POST /tasks/{id}/decision` answers with (`approver_required`, `coverage_gaps`…).",
  request: jsonBody(ApproveAllInput),
  responses: { 200: jsonContent(z.object({ results: z.array(ApproveAllResult) }), "One row for each gate, in order"), ...errorResponses(400) },
});

export const digestRoute = createRoute({
  operationId: "getDigest",
  method: "get",
  path: "/digest",
  tags: TAGS,
  summary: "What changed since you looked",
  description: "The tickets that changed, by group, newest first within one; a group with none is left out. Without `since` it is since `POST /digest/seen`, and before any of those every ticket with a group.",
  request: { query: Since("the changes") },
  responses: { 200: jsonContent(DigestSchema, "The groups"), ...errorResponses(400) },
});

export const digestSeenRoute = createRoute({
  operationId: "markDigestSeen",
  method: "post",
  path: "/digest/seen",
  tags: TAGS,
  summary: "The digest was looked at",
  description: "Never moves back, and never past now.",
  request: jsonBody(z.object({ at: z.iso.datetime() })),
  responses: { 204: { description: "Kept" }, ...errorResponses(400) },
});

export const NOTICES_MAX = 500;

export const noticesRoute = createRoute({
  operationId: "getNotices",
  method: "get",
  path: "/notices",
  tags: TAGS,
  summary: "What was worth saying out loud",
  description: `Ids and a kind, oldest first, ${NOTICES_MAX} at most: ask again with the last one's \`at\` as \`since\` and its \`id\` as \`after\`. Each was made once, for the moment its item entered the condition, and lives 30 days. The client builds the sentence from the item. \`notices.changed\` on the stream says there are new ones. What already waited when a part was first read is not said. Made only while \`settings/inbox\` is enabled.`,
  request: { query: Since("the notices made").extend({ after: z.uuid().optional().openapi({ description: "With `since`: the id of the last notice read, so several of one moment are never skipped" }) }) },
  responses: { 200: jsonContent(z.object({ notices: z.array(NoticeSchema) }), "The notices"), ...errorResponses(400) },
});

export const noticesSeenRoute = createRoute({
  operationId: "markNoticesSeen",
  method: "post",
  path: "/notices/seen",
  tags: TAGS,
  summary: "Notices were said",
  request: jsonBody(z.object({ ids: z.array(z.uuid()).min(1).max(NOTICES_MAX) })),
  responses: { 204: { description: "Kept" }, ...errorResponses(400) },
});
