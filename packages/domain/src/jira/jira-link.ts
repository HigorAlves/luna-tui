// The Jira link a task carries, and the branch a linked task works on. Pure.
import type { JiraLink, TaskSource } from "@hardness/contracts";

import { findJiraAddress, issueUrlOf, siteName, siteOfLink, withoutIssueAddresses } from "@domain/shared/jira-site.ts";
import { DEFAULT_JIRA_BRANCH } from "@domain/projects/policy.ts";

/** A bare link: the key, the url and the site it is on, nothing JiraWatch has filled in yet; `linkedAt` when the link was made by hand (null: with the ticket). */
export function bareLink(key: string, url: string, issueType: string | null = null, linkedAt: string | null = null): JiraLink {
  return { key, url, issueType, status: null, priority: null, dueAt: null, syncedAt: null, blocked: null, linkedAt, timeZone: null, site: siteName(url) };
}

const BARE_KEY = /\b([A-Z][A-Z0-9_]+-\d+)\b/;

/** The issue a new ticket's texts name, the first text first: a full address on a configured site, else a bare key, which says
 *  nothing about its site and so links only when exactly one is configured. */
export function detectLink(texts: readonly string[], sites: readonly string[]): JiraLink | null {
  for (const text of texts) {
    const named = findJiraAddress(text, sites);
    if (named) return bareLink(named.key, issueUrlOf(named.site, named.key));
  }
  if (sites.length !== 1) return null;
  for (const text of texts) {
    const key = BARE_KEY.exec(withoutIssueAddresses(text))?.[1];
    if (key) return bareLink(key, issueUrlOf(sites[0]!, key));
  }
  return null;
}

/** Whether two links show the same: the sync time alone is not a change, nor a site the url already said. */
export function sameLink(a: JiraLink | null, b: JiraLink | null): boolean {
  if (!a || !b) return a === b;
  const seen = (link: JiraLink): string =>
    JSON.stringify([link.key, link.url, link.issueType, link.status, link.priority, link.dueAt, link.linkedAt ?? null, link.timeZone ?? null, siteOfLink(link), link.blocked ? [link.blocked.wanted, link.blocked.current, link.blocked.why, link.blocked.at] : null]);
  return seen(a) === seen(b);
}

/** A task the notch made: the notch talks to Jira, Slack and Teams about it, the machine never does. */
export const fromNotch = (row: { source: TaskSource | null }): boolean => row.source?.kind === "notch";

/** The task's Jira link: the column, or, for an intake import never refreshed yet, the key its source carries. A notch task has none. */
export function jiraOf(row: { jira: JiraLink | null; source: TaskSource | null }): JiraLink | null {
  if (fromNotch(row)) return null;
  if (row.jira) return row.jira.site ? row.jira : { ...row.jira, site: siteOfLink(row.jira) };
  if (row.source?.kind !== "jira") return null;
  return { ...bareLink(row.source.key, row.source.url, row.source.issueType), ...(row.source.site ? { site: siteName(row.source.site) } : {}) };
}

/** The issue a task's branch is named from: its link, or a notch task's `jiraKey`, which is never read or written. */
export function branchLinkOf(row: { jira: JiraLink | null; source: TaskSource | null }): Pick<JiraLink, "key" | "issueType"> | null {
  if (row.source?.kind === "notch") return row.source.jiraKey ? { key: row.source.jiraKey, issueType: null } : null;
  return jiraOf(row);
}

/** Lowercase ascii words joined by `-`. Never empty. */
export function slug(text: string): string {
  const words = text
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40)
    .replace(/-+$/, "");
  return words || "task";
}

/** The issue type as a branch segment: `Story` → `story`, `Tech Debt` → `tech-debt`; unknown → `task`. */
export function branchType(issueType: string | null | undefined): string {
  const type = (issueType ?? "").trim().toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
  return type || "task";
}

/** Branches no task may ever work on, whatever a pattern or a row says. */
export const PROTECTED_BRANCHES: ReadonlySet<string> = new Set(["main", "master", "develop"]);

/** Why a `jira.branch` pattern cannot be used, or null when it can: it must carry `{key}` or `{id}`,
 *  so two tasks never share a branch and no render is ever a bare `main`, `master` or `develop`
 *  (the pack runner refuses those, and the repo's default branch, at run time all the same). */
export function branchPatternProblem(pattern: string): string | null {
  if (!pattern.includes("{key}") && !pattern.includes("{id}")) return `"${pattern}" must contain {key} or {id}, so every task gets its own branch`;
  return null;
}

/** The branch for a linked task (or a notch task with a Jira key) from the repo's pattern: `{type}`, `{key}`, `{slug}`, `{route}`, `{id}`. */
export function jiraBranch(task: { id: string; title: string; route: string; jira: JiraLink | null; source: TaskSource | null }, pattern: string = DEFAULT_JIRA_BRANCH): string | null {
  const link = branchLinkOf(task);
  if (!link) return null;
  const rendered = pattern
    .replaceAll("{type}", branchType(link.issueType))
    .replaceAll("{key}", link.key)
    .replaceAll("{slug}", slug(task.title))
    .replaceAll("{route}", task.route)
    .replaceAll("{id}", task.id.slice(0, 8));
  // A branch name must be something git takes and the worktree layout can hold.
  const clean = rendered.replace(/[\s~^:?*[\]\\]+/g, "-").replace(/\/{2,}/g, "/").replace(/^\/+|\/+$/g, "").replace(/\.\.+/g, ".");
  return clean || null;
}
