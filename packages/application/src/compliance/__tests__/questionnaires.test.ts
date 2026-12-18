import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { QuestionnaireContext } from "@hardness/contracts";
import { beforeEach, describe, expect, it, vi } from "vitest";

import { fakeJira } from "@hardness/testing/jira";
import { ComplianceDrafts, DraftStatusError } from "../compliance-drafts.ts";
import { Questionnaires, pickRepo } from "../questionnaires.ts";
import type { Wiki, WikiPage } from "../wiki.ts";

let stateDir: string;
beforeEach(() => void (stateDir = mkdtempSync(join(tmpdir(), "questionnaires-"))));

const POLICY: WikiPage = { path: "Compliance/Policies/Encryption.md", text: "Data at rest is encrypted with AES-256." };
const CONTROL: WikiPage = { path: "Compliance/Controls/Access.md", text: "MFA is required for every admin." };
const BANK: WikiPage = { path: "Compliance/Answers/do-you-encrypt-5a02c3.md", text: "# Do you encrypt?\n\nYes." };

const answer = {
  answers: [
    { n: 1, question: "Do you encrypt data at rest?", answer: "Yes, with AES-256.", citations: [POLICY.path, "Compliance/Policies/Invented.md"], fromBank: null, confidence: "high" },
    { n: 2, question: "Is MFA on?", answer: "Yes.", citations: [CONTROL.path], fromBank: "Compliance/Answers/not-in-the-bank.md", confidence: "medium" },
  ],
  unanswered: [{ n: 3, question: "Do you hold ISO 27001?", why: "No page names it." }],
};

const ID = "questionnaire:jira:acme.atlassian.net/SEC-42";
const FILE = "1,Do you encrypt data at rest?\n2,Is MFA on?\n3,Do you hold ISO 27001?";

function setup(over: { repos?: string[]; defaultRepo?: string | null; pages?: Record<string, WikiPage[]>; run?: (c: QuestionnaireContext) => Promise<unknown>; fileText?: string; summary?: string; key?: string; fileName?: string; bankChars?: number } = {}) {
  const pages = over.pages ?? { "acme/api": [POLICY, CONTROL, BANK], "acme/web": [CONTROL] };
  const readPages = vi.fn<Wiki["readPages"]>(async (slug, prefix) => (pages[slug] ?? []).filter((p) => p.path.startsWith(prefix)));
  const run = vi.fn(over.run ?? (async () => answer));
  const logs: string[] = [];
  const drafts = new ComplianceDrafts({ stateDir });
  const key = over.key ?? "SEC-42";
  const jira = fakeJira({
    issues: [{ key, ...(over.summary ? { summary: over.summary } : {}) }, { key: "SEC-43" }],
    attachments: { [key]: [{ id: "9001", name: over.fileName ?? "acme.csv", mimetype: "text/csv", text: over.fileText ?? FILE }, { id: "9002", name: "x.png", mimetype: "image/png", text: "" }], "SEC-43": [{ id: "9003", name: "x.png", mimetype: "image/png", text: "" }] },
  });
  const job = new Questionnaires({ jira: () => jira, wiki: { readPages }, drafts, run, repos: async () => over.repos ?? ["acme/api", "acme/web"], defaultRepo: over.defaultRepo === undefined ? null : over.defaultRepo, stateDir, ...(over.bankChars ? { bankChars: over.bankChars } : {}), log: (l) => void logs.push(l) });
  const issue = () => jira.issue(key);
  return { job, drafts, readPages, run, logs, jira, issue };
}

describe("Questionnaires.fromJira", () => {
  it("downloads the attachment, reads the repo's pages, runs the pack and opens one draft with the comment and the bank as targets", async () => {
    const { job, run, readPages, issue } = setup({ summary: "Security questionnaire for acme/api" });
    const draft = await job.fromJira(await issue());
    expect(readPages).toHaveBeenCalledWith("acme/api", "Compliance/Policies/");
    expect(readPages).toHaveBeenCalledWith("acme/api", "Compliance/Controls/");
    expect(readPages).toHaveBeenCalledWith("acme/api", "Compliance/Answers/");
    const context = run.mock.calls[0]![0];
    expect(context).toMatchObject({ repo: "acme/api", source: "jira", requester: null, questionnaire: { name: "acme.csv" } });
    expect(context.questionnaire.markdown).toContain("Do you hold ISO 27001?");
    expect(context.policies.map((p) => p.path)).toEqual([POLICY.path, CONTROL.path]);
    expect(context.bank.map((p) => p.path)).toEqual([BANK.path]);
    expect(draft).toMatchObject({
      id: ID,
      kind: "questionnaire",
      repo: "acme/api",
      title: "Questionnaire: acme.csv",
      period: null,
      summary: "2 answered, 1 unanswered",
      status: "waiting",
      targets: [{ kind: "jira_comment", key: "SEC-42", site: "acme.atlassian.net" }, { kind: "answer_bank", repo: "acme/api" }],
    });
    expect(draft!.text).toContain("## 1. Do you encrypt data at rest?");
  });

  it("keeps only citations and a bank page that are in the context", async () => {
    const { job, issue } = setup({ defaultRepo: "acme/api" });
    const draft = await job.fromJira(await issue());
    expect(draft!.text).toContain("_Sources: Compliance/Policies/Encryption.md · confidence high_");
    expect(draft!.text).not.toContain("Invented");
    expect(draft!.text).not.toContain("not-in-the-bank");
  });

  it("makes one draft per issue: a second pass runs nothing", async () => {
    const { job, run, issue } = setup({ defaultRepo: "acme/api" });
    await job.fromJira(await issue());
    expect(await job.fromJira(await issue())).toMatchObject({ id: ID });
    expect(run).toHaveBeenCalledTimes(1);
  });

  it("does nothing for an issue with no text attachment", async () => {
    const { job, run, jira } = setup({ defaultRepo: "acme/api" });
    expect(await job.fromJira(await jira.issue("SEC-43"))).toBeNull();
    expect(run).not.toHaveBeenCalled();
  });

  it("takes the repo named in the text, by slug or by name, else the default and says so", async () => {
    const byName = setup({ defaultRepo: "acme/web", summary: "the api questionnaire from Acme" });
    await byName.job.fromJira(await byName.issue());
    expect(byName.run.mock.calls[0]![0].repo).toBe("acme/api");
    const fallback = setup({ defaultRepo: "acme/web", key: "SEC-44", summary: "questionnaire from Acme" });
    const draft = await fallback.job.fromJira(await fallback.issue());
    expect(fallback.run.mock.calls[0]![0].repo).toBe("acme/web");
    expect(draft!.summary).toBe("2 answered, 1 unanswered; answered from the home wiki: acme/web");
  });

  it("opens a draft that asks for a repository when none is named and there is no default; the board's pick then answers it", async () => {
    const { job, run, drafts, issue } = setup({ summary: "questionnaire from Acme" });
    const draft = await job.fromJira(await issue());
    expect(run).not.toHaveBeenCalled();
    expect(draft).toMatchObject({ id: ID, kind: "questionnaire", status: "waiting", summary: "pick a repository", targets: [{ kind: "jira_comment", key: "SEC-42", site: "acme.atlassian.net" }] });
    expect(draft!.text).toContain("needs a repository");
    expect(draft!.text).toContain("acme.csv");
    const answered = await job.rerun(draft!.id, "acme/api");
    expect(answered).toMatchObject({ repo: "acme/api", summary: "2 answered, 1 unanswered", targets: [{ kind: "jira_comment" }, { kind: "answer_bank", repo: "acme/api" }] });
    expect((await drafts.get(draft!.id))!.repo).toBe("acme/api");
  });

  it("never throws when the pack fails", async () => {
    const failing = setup({ run: async () => Promise.reject(new Error("no credential")), defaultRepo: "acme/api" });
    expect(await failing.job.fromJira(await failing.issue())).toBeNull();
    expect(failing.logs.join("\n")).toContain("no credential");
  });

  it("asks for another repository when the chosen wiki has no policy page", async () => {
    const empty = setup({ pages: { "acme/api": [] }, defaultRepo: "acme/api" });
    const draft = await empty.job.fromJira(await empty.issue());
    expect(empty.run).not.toHaveBeenCalled();
    expect(draft).toMatchObject({ repo: "acme/api", summary: "pick a repository", targets: [{ kind: "jira_comment" }] });
    expect(draft!.text).toContain("no policy or control pages");
    expect(draft!.text).toContain("acme/api");
  });

  it("sends the bank pages that share words with the questionnaire first, within a character budget", async () => {
    const filler = Array.from({ length: 30 }, (_, i): WikiPage => ({ path: `Compliance/Answers/filler-${i}.md`, text: `# Unrelated ${i}\n\n${"lorem ".repeat(30)}` }));
    const match: WikiPage = { path: "Compliance/Answers/encrypt-zzz.md", text: "# Do you encrypt data at rest?\n\nYes." };
    const { job, run, issue } = setup({ pages: { "acme/api": [POLICY, ...filler, match] }, bankChars: 600, defaultRepo: "acme/api" });
    await job.fromJira(await issue());
    const paths = run.mock.calls[0]![0].bank.map((p) => p.path);
    expect(paths[0]).toBe(match.path);
    expect(paths.reduce((n, path) => n + [...filler, match].find((p) => p.path === path)!.text.length, 0)).toBeLessThanOrEqual(600);
  });
});

describe("pickRepo", () => {
  const known = ["acme/api", "acme/api-gateway", "acme/security"];

  it("prefers the longest match and respects word boundaries", () => {
    expect(pickRepo("for acme/api-gateway please", known)).toBe("acme/api-gateway");
    expect(pickRepo("use acme/api.", known)).toBe("acme/api");
    expect(pickRepo("the api-gateway repo", known)).toBe("acme/api-gateway");
    expect(pickRepo("the gateway questionnaire", known)).toBeNull();
    expect(pickRepo("see other/acme/api2", known)).toBeNull();
  });

  it("is ambiguous, so null, when two owners share the name named", () => {
    expect(pickRepo("the api repo", ["a/api", "b/api"])).toBeNull();
    expect(pickRepo("b/api", ["a/api", "b/api"])).toBe("b/api");
  });
});

describe("Questionnaires: the text that names the repository", () => {
  it("is the issue's summary and the file name, never the file's body", async () => {
    const { job, run, issue } = setup({ defaultRepo: "acme/web", repos: ["acme/api", "acme/web", "acme/security"], summary: "questionnaire from Acme", fileText: "1,Does the api use TLS?\n2,Is there a security team?" });
    await job.fromJira(await issue());
    expect(run.mock.calls[0]![0].repo).toBe("acme/web");
  });
});

describe("Questionnaires.rerun", () => {
  it("answers the same questionnaire from another repo's pages and reopens the draft there", async () => {
    const { job, run, drafts, issue } = setup({ defaultRepo: "acme/api" });
    const first = await job.fromJira(await issue());
    const again = await job.rerun(first!.id, "acme/web");
    expect(run.mock.calls[1]![0]).toMatchObject({ repo: "acme/web", policies: [{ path: CONTROL.path }] });
    expect(again).toMatchObject({ id: first!.id, repo: "acme/web", status: "waiting", targets: [{ kind: "jira_comment" }, { kind: "answer_bank", repo: "acme/web" }] });
    expect((await drafts.get(first!.id))!.repo).toBe("acme/web");
  });

  it("refuses a draft that is posting or posted", async () => {
    const { job, drafts, issue } = setup({ defaultRepo: "acme/api" });
    const first = await job.fromJira(await issue());
    await drafts.claim(first!.id, first!.hash);
    await expect(job.rerun(first!.id, "acme/web")).rejects.toBeInstanceOf(DraftStatusError);
  });
});
