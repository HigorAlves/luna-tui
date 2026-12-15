// What a client does with Jira's own issues (RFC 0015): the lists over every site, one issue with its comments, a comment, a
// transition through its screen, projects, statuses, types and fields, an issue with no ticket, tickets from issues, and the
// mapping in force. Each call goes to the site it names. A list asks every site at once, and one that fails keeps the rows it
// last read. Nothing here runs by itself: every write is a person's request.
import {
  type JiraFieldView,
  type JiraImportInput,
  type JiraImportRow,
  type JiraIssueDetail,
  type JiraIssuePage,
  type JiraIssueRow,
  type JiraIssueView,
  type JiraItemAction,
  type JiraLink,
  type JiraNewIssueInput,
  type JiraRepoView,
  type JiraSiteRead,
  type JiraTransitionInput,
  type JiraTransitionView,
  type TaskState,
  isTerminal,
} from "@hardness/contracts";

import { screenFields } from "@hardness/domain/jira";
import { canonicalTicketOf, cardText, screenedIssue } from "@hardness/domain/tickets";
import { jiraOf } from "@hardness/domain/jira";
import { issueId, siteOfLink } from "@hardness/domain/shared";
import type { TaskRow } from "@hardness/domain/tasks";
import { isFenced } from "@application/ops/fence.ts";
import { parseChecklist } from "@application/github/intake.ts";
import { JiraAuthError, JiraError, JiraForbiddenError, type JiraIssue, JiraNotFoundError, JiraRateLimitError, NoJiraTokenError, SiteRequiredError, UnknownSiteError, jiraWhy } from "./jira.ts";
import type { JiraMapping } from "./jira-mapping.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";
import { NoIssueError, jqlText, linkOf } from "./jira-tasks.ts";
import type { KeyedLock } from "./keyed-lock.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import type { TicketIntake } from "@application/tickets/ticket-machine.ts";

/** The issue takes no such transition now: 409 `no_transition`. */
export class NoTransitionError extends Error {
  constructor(key: string, wanted: string) {
    super(`${key} takes no transition to ${wanted.slice(0, 255)} now`);
    this.name = "NoTransitionError";
  }
}

/** A transition's fields cannot be sent as they are: 422 `fields_required`, with the words of each. */
export class FieldsRequiredError extends Error {
  constructor(readonly fields: Record<string, string>) {
    super(Object.values(fields).join("; "));
    this.name = "FieldsRequiredError";
  }
}

/** A list's cursor that this machine did not make: 400. */
export class BadCursorError extends Error {
  constructor() {
    super("the cursor is not one of a list's");
    this.name = "BadCursorError";
  }
}

/** A write that Jira may have made: it was sent, and its answer never came or could not be read. Not sent again by itself. */
export class JiraOutcomeUnknownError extends JiraError {
  constructor(cause: JiraError) {
    super(`${cause.message}; it may have been made`, cause.status);
    this.name = "JiraOutcomeUnknownError";
  }
}

/** Runs a write, telling a refusal of Jira's from an outcome nobody knows. */
async function sent<T>(write: Promise<T>): Promise<T> {
  return write.catch((error: unknown) => {
    if (error instanceof JiraError && (error.status === null ? !(error instanceof JiraRateLimitError) : error.status >= 500 || error.status < 400)) throw new JiraOutcomeUnknownError(error);
    throw error;
  });
}

/** The error code of a failed Jira call, as the routes answer it. */
export function jiraErrorCode(error: unknown): string {
  if (isFenced(error)) return "credential_changed";
  if (error instanceof NoJiraTokenError) return "no_token";
  if (error instanceof SiteRequiredError) return "site_required";
  if (error instanceof UnknownSiteError) return "unknown_site";
  if (error instanceof NoIssueError || error instanceof JiraNotFoundError) return "no_issue";
  if (error instanceof JiraAuthError) return "jira_unauthorized";
  if (error instanceof JiraForbiddenError) return "jira_forbidden";
  if (error instanceof JiraRateLimitError) return "jira_rate_limited";
  if (error instanceof JiraError) return error.status === null ? "jira_unreachable" : "jira_failed";
  return "internal";
}

export interface JiraListQuery {
  view: JiraIssueView;
  site?: string;
  project?: string;
  status?: string;
  q?: string;
  limit?: number;
  cursor?: string;
}

export interface JiraIssuesOptions {
  sites: JiraSites;
  mapping: Pick<JiraMapping, "for" | "siteOf" | "reposOf" | "named">;
  pipeline: {
    list(): Promise<TaskRow[]>;
    createTask(input: NewTask & { projectId?: string }): Promise<TaskRow>;
    findByJiraKey(key: string, site?: string | null): Promise<TaskRow | null>;
    setJira(id: string, link: JiraLink | null): Promise<TaskRow>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
  };
  /** Starts a ticket the import made. */
  start(taskId: string): Promise<{ state: TaskState }>;
  /** A repository's checkout by `host/owner/name`; null when there is none. */
  resolveRepo(repo: string): Promise<string | null>;
  /** The repository (`host/owner/name`) of a planner project; null when it has none. Without it, an import's project gives no home. */
  projectRepoOf?(projectId: string): Promise<string | null>;
  /** Every checkout the machine knows, and each one's repository. */
  checkouts(): Promise<string[]>;
  repoOf(repoPath: string): Promise<string | null>;
  /** Shared with the links and the intake. */
  locks: KeyedLock;
  /** The ticket machine's safety screen. An import reads an issue through it: a held issue makes no card. Without it, nothing is screened here. */
  tickets?: Pick<TicketIntake, "screenAndHold"> | null;
  /** A site's items changed (`jira.changed`). */
  publishChanged?(site: string): void;
  /** Publishes a ticket whose link was written. */
  publish?(task: TaskRow): void;
  now?: () => Date;
}

const VIEWS: Record<Exclude<JiraIssueView, "intake">, string> = {
  mine: "assignee = currentUser() AND statusCategory != Done",
  done: "assignee = currentUser() AND statusCategory = Done AND resolved >= -7d",
  reported: "reporter = currentUser() AND statusCategory != Done",
  watching: "watcher = currentUser() AND statusCategory != Done",
  recent: "updated >= -7d",
};
export const LIST_MAX = 50;
/** How many lists' rows are kept for a site that fails. */
const KEPT_LISTS = 100;

type Open = Map<string, string>;
interface Read {
  rows: JiraIssue[];
  next: string | null;
  at: Date;
}

export class JiraIssues {
  private readonly now: () => Date;
  /** The first page of each list as last read, by site and JQL, oldest first. */
  private readonly kept = new Map<string, Read>();

  constructor(private readonly options: JiraIssuesOptions) {
    this.now = options.now ?? (() => new Date());
  }

  async list(query: JiraListQuery): Promise<JiraIssuePage> {
    const { sites } = this.options;
    const limit = Math.min(LIST_MAX, Math.max(1, query.limit ?? LIST_MAX));
    const tokens = query.cursor ? readCursor(query.cursor) : null;
    const named = query.site ? [sites.resolve(query.site)] : sites.list();
    if (named.length === 0) throw new NoJiraTokenError();
    const asked = tokens ? named.filter((s) => tokens.has(s.site)) : named;
    const jqls = await this.jqls(query, asked);
    const open = await this.open();
    const reads = await Promise.all(asked.map((site) => this.readSite(site, jqls.get(site) ?? [], limit, tokens?.get(site.site) ?? null)));
    const rows = reads.flatMap((r, i) => r.rows.map((issue) => this.row(asked[i]!, issue, open)));
    rows.sort((a, b) => (Date.parse(b.updated ?? "") || 0) - (Date.parse(a.updated ?? "") || 0));
    const next = new Map(reads.flatMap((r, i) => (r.next ? [[asked[i]!.site, r.next] as const] : [])));
    return { issues: rows, sites: reads.map((r) => r.read), cursor: next.size > 0 ? writeCursor(next) : null };
  }

  async detail(site: string, key: string): Promise<JiraIssueDetail> {
    const on = this.options.sites.resolve(site);
    return this.view(on, await this.issue(on, key), await this.open());
  }

  async comment(site: string, key: string, body: string): Promise<{ id: string | null; url: string }> {
    const on = this.options.sites.resolve(site);
    const posted = await sent(on.jira.comment(key, body)).catch(noIssue(key));
    const id = posted?.id ?? null;
    await this.onTicket(on, key, async (task) => this.options.pipeline.record(task.id, "jira.commented", { kind: "person", key, site: on.site }));
    this.options.publishChanged?.(on.site);
    return { id, url: `${on.url}/browse/${key}${id ? `?focusedCommentId=${encodeURIComponent(id)}` : ""}` };
  }

  async transitions(site: string, key: string): Promise<JiraTransitionView[]> {
    const on = this.options.sites.resolve(site);
    const list = await on.jira.transitions(key, { fields: true }).catch(noIssue(key));
    return list.map((t) => ({ id: t.id, name: t.name, to: { name: t.to.name, category: t.to.categoryKey }, hasScreen: t.hasScreen ?? false, fields: (t.fields ?? []) as JiraFieldView[] }));
  }

  /** Moves the issue, its fields held to the screen first; answers it as it is after. */
  async transition(site: string, key: string, input: JiraTransitionInput): Promise<JiraIssueDetail> {
    const on = this.options.sites.resolve(site);
    const before = await this.issue(on, key);
    const list = await on.jira.transitions(key, { fields: true }).catch(noIssue(key));
    const wanted = input.to?.trim().toLowerCase();
    const found = input.id !== undefined ? list.find((t) => t.id === input.id) : list.find((t) => t.to.name.toLowerCase() === wanted);
    if (!found) throw new NoTransitionError(key, input.to ?? input.id ?? "");
    const { values, problems } = screenFields(found.fields ?? [], input.fields ?? {});
    if (Object.keys(problems).length > 0) throw new FieldsRequiredError(problems);
    await sent(on.jira.transition(key, found.id, Object.keys(values).length > 0 ? values : undefined));
    // The move is made: what follows only shows it, and its failure must not read as the move's.
    const after = await this.issue(on, key).catch(() => ({ ...before, status: found.to.name, statusCategory: found.to.categoryKey }));
    await this.onTicket(on, key, async (task, link) => {
      const updated = await this.options.pipeline.setJira(task.id, { ...link, status: after.status, syncedAt: this.now().toISOString(), blocked: null });
      if (Number(updated.seq) !== Number(task.seq)) this.options.publish?.(updated);
      await this.options.pipeline.record(task.id, "jira.transitioned", { from: before.status, to: after.status, by: "person" });
    });
    this.options.publishChanged?.(on.site);
    return this.view(on, after, await this.open());
  }

  async create(input: JiraNewIssueInput): Promise<JiraIssueRow> {
    const on = this.options.sites.resolve(input.site);
    const made = await sent(on.jira.createIssue(input.project, input.issueType, input.summary, input.description));
    this.options.publishChanged?.(on.site);
    // Made: a read of it that fails still answers what was made.
    const issue = await this.issue(on, made.key).catch((): JiraIssue => ({ key: made.key, url: made.url, summary: input.summary, description: input.description, status: null, statusCategory: null, issueType: input.issueType, priority: null, dueAt: null, labels: [], updated: null, comments: [] }));
    return this.row(on, issue, await this.open());
  }

  /** Tickets from issues, in order, each by itself: one that fails says why and the rest go on. */
  async import(input: JiraImportInput): Promise<JiraImportRow[]> {
    const out: JiraImportRow[] = [];
    for (const { site, key } of input.issues) {
      try {
        const on = this.options.sites.resolve(site);
        const made = await this.options.locks.run(issueId(on.site, key), () => this.importOne(on, key, input));
        if ("error" in made) {
          out.push({ site: on.site, key, ok: false, error: made.error, message: made.message });
          continue;
        }
        out.push({ site: on.site, key, ok: true, taskId: made.task.id, created: made.created, start: input.start && made.created ? await this.startOne(made.task.id) : null });
        if (made.created) this.options.publishChanged?.(on.site);
      } catch (error) {
        const code = jiraErrorCode(error);
        out.push({ site, key, ok: false, error: code, message: code === "no_issue" || code === "unknown_site" || code === "no_token" ? (error as Error).message : jiraWhy(error) });
      }
    }
    return out;
  }

  async projects(site?: string): Promise<{ projects: Array<{ site: string; id: string; key: string; name: string }>; sites: JiraSiteRead[] }> {
    const asked = site ? [this.options.sites.resolve(site)] : this.options.sites.list();
    if (asked.length === 0) throw new NoJiraTokenError();
    const reads = await Promise.all(asked.map((s) => s.jira.projects().catch(() => null)));
    const at = this.now().toISOString();
    return {
      projects: reads.flatMap((list, i) => (list ?? []).map((p) => ({ site: asked[i]!.site, ...p }))),
      sites: asked.map((s, i) => readOf(s, reads[i] === null ? null : at, reads[i] === null)),
    };
  }

  async statuses(site: string, project: string): Promise<Array<{ name: string; category: string | null }>> {
    return (await this.options.sites.resolve(site).jira.statuses(project)).map((s) => ({ name: s.name, category: s.categoryKey }));
  }

  async issueTypes(site: string, project: string): Promise<Array<{ id: string; name: string; subtask: boolean }>> {
    return this.options.sites.resolve(site).jira.issueTypes(project);
  }

  async createFields(site: string, project: string, issueType: string): Promise<JiraFieldView[]> {
    return this.options.sites.resolve(site).jira.createFields(project, issueType);
  }

  async fields(site: string): Promise<JiraFieldView[]> {
    return this.options.sites.resolve(site).jira.fields();
  }

  /** About how many issues a JQL matches on one site. */
  async count(jql: string, site?: string): Promise<number> {
    return this.options.sites.resolve(site).jira.count(jql);
  }

  /** Every known repository's Jira as it is in force. */
  async mappings(): Promise<JiraRepoView[]> {
    const out = new Map<string, JiraRepoView>();
    for (const path of await this.options.checkouts()) {
      const repo = await this.options.repoOf(path).catch(() => null);
      if (!repo || out.has(repo)) continue;
      const [found, policy, named] = await Promise.all([this.options.mapping.siteOf(path), this.options.mapping.for(path), this.options.mapping.named(path)]);
      const jira = policy.jira;
      out.set(repo, {
        repo,
        site: found.site?.site ?? null,
        problem: found.site ? null : found.why,
        mapped: named,
        project: jira?.project ?? null,
        intake: jira?.intake ?? null,
        on: defined(jira?.on ?? {}),
        comments: jira?.comments ?? "milestones",
        fields: defined(jira?.fields ?? {}),
        branch: jira?.branch ?? "{type}/{key}",
      });
    }
    return [...out.values()].sort((a, b) => a.repo.localeCompare(b.repo));
  }

  /** The home of an issue whose board maps to `mapped`. One board may span several repositories (an API and its app): the card still needs
   *  one checkout to start in, so it takes the import's project's repository when the board maps it, else the first one with a checkout. The
   *  plan splits a change that needs several, and triage moves a card whose change belongs to another. Null only when none has a checkout. */
  private async homeOf(mapped: readonly string[], projectId: string | undefined): Promise<string | null> {
    if (mapped.length <= 1) return mapped[0] ?? null;
    const fromProject = projectId ? await this.options.projectRepoOf?.(projectId).catch(() => null) : null;
    const named = fromProject ? mapped.find((r) => r.toLowerCase() === fromProject.toLowerCase()) : undefined;
    if (named) return named;
    for (const repo of mapped) if (await this.options.resolveRepo(repo).catch(() => null)) return repo;
    return null;
  }

  private async importOne(on: JiraSite, key: string, input: JiraImportInput): Promise<{ task: TaskRow; created: boolean } | { error: string; message: string }> {
    const holder = await this.options.pipeline.findByJiraKey(key, on.site);
    if (holder && !isTerminal(holder.state)) return { task: holder, created: false };
    const pass = on.pass();
    const fetched = await this.issue(on, key);
    const mapped = await this.options.mapping.reposOf(on.site, projectOf(key));
    const repo = input.repo ?? (await this.homeOf(mapped, input.projectId));
    const repoPath = repo ? await this.options.resolveRepo(repo) : null;
    if (input.repo && !repoPath) return { error: "no_checkout", message: `${input.repo} has no checkout on this machine` };
    // Read with a credential that is not in use any more: no ticket is made of it.
    pass.check();
    // The safety screen reads the issue before the card does. A held issue makes no card.
    const held = await this.options.tickets?.screenAndHold?.(canonicalTicketOf({ tool: "jira", issue: fetched }), { repoPath });
    pass.check();
    if (held?.held) return { error: "held_safety", message: `${key} is held by the safety screen: it makes no ticket` };
    // From here on, the issue is what the screen read of it.
    const issue = screenedIssue(fetched);
    const task = await this.options.pipeline.createTask({
      title: issue.summary,
      description: cardText(issue.description),
      criteria: parseChecklist(issue.description),
      ...(repoPath ? { repoPath } : {}),
      ...(input.projectId ? { projectId: input.projectId } : {}),
      source: { kind: "jira", key: issue.key, url: issue.url, issueType: issue.issueType, site: on.site, ...(issue.labels.length > 0 ? { labels: issue.labels.slice(0, 50).map((l) => l.slice(0, 100)) } : {}) },
      ...(issue.reporter ? { reporter: { ...issue.reporter, channel: "jira" } } : {}),
    });
    const linked = await this.options.pipeline.setJira(task.id, { ...linkOf(fetched, this.now()), linkedAt: null, site: on.site, timeZone: on.me?.timeZone ?? null });
    await this.options.pipeline.record(task.id, "jira.imported", { key: issue.key, site: on.site });
    return { task: linked, created: true };
  }

  private async startOne(taskId: string): Promise<{ ok: true; state: TaskState } | { ok: false; error: string; message: string }> {
    try {
      return { ok: true, state: (await this.options.start(taskId)).state };
    } catch (error) {
      return { ok: false, error: "start_failed", message: error instanceof Error ? error.message : String(error) };
    }
  }

  /** The JQLs of a list on each site: one for a view, each repository's own for what the intakes match. */
  private async jqls(query: JiraListQuery, sites: JiraSite[]): Promise<Map<JiraSite, string[]>> {
    if (query.view !== "intake") {
      const where = [VIEWS[query.view], ...(query.project ? [`project = "${jqlText(query.project)}"`] : []), ...(query.status ? [`status = "${jqlText(query.status)}"`] : []), ...(query.q?.trim() ? [`text ~ "${jqlText(query.q.trim())}"`] : [])];
      const jql = `${where.join(" AND ")} ORDER BY updated DESC`;
      return new Map(sites.map((s) => [s, [jql]]));
    }
    const out = new Map<JiraSite, string[]>();
    for (const path of await this.options.checkouts()) {
      const found = await this.options.mapping.siteOf(path);
      const jql = (await this.options.mapping.for(path).catch(() => null))?.jira?.intake?.jql;
      if (!found.site || !jql || !sites.includes(found.site)) continue;
      const list = out.get(found.site) ?? [];
      if (!list.includes(jql)) out.set(found.site, [...list, jql]);
    }
    return out;
  }

  private async readSite(site: JiraSite, jqls: string[], limit: number, token: string | null): Promise<{ rows: JiraIssue[]; next: string | null; read: JiraSiteRead }> {
    const key = JSON.stringify([site.credentialId, site.site, limit, jqls]);
    try {
      const pages = await Promise.all(jqls.map((jql) => site.jira.search(jql, { maxResults: limit, ...(token ? { nextPageToken: token } : {}) })));
      const rows = [...new Map(pages.flatMap((p) => p.issues).map((i) => [i.key, i])).values()];
      // Only a list of one JQL has a next page: what several intakes match is their first pages.
      const next = pages.length === 1 ? pages[0]!.nextPageToken : null;
      const at = this.now();
      if (!token) this.keep(key, { rows, next, at });
      return { rows, next, read: readOf(site, at.toISOString(), false) };
    } catch {
      const last = token ? undefined : this.kept.get(key);
      return { rows: last?.rows ?? [], next: null, read: readOf(site, last?.at.toISOString() ?? null, true) };
    }
  }

  private keep(key: string, read: Read): void {
    this.kept.delete(key);
    this.kept.set(key, read);
    if (this.kept.size > KEPT_LISTS) this.kept.delete(this.kept.keys().next().value!);
  }

  private issue(on: JiraSite, key: string): Promise<JiraIssue> {
    return on.jira.issue(key).catch(noIssue(key));
  }

  /** The open ticket of each issue, by the issue's id. A link that names no site is on the only one. */
  private async open(): Promise<Open> {
    const out: Open = new Map();
    for (const task of await this.options.pipeline.list()) {
      const link = isTerminal(task.state) ? null : jiraOf(task);
      const site = link ? (siteOfLink(link) ?? this.options.sites.forLink(link)?.site) : null;
      if (link && site) out.set(issueId(site, link.key), task.id);
    }
    return out;
  }

  /** Does `fn` with the open ticket linked to the issue, if one is. The issue was written by then: a failure here is only logged. */
  private async onTicket(on: JiraSite, key: string, fn: (task: TaskRow, link: JiraLink) => Promise<void>): Promise<void> {
    try {
      const task = await this.options.pipeline.findByJiraKey(key, on.site);
      const link = task && !isTerminal(task.state) ? jiraOf(task) : null;
      if (task && link && link.key === key && this.options.sites.forLink(link) === on) await fn(task, link);
    } catch (error) {
      console.warn(`jira: ${key} on ${on.site} was written, its ticket was not updated: ${jiraWhy(error)}`);
    }
  }

  private row(on: JiraSite, issue: JiraIssue, open: Open): JiraIssueRow {
    const id = issueId(on.site, issue.key);
    const taskId = open.get(id) ?? null;
    return {
      id,
      site: on.site,
      key: issue.key,
      url: issue.url,
      project: projectOf(issue.key),
      summary: issue.summary,
      status: issue.status,
      statusCategory: issue.statusCategory,
      issueType: issue.issueType,
      priority: issue.priority,
      dueAt: issue.dueAt,
      labels: issue.labels,
      updated: issue.updated,
      assignee: issue.assignee ? { id: issue.assignee.id, name: issue.assignee.name ?? null } : null,
      reporter: issue.reporter ? { id: issue.reporter.id, name: issue.reporter.name ?? null } : null,
      taskId,
      actions: actionsOf(on, taskId),
    };
  }

  private view(on: JiraSite, issue: JiraIssue, open: Open): JiraIssueDetail {
    return {
      ...this.row(on, issue, open),
      description: issue.description,
      components: issue.components ?? [],
      comments: issue.comments.map((c) => ({ id: c.id ?? null, author: c.author, authorId: c.authorId, body: c.text, created: c.created })),
    };
  }
}

const projectOf = (key: string): string => key.slice(0, key.lastIndexOf("-"));
const defined = <T>(record: Partial<Record<string, T>>): Record<string, T> => Object.fromEntries(Object.entries(record).filter((e): e is [string, T] => e[1] !== undefined));
const noIssue = (key: string) => (error: unknown): never => {
  throw error instanceof JiraNotFoundError ? new NoIssueError(key) : error;
};
const readOf = (site: JiraSite, readAt: string | null, stale: boolean): JiraSiteRead => ({ site: site.site, error: stale ? (site.problem?.message ?? `${site.site} could not be read`) : null, problem: stale ? site.problem : null, readAt, stale });

/** What can be done with an issue now; a site whose token is refused, or that limits the rate, takes no write. */
function actionsOf(on: JiraSite, taskId: string | null): JiraItemAction[] {
  const down = on.problem && on.problem.code !== "identity_taken" && !on.ready() ? `${on.problem.message}.` : null;
  const action = (id: JiraItemAction["id"], reason: string | null): JiraItemAction => ({ id, allowed: reason === null, reason, confirm: null });
  return [action("comment", down), action("transition", down), action("import", taskId ? "An open ticket already holds it." : down)];
}

const writeCursor = (tokens: Map<string, string>): string => Buffer.from(JSON.stringify([...tokens])).toString("base64url");
function readCursor(cursor: string): Map<string, string> {
  try {
    const parsed: unknown = JSON.parse(Buffer.from(cursor, "base64url").toString("utf8"));
    if (Array.isArray(parsed) && parsed.every((e): e is [string, string] => Array.isArray(e) && e.length === 2 && e.every((v) => typeof v === "string"))) return new Map(parsed);
  } catch {
    // Not a cursor.
  }
  throw new BadCursorError();
}
