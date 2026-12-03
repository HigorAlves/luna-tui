// The inbox's area (RFC 0015, B4): what it reads of the machine, its routes, and the loop that keeps it read. It reads every other area and none reads it.
import type { InboxAction, InboxSettings, McpServerConfig, RepoHealth, TaskGate, TaskSla } from "@hardness/contracts";
import { isTerminal } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import type { Bus } from "../../../../../packages/adapters/src/http/bus.ts";
import { inboxErrors, inboxRoutes } from "../../../../../packages/adapters/src/http/routes/inbox/inbox.routes.ts";
import { toTask } from "../../../../../packages/adapters/src/http/serialize.ts";
import { PgInboxStore, PgTicketFacts } from "../../../../../packages/adapters/src/persistence/inbox/inbox-store.ts";
import type { ComplianceDrafts } from "../../../../../packages/application/src/compliance/compliance-drafts.ts";
import { Inbox, type InboxNews, type InboxReader } from "../../../../../packages/application/src/inbox/inbox.ts";
import type { InboxStore } from "../../../../../packages/application/src/inbox/inbox-store.ts";
import type { Pipeline } from "../../../../../packages/application/src/pipeline/pipeline.ts";
import type { PullsPort } from "../../../../../packages/application/src/github/pulls.ts";
import type { SlaClocks } from "../../../../../packages/application/src/inbox/sla.ts";
import type { SlackInboxPort } from "../../../../../packages/application/src/slack/slack-inbox.ts";
import type { TicketMachine } from "../../../../../packages/application/src/tickets/ticket-machine.ts";
import type { TicketFacts } from "../../../../../packages/domain/src/inbox/inbox.ts";
import type { TaskRow } from "../../../../../packages/domain/src/tasks/task.ts";

export interface InboxAreaDeps {
  db: DataSource;
  bus: Pick<Bus, "subscribe">;
  pipeline: Pick<Pipeline, "list" | "glances" | "decide" | "lastSeq">;
  /** Its own clocks: the board's remember what they showed, so that a flip is published, and a reading of them here would hide one. */
  sla: Pick<SlaClocks, "forAll">;
  /** What a ticket can be asked: the board's own rules (`domain/board-moves.ts` of the tickets area). */
  ticketActions(row: TaskRow, gate: TaskGate | null): InboxAction[];
  pulls?: Pick<PullsPort, "snapshot">;
  slack?: Pick<SlackInboxPort, "snapshot">;
  tickets?: Pick<TicketMachine, "list">;
  compliance?: Pick<ComplianceDrafts, "list">;
  repoHealth?: () => Promise<RepoHealth[]>;
  /** A checkout's `owner/name`; null for one with no GitHub remote. */
  repoOf(path: string): Promise<string | null>;
  mcp?: { servers(): readonly McpServerConfig[]; loggedIn(server: McpServerConfig): Promise<boolean> };
  /** The stream's `invalidations(bus)`. */
  news: InboxNews;
  settings?: () => Promise<InboxSettings>;
  store?: InboxStore;
  facts?: Pick<PgTicketFacts, "lastEvents" | "holds" | "jiraMoves" | "signature">;
  now?: () => Date;
  pokeMs?: number;
}

/** A move in Jira this far back is still said after a restart. */
const MOVES_MS = 24 * 60 * 60 * 1000;
const basename = (path: string): string => path.replace(/\/+$/, "").split("/").at(-1) ?? path;

/** What the inbox reads, over the machine's parts; one that is off reads as empty. */
export function inboxReader(deps: InboxAreaDeps): InboxReader {
  const facts = deps.facts ?? new PgTicketFacts(deps.db);
  const now = deps.now ?? (() => new Date());
  return {
    ticketsSignature: () => facts.signature(),
    async tickets() {
      const rows = (await deps.pipeline.list()).filter((row) => !isTerminal(row.state));
      const ids = rows.map((row) => row.id);
      const [glances, slas, holds, moves] = await Promise.all([
        deps.pipeline.glances(ids),
        deps.sla.forAll(rows) as Promise<Map<string, TaskSla | null>>,
        facts.holds(rows.filter((row) => row.queued).map((row) => row.id)),
        facts.jiraMoves(rows.filter((row) => row.jira !== null).map((row) => row.id), new Date(now().getTime() - MOVES_MS)),
      ]);
      const tasks = rows.map((row) => ({ row, task: toTask(row, null, slas.get(row.id) ?? null, glances.get(row.id) ?? null) }));
      const heard = await facts.lastEvents(tasks.filter(({ task }) => task.running).map(({ row }) => row.id));
      return {
        moves,
        tickets: tasks.map(({ row, task }): TicketFacts => {
          const hold = holds.get(row.id);
          return { task, stateSince: row.stateSince?.toISOString() ?? null, lastEventAt: heard.get(row.id)?.toISOString() ?? null, actions: deps.ticketActions(row, task.gate), hold: hold ? { why: hold.why, at: hold.at.toISOString() } : null };
        }),
      };
    },
    // Off and not polled yet are the same: not read, so the first poll is where it starts from.
    prs: async () => (deps.pulls?.snapshot.polledAt ? deps.pulls.snapshot.prs : null),
    slack: async () => (deps.slack?.snapshot.polledAt ? { items: deps.slack.snapshot.items, quiet: deps.slack.snapshot.quiet } : null),
    async drafts() {
      const [tickets, compliance] = await Promise.all([deps.tickets?.list() ?? [], deps.compliance?.list() ?? []]);
      return {
        ticketDrafts: tickets.flatMap((t) => t.drafts.map((d) => ({ ticket: t.key, id: d.id, kind: d.kind, status: d.status, title: t.canonical.title, since: d.history.at(-1)?.at ?? null, hash: d.hash }))),
        complianceDrafts: compliance.map((d) => ({ id: d.id, kind: d.kind, status: d.status, title: d.title, summary: d.summary, since: d.createdAt, hash: d.hash })),
      };
    },
    async bases() {
      const waiting = ((await deps.repoHealth?.()) ?? []).filter((h) => h.image.pendingBase !== null || h.image.pendingDockerfile !== undefined);
      return (
        await Promise.all(
          waiting.map(async (h) => {
            const repo = (await deps.repoOf(h.repo).catch(() => null)) ?? basename(h.repo);
            const { pendingBase, pendingDockerfile: file } = h.image;
            return [...(pendingBase !== null ? [{ repo, kind: "base" as const, ref: pendingBase }] : []), ...(file ? [{ repo, kind: "dockerfile" as const, ref: file.key, path: file.path, changed: file.changed }] : [])];
          }),
        )
      ).flat();
    },
    mcp: async () => Promise.all((deps.mcp?.servers() ?? []).filter((s) => s.credential.kind === "oauth").map(async (s) => ({ server: s.name, loggedIn: await deps.mcp!.loggedIn(s) }))),
  };
}

export function inboxArea(deps: InboxAreaDeps) {
  const inbox = new Inbox({
    reader: inboxReader(deps),
    store: deps.store ?? new PgInboxStore(deps.db),
    news: deps.news,
    lastSeq: () => deps.pipeline.lastSeq(),
    async digestTickets() {
      const rows = await deps.pipeline.list();
      // Only an open ticket's gate says whether it waits; an ended one has none.
      const glances = await deps.pipeline.glances(rows.filter((row) => !isTerminal(row.state)).map((row) => row.id));
      return rows.map((row) => toTask(row, null, null, glances.get(row.id) ?? null));
    },
    decide: async (taskId, gate) => void (await deps.pipeline.decide(taskId, "approved", undefined, undefined, { gate })),
    ...(deps.settings ? { settings: deps.settings } : {}),
    ...(deps.now ? { now: deps.now } : {}),
    ...(deps.pokeMs !== undefined ? { pokeMs: deps.pokeMs } : {}),
  });
  let off: (() => void) | null = null;
  const loop = {
    name: "inbox",
    gate: "inbox" as const,
    async start(): Promise<void> {
      off ??= deps.bus.subscribe((message) => inbox.poke(message.type === "task.event" ? message : { type: message.type }));
      await inbox.start();
    },
    async stop(): Promise<void> {
      off?.();
      off = null;
      await inbox.stop();
    },
  };
  return { id: "inbox", inbox, routes: inboxRoutes({ inbox }), loops: [loop], onError: inboxErrors };
}
