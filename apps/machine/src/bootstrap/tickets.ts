// The backlog, the Ticket Machine and the checkouts the machine knows.
import { FACTORY_DEFAULTS, type TicketContext, isTerminal } from "@hardness/contracts";
import { PgBacklogStore } from "../adapters/persistence/backlog-store.ts";
import { PgTicketStore } from "../adapters/persistence/ticket-store.ts";
import { GitHubTickets } from "../adapters/tickets/github-tickets.ts";
import { JiraTickets } from "../adapters/tickets/jira-tickets.ts";
import { Backlog } from "../application/backlog.ts";
import { INTAKE_CLIENT } from "../application/classify.ts";
import { tagged } from "../application/decision-truth.ts";
import { ticketTruthWriter } from "../application/ground-truth.ts";
import { JiraTasks } from "../application/jira-tasks.ts";
import { ownCalls } from "../application/pack-runs.ts";
import { TicketEvents } from "../application/ticket-events.ts";
import { TicketMachine, cardOnce, ticketSource } from "../application/ticket-machine.ts";
import type { Machine } from "./machine.ts";

export function buildTickets(m: Machine): Pick<Machine, "jiraTasks" | "backlog" | "ticketMachine" | "ticketEvents" | "knownRepos"> {
  const { config, db, policies, decisionTruth, github, graph, jiraApi, repoMap, jiraExpiry, packRuns } = m;
  const jiraTasks = config.jira ? new JiraTasks({ jira: jiraApi, site: config.jira.site, pipeline: m.pipeline, expiry: jiraExpiry }) : undefined;
  /** The shared backlog; the duplicate check reads and bumps it through the pipeline's `dedup` port. */
  const backlog = new Backlog({ store: new PgBacklogStore(db), pipeline: m.pipeline, staleDays: FACTORY_DEFAULTS.backlog.stale_days, onDecline: (row) => ticketMachine.declineFromBacklog(row.sources), stackOf: (sources) => ticketMachine.stackOfSources(sources) });
  /** The Ticket Machine: Jira and GitHub tickets in scope are read, checked, assessed and drafted, then held for a person's tap. Every model call is a pack through `packRuns`; the port's writes are reached only from the tap routes. */
  const ticketPack = async (pack: "ticket_validity" | "ticket_assess" | "ticket_recommend" | "ticket_reply", context: TicketContext): Promise<unknown> => {
    if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
    const { answer, recordId } = await ownCalls(packRuns).run({ pack, context: { ticket: context } }, INTAKE_CLIENT);
    return pack === "ticket_recommend" && recordId ? { ...(answer as object), recordId } : answer;
  };
  const ticketMachine = new TicketMachine({
    store: new PgTicketStore(db),
    port: (tool) => (tool === "jira" ? new JiraTickets(jiraApi) : new GitHubTickets(github)),
    intakeLabel: config.githubPoll.label,
    candidates: (ticket, repoPath) => m.pipeline.ticketCandidates(repoPath, ticketSource(ticket)),
    association: (slug, number) => github.issueAssociation(slug, number),
    record: (id, kind, payload) => m.pipeline.record(id, kind, payload),
    config: async (repoPath) => (await policies.for(repoPath)).factory,
    locate: async (repoPath, text) => (repoPath ? ((await graph.locate(repoPath, text))?.files ?? []).map((f: { path?: string } | string) => (typeof f === "string" ? f : (f.path ?? ""))).filter(Boolean) : []),
    createCard: (input, key) => cardOnce(m.pipeline, input, key),
    validity: { decide: async (c) => (await ticketPack("ticket_validity", c)) as never },
    assess: { decide: async (c) => (await ticketPack("ticket_assess", c)) as never },
    recommend: { decide: async (c) => (await ticketPack("ticket_recommend", c)) as never },
    split: {
      decompose: async (split) => {
        if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
        return (await ownCalls(packRuns).run({ pack: "decompose", context: { split }, stage: "plan" }, INTAKE_CLIENT)).answer as Record<string, unknown>;
      },
      check: async (split) => {
        if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
        return tagged(await ownCalls(packRuns).run({ pack: "split_check", context: { split } }, INTAKE_CLIENT)) as never;
      },
    },
    size: {
      decide: async (size) => {
        if (!packRuns) throw new Error("agents are off: the ticket machine has no model to ask");
        return tagged(await ownCalls(packRuns).run({ pack: "size_estimate", context: { size } }, INTAKE_CLIENT)) as never;
      },
      counted: (ids) => m.pipeline.countedDiffs(ids),
    },
    reply: { write: async (c) => (await ticketPack("ticket_reply", c)) as never },
    backlog: { upsertFromSource: (input, options) => backlog.upsertFromSource(input, options) },
    truth: { learned: (fact) => decisionTruth.learned(fact), draft: async (entry) => void (await ticketTruthWriter(config.stateDir, m.repoKeepsTruth)(entry)) },
  });
  // Ticket clocks: computed and kept on the ticket, drafts only. A clock never posts and never approves.
  setInterval(() => void ticketMachine.sweepClocks().catch((error: unknown) => console.warn("ticket clocks failed", error)), 10 * 60_000).unref();
  const ticketEvents = new TicketEvents({ store: new PgTicketStore(db), machine: ticketMachine, pipeline: m.pipeline, config: async (repoPath) => (await policies.for(repoPath)).factory });
  /** Every checkout the machine knows: the repo map, the repos dir's remembered ones, and the repos of live tasks. */
  const knownRepos = async (): Promise<string[]> => {
    const known = [...Object.values(config.repoMap), ...(await repoMap.remembered())];
    for (const task of await m.pipeline.list()) if (task.repoPath && !isTerminal(task.state)) known.push(task.repoPath);
    return [...new Set(known)];
  };
  return { jiraTasks, backlog, ticketMachine, ticketEvents, knownRepos };
}
