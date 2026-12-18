import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { ComplianceDraft } from "@hardness/contracts";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { bankPath } from "@hardness/domain/compliance";
import { fakeJira } from "@hardness/testing/jira";
import { questionnaireWriters } from "../compliance-writers.ts";
import type { Wiki } from "../wiki.ts";

const text = [
  "# acme.csv: answers",
  "",
  "## 1. Do you encrypt data at rest?",
  "",
  "Yes, with AES-256.",
  "",
  "_Sources: Compliance/Policies/Encryption.md_",
  "",
  "## 2. Is MFA on?",
  "",
  "Yes.",
  "",
  "_Sources: Compliance/Controls/Access.md · from the answer bank: Compliance/Answers/is-mfa-on-abcdef.md_",
  "",
  "## Unanswered",
  "",
  "- 3. ISO 27001? No page.",
  "",
].join("\n");

const draft = (over: Partial<ComplianceDraft> = {}): ComplianceDraft =>
  ({ id: "questionnaire:jira:SEC-42", kind: "questionnaire", repo: "acme/api", title: "Questionnaire: acme.csv", period: null, summary: "2 answered, 1 unanswered", text, status: "posting", hash: "h", targets: [], ...over }) as ComplianceDraft;

let stateDir: string;
beforeEach(() => void (stateDir = mkdtempSync(join(tmpdir(), "compliance-writers-"))));

function world(over: { limit?: number } = {}) {
  const writePages = vi.fn<Wiki["writePages"]>(async () => ({ sha: "abc" }));
  const wiki: Wiki = { readPages: async () => [], writePages };
  const jira = fakeJira({ issues: [{ key: "SEC-42" }] });
  const writers = questionnaireWriters({ wiki, jira: () => jira, stateDir, now: () => new Date("2026-11-16T12:00:00Z"), ...(over.limit ? { jiraLimit: over.limit } : {}) });
  return { writers, writePages, jira };
}

describe("answer_bank writer", () => {
  it("writes one bank page per answer in one commit, each at its own question's page", async () => {
    const { writers, writePages } = world();
    await writers.answer_bank!(draft(), { kind: "answer_bank", repo: "acme/api" });
    expect(writePages).toHaveBeenCalledTimes(1);
    const [repo, pages, message] = writePages.mock.calls[0]!;
    expect(repo).toBe("acme/api");
    expect(message).toBe("Questionnaire answers Questionnaire: acme.csv");
    expect(pages.map((p) => p.path)).toEqual(["Compliance/Answers/do-you-encrypt-data-at-rest-5a02c3.md", "Compliance/Answers/is-mfa-on-7f555c.md"]);
    expect(pages[0]!.text).toContain("Yes, with AES-256.");
    expect(pages[0]!.text).toContain("- Approved: 2026-11-16");
    expect(pages[1]!.text).toContain("- Sources: Compliance/Controls/Access.md");
  });

  it("never overwrites another question's bank page that an answer cites", async () => {
    const { writers, writePages } = world();
    const sso = "## 5. Do you use SSO?\n\nYes.\n\n_Sources: Compliance/Answers/is-mfa-on-abcdef.md_\n";
    await writers.answer_bank!(draft({ text: `# a: answers\n\n${sso}` }), { kind: "answer_bank", repo: "acme/api" });
    const pages = writePages.mock.calls[0]![1];
    expect(pages.map((p) => p.path)).toEqual([bankPath("Do you use SSO?")]);
  });

  it("writes what the person edited, not what the model answered", async () => {
    const { writers, writePages } = world();
    await writers.answer_bank!(draft({ text: text.replace("Yes, with AES-256.", "Yes: AES-256 and TLS 1.3.") }), { kind: "answer_bank", repo: "acme/api" });
    expect(writePages.mock.calls[0]![1][0]!.text).toContain("Yes: AES-256 and TLS 1.3.");
  });

  it("writes nothing when the approved text holds no answer", async () => {
    const { writers, writePages } = world();
    await writers.answer_bank!(draft({ text: "# acme.csv: answers\n" }), { kind: "answer_bank", repo: "acme/api" });
    expect(writePages).not.toHaveBeenCalled();
  });
});

describe("jira_comment writer", () => {
  const target = { kind: "jira_comment" as const, key: "SEC-42" };
  const issue = draft({ id: "questionnaire:jira:SEC-42" });

  it("comments on the issue with the approved text, once", async () => {
    const { writers, jira } = world();
    await writers.jira_comment!(issue, target);
    await writers.jira_comment!(issue, target);
    expect(jira.comments["SEC-42"]).toEqual([text.trim()]);
  });

  it("splits a comment over the limit into ordered comments under the limit", async () => {
    const { writers, jira } = world({ limit: 120 });
    await writers.jira_comment!(issue, target);
    const posted = jira.comments["SEC-42"]!;
    expect(posted.length).toBeGreaterThan(1);
    for (const chunk of posted) expect(chunk.length).toBeLessThanOrEqual(120);
    expect(posted.join("\n\n").replace(/\s+/g, " ")).toBe(text.trim().replace(/\s+/g, " "));
  });

  it("is safe to repeat: a second approve posts nothing, and a retry after a failure posts only what is left", async () => {
    const { writers, jira } = world({ limit: 120 });
    await writers.jira_comment!(issue, target);
    const first = jira.comments["SEC-42"]!.length;
    await writers.jira_comment!(issue, target);
    expect(jira.comments["SEC-42"]).toHaveLength(first);

    const sent: string[] = [];
    let n = 0;
    const flaky = questionnaireWriters({
      wiki: { readPages: async () => [], writePages: vi.fn() },
      jira: () => ({
        comment: async (_key: string, chunk: string) => {
          if (++n === 2) throw new Error("ratelimited");
          sent.push(chunk);
        },
      }),
      stateDir,
      jiraLimit: 120,
    } as never);
    const d = draft({ id: "questionnaire:jira:SEC-43" });
    await expect(flaky.jira_comment!(d, { kind: "jira_comment", key: "SEC-43" })).rejects.toThrow("ratelimited");
    await flaky.jira_comment!(d, { kind: "jira_comment", key: "SEC-43" });
    expect(sent).toHaveLength(first);
  });

  it("posts again when the person's text changed", async () => {
    const { writers, jira } = world();
    await writers.jira_comment!(issue, target);
    await writers.jira_comment!(draft({ id: issue.id, text: text.replace("Yes.", "Yes, always.") }), target);
    expect(jira.comments["SEC-42"]).toHaveLength(2);
  });

  it("posts an edited text complete and in order after a partial post, never beside the old chunks", async () => {
    const whole = world({ limit: 120 });
    await whole.writers.jira_comment!(draft({ id: "x" }), target);
    const count = whole.jira.comments["SEC-42"]!.length;
    expect(count).toBeGreaterThan(2);

    const sent: string[] = [];
    let n = 0;
    const writers = questionnaireWriters({
      wiki: { readPages: async () => [], writePages: vi.fn() },
      jira: () => ({
        comment: async (_key: string, chunk: string) => {
          if (++n === count) throw new Error("ratelimited");
          sent.push(chunk);
        },
      }),
      stateDir,
      jiraLimit: 120,
    } as never);
    await expect(writers.jira_comment!(issue, target)).rejects.toThrow("ratelimited");
    const edited = draft({ id: issue.id, text: text.replace("Yes, with AES-256.", "Yes: AES-256.") });
    const before = sent.length;
    await writers.jira_comment!(edited, target);
    const again = sent.slice(before);
    const fresh = world({ limit: 120 });
    await fresh.writers.jira_comment!({ ...edited, id: "y" }, target);
    expect(again).toEqual(fresh.jira.comments["SEC-42"]);
  });
});
