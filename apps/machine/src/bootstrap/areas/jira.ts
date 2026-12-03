// The Jira area (RFC 0015): what `main.ts` wires for Jira, as one factory. Deps in; the routes, the loops and the parts other areas
// take (the sites, the mapping, the sync) out. The loops run on timers and do nothing while `settings/jira` is off; JiraSync goes by
// `settings/tickets`. A credential or a setting that changes takes effect at the next read, with no restart.
import type { JiraProblemCode, JiraSettings, TaskState } from "@hardness/contracts";
import type { OpenAPIHono } from "@hono/zod-openapi";

import type { Fence } from "../../../../../packages/application/src/ops/fence.ts";
import { JiraTickets } from "../../../../../packages/adapters/src/tickets/jira-tickets.ts";
import { createJira } from "../../../../../packages/adapters/src/jira/rest.ts";
import { jiraIssuesRoutes } from "../../../../../packages/adapters/src/http/routes/jira/jira-issues.routes.ts";
import { type Jira, noTokenJira } from "../../../../../packages/application/src/jira/jira.ts";
import { JiraIntake, type JiraIntakeOptions } from "../../../../../packages/application/src/jira/jira-intake.ts";
import { JiraIssues, type JiraIssuesOptions } from "../../../../../packages/application/src/jira/jira-issues.ts";
import { JiraMapping } from "../../../../../packages/application/src/jira/jira-mapping.ts";
import { intakeCandidates } from "../../../../../packages/application/src/jira/jira-intake.ts";
import type { Sends } from "../../../../../packages/application/src/jira/jira-sends.ts";
import { type JiraCredential, type JiraCredentials, type JiraIdentity, JiraSites } from "../../../../../packages/application/src/jira/jira-sites.ts";
import { JiraSync, type JiraSyncOptions } from "../../../../../packages/application/src/jira/jira-sync.ts";
import { JiraTasks, type JiraTasksOptions } from "../../../../../packages/application/src/jira/jira-tasks.ts";
import { jiraValues } from "../../../../../packages/application/src/jira/jira-values.ts";
import { JiraWatch, type JiraWatchOptions } from "../../../../../packages/application/src/jira/jira-watch.ts";
import { KeyedLock } from "../../../../../packages/application/src/jira/keyed-lock.ts";
import type { Tickets } from "../../../../../packages/application/src/tickets/tickets.ts";
import type { EventRow, TaskRow } from "../../../../../packages/domain/src/tasks/task.ts";
import type { Policy } from "../../../../../packages/domain/src/projects/policy.ts";

/** How often the linked issues are read again. */
export const WATCH_EVERY_MS = 5 * 60_000;

export interface JiraAreaDeps {
  /** The credential store's Jira credentials, the environment's included, read on each use. */
  credentials: JiraCredentials;
  /** `settings/jira`, as it is now, and whether `settings/tickets` is on. */
  settings: { jira(): { enabled: boolean; values: JiraSettings }; ticketsEnabled(): boolean };
  /** The idempotency table. */
  sends: Sends;
  pipeline: JiraSyncOptions["pipeline"] & JiraWatchOptions["pipeline"] & JiraIntakeOptions["pipeline"] & JiraTasksOptions["pipeline"] & JiraIssuesOptions["pipeline"] & { start(id: string): Promise<{ state: TaskState }> };
  /** Each repo's policy, from its project settings. */
  policies: { for(repoPath: string | null): Promise<Policy> };
  repos: {
    /** Every checkout the machine knows. */
    checkouts(): Promise<string[]>;
    /** A checkout's repository as `host/owner/name`. */
    repoOf(repoPath: string): Promise<string | null>;
    /** A repository's checkout by `host/owner/name`. */
    resolve(repo: string): Promise<string | null>;
  };
  publish: {
    /** A ticket whose link was written. */
    task(task: TaskRow): void;
    /** `jira.changed`. */
    changed(site: string): void;
  };
  intake: Pick<JiraIntakeOptions, "triager" | "classifier" | "tickets" | "questionnaires">;
  /** The Ticket Machine's events on each linked issue. */
  ticketEvents?: JiraWatchOptions["tickets"];
  boardUrl?: string | null;
  /** What a call said about a credential, for the store. */
  noted?(credentialId: string, what: { identity: JiraIdentity & { site: string } } | { problem: { code: JiraProblemCode; message: string } | null }): void;
  /** Tests pass a fake. */
  connect?(credential: JiraCredential): Jira;
  now?: () => Date;
}

export interface JiraArea {
  routes: OpenAPIHono[];
  /** Each with the settings area it runs under; `settled` resolves once no pass of it is under way. The Ticket Machine's is its owner's. */
  loops: Array<{ name: string; gate: "jira" | "tickets"; start(): void; stop(): void; settled(): Promise<void>; fence: Pick<Fence, "renew"> }>;
  sites: JiraSites;
  mapping: JiraMapping;
  tasks: JiraTasks;
  issues: JiraIssues;
  sync: JiraSync;
  locks: KeyedLock;
  /** What `values` of `settings/jira` may hold, and how a PATCH is laid over it: for `settings.define("jira", …)`, before the API serves. */
  settingsValues: typeof jiraValues;
  /** To call as soon as a credential changes: what goes on with the old one ends at once, not at its next call. */
  credentialsChanged(): void;
  /** For `/capabilities`. */
  capability(): { id: "jira"; enabled: boolean; sites: string[] };
  /** Reacts to a pipeline event (JiraSync). */
  onEvent(event: EventRow): void;
  /** The configured sites' names, for `Pipeline`'s `jiraSites`. */
  siteNames(): string[];
  /** The Ticket Machine's port on a ticket's site. */
  ticketsPort(site: string | null): Tickets;
  /** The client of a named site (none named: the only one), for the writers of approved pages and the questionnaires. */
  client(site?: string | null): Jira;
  /** The client of the settings' site for the incident search, and for action items. */
  incidents: Pick<Jira, "search">;
  actionItems(site?: string): Pick<Jira, "createIssue">;
  /** The site of a checkout's repository, for the PR review. */
  forReview(repoPath: string | null): Promise<{ site: string; jira: Jira } | null>;
  /** The comments of the issue a card came from, for context setup. */
  history(source: Extract<NonNullable<TaskRow["source"]>, { kind: "jira" }>): Promise<Array<{ author: string; text: string; at: string }>>;
}

export function jiraArea(deps: JiraAreaDeps): JiraArea {
  const now = deps.now ? { now: deps.now } : {};
  const enabled = (): boolean => deps.settings.jira().enabled;
  const values = (): JiraSettings => deps.settings.jira().values;
  const sites = new JiraSites({
    credentials: deps.credentials,
    connect: deps.connect ?? ((c) => createJira({ site: `https://${siteHost(c.site)}`, email: c.email, token: c.token, cloudId: c.cloudId })),
    onChanged: deps.publish.changed,
    ...(deps.noted ? { noted: deps.noted } : {}),
    ...now,
  });
  const mapping = new JiraMapping({ sites, settings: values, repoOf: deps.repos.repoOf, checkouts: deps.repos.checkouts, policies: deps.policies });
  const locks = new KeyedLock();
  const pipeline = { ...bound(deps.pipeline), policyFor: (repoPath: string | null) => mapping.for(repoPath) };

  const sync = new JiraSync({ pipeline, sites, enabled: deps.settings.ticketsEnabled, publish: deps.publish.task, boardUrl: deps.boardUrl ?? null, ...now });
  const watch = new JiraWatch({ pipeline, sites, enabled, intervalMs: WATCH_EVERY_MS, publish: deps.publish.task, retryBlocked: (task) => sync.retry(task), ...(deps.ticketEvents ? { tickets: deps.ticketEvents } : {}), ...now });
  // The projects whose settings ask for a Jira intake.
  const intakeRepos = async () => intakeCandidates(await deps.repos.checkouts(), async (repoPath) => (await mapping.for(repoPath)).jira?.intake ?? null);
  const intake = new JiraIntake({ ...deps.intake, pipeline, sites, mapping, enabled, locks, repos: intakeRepos, ...now });
  const tasks = new JiraTasks({ sites, pipeline, mapping, locks, ...now });
  const issues = new JiraIssues({
    sites,
    mapping,
    pipeline,
    start: (id) => deps.pipeline.start(id),
    resolveRepo: deps.repos.resolve,
    checkouts: deps.repos.checkouts,
    repoOf: deps.repos.repoOf,
    locks,
    publishChanged: deps.publish.changed,
    publish: deps.publish.task,
    ...now,
  });
  const client = (site?: string | null): Jira => sites.resolve(site).jira;

  return {
    routes: [jiraIssuesRoutes({ issues, sends: deps.sends })],
    loops: [
      { name: "jira watch", gate: "jira", start: () => watch.start(), stop: () => watch.stop(), settled: () => watch.settled(), fence: watch.fence },
      { name: "jira intake", gate: "jira", start: () => intake.start(), stop: () => intake.stop(), settled: () => intake.settled(), fence: intake.fence },
      { name: "jira sync", gate: "tickets", start: () => sync.start(), stop: () => sync.stop(), settled: () => sync.settled(), fence: sync.fence },
    ],
    sites,
    mapping,
    tasks,
    issues,
    sync,
    locks,
    settingsValues: jiraValues,
    credentialsChanged: () => void sites.list(),
    capability: () => ({ id: "jira", enabled: enabled(), sites: sites.list().map((s) => s.site) }),
    onEvent: (event) => void sync.handle(event),
    siteNames: () => sites.list().map((s) => s.site),
    ticketsPort: (site) => new JiraTickets(client(site)),
    client,
    incidents: { search: async (jql, options) => client(values().incidents.site).search(jql, options) },
    actionItems: (site) => ({ createIssue: async (...args) => client(site ?? values().actionItems.site).createIssue(...args) }),
    forReview: async (repoPath) => {
      const { site } = await mapping.siteOf(repoPath);
      return site ? { site: site.site, jira: site.jira } : null;
    },
    history: async (source) => (await (sites.forSource(source)?.jira ?? noTokenJira()).issue(source.key)).comments.map((c) => ({ author: c.author, text: c.text, at: c.created })),
  };
}

const siteHost = (address: string): string => address.trim().toLowerCase().replace(/^https:\/\//, "").replace(/\/+$/, "");

/** The pipeline's calls as own properties, so one can be replaced beside them. */
function bound(pipeline: JiraAreaDeps["pipeline"]) {
  return {
    get: (id: string) => pipeline.get(id),
    list: () => pipeline.list(),
    events: (id: string) => pipeline.events(id),
    stageRuns: (id: string) => pipeline.stageRuns(id),
    artifacts: (id: string) => pipeline.artifacts(id),
    record: (id: string, kind: string, payload: Record<string, unknown>) => pipeline.record(id, kind, payload),
    setJira: (...args: Parameters<JiraAreaDeps["pipeline"]["setJira"]>) => pipeline.setJira(...args),
    createTask: (input: Parameters<JiraAreaDeps["pipeline"]["createTask"]>[0]) => pipeline.createTask(input),
    findByJiraKey: (key: string, site?: string | null) => pipeline.findByJiraKey(key, site),
  };
}

