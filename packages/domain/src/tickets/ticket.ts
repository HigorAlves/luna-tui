// The canonical ticket, built from what a tool says: pure. A ticket's words are a stranger's, so every text is
// redacted of token-shaped strings and capped, the title is one line, and every list is bounded.
import { createHash } from "node:crypto";

import { type CanonicalTicket, TICKET_CAPS } from "@hardness/contracts";

import type { GhIssue } from "@domain/github/github-types.ts";
import type { JiraIssue } from "@domain/jira/jira-types.ts";
import { redact } from "@domain/shared/sanitize/redact.ts";
import { siteName } from "@domain/shared/jira-site.ts";

import { screenedComments } from "./ticket-screen.ts";

const cap = (text: string, max: number): string => {
  const clean = redact(text);
  return clean.length > max ? clean.slice(0, max) : clean;
};
const line = (text: string, max: number): string => cap(text.replace(/\s+/g, " ").trim(), max);
const word = (text: string | null | undefined): string | null => (text ? line(text, TICKET_CAPS.name) : null);
const words = (items: readonly string[], max: number): string[] => items.slice(0, max).map((i) => line(i, TICKET_CAPS.name));

/** A hash of the text as the tool sent it, before the caps. An edit past a cap is still an edit. */
const textHashOf = (title: string, description: string, comments: readonly string[]): string => createHash("sha256").update(JSON.stringify([title, description, comments])).digest("hex");

/** The issue with the comments that its own account posted marked `mine`: the machine reads them as its own words, not a person's. */
export function markMine(issue: JiraIssue, accountId: string | null): JiraIssue {
  if (!accountId) return issue;
  return { ...issue, comments: issue.comments.map((c) => (c.authorId === accountId ? { ...c, mine: true } : c)) };
}

export type TicketSource = { tool: "jira"; issue: JiraIssue } | { tool: "github"; slug: string; issue: GhIssue };

export function canonicalTicketOf(source: TicketSource): CanonicalTicket {
  if (source.tool === "jira") {
    const i = source.issue;
    return {
      tool: "jira",
      id: i.key,
      key: i.key,
      title: line(i.summary, TICKET_CAPS.title),
      description: cap(i.description, TICKET_CAPS.description),
      type: word(i.issueType),
      status: word(i.status),
      priority: word(i.priority),
      reporter: i.reporter ? { id: line(i.reporter.id, TICKET_CAPS.name), ...(i.reporter.name ? { name: line(i.reporter.name, TICKET_CAPS.name) } : {}) } : null,
      assignee: i.assignee ? line(i.assignee.name ?? i.assignee.id, TICKET_CAPS.name) : null,
      labels: words(i.labels, TICKET_CAPS.labels),
      components: words(i.components ?? [], TICKET_CAPS.components),
      links: { blocks: [], duplicates: [], epic: null },
      comments: i.comments.slice(-TICKET_CAPS.comments).map((c) => ({ author: line(c.author, TICKET_CAPS.name), text: cap(c.text, TICKET_CAPS.commentText), at: c.created || null, ...(c.mine ? { byMachine: true } : {}) })),
      attachments: [],
      sprint: null,
      dueAt: i.dueAt,
      createdAt: null,
      updatedAt: i.updated,
      permalink: line(i.url, 500),
      ...(siteName(i.url) ? { site: siteName(i.url)! } : {}),
      textHash: textHashOf(i.summary, i.description, i.comments.map((c) => c.text)),
    };
  }
  const g = source.issue;
  const id = `${source.slug}#${g.number}`;
  return {
    tool: "github",
    id,
    key: id,
    title: line(g.title, TICKET_CAPS.title),
    description: cap(g.body ?? "", TICKET_CAPS.description),
    type: null,
    status: "open",
    priority: null,
    reporter: g.author ? { id: line(g.author, TICKET_CAPS.name), name: line(g.author, TICKET_CAPS.name) } : null,
    assignee: null,
    labels: words(g.labels ?? [], TICKET_CAPS.labels),
    components: [],
    links: { blocks: [], duplicates: [], epic: null },
    comments: (g.comments ?? []).slice(-TICKET_CAPS.comments).map((c) => ({ author: line(c.author, TICKET_CAPS.name), text: cap(c.body, TICKET_CAPS.commentText), at: c.at || null, ...(c.mine ? { byMachine: true } : {}) })),
    attachments: [],
    sprint: null,
    dueAt: null,
    createdAt: null,
    updatedAt: null,
    permalink: line(g.url, 500),
    ...(g.authorAssociation ? { authorAssociation: line(g.authorAssociation, 40) } : {}),
    textHash: textHashOf(g.title, g.body ?? "", (g.comments ?? []).map((c) => c.body)),
  };
}

/**
 * A Jira issue, cut to what the safety screen reads of it.
 * It keeps the title and description of the canonical ticket, and the last comments, with their texts held to the screen's total.
 * A classifier or a triager reads an issue through this function, so none of them gets a character that the screen did not read.
 */
export function screenedIssue(issue: JiraIssue): JiraIssue {
  const t = canonicalTicketOf({ tool: "jira", issue });
  const kept = issue.comments.slice(-TICKET_CAPS.comments);
  const texts = screenedComments(t.comments.map((c) => c.text));
  return { ...issue, summary: t.title, description: t.description, comments: texts.map((text, i) => ({ ...kept[i]!, author: t.comments[i]!.author, text })) };
}
