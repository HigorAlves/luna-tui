// Polls Jira for the issues each repo's luna.yaml asks for (`jira.intake.jql`) and turns each
// new one into a ticket in Intake, after the jira_intake pack has read it: `ready` makes the
// ticket with the pack's title, description and criteria; `needs_brief` asks the questions back
// on the issue and waits for it to change; `not_for_agent` says why once and moves on. With a
// Jev credential, triage_signals reads the issue first: a question Jev is sure of on every answer
// is declined like `not_for_agent` without running jira_intake; anything else goes to jira_intake
// as before, the classification passed as a hint and kept on the ticket. An
// issue already behind a ticket (by its key) is never imported twice; one the machine spoke
// last on is left alone until someone else writes or edits it. Like GitHubIntake, never throws.
import { type IssueContext, type JiraIntakeAnswer, type TaskClassification, classificationLine } from "@hardness/contracts";

import type { Policy } from "../domain/policy.ts";
import { canonicalTicketOf } from "../domain/ticket.ts";
import { inScope, scopeConfigured, settled } from "../domain/ticket-scope.ts";
import type { TaskRow } from "../domain/task.ts";
import { Fence, type Pass, isFenced } from "./fence.ts";
import { type IssueClassifier, confidentQuestion } from "./classify.ts";
import { parseChecklist } from "./intake.ts";
import { type Jira, JiraAuthError, type JiraIssue, type JiraMe, messageOf } from "./jira.ts";
import type { NewTask } from "./pipeline.ts";
import type { TicketIntake } from "./ticket-machine.ts";
import type { JiraTriager } from "./stages/jira-intake-runner.ts";

export interface JiraIntakeOptions {
  pipeline: {
    createTask(input: NewTask): Promise<TaskRow>;
    findByJiraKey(key: string): Promise<TaskRow | null>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
  };
  jira: Jira;
  /** Each repo's luna.yaml, read on every pass so an edit applies at the next one. */
  policies: { for(repoPath: string | null): Promise<Policy> };
  /** The checkouts to look at: every repo the machine knows. */
  repos: () => Promise<string[]>;
  /** The jira_intake pack; null (agents off) imports every issue as it reads in Jira. */
  triager: JiraTriager | null;
  /** triage_signals on Jev, before jira_intake; absent or answering null, intake runs as without it. */
  classifier?: IssueClassifier | null;
  /** The ticket machine. With it, and `tickets.auto` off (the default), an issue is read and held as a ticket with drafts: nothing is posted and no card is made until a person taps. */
  tickets?: TicketIntake | null;
  /** The questionnaire job: an issue triage_signals calls a `compliance_request` goes to it; a draft opened there keeps it off the board. */
  questionnaires?: { fromJira(issue: JiraIssue): Promise<unknown> } | null;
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

/** A pass's own ports: bound to one client, and shut once the pass is stopped. */
type On = Pick<JiraIntakeOptions, "pipeline" | "jira" | "triager" | "classifier" | "tickets" | "questionnaires"> & { pass: Pass };

export class JiraIntake {
  private timer: NodeJS.Timeout | undefined;
  private warnedAuth = false;
  private me: JiraMe | null = null;
  /** When each repo last polled. */
  private readonly lastPoll = new Map<string, number>();
  readonly fence = new Fence();
  /** Repositories a pass is on now: one that hangs is left to itself, and the others are polled. */
  private readonly busy = new Map<string, Pass>();
  /** Issues a pass is on now: one that hangs past a stop is not taken up beside it by the next run. By address, as two sites may share a key. */
  private readonly taken = new Set<string>();
  /** Issues answered with a brief or a refusal, by address, with the `updated` stamp they had; a changed issue is read again. Kept while the loop is stopped and started. */
  private readonly answered = new Map<string, string | null>();
  private readonly passes = new Set<Promise<void>>();
  private readonly now: () => Date;
  private readonly log: (line: string) => void;

  constructor(private readonly options: JiraIntakeOptions) {
    this.now = options.now ?? (() => new Date());
    this.log = options.log ?? ((line) => console.log(line));
  }

  /** Checks every minute which repos are due, polls those. Never throws. May be called again after `stop`. */
  start(): void {
    if (this.timer) return;
    this.forget();
    const tick = () => void this.tick().catch((error: unknown) => console.warn("jira intake: poll failed", error));
    tick();
    this.timer = setInterval(tick, this.options.tickMs ?? DEFAULT_TICK_MS);
    this.timer.unref();
  }

  /** The account may be another one now, and a repository that waits for its turn is asked at once. */
  forget(): void {
    this.me = null;
    this.lastPoll.clear();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
    this.fence.renew();
  }

  /** Resolves once every pass under way has ended, those of a run before included. */
  async settled(): Promise<void> {
    while (this.passes.size > 0) await Promise.allSettled([...this.passes]);
  }

  /** One pass: every repo whose `every` has elapsed since its last poll and that no pass is on. */
  tick(): Promise<void> {
    const run: Promise<void> = this.pass(this.on()).finally(() => this.passes.delete(run));
    this.passes.add(run);
    return run;
  }

  private on(): On {
    const { pipeline, jira, triager, classifier, tickets, questionnaires } = this.options;
    const pass = this.fence.pass();
    return { pass, pipeline: pass.guard(pipeline), jira: pass.guard(jira), triager: triager && pass.guard(triager), classifier: classifier && pass.guard(classifier), tickets: tickets && pass.guard(tickets), questionnaires: questionnaires && pass.guard(questionnaires) };
  }

  private async pass(on: On): Promise<void> {
    const repos = [...new Set(await this.options.repos())];
    for (const repoPath of repos) {
      if (on.pass.ended) return;
      let intake: NonNullable<Policy["jira"]>["intake"];
      let comments: NonNullable<Policy["jira"]>["comments"] = "milestones";
      let scope: ScopeRule | null = null;
      let route = false;
      try {
        const whole = await this.options.policies.for(repoPath);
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
      if (on.pass.ended) return;
      // A pass that was stopped does not hold its repository against the next run: what it does now it may not write.
      const before = this.busy.get(repoPath);
      if (before && !before.ended) continue;
      const last = this.lastPoll.get(repoPath);
      const now = this.now().getTime();
      if (last !== undefined && now - last < intake.everySecs * 1000) continue;
      this.lastPoll.set(repoPath, now);
      this.busy.set(repoPath, on.pass);
      try {
        await this.pollRepo(repoPath, intake.jql, comments, scope, route, on);
      } catch (error) {
        if (isFenced(error)) return;
        if (error instanceof JiraAuthError) {
          if (!this.warnedAuth) console.warn(`jira intake: ${error.message}`);
          this.warnedAuth = true;
          return;
        }
        console.warn(`jira intake: ${repoPath}: ${messageOf(error)}`);
      } finally {
        if (this.busy.get(repoPath) === on.pass) this.busy.delete(repoPath);
      }
    }
  }

  /** Polls one repo's JQL now, whatever its schedule says (tests, and a refresh). */
  async pollRepo(repoPath: string, jql: string, comments: "none" | "milestones" | "gates" = "milestones", scope: ScopeRule | null = null, route = false, on: On = this.on()): Promise<void> {
    const page = await on.jira.search(jql, { maxResults: INTAKE_PAGE });
    this.warnedAuth = false;
    for (const issue of page.issues) {
      // The ticket machine's scope narrows the repo's JQL: an issue that is not assigned to me or my team is ignored, silently.
      if (scope && !inScope(canonicalTicketOf({ tool: "jira", issue }), scope.tickets)) continue;
      if (scope && !settled(issue.updated, scope.now, scope.tickets.debounce_seconds)) continue;
      if (this.answered.has(issue.url) && this.answered.get(issue.url) === issue.updated) continue;
      if (this.taken.has(issue.url)) continue;
      this.taken.add(issue.url);
      try {
        // Asked once the issue is taken: a card that another pass was making is there by now.
        if (await on.pipeline.findByJiraKey(issue.key)) continue;
        if (await this.spokeLast(issue, on)) {
          this.answer(issue, on);
          continue;
        }
        if (route && on.tickets) {
          await this.hold(issue, repoPath, on);
          continue;
        }
        await this.consider(issue, repoPath, comments, on);
      } catch (error) {
        if (error instanceof JiraAuthError || isFenced(error)) throw error;
        console.warn(`jira intake: ${issue.key}: ${messageOf(error)}`);
      } finally {
        this.taken.delete(issue.url);
      }
    }
  }

  /** The issue's last comment is the machine's own and nothing moved since: `updated` is no later
   *  than that comment (give or take the seconds Jira takes to stamp it). An edit after the
   *  comment, an answer written into the description say, reads as new. */
  private async spokeLast(issue: JiraIssue, on: On): Promise<boolean> {
    const last = issue.comments.at(-1);
    if (!last?.authorId) return false;
    if (!this.me) {
      const me = await on.jira.me();
      on.pass.check();
      this.me = me;
    }
    if (last.authorId !== this.me.accountId) return false;
    const updated = Date.parse(issue.updated ?? "");
    const commented = Date.parse(last.created);
    if (Number.isNaN(updated) || Number.isNaN(commented)) return true;
    return updated <= commented + COMMENT_STAMP_SLACK_MS;
  }

  /** The issue was answered: not read again until it changes. Never by a pass that was stopped, which may not have said so on the issue. */
  private answer(issue: JiraIssue, on: On): void {
    on.pass.check();
    this.answered.set(issue.url, issue.updated);
  }

  /** The ticket machine's path: the issue becomes a ticket object with its drafts. Nothing is written to Jira and no card is made. */
  private async hold(issue: JiraIssue, repoPath: string, on: On): Promise<void> {
    const classification = (await on.classifier?.classify(issueContext(issue)).catch(() => null)) ?? null;
    if (await this.requested(issue, classification, on)) {
      // A questionnaire is not a ticket: it lives in the Compliance view.
      this.answer(issue, on);
      this.log(`jira intake: ${issue.key} is a compliance request: went to the Compliance view, no ticket`);
      return;
    }
    const overrides = (await this.options.policies.for(repoPath)).decisions.triage_signals ?? {};
    await on.tickets!.ingest(canonicalTicketOf({ tool: "jira", issue }), { repoPath, question: confidentQuestion(classification, overrides) });
    this.answer(issue, on);
  }

  private async consider(issue: JiraIssue, repoPath: string, comments: "none" | "milestones" | "gates", on: On): Promise<void> {
    const classification = (await on.classifier?.classify(issueContext(issue))) ?? null;
    if (await this.requested(issue, classification, on)) {
      // A questionnaire is not agent work: it lives in the Compliance view, not on the board.
      this.answer(issue, on);
      this.log(`jira intake: ${issue.key} is a compliance request: went to the Compliance view, no card`);
      return;
    }
    const overrides = (await this.options.policies.for(repoPath)).decisions.triage_signals ?? {};
    if (confidentQuestion(classification, overrides)) {
      this.answer(issue, on);
      await this.comment(on, issue, `Not for an agent: it reads as a question, not a change (${classificationLine(classification)}).`);
      this.log(`jira intake: ${issue.key} not for an agent: classified as a question (${classificationLine(classification)})`);
      return;
    }
    const answer: JiraIntakeAnswer = (await on.triager?.triage(issue, repoPath, classification)) ?? { verdict: "ready", reason: "imported as written" };
    if (answer.verdict === "ready") {
      const task = await on.pipeline.createTask({
        title: answer.title?.trim() || issue.summary,
        description: answer.description?.trim() || issue.description,
        criteria: answer.criteria?.length ? answer.criteria : parseChecklist(issue.description),
        repoPath,
        source: { kind: "jira", key: issue.key, url: issue.url, issueType: issue.issueType, ...(issue.labels.length > 0 ? { labels: issue.labels.slice(0, 50).map((l) => l.slice(0, 100)) } : {}) },
        ...(issue.reporter ? { reporter: { ...issue.reporter, channel: "jira" } } : {}),
        // The card's classification is triage's: intake's reading only routed a report (and rode into jira_intake as a hint).
      });
      // The card is there: its record is kept though the loop was stopped meanwhile. The comment is not: it would be a write to Jira by an area that is off.
      await this.options.pipeline.record(task.id, "jira.intake", { key: issue.key, verdict: "ready", reason: answer.reason });
      if (comments !== "none") await this.comment(on, issue, `Picked up as task #${task.id.slice(0, 8)} on the Luna board. ${answer.reason}`.trim());
      this.log(`jira intake: ${issue.key} -> task ${task.id}`);
      return;
    }
    this.answer(issue, on);
    if (answer.verdict === "needs_brief") {
      await this.comment(on, issue, briefComment(answer));
      this.log(`jira intake: ${issue.key} needs a brief: ${answer.reason}`);
      return;
    }
    await this.comment(on, issue, `Not for an agent: ${answer.reason}`);
    this.log(`jira intake: ${issue.key} not for an agent: ${answer.reason}`);
  }

  /** A compliance request goes through the questionnaire job. True only when the job has a draft for it; a failure is a log line and false. */
  private async requested(issue: JiraIssue, classification: { kind: string } | null, on: On): Promise<boolean> {
    if (classification?.kind !== "compliance_request" || !on.questionnaires) return false;
    try {
      return (await on.questionnaires.fromJira(issue)) != null;
    } catch (error) {
      if (isFenced(error)) throw error;
      this.log(`jira intake: questionnaire for ${issue.key} failed: ${messageOf(error)}`);
      return false;
    }
  }

  private async comment(on: On, issue: JiraIssue, text: string): Promise<void> {
    try {
      await on.jira.comment(issue.key, text);
    } catch (error) {
      if (isFenced(error)) throw error;
      console.warn(`jira intake: comment on ${issue.key} failed: ${messageOf(error)}`);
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
