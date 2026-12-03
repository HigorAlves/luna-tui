// A fake Jira port for tests: a handful of issues in memory, the transitions each status
// allows, and a record of every write. Reads answer from memory; writes change it.
import type { JiraSettings } from "@hardness/contracts";

import { JiraMapping } from "@hardness/application/jira";
import { type JiraCredential, JiraSites, oneSite } from "@hardness/application/jira";
import type { Policy } from "@hardness/domain/projects";
import { type Jira, JiraError, type JiraIssue, type JiraField, type JiraIssueType, JiraNotFoundError, type JiraProject, type JiraTransition } from "@hardness/application/jira";

export interface FakeJiraOptions {
  site?: string;
  issues?: Array<Partial<JiraIssue> & { key: string }>;
  /** Per current status, the transitions available (the fake moves the issue to `to.name`). */
  transitions?: Record<string, JiraTransition[]>;
  /** Makes a call fail: the method name to the error it throws. */
  failing?: Partial<Record<keyof Jira, Error>>;
  /** Attachments by issue key, with their text by id. */
  attachments?: Record<string, Array<{ id: string; name: string; mimetype: string; text: string }>>;
  /** Every page of `projects()`, the site's fields, and a project's issue types. */
  projects?: JiraProject[];
  fields?: JiraField[];
  issueTypes?: JiraIssueType[];
  me?: { accountId: string; displayName: string; email: string | null; timeZone: string | null };
}

export interface FakeJira extends Jira {
  issues: Map<string, JiraIssue>;
  /** Every write, as `[method, ...args]`. */
  writes: unknown[][];
  /** Comments posted, by key, oldest first, as markdown. */
  comments: Record<string, string[]>;
  /** Every search, as the JQL asked. */
  searches: string[];
  /** The next search answers these keys (then every issue). */
  searchHits: string[] | null;
  nextKey: number;
}

export const SITE = "https://acme.atlassian.net";

export function issueOf(over: Partial<JiraIssue> & { key: string }, site = SITE): JiraIssue {
  return {
    url: `${site}/browse/${over.key}`,
    summary: `Issue ${over.key}`,
    description: "",
    status: "To Do",
    statusCategory: "new",
    issueType: "Story",
    priority: "Medium",
    dueAt: null,
    labels: [],
    updated: "2026-10-28T10:00:00.000+0000",
    comments: [],
    ...over,
  };
}

export function fakeJira(options: FakeJiraOptions = {}): FakeJira {
  const site = options.site ?? SITE;
  const issues = new Map((options.issues ?? []).map((i) => [i.key, issueOf(i, site)]));
  const transitions = options.transitions ?? {};
  const failing = options.failing ?? {};
  const fail = (method: keyof Jira) => {
    const error = failing[method];
    if (error) throw error;
  };
  const find = (key: string): JiraIssue => {
    const issue = issues.get(key);
    if (!issue) throw new JiraNotFoundError(key);
    return issue;
  };
  const fake: FakeJira = {
    issues,
    writes: [],
    comments: {},
    searches: [],
    searchHits: null,
    nextKey: 500,
    async me() {
      fail("me");
      return options.me ?? { accountId: "A-ME", displayName: "Higor", email: "me@acme.com", timeZone: "America/Sao_Paulo" };
    },
    async issue(key) {
      fail("issue");
      return structuredClone(find(key));
    },
    async transitions(key) {
      fail("transitions");
      const issue = find(key);
      return transitions[issue.status ?? ""] ?? [];
    },
    async transition(key, id, fields) {
      fail("transition");
      const issue = find(key);
      const available = transitions[issue.status ?? ""] ?? [];
      const t = available.find((x) => x.id === id);
      if (!t) throw new Error(`transition ${id} is not available from ${issue.status}`);
      issue.status = t.to.name;
      issue.statusCategory = t.to.categoryKey;
      fake.writes.push(["transition", key, id, fields ?? null]);
    },
    async comment(key, text) {
      fail("comment");
      find(key);
      fake.writes.push(["comment", key, text]);
      (fake.comments[key] ??= []).push(text);
      return { id: String(fake.writes.length) };
    },
    async editFields(key, fields) {
      fail("editFields");
      find(key);
      fake.writes.push(["editFields", key, fields]);
    },
    async search(jql, opts = {}) {
      fail("search");
      fake.searches.push(jql);
      const keys = fake.searchHits ?? [...issues.keys()];
      fake.searchHits = null;
      const max = opts.maxResults ?? 50;
      return { issues: keys.slice(0, max).map((k) => structuredClone(find(k))), nextPageToken: null };
    },
    async count(jql) {
      fail("count");
      fake.searches.push(jql);
      return issues.size;
    },
    async createIssue(project, issueType, summary, description) {
      fail("createIssue");
      const key = `${project}-${fake.nextKey++}`;
      issues.set(key, issueOf({ key, summary, description, issueType }, site));
      fake.writes.push(["createIssue", project, issueType, summary, description]);
      return { key, url: `${site}/browse/${key}` };
    },
    async attachments(key) {
      fail("attachments");
      find(key);
      return (options.attachments?.[key] ?? []).map((f) => ({ id: f.id, name: f.name, mimetype: f.mimetype, size: Buffer.byteLength(f.text) }));
    },
    async downloadAttachment(id) {
      fail("downloadAttachment");
      const file = Object.values(options.attachments ?? {}).flat().find((f) => f.id === id);
      if (!file) throw new JiraError(`no attachment ${id}`, 404);
      return { name: file.name, mimetype: file.mimetype, text: file.text };
    },
    async projects() {
      fail("projects");
      return options.projects ?? [];
    },
    async issueTypes() {
      fail("issueTypes");
      return options.issueTypes ?? [];
    },
    async createFields() {
      fail("createFields");
      return options.fields ?? [];
    },
    async fields() {
      fail("fields");
      return options.fields ?? [];
    },
    async statuses() {
      fail("statuses");
      return [...new Set(Object.values(transitions).flat().map((t) => t.to.name))].map((name) => ({ name, categoryKey: null }));
    },
  };
  return fake;
}

/** The usual workflow: To Do → In Progress → In Review → Done, Blocked from In Progress and back. */
export const WORKFLOW: Record<string, JiraTransition[]> = {
  "To Do": [{ id: "11", name: "Start", to: { name: "In Progress", categoryKey: "indeterminate" } }],
  "In Progress": [
    { id: "21", name: "Review", to: { name: "In Review", categoryKey: "indeterminate" } },
    { id: "22", name: "Block", to: { name: "Blocked", categoryKey: "indeterminate" } },
  ],
  Blocked: [{ id: "31", name: "Unblock", to: { name: "In Progress", categoryKey: "indeterminate" } }],
  "In Review": [{ id: "41", name: "Finish", to: { name: "Done", categoryKey: "done" } }],
  Done: [],
};

export const ACME = "acme.atlassian.net";
export const BETA = "beta.atlassian.net";

/** Several fake sites behind one JiraSites: each name with its fake's options, and the clock both sides read. */
export function siteSet(options: Record<string, FakeJiraOptions>, now: () => Date = () => new Date("2026-12-01T12:00:00Z")) {
  const fakes = Object.fromEntries(Object.entries(options).map(([site, o]) => [site, fakeJira({ site: `https://${site}`, ...o })])) as Record<string, FakeJira>;
  let credentials: JiraCredential[] = Object.keys(options).map((site) => ({ id: `c-${site.split(".")[0]}`, site, email: "me@acme.com", token: "t0k3n", cloudId: null, tokenExpiresAt: null }));
  const changed: string[] = [];
  const sites = new JiraSites({ credentials: { list: () => credentials }, connect: (c) => fakes[c.site]!, now, onChanged: (site) => changed.push(site) });
  return { sites, fakes, changed, setCredentials: (next: JiraCredential[]) => (credentials = next), credentials: () => credentials };
}

/** What an intake over one fake site takes: the site, and the repositories' policies with no mapping over them. */
export function intakeOn(jira: Jira, policies: { for(repoPath: string | null): Promise<Policy> }) {
  const sites = oneSite(SITE, jira);
  const settings: JiraSettings = { repos: {}, incidents: {}, actionItems: {} };
  return { sites, mapping: new JiraMapping({ sites, settings: () => settings, repoOf: async () => null, policies }) };
}
