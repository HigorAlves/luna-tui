// The questionnaire job (RFC 0008, wave 3). When triage calls a Slack thread or a Jira issue a `compliance_request` and it carries
// a text file (or, in Slack, two or more questions inline), the file is downloaded, the repository's policy, control and answer-bank
// pages are read from its wiki, the `questionnaire` pack answers from them, and one draft waits for the person. One draft per source
// item: the id is the dedupe. Nothing here throws into triage: a failure is a log line and the item is left as it was.
import { createHash } from "node:crypto";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { type ComplianceDraft, type ComplianceTarget, QuestionnaireAnswer, type QuestionnaireContext } from "@hardness/contracts";
import { z } from "zod";

import { filledMarkdown } from "@hardness/domain/compliance";
import type { SlackItemRow } from "@hardness/domain/slack";
import { rootTsOf } from "@hardness/domain/slack";
import { textFileRefusal } from "@hardness/domain/shared";
import { COMPLIANCE_DIR, type ComplianceDrafts, DraftNotFoundError, DraftStatusError } from "./compliance-drafts.ts";
import { issueId, siteName } from "@hardness/domain/shared";
import { type Jira, JiraError, type JiraIssue, jiraWhy } from "@application/jira/jira.ts";
import type { Slack } from "@application/slack/slack.ts";
import type { Wiki } from "./wiki.ts";

const POLICY_DIRS = ["Compliance/Policies/", "Compliance/Controls/"];
const BANK_DIR = "Compliance/Answers/";
const MAX_POLICIES = 20;
const POLICY_CAP = 12_000;
/** The characters of bank pages sent to the pack; the pages that share words with the questionnaire go first. */
const BANK_CHARS = 100_000;
const BANK_CAP = 2_000;
const MARKDOWN_CAP = 100_000;

const Source = z.object({
  name: z.string(),
  markdown: z.string(),
  source: z.enum(["slack", "jira"]),
  requester: z.string().nullable(),
  /** The target that takes the filled text back to where the questionnaire came from. */
  reply: z.union([z.object({ kind: z.literal("slack_thread"), channel: z.string(), ts: z.string(), workspace: z.string().optional() }), z.object({ kind: z.literal("jira_comment"), key: z.string(), site: z.string().optional() })]),
  /** What names the repository: the item's own text and the file's name, never the file's body. */
  hint: z.string(),
});
type Source = z.infer<typeof Source>;

export interface QuestionnairesDeps {
  /** Where a thread's files are read; a function answers the port of the row's own workspace. */
  slack: Pick<Slack, "downloadFile"> | ((workspace: string | null) => Pick<Slack, "downloadFile">);
  /** The client of an issue's site. */
  jira: (site: string | null) => Pick<Jira, "attachments" | "downloadAttachment">;
  wiki: Pick<Wiki, "readPages">;
  drafts: Pick<ComplianceDrafts, "open" | "get">;
  /** One run of the `questionnaire` pack; its answer is validated here. */
  run(context: QuestionnaireContext): Promise<unknown>;
  /** The `owner/name` of every repository the machine knows. */
  repos(): Promise<string[]>;
  /** `MACHINE_MANAGER_WIKI_REPO`, the repository used when the text names none. */
  defaultRepo: string | null;
  /** The characters of answer-bank pages sent to the pack; default 100,000. */
  bankChars?: number;
  stateDir: string;
  log?: (line: string) => void;
}

/** True when the text holds at least two sentences that end in a question mark. */
export const hasInlineQuestions = (text: string): boolean => (text.match(/\?(?=\s|$)/g) ?? []).length >= 2;

/** The known repository the text names, by `owner/name` or by name, whole words only; the longest match wins. Else null. Two repositories of one name and no owner given is no match. */
export function pickRepo(text: string, known: string[]): string | null {
  const lower = text.toLowerCase();
  const escape = (t: string) => t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const found = (term: string) => new RegExp(`(?<![a-z0-9_./-])${escape(term.toLowerCase())}(?![a-z0-9_-])(?!\\.[a-z0-9_-])`).test(lower);
  let best = 0;
  let picks: string[] = [];
  for (const slug of known) {
    const score = found(slug) ? slug.length : found(slug.split("/")[1]!) ? slug.split("/")[1]!.length : 0;
    if (score === 0 || score < best) continue;
    if (score > best) picks = [];
    best = score;
    picks.push(slug);
  }
  return picks.length === 1 ? picks[0]! : null;
}

const WORD = /[a-z0-9]{4,}/g;

/** The bank pages that share the most words with the questionnaire first, as many as fit in `budget` characters; a page too big for what is left is passed over. */
export function selectBank(pages: Array<{ path: string; text: string }>, questionnaire: string, budget: number): Array<{ path: string; text: string }> {
  const wanted = new Set(questionnaire.toLowerCase().match(WORD) ?? []);
  const scored = pages.map((page, order) => ({ page, order, score: [...new Set(`${page.path} ${page.text}`.toLowerCase().match(WORD) ?? [])].filter((w) => wanted.has(w)).length }));
  scored.sort((a, b) => b.score - a.score || a.order - b.order);
  const out: Array<{ path: string; text: string }> = [];
  let left = budget;
  for (const { page } of scored) {
    if (page.text.length > left) continue;
    out.push(page);
    left -= page.text.length;
  }
  return out;
}

export class Questionnaires {
  private readonly log: (line: string) => void;

  constructor(private readonly deps: QuestionnairesDeps) {
    this.log = deps.log ?? ((line) => console.warn(line));
  }

  /** A thread triage marked `compliance_request`: a draft, or null when there is nothing to answer, it has a draft already, or it failed (logged). */
  async fromSlack(row: SlackItemRow): Promise<ComplianceDraft | null> {
    if (row.triage?.category !== "compliance_request") return null;
    const id = `questionnaire:slack:${row.id}`;
    try {
      if (await this.deps.drafts.get(id)) return null;
      const files = (row.conversation?.history ?? []).flatMap((m) => m.attachments);
      let file: { name: string; text: string } | null = null;
      const slack = typeof this.deps.slack === "function" ? this.deps.slack(row.workspace ?? null) : this.deps.slack;
      for (const f of files) {
        if (textFileRefusal(f.name, "", null)) continue;
        try {
          file = await slack.downloadFile(f.id);
          break;
        } catch (error) {
          this.log(`questionnaires: ${id}: ${f.name}: ${error instanceof Error ? error.message : String(error)}`);
        }
      }
      if (!file && !hasInlineQuestions(row.text)) return null;
      const source: Source = {
        name: file?.name ?? "Slack thread",
        markdown: (file?.text ?? row.text).slice(0, MARKDOWN_CAP),
        source: "slack",
        requester: row.author.name,
        reply: { kind: "slack_thread", channel: row.channel.id, ts: rootTsOf(row.id, row.slackTs), ...(row.workspace ? { workspace: row.workspace } : {}) },
        hint: `${row.text}\n${file?.name ?? ""}`,
      };
      return await this.build(id, source, null);
    } catch (error) {
      this.log(`questionnaires: ${id}: ${error instanceof Error ? error.message : String(error)}`);
      return null;
    }
  }

  /** An issue triage_signals called `compliance_request`: its first text attachment is the questionnaire. */
  async fromJira(issue: JiraIssue, on?: string): Promise<ComplianceDraft | null> {
    const site = siteName(on) ?? siteName(issue.url);
    const id = `questionnaire:jira:${site ? issueId(site, issue.key) : issue.key}`;
    try {
      // A draft from before sites is named by the key alone; it is never made a second time.
      const held = (await this.deps.drafts.get(id)) ?? (site ? await this.deps.drafts.get(`questionnaire:jira:${issue.key}`) : null);
      if (held) return held;
      const jira = this.deps.jira(site);
      const attachment = (await jira.attachments(issue.key)).find((a) => textFileRefusal(a.name, a.mimetype, a.size) === null);
      if (!attachment) return null;
      const file = await jira.downloadAttachment(attachment.id);
      const source: Source = {
        name: file.name,
        markdown: file.text.slice(0, MARKDOWN_CAP),
        source: "jira",
        requester: issue.reporter?.name ?? null,
        reply: { kind: "jira_comment", key: issue.key, ...(site ? { site } : {}) },
        hint: `${issue.summary}\n${issue.description}\n${file.name}`,
      };
      return await this.build(id, source, null);
    } catch (error) {
      this.log(`questionnaires: ${id}: ${error instanceof JiraError ? jiraWhy(error) : error instanceof Error ? error.message : String(error)}`);
      return null;
    }
  }

  /** The same questionnaire answered from another repository's pages; the draft is reopened there. A posting or posted draft is refused (`DraftStatusError`). */
  async rerun(id: string, repo: string): Promise<ComplianceDraft> {
    const held = await this.deps.drafts.get(id);
    if (!held) throw new DraftNotFoundError(id);
    if (held.status === "posting" || held.status === "posted") throw new DraftStatusError(id, held.status);
    const source = await this.loadSource(id);
    if (!source) throw new DraftNotFoundError(id);
    const draft = await this.build(id, source, repo);
    if (!draft) throw new Error(`no policy pages in the wiki of ${repo}`);
    return draft;
  }

  private async build(id: string, source: Source, forced: string | null): Promise<ComplianceDraft | null> {
    const picked = forced ?? pickRepo(source.hint, await this.deps.repos());
    const repo = picked ?? this.deps.defaultRepo;
    await this.saveSource(id, source);
    if (!repo) {
      const known = await this.deps.repos();
      if (known.length === 0) {
        this.log(`questionnaires: ${id}: no repository named in the text, no MACHINE_MANAGER_WIKI_REPO and no known repository, so it was skipped`);
        return null;
      }
      return this.needsRepo(id, source, known[0]!, "No repository was named in the message or the file name, and no home wiki is set.");
    }
    const policies = await this.pages(repo, POLICY_DIRS, MAX_POLICIES, POLICY_CAP);
    if (policies.length === 0) {
      if (forced) {
        this.log(`questionnaires: ${id}: no policy pages under Compliance/Policies/ or Compliance/Controls/ in the wiki of ${repo}`);
        return null;
      }
      return this.needsRepo(id, source, repo, `The wiki of ${repo} has no policy or control pages under Compliance/Policies/ or Compliance/Controls/.`);
    }
    const bank = selectBank(await this.pages(repo, [BANK_DIR], Infinity, BANK_CAP), source.markdown, this.deps.bankChars ?? BANK_CHARS);
    const context: QuestionnaireContext = { repo, source: source.source, requester: source.requester, questionnaire: { name: source.name, markdown: source.markdown }, policies, bank };
    const parsed = QuestionnaireAnswer.parse(await this.deps.run(context));
    const known = new Set([...policies, ...bank].map((p) => p.path));
    const bankPaths = new Set(bank.map((p) => p.path));
    const answers = parsed.answers.map((a) => ({ ...a, citations: a.citations.filter((c) => known.has(c)), fromBank: a.fromBank && bankPaths.has(a.fromBank) ? a.fromBank : null }));
    const targets: ComplianceTarget[] = [source.reply, { kind: "answer_bank", repo }];
    const counts = `${answers.length} answered, ${parsed.unanswered.length} unanswered`;
    return this.deps.drafts.open({
      id,
      kind: "questionnaire",
      repo,
      title: `Questionnaire: ${source.name}`,
      period: null,
      summary: picked ? counts : `${counts}; answered from the home wiki: ${repo}`,
      text: filledMarkdown(source.name, answers, parsed.unanswered),
      targets,
    });
  }

  /** A draft that answers nothing and says why: the person picks a repository (`POST /compliance/drafts/:id/repo`), and the questionnaire is answered then. It only replies to where it came from. */
  private needsRepo(id: string, source: Source, repo: string, why: string): Promise<ComplianceDraft> {
    this.log(`questionnaires: ${id}: ${why} A draft asks the person for a repository.`);
    return this.deps.drafts.open({
      id,
      kind: "questionnaire",
      repo,
      title: `Questionnaire: ${source.name}`,
      period: null,
      summary: "pick a repository",
      text: [`# ${source.name}: needs a repository`, "", `This questionnaire needs a repository before it can be answered. ${why}`, "", "No question has been answered yet. Pick the repository whose wiki holds the policies; the questionnaire is then answered from it.", ""].join("\n"),
      targets: [source.reply],
    });
  }

  private async pages(repo: string, prefixes: string[], max: number, cap: number): Promise<Array<{ path: string; text: string }>> {
    const out: Array<{ path: string; text: string }> = [];
    for (const prefix of prefixes) for (const p of await this.deps.wiki.readPages(repo, prefix)) out.push({ path: p.path, text: p.text.slice(0, cap) });
    return out.slice(0, max);
  }

  private fileOf(id: string): string {
    return join(this.deps.stateDir, COMPLIANCE_DIR, "questionnaires", `${createHash("sha256").update(id).digest("hex").slice(0, 24)}.json`);
  }

  /** The questionnaire is kept beside its draft so a re-run against another repository has it. */
  private async saveSource(id: string, source: Source): Promise<void> {
    const path = this.fileOf(id);
    await mkdir(join(this.deps.stateDir, COMPLIANCE_DIR, "questionnaires"), { recursive: true });
    await writeFile(`${path}.tmp`, JSON.stringify(source));
    await rename(`${path}.tmp`, path);
  }

  private async loadSource(id: string): Promise<Source | null> {
    try {
      return Source.parse(JSON.parse(await readFile(this.fileOf(id), "utf8")));
    } catch {
      return null;
    }
  }
}
