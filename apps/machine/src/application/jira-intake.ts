// Polls Jira for the issues each repo's luna.yaml asks for (`jira.intake.jql`) and turns each
// new one into a ticket in Intake, after the jira_intake pack has read it: `ready` makes the
// ticket with the pack's title, description and criteria; `needs_brief` asks the questions back
// on the issue and waits for it to change; `not_for_agent` says why once and moves on. With a
// Jev credential, triage_signals reads the issue first: a question Jev is sure of on every answer
// is declined like `not_for_agent` without running jira_intake; anything else goes to jira_intake
// as before, the classification passed as a hint and kept on the ticket. An
// issue already behind a ticket (by its key) is never imported twice; one the machine spoke
// last on is left alone until someone else writes or edits it. Each repository is read on one
// site: the one `settings/jira` maps it to, else the only one; with several and no mapping it is
// not read. A site that refuses its token or limits the rate is left alone for a while, the
// others are read. It runs only while `settings/jira` is on. Like GitHubIntake, never throws, and
// no log line holds a word of an issue.
import { type IssueContext, type JiraIntakeAnswer, type TaskClassification, classificationLine } from "@hardness/contracts";

import type { Policy } from "../domain/policy.ts";
import { issueId } from "../domain/jira-site.ts";
import { canonicalTicketOf } from "../domain/ticket.ts";
import { inScope, scopeConfigured, settled } from "../domain/ticket-scope.ts";
import type { TaskRow } from "../domain/task.ts";
import { type IssueClassifier, confidentQuestion } from "./classify.ts";
import { parseChecklist } from "./intake.ts";
import { JiraAuthError, type JiraIssue, JiraRateLimitError, jiraWhy } from "./jira.ts";
import type { JiraMapping } from "./jira-mapping.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";
import { KeyedLock } from "./keyed-lock.ts";
import type { NewTask } from "./pipeline.ts";
import type { TicketIntake } from "./ticket-machine.ts";
import type { JiraTriager } from "./stages/jira-intake-runner.ts";

export interface JiraIntakeOptions {
  pipeline: {
    createTask(input: NewTask): Promise<TaskRow>;
    findByJiraKey(key: string, site?: string | null): Promise<TaskRow | null>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
  };
  sites: JiraSites;
  /** Each repo's luna.yaml with the settings over it, and its site; read on every pass so an edit applies at the next one. */
  mapping: Pick<JiraMapping, "for" | "siteOf">;
  /** Whether the loop may run now (`settings/jira.enabled`); asked again before each issue and each write. Absent, always. */
  enabled?: () => boolean;
  /** Shared with the import and the links, so two of them never take one issue at once. */
  locks?: KeyedLock;
  /** The checkouts to look at: every repo the machine knows. */
  repos: () => Promise<string[]>;
  /** The jira_intake pack; null (agents off) imports every issue as it reads in Jira. */
  triager: JiraTriager | null;
  /** triage_signals on Jev, before jira_intake; absent or answering null, intake runs as without it. */
  classifier?: IssueClassifier | null;
  /** The ticket machine. With it, and `tickets.auto` off (the default), an issue is read and held as a ticket with drafts: nothing is posted and no card is made until a person taps. */
  tickets?: TicketIntake | null;
  /** The questionnaire job: an issue triage_signals calls a `compliance_request` goes to it; a draft opened there keeps it off the board. */
  questionnaires?: { fromJira(issue: JiraIssue, site: string): Promise<unknown> } | null;
  /** How often repos are checked for a due poll; each repo polls at its own `every`. */
  tickMs?: number;
  now?: () => Date;
  log?: (line: string) => void;
}

/** The ticket machine's scope for one repo's pass, set when `tickets.assignees` or `tickets.teams` is configured. */
export interface ScopeRule {
  tickets: Policy["factory"]["tickets"];
  now: Date;
}

/** The most issues one pass reads per repo. */
export const INTAKE_PAGE = 50;
const DEFAULT_TICK_MS = 60_000;
/** How far `updated` may trail the machine's own last comment and still be that comment landing. */
const COMMENT_STAMP_SLACK_MS = 5_000;

/** The questions as the issue comment reads them. */
export function briefComment(answer: JiraIntakeAnswer): string {
  const lines = ["Before an agent starts on this, a few things need settling:", ""];
  for (const q of answer.questions ?? []) lines.push(`- ${q.question}${q.recommended ? ` (the agent would go with: ${q.recommended})` : ""}`);
  if (!answer.questions?.length) lines.push(`- ${answer.reason}`);
  lines.push("", "Edit the issue (or answer here) and it is picked up again.");
  return lines.join("\n");
}

export class JiraIntake {
  private timer: NodeJS.Timeout | undefined;
  /** The sites whose refusal, and the repositories whose missing site, was said. */
  private readonly warnedAuth = new Set<string>();
  private readonly saidNoSite = new Map<string, string>();
  /** When each repo last polled, by its site. */
  private readonly lastPoll = new Map<string, number>();
  /** Issues answered with a brief or a refusal, by their id (site and key), with the `updated` stamp they had; a changed issue is read again. */
  private readonly answered = new Map<string, string | null>();
  private readonly now: () => Date;
  private readonly log: (line: string) => void;
  private readonly locks: KeyedLock;

  constructor(private readonly options: JiraIntakeOptions) {
    this.now = options.now ?? (() => new Date());
    this.log = options.log ?? ((line) => console.log(line));
    this.locks = options.locks ?? new KeyedLock();
  }

  private on(): boolean {
    return this.options.enabled?.() ?? true;
  }

  /** Checks every minute which repos are due, polls those. Never throws. */
  start(): void {
    if (this.timer) return;
    const tick = () => void this.tick().catch((error: unknown) => console.warn(`jira intake: poll failed: ${jiraWhy(error)}`));
    tick();
    this.timer = setInterval(tick, this.options.tickMs ?? DEFAULT_TICK_MS);
    this.timer.unref();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
  }

  /** One pass: every repo whose `every` has elapsed since its last poll. */
  async tick(): Promise<void> {
    if (!this.on()) return;
    const repos = [...new Set(await this.options.repos())];
    for (const repoPath of repos) {
      let intake: NonNullable<Policy["jira"]>["intake"];
      let comments: NonNullable<Policy["jira"]>["comments"] = "milestones";
      let scope: ScopeRule | null = null;
      let route = false;
      try {
        const whole = await this.options.mapping.for(repoPath);
        const policy = whole.jira;
        intake = policy?.intake ?? null;
        comments = policy?.comments ?? "milestones";
        const tickets = whole.factory?.tickets;
        route = Boolean(this.options.tickets) && tickets?.auto !== "on";
        if (tickets && scopeConfigured(tickets)) scope = { tickets, now: this.now() };
      } catch {
        continue;
      }
      if (!intake) continue;
      const found = await this.options.mapping.siteOf(repoPath);
      if (!found.site) {
        // Said once per reason: a repository is not read on a site nobody named.
        if (found.why !== "no_site" && this.saidNoSite.get(repoPath) !== found.why) this.log(`jira intake: ${repoPath} is not read: ${found.why === "site_required" ? "several sites are configured and settings/jira maps it to none" : "the site settings/jira maps it to has no credential"}`);
        this.saidNoSite.set(repoPath, found.why);
        continue;
      }
      this.saidNoSite.delete(repoPath);
      const site = found.site;
      if (!site.ready()) continue;
      const pollKey = `${site.site} ${repoPath}`;
      const last = this.lastPoll.get(pollKey);
      const now = this.now().getTime();
      if (last !== undefined && now - last < intake.everySecs * 1000) continue;
      this.lastPoll.set(pollKey, now);
      try {
        await this.pollRepo(repoPath, intake.jql, comments, scope, route, site);
      } catch (error) {
        if (error instanceof JiraAuthError) {
          if (!this.warnedAuth.has(site.site)) console.warn(`jira intake: ${site.site}: ${jiraWhy(error)}`);
          this.warnedAuth.add(site.site);
        } else console.warn(`jira intake: ${repoPath} on ${site.site}: ${jiraWhy(error)}`);
      }
    }
  }

  /** Polls one repo's JQL now, whatever its schedule says (tests, and a refresh). Nothing is read when no site is the repository's. */
  async pollRepo(repoPath: string, jql: string, comments: "none" | "milestones" | "gates" = "milestones", scope: ScopeRule | null = null, route = false, on?: JiraSite): Promise<void> {
    const site = on ?? (await this.options.mapping.siteOf(repoPath)).site;
    if (!site) return;
    const page = await site.jira.search(jql, { maxResults: INTAKE_PAGE });
    this.warnedAuth.delete(site.site);
    for (const issue of page.issues) {
      if (!this.on() || !this.options.sites.current(site)) return;
      const id = issueId(site.site, issue.key);
      // The ticket machine's scope narrows the repo's JQL: an issue that is not assigned to me or my team is ignored, silently.
      if (scope && !inScope(canonicalTicketOf({ tool: "jira", issue }), scope.tickets)) continue;
      if (scope && !settled(issue.updated, scope.now, scope.tickets.debounce_seconds)) continue;
      if (await this.options.pipeline.findByJiraKey(issue.key, site.site)) continue;
      if (this.answered.has(id) && this.answered.get(id) === issue.updated) continue;
      try {
        if (await this.spokeLast(site, issue)) {
          this.answered.set(id, issue.updated);
          continue;
        }
        if (route && this.options.tickets) {
          await this.hold(site, issue, repoPath);
          continue;
        }
        await this.consider(site, issue, repoPath, comments);
      } catch (error) {
        if (error instanceof JiraAuthError || error instanceof JiraRateLimitError) throw error;
        console.warn(`jira intake: ${issue.key} on ${site.site}: ${jiraWhy(error)}`);
      }
    }
  }

  /** The issue's last comment is the machine's own and nothing moved since: `updated` is no later
   *  than that comment (give or take the seconds Jira takes to stamp it). An edit after the
   *  comment, an answer written into the description say, reads as new. */
  private async spokeLast(site: JiraSite, issue: JiraIssue): Promise<boolean> {
    const last = issue.comments.at(-1);
    if (!last?.authorId) return false;
    if (last.authorId !== (await site.identity()).accountId) return false;
    const updated = Date.parse(issue.updated ?? "");
    const commented = Date.parse(last.created);
    if (Number.isNaN(updated) || Number.isNaN(commented)) return true;
    return updated <= commented + COMMENT_STAMP_SLACK_MS;
  }

  /** The ticket machine's path: the issue becomes a ticket object with its drafts. Nothing is written to Jira and no card is made. */
  private async hold(site: JiraSite, issue: JiraIssue, repoPath: string): Promise<void> {
    const id = issueId(site.site, issue.key);
    const classification = (await this.options.classifier?.classify(issueContext(issue)).catch(() => null)) ?? null;
    if (await this.requested(site, issue, classification)) {
      // A questionnaire is not a ticket: it lives in the Compliance view.
      this.answered.set(id, issue.updated);
      this.log(`jira intake: ${issue.key} is a compliance request: went to the Compliance view, no ticket`);
      return;
    }
    const overrides = (await this.options.mapping.for(repoPath)).decisions.triage_signals ?? {};
    await this.options.tickets!.ingest(canonicalTicketOf({ tool: "jira", issue }), { repoPath, question: confidentQuestion(classification, overrides) });
    this.answered.set(id, issue.updated);
  }

  private async consider(site: JiraSite, issue: JiraIssue, repoPath: string, comments: "none" | "milestones" | "gates"): Promise<void> {
    const id = issueId(site.site, issue.key);
    const classification = (await this.options.classifier?.classify(issueContext(issue))) ?? null;
    if (await this.requested(site, issue, classification)) {
      // A questionnaire is not agent work: it lives in the Compliance view, not on the board.
      this.answered.set(id, issue.updated);
      this.log(`jira intake: ${issue.key} is a compliance request: went to the Compliance view, no card`);
      return;
    }
    const overrides = (await this.options.mapping.for(repoPath)).decisions.triage_signals ?? {};
    if (confidentQuestion(classification, overrides)) {
      this.answered.set(id, issue.updated);
      await this.comment(site, issue, `Not for an agent: it reads as a question, not a change (${classificationLine(classification)}).`);
      this.log(`jira intake: ${issue.key} not for an agent: classified as a question (${classificationLine(classification)})`);
      return;
    }
    const answer: JiraIntakeAnswer = (await this.options.triager?.triage(issue, repoPath, classification)) ?? { verdict: "ready", reason: "imported as written" };
    if (answer.verdict === "ready") {
      // Looked up again under the issue's lock: it may have been imported or linked while it was read.
      const task = await this.locks.run(id, async () => {
        if (!this.on() || (await this.options.pipeline.findByJiraKey(issue.key, site.site))) return null;
        return this.options.pipeline.createTask({
          title: answer.title?.trim() || issue.summary,
          description: answer.description?.trim() || issue.description,
          criteria: answer.criteria?.length ? answer.criteria : parseChecklist(issue.description),
          repoPath,
          source: { kind: "jira", key: issue.key, url: issue.url, issueType: issue.issueType, site: site.site, ...(issue.labels.length > 0 ? { labels: issue.labels.slice(0, 50).map((l) => l.slice(0, 100)) } : {}) },
          ...(issue.reporter ? { reporter: { ...issue.reporter, channel: "jira" } } : {}),
          // The card's classification is triage's: intake's reading only routed a report (and rode into jira_intake as a hint).
        });
      });
      if (!task) return;
      await this.options.pipeline.record(task.id, "jira.intake", { key: issue.key, verdict: "ready", reason: answer.reason });
      if (comments !== "none") await this.comment(site, issue, `Picked up as task #${task.id.slice(0, 8)} on the Luna board. ${answer.reason}`.trim());
      this.log(`jira intake: ${issue.key} -> task ${task.id}`);
      return;
    }
    this.answered.set(id, issue.updated);
    if (answer.verdict === "needs_brief") {
      await this.comment(site, issue, briefComment(answer));
      this.log(`jira intake: ${issue.key} needs a brief`);
      return;
    }
    await this.comment(site, issue, `Not for an agent: ${answer.reason}`);
    this.log(`jira intake: ${issue.key} not for an agent`);
  }

  /** A compliance request goes through the questionnaire job. True only when the job has a draft for it; a failure is a log line and false. */
  private async requested(site: JiraSite, issue: JiraIssue, classification: { kind: string } | null): Promise<boolean> {
    if (classification?.kind !== "compliance_request" || !this.options.questionnaires) return false;
    try {
      return (await this.options.questionnaires.fromJira(issue, site.site)) != null;
    } catch (error) {
      this.log(`jira intake: questionnaire for ${issue.key} failed: ${jiraWhy(error)}`);
      return false;
    }
  }

  private async comment(site: JiraSite, issue: JiraIssue, text: string): Promise<void> {
    if (!this.on()) return;
    try {
      await site.jira.comment(issue.key, text);
    } catch (error) {
      console.warn(`jira intake: comment on ${issue.key} failed: ${jiraWhy(error)}`);
    }
  }
}

/** What triage_signals reads of a Jira issue. */
export function issueContext(issue: JiraIssue): IssueContext {
  return { title: issue.summary, description: issue.description, labels: issue.labels, source: `jira:${issue.key}` };
}

/** The checkouts one level under `reposDir` that carry a luna.yaml, for intake to look at. */
export async function reposUnder(reposDir: string, deps: { readdir: (dir: string) => Promise<string[]>; exists: (path: string) => boolean }): Promise<string[]> {
  let names: string[];
  try {
    names = await deps.readdir(reposDir);
  } catch {
    return [];
  }
  return names.map((name) => `${reposDir.replace(/\/+$/, "")}/${name}`).filter((path) => deps.exists(`${path}/luna.yaml`));
}
