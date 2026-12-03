// What the board does with Jira by hand, behind the `/jira/*` and `/tasks/:id/jira*` routes:
// link a ticket to an issue (checking it exists), unlink it, create an issue from the ticket,
// search issues to pick from, and say whether Jira is reachable. JiraSync, JiraIntake and
// JiraWatch do the automatic part; this is the `J` key.
import { JiraCreateInput, JiraIssueHit, JiraLink, JiraStatus, isTerminal } from "@hardness/contracts";

import { bareLink, fromNotch, jiraOf } from "@hardness/domain/jira";
import type { TaskRow } from "@hardness/domain/tasks";
import type { Policy } from "@hardness/domain/projects";
import { issueId, siteOfLink } from "@hardness/domain/shared";
import { JIRA_KEY, type JiraIssue, JiraNotFoundError, NoJiraTokenError, messageOf } from "./jira.ts";
import type { JiraMapping } from "./jira-mapping.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";
import { KeyedLock } from "./keyed-lock.ts";

export { TokenExpiry } from "./jira-sites.ts";

/** `POST /tasks/:id/jira` named an issue Jira does not have: 404 `no_issue`. */
export class NoIssueError extends Error {
  constructor(key: string) {
    super(`Jira has no issue ${key}`);
    this.name = "NoIssueError";
  }
}

/** `POST /tasks/:id/jira/create` on a ticket that already carries an issue: 409 `already_linked`. */
export class AlreadyLinkedError extends Error {
  constructor(taskId: string, key: string) {
    super(`task ${taskId} is already linked to ${key}`);
    this.name = "AlreadyLinkedError";
  }
}

/** `POST /tasks/:id/jira` named an issue another open task already holds: 409 `already_linked_elsewhere`. */
export class AlreadyLinkedElsewhereError extends Error {
  constructor(key: string, otherTaskId: string) {
    super(`${key} is already linked to the open task #${otherTaskId.slice(0, 8)}; close or unlink that one first`);
    this.name = "AlreadyLinkedElsewhereError";
  }
}

/** Unlinking or relinking a ticket that already works on a branch: 409 `has_worktree`. The branch was named from the link. */
export class HasWorktreeError extends Error {
  constructor(taskId: string, branch: string, key: string) {
    super(`task ${taskId} already works on ${branch} for ${key}; its Jira link cannot change until the task closes`);
    this.name = "HasWorktreeError";
  }
}

/** Creating an issue with no project named by the request or the repo's luna.yaml: 409 `no_project`. */
/** A notch task's Jira issue belongs to the notch: the machine neither links nor creates one. */
export class NotchTaskError extends Error {
  constructor(taskId: string) {
    super(`task ${taskId.slice(0, 8)} came from Luna Notch, which owns its Jira issue`);
  }
}

export class NoProjectError extends Error {
  constructor() {
    super("no Jira project: pass one, or set jira.project in the repo's luna.yaml");
    this.name = "NoProjectError";
  }
}

/** What the routes need; the real class and a test fake both fit. `site` is optional while one is configured. */
export interface JiraTasksPort {
  status(): Promise<JiraStatus>;
  search(q: string, site?: string | null): Promise<JiraIssueHit[]>;
  link(taskId: string, key: string, site?: string | null): Promise<TaskRow>;
  unlink(taskId: string): Promise<TaskRow>;
  create(taskId: string, input: JiraCreateInput): Promise<TaskRow>;
}

export interface JiraTasksOptions {
  /** The configured sites; with none, status says so and every other call fails as an unconfigured port does. */
  sites: JiraSites;
  pipeline: {
    get(id: string): Promise<TaskRow>;
    setJira(id: string, link: JiraLink | null): Promise<TaskRow>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
    policyFor(repoPath: string | null): Promise<Policy>;
    /** The latest task on an issue of a site, if any; an open one keeps a second task off the same issue. */
    findByJiraKey(key: string, site?: string | null): Promise<TaskRow | null>;
  };
  /** Which site and project a repository is tied to; absent, the only site and luna.yaml's project. */
  mapping?: Pick<JiraMapping, "for">;
  /** Shared with the import and the intake, so two of them never take one issue at once. */
  locks?: KeyedLock;
  now?: () => Date;
}

/** The most hits a search answers. */
export const SEARCH_MAX = 15;
const DEFAULT_ISSUE_TYPE = "Task";

/** The link for an issue as Jira shows it now, linked at `now`. */
export function linkOf(issue: JiraIssue, now: Date): JiraLink {
  return { ...bareLink(issue.key, issue.url, issue.issueType, now.toISOString()), status: issue.status, priority: issue.priority, dueAt: issue.dueAt, syncedAt: now.toISOString() };
}

const hit = (issue: JiraIssue, site: string): JiraIssueHit => ({ key: issue.key, summary: issue.summary, status: issue.status, issueType: issue.issueType, url: issue.url, site });

/** The markdown an issue created from a ticket carries: the description, then the criteria as a checklist. */
export function issueDescription(task: Pick<TaskRow, "description" | "criteria">): string {
  const parts = [task.description.trim()].filter(Boolean);
  if (task.criteria.length > 0) parts.push(`## Criteria\n${task.criteria.map((c) => `- [ ] ${c}`).join("\n")}`);
  return parts.join("\n\n");
}

export class JiraTasks implements JiraTasksPort {
  private readonly now: () => Date;
  private readonly locks: KeyedLock;

  constructor(private readonly options: JiraTasksOptions) {
    this.now = options.now ?? (() => new Date());
    this.locks = options.locks ?? new KeyedLock();
  }

  /** Asks every site who the credential is. The fields from before sites are the first one's. */
  async status(): Promise<JiraStatus> {
    const { sites } = this.options;
    const list = sites.list();
    const errors = await Promise.all(list.map((s) => s.jira.me().then(() => null, (error: unknown) => messageOf(error))));
    const first = list[0];
    return { configured: first !== undefined, site: first?.url ?? null, tokenExpiresAt: first?.expiry.at ?? null, error: errors[0] ?? null, sites: sites.statuses() };
  }

  /** A key answers that issue; text searches `text ~ "q"`, your open issues first, at most 15 per site. Without a site every one is asked, and
   *  one that fails leaves the others' hits; only when none answered is it the caller's error. */
  async search(q: string, site?: string | null): Promise<JiraIssueHit[]> {
    const query = q.trim();
    if (query === "") return [];
    const asked = site ? [this.options.sites.resolve(site)] : this.options.sites.list();
    if (asked.length === 0) throw new NoJiraTokenError();
    const found = await Promise.allSettled(asked.map((s) => searchOn(s, query)));
    const hits = found.flatMap((f) => (f.status === "fulfilled" ? f.value : []));
    const failed = found.find((f) => f.status === "rejected");
    if (failed && found.every((f) => f.status === "rejected")) throw failed.reason;
    return hits;
  }

  async link(taskId: string, key: string, site?: string | null): Promise<TaskRow> {
    const before = await this.options.pipeline.get(taskId);
    if (fromNotch(before)) throw new NotchTaskError(taskId);
    const on = this.options.sites.resolve(site);
    const pass = on.pass();
    return this.locks.run(issueId(on.site, key), async () => {
      const current = jiraOf(before);
      // A ticket already on its branch keeps the issue the branch was named from; the same issue again only refreshes.
      if (before.worktreePath && before.branch && current && (current.key !== key || (siteOfLink(current) ?? on.site) !== on.site)) throw new HasWorktreeError(taskId, before.branch, current.key);
      const holder = await this.options.pipeline.findByJiraKey(key, on.site);
      if (holder && holder.id !== taskId && !isTerminal(holder.state)) throw new AlreadyLinkedElsewhereError(key, holder.id);
      let issue: JiraIssue;
      try {
        issue = await on.jira.issue(key);
      } catch (error) {
        if (error instanceof JiraNotFoundError) throw new NoIssueError(key);
        throw error;
      }
      // Read with a credential that is not in use any more: not kept.
      pass.check();
      const task = await this.options.pipeline.setJira(taskId, { ...linkOf(issue, this.now()), site: on.site });
      await this.options.pipeline.record(taskId, "jira.linked", { key: issue.key, url: issue.url, site: on.site });
      return task;
    });
  }

  async unlink(taskId: string): Promise<TaskRow> {
    const before = await this.options.pipeline.get(taskId);
    const current = jiraOf(before);
    if (before.worktreePath && before.branch && current) throw new HasWorktreeError(taskId, before.branch, current.key);
    const task = await this.options.pipeline.setJira(taskId, null);
    const key = current?.key;
    if (key) await this.options.pipeline.record(taskId, "jira.unlinked", { key, site: siteOfLink(current) });
    return task;
  }

  /** One at a time per ticket: a second click finds the issue the first one made. */
  create(taskId: string, input: JiraCreateInput): Promise<TaskRow> {
    return this.locks.run(`create:${taskId}`, async () => {
      const task = await this.options.pipeline.get(taskId);
      if (fromNotch(task)) throw new NotchTaskError(taskId);
      const linked = jiraOf(task);
      if (linked) throw new AlreadyLinkedError(taskId, linked.key);
      const { sites, mapping } = this.options;
      // The site the project's settings name is known before the policy is read for the project, as the mapping's was.
      const named = mapping ? ((await mapping.for(task.repoPath)).jira?.site ?? null) : null;
      const site = sites.resolve(input.site ?? named ?? undefined);
      const policy = mapping ? await mapping.for(task.repoPath) : await this.options.pipeline.policyFor(task.repoPath);
      // A project whose settings name a site is one of that site's; one with no site goes with the one that was named.
      const project = input.project ?? (named ? (named === site.site ? (policy.jira?.project ?? null) : null) : (policy.jira?.project ?? null));
      if (!project) throw new NoProjectError();
      const issueType = input.issueType ?? DEFAULT_ISSUE_TYPE;
      const created = await site.jira.createIssue(project, issueType, task.title, issueDescription(task));
      const now = this.now().toISOString();
      const after = await this.options.pipeline.setJira(taskId, { ...bareLink(created.key, created.url, issueType, now), site: site.site, syncedAt: now });
      await this.options.pipeline.record(taskId, "jira.linked", { key: created.key, url: created.url, site: site.site, created: true });
      return after;
    });
  }
}

/** One site's hits for a key or a text. */
async function searchOn({ jira, site }: JiraSite, query: string): Promise<JiraIssueHit[]> {
  if (new RegExp(`^${JIRA_KEY.source.slice(2, -2)}$`, "i").test(query)) {
    try {
      return [hit(await jira.issue(query.toUpperCase()), site)];
    } catch (error) {
      if (error instanceof JiraNotFoundError) return [];
      throw error;
    }
  }
  const text = jqlText(query);
  const mine = await jira.search(`text ~ "${text}" AND assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC`, { maxResults: SEARCH_MAX });
  const hits = new Map(mine.issues.map((i) => [i.key, hit(i, site)]));
  if (hits.size < SEARCH_MAX) {
    const all = await jira.search(`text ~ "${text}" ORDER BY updated DESC`, { maxResults: SEARCH_MAX });
    for (const issue of all.issues) if (!hits.has(issue.key) && hits.size < SEARCH_MAX) hits.set(issue.key, hit(issue, site));
  }
  return [...hits.values()];
}

/** A text inside a JQL string's quotes: nothing in it ends the string. */
export const jqlText = (text: string): string => text.replace(/[\r\n\t]+/g, " ").replace(/\\/g, "\\\\").replace(/"/g, '\\"');
