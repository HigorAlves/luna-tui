import { TICKET_CAPS } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { GhIssue } from "@domain/github/github-types.ts";
import type { JiraIssue } from "@domain/jira/jira-types.ts";
import { SCREENED_TEXT_LIMIT } from "../ticket-screen.ts";
import { canonicalTicketOf, markMine, screenedIssue } from "../ticket.ts";

const jiraIssue = (over: Partial<JiraIssue> = {}): JiraIssue => ({
  key: "PAY-12",
  url: "https://acme.atlassian.net/browse/PAY-12",
  summary: "Refund   fails\nfor  EU",
  description: "Steps:\n1. pay\n2. refund",
  status: "To Do",
  statusCategory: "new",
  issueType: "Bug",
  priority: "High",
  dueAt: "2026-12-01",
  labels: ["team-payments"],
  updated: "2026-11-01T10:00:00.000+0000",
  reporter: { id: "acc-1", name: "Ana" },
  comments: [{ author: "Bo", authorId: "acc-2", text: "seen it too", created: "2026-11-02T10:00:00.000+0000" }],
  ...over,
});

describe("canonicalTicketOf", () => {
  it("builds a ticket from a Jira issue, the title on one line", () => {
    const t = canonicalTicketOf({ tool: "jira", issue: jiraIssue() });
    expect(t).toMatchObject({ tool: "jira", id: "PAY-12", key: "PAY-12", title: "Refund fails for EU", type: "Bug", priority: "High", dueAt: "2026-12-01", permalink: "https://acme.atlassian.net/browse/PAY-12" });
    expect(t.reporter).toEqual({ id: "acc-1", name: "Ana" });
    expect(t.comments).toEqual([{ author: "Bo", text: "seen it too", at: "2026-11-02T10:00:00.000+0000" }]);
    expect(t.description).toContain("1. pay");
  });

  it("takes the assignee's name (else id) and the components from a Jira issue", () => {
    const t = canonicalTicketOf({ tool: "jira", issue: jiraIssue({ assignee: { id: "acc-3", name: "Bo" }, components: ["payments", "api"] }) });
    expect(t.assignee).toBe("Bo");
    expect(t.components).toEqual(["payments", "api"]);
    expect(canonicalTicketOf({ tool: "jira", issue: jiraIssue({ assignee: { id: "acc-3" } }) }).assignee).toBe("acc-3");
  });

  it("builds a ticket from a GitHub issue, keyed by repository and number", () => {
    const issue: GhIssue = { number: 7, title: "Crash on start", body: "stack", url: "https://github.com/o/r/issues/7", labels: ["bug"], author: "ana" };
    const t = canonicalTicketOf({ tool: "github", slug: "o/r", issue });
    expect(t).toMatchObject({ tool: "github", id: "o/r#7", key: "o/r#7", title: "Crash on start", labels: ["bug"], reporter: { id: "ana", name: "ana" }, assignee: null, status: "open" });
  });

  it("carries a GitHub issue's author association, and none when the issue has none", () => {
    const issue: GhIssue = { number: 7, title: "t", body: null, url: "https://github.com/o/r/issues/7", authorAssociation: "MEMBER" };
    expect(canonicalTicketOf({ tool: "github", slug: "o/r", issue }).authorAssociation).toBe("MEMBER");
    expect(canonicalTicketOf({ tool: "github", slug: "o/r", issue: { ...issue, authorAssociation: undefined } })).not.toHaveProperty("authorAssociation");
  });

  it("caps every text and bounds every list", () => {
    const long = "x".repeat(TICKET_CAPS.description * 2);
    const t = canonicalTicketOf({
      tool: "jira",
      issue: jiraIssue({
        summary: "t".repeat(1000),
        description: long,
        labels: Array.from({ length: 100 }, (_, i) => `l${i}`),
        comments: Array.from({ length: 100 }, () => ({ author: "a", authorId: null, text: long, created: "2026-11-02" })),
      }),
    });
    expect(t.title.length).toBeLessThanOrEqual(TICKET_CAPS.title);
    expect(t.description.length).toBeLessThanOrEqual(TICKET_CAPS.description);
    expect(t.labels).toHaveLength(TICKET_CAPS.labels);
    expect(t.comments).toHaveLength(TICKET_CAPS.comments);
    expect(t.comments[0]!.text.length).toBeLessThanOrEqual(TICKET_CAPS.commentText);
  });

  it("keeps the newest 30 comments, so a comment after the thirtieth is still seen", () => {
    const many = (n: number) => Array.from({ length: n }, (_, i) => ({ author: "Bo", authorId: "acc-2", text: `c${i + 1}`, created: `2026-11-02T10:${String(i).padStart(2, "0")}:00.000+0000` }));
    const t = canonicalTicketOf({ tool: "jira", issue: jiraIssue({ comments: many(40) }) });
    expect(t.comments).toHaveLength(TICKET_CAPS.comments);
    expect(t.comments[0]!.text).toBe("c11");
    expect(t.comments.at(-1)!.text).toBe("c40");
  });

  it("redacts a token-shaped string in any text", () => {
    const secret = ["gh", "p_"].join("") + "a".repeat(36);
    const t = canonicalTicketOf({ tool: "jira", issue: jiraIssue({ description: `use ${secret} here` }) });
    expect(t.description).not.toContain(secret);
  });
});

describe("markMine (MA-004)", () => {
  const issue = jiraIssue({
    comments: [
      { author: "Luna", authorId: "acc-me", text: "Which browser?", created: "2026-11-02T10:00:00.000+0000" },
      { author: "Bo", authorId: "acc-2", text: "Firefox", created: "2026-11-02T11:00:00.000+0000" },
      { author: "Old", authorId: null, text: "no id", created: "2026-11-02T12:00:00.000+0000" },
    ],
  });

  it("marks only the comments whose author id is the machine's account id", () => {
    expect(markMine(issue, "acc-me").comments.map((c) => c.mine === true)).toEqual([true, false, false]);
  });

  it("marks nothing when the account id is unknown", () => {
    expect(markMine(issue, null).comments.some((c) => c.mine)).toBe(false);
  });
});

describe("canonicalTicketOf and the machine's own comments (MA-004, MX-005)", () => {
  it("maps a Jira comment marked mine to byMachine, and leaves a person's unmarked", () => {
    const t = canonicalTicketOf({ tool: "jira", issue: markMine(jiraIssue({ comments: [{ author: "Luna", authorId: "acc-me", text: "q", created: "2026-11-02" }, { author: "Bo", authorId: "acc-2", text: "a", created: "2026-11-03" }] }), "acc-me") });
    expect(t.comments[0]).toMatchObject({ author: "Luna", byMachine: true });
    expect(t.comments[1]).not.toHaveProperty("byMachine");
  });

  it("keeps a GitHub issue's comments, oldest first, and maps mine to byMachine", () => {
    const issue: GhIssue = {
      number: 7,
      title: "t",
      body: null,
      url: "https://github.com/o/r/issues/7",
      comments: [
        { author: "luna-bot", body: "Which version?", at: "2026-11-02T10:00:00Z", mine: true },
        { author: "ana", body: "v2", at: "2026-11-02T11:00:00Z" },
      ],
    };
    const t = canonicalTicketOf({ tool: "github", slug: "o/r", issue });
    expect(t.comments).toEqual([
      { author: "luna-bot", text: "Which version?", at: "2026-11-02T10:00:00Z", byMachine: true },
      { author: "ana", text: "v2", at: "2026-11-02T11:00:00Z" },
    ]);
  });
});

describe("textHash", () => {
  it("changes with an edit past a cap, which the canonical text no longer holds", () => {
    const long = "x".repeat(TICKET_CAPS.description + 10);
    const a = canonicalTicketOf({ tool: "jira", issue: jiraIssue({ description: long }) });
    const b = canonicalTicketOf({ tool: "jira", issue: jiraIssue({ description: `${long}y` }) });
    expect(a.description).toBe(b.description);
    expect(a.textHash).toMatch(/^[0-9a-f]{64}$/);
    expect(a.textHash).not.toBe(b.textHash);
  });

  it("covers a GitHub issue's comments", () => {
    const issue: GhIssue = { number: 7, title: "t", body: "b", url: "https://github.com/o/r/issues/7", comments: [{ author: "ana", body: "one", at: "" }] };
    const a = canonicalTicketOf({ tool: "github", slug: "o/r", issue });
    const b = canonicalTicketOf({ tool: "github", slug: "o/r", issue: { ...issue, comments: [{ author: "ana", body: "two", at: "" }] } });
    expect(a.textHash).not.toBe(b.textHash);
  });
});

describe("screenedIssue", () => {
  it("cuts the description and the comment texts to what the screen reads", () => {
    const comments = Array.from({ length: 5 }, (_, i) => ({ author: "Bo", authorId: "acc-2", text: `${i}`.repeat(TICKET_CAPS.commentText), created: "2026-11-02T10:00:00.000+0000" }));
    const out = screenedIssue(jiraIssue({ description: "d".repeat(TICKET_CAPS.description * 2), comments }));
    expect(out.description).toHaveLength(TICKET_CAPS.description);
    expect(out.comments.every((c) => c.text.length <= TICKET_CAPS.commentText)).toBe(true);
    expect(out.comments.reduce((n, c) => n + c.text.length, 0)).toBeLessThanOrEqual(SCREENED_TEXT_LIMIT);
    expect(out.comments[0]).toMatchObject({ authorId: "acc-2", created: "2026-11-02T10:00:00.000+0000" });
  });
});
