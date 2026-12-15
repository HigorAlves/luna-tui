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
// not read. A pass that was stopped (the loop, the area or the site's credential) reads and writes
// nothing more; the pass after it does the work. A site that refuses its token or limits the rate is left alone for a while, the
// others are read. It runs only while `settings/jira` is on. Like GitHubIntake, never throws, and
// no log line holds a word of an issue.
import { type IssueContext, type JiraIntakeAnswer, type TaskClassification, classificationLine } from "@hardness/contracts";

import type { Policy } from "@hardness/domain/projects";
import { issueId } from "@hardness/domain/shared";
import { canonicalTicketOf, cardText, markMine, screenedIssue } from "@hardness/domain/tickets";
import { inScope, scopeConfigured, settled } from "@hardness/domain/tickets";
import type { TaskRow } from "@hardness/domain/tasks";
import { type IssueClassifier, confidentQuestion } from "@application/agents/classify.ts";
import { parseChecklist } from "@application/github/intake.ts";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import { type Jira, JiraAuthError, type JiraIssue, JiraRateLimitError, jiraWhy } from "./jira.ts";
import type { JiraMapping } from "./jira-mapping.ts";
import type { JiraSite, JiraSites } from "./jira-sites.ts";
import { joinedPass } from "./joined-pass.ts";
import { KeyedLock } from "./keyed-lock.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import type { TicketIntake } from "@application/tickets/ticket-machine.ts";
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

/** One poll of one site: the pass it runs under, and the ports as that pass may call them. */
interface Run {
  site: JiraSite;
  pass: Pass;
  /** Whether it left an issue to the pass that still has it. */
  left: boolean;
  jira: Jira;
  pipeline: JiraIntakeOptions["pipeline"];
  classifier: IssueClassifier | null;
  triager: JiraTriager | null;
  tickets: TicketIntake | null;
  questionnaires: NonNullable<JiraIntakeOptions["questionnaires"]> | null;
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
  readonly fence = new Fence();
  /** The tick under way, with the pass it runs under; one that has ended is shared with nobody. */
  private ticking: { pass: Pass; done: Promise<void> } | null = null;
  private readonly running = new Set<Promise<void>>();
  /** The issues a pass is on now, by their id: one that hangs past a stop is not taken up beside it by the next pass. */
  private readonly taken = new Set<string>();
  /** Each repo's last poll by its site: when, and whether it ran to its end. One whose pass was stopped counts for nothing. */
  private readonly lastPoll = new Map<string, { at: number; pass: Pass; ran: boolean }>();
  /** What polls a repository on its site now: no other pass takes it up beside one that has not ended. */
  private readonly polling = new Map<string, Pass>();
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

  /** Checks every minute which repos are due, polls those. Never throws. May be called again after `stop`. */
  start(): void {
    if (this.timer) return;
    this.fence.renew();
    // A repository that waits for its turn is asked at once.
    this.lastPoll.clear();
    // Each its own pass: a repository that hangs is skipped by the next one, and the others are read.
    const tick = () => void this.tracked(this.pollDue(this.pass())).catch((error: unknown) => console.warn(`jira intake: poll failed: ${jiraWhy(error)}`));
    tick();
    this.timer = setInterval(tick, this.options.tickMs ?? DEFAULT_TICK_MS);
    this.timer.unref();
  }

  /** Stops the timer and ends the pass under way: none of its later calls is made. */
  stop(): void {
    this.fence.renew();
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
  }

  /** Resolves once no pass is under way. */
  async settled(): Promise<void> {
    while (this.running.size > 0) await Promise.allSettled([...this.running]);
  }

  private pass(): Pass {
    return joinedPass([this.fence.pass()], () => this.on());
  }

  /** Keeps a pass among the running until it ends; one that was stopped is not a failure. */
  private tracked(work: Promise<void>): Promise<void> {
    const done: Promise<void> = work
      .catch((error: unknown) => {
        if (!isFenced(error)) throw error;
      })
      .finally(() => this.running.delete(done));
    this.running.add(done);
    done.catch(() => {});
    return done;
  }

  /** One pass: every repo whose `every` has elapsed since its last poll. One under way is shared, unless it has ended. */
  tick(): Promise<void> {
    if (this.ticking && !this.ticking.pass.ended) return this.ticking.done;
    const pass = this.pass();
    const done = this.tracked(this.pollDue(pass)).finally(() => {
      if (this.ticking?.pass === pass) this.ticking = null;
    });
    this.ticking = { pass, done };
    done.catch(() => {});
    return done;
  }

  private async pollDue(pass: Pass): Promise<void> {
    if (pass.ended) return;
    const repos = [...new Set(await this.options.repos())];
    for (const repoPath of repos) {
      pass.check();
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
      pass.check();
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
      const busy = this.polling.get(pollKey);
      if (busy && !busy.ended) continue;
      const last = this.lastPoll.get(pollKey);
      const now = this.now().getTime();
      if (last !== undefined && (last.ran || !last.pass.ended) && now - last.at < intake.everySecs * 1000) continue;
      const run = this.onSite(site, pass);
      const poll = { at: now, pass: run.pass, ran: false };
      this.lastPoll.set(pollKey, poll);
      this.polling.set(pollKey, run.pass);
      try {
        await this.pollOn(run, repoPath, intake.jql, comments, scope, route);
        poll.ran = true;
        // An issue that a stopped pass still has is looked at again at the next tick.
        if (run.left && this.lastPoll.get(pollKey) === poll) this.lastPoll.delete(pollKey);
      } catch (error) {
        // Stopped: the pass after it reads the repository again at once, not a whole `every` later.
        if (isFenced(error)) continue;
        pass.check();
        poll.ran = true;
        if (error instanceof JiraAuthError) {
          if (!this.warnedAuth.has(site.site)) console.warn(`jira intake: ${site.site}: ${jiraWhy(error)}`);
          this.warnedAuth.add(site.site);
        } else console.warn(`jira intake: ${repoPath} on ${site.site}: ${jiraWhy(error)}`);
      } finally {
        if (this.polling.get(pollKey) === run.pass) this.polling.delete(pollKey);
      }
    }
  }

  /** Polls one repo's JQL now, whatever its schedule says (tests, and a refresh). Nothing is read when no site is the repository's. */
  async pollRepo(repoPath: string, jql: string, comments: "none" | "milestones" | "gates" = "milestones", scope: ScopeRule | null = null, route = false): Promise<void> {
    const { site } = await this.options.mapping.siteOf(repoPath);
    if (site) await this.tracked(this.pollOn(this.onSite(site, this.pass()), repoPath, jql, comments, scope, route));
  }

  /** What one poll of one site works through: every port refuses once the loop is stopped, the area is off or the site's credential changed. */
  private onSite(site: JiraSite, loop: Pass): Run {
    const pass = site.pass([loop]);
    const { pipeline, classifier, triager, tickets, questionnaires } = this.options;
    return {
      site,
      pass,
      left: false,
      jira: pass.guard(site.jira),
      pipeline: pass.guard(pipeline),
      classifier: classifier ? pass.guard(classifier) : null,
      triager: triager ? pass.guard(triager) : null,
      tickets: tickets ? pass.guard(tickets) : null,
      questionnaires: questionnaires ? pass.guard(questionnaires) : null,
    };
  }

  private async pollOn(run: Run, repoPath: string, jql: string, comments: "none" | "milestones" | "gates", scope: ScopeRule | null, route: boolean): Promise<void> {
    const { site, pass } = run;
    const page = await run.jira.search(jql, { maxResults: INTAKE_PAGE });
    pass.check();
    this.warnedAuth.delete(site.site);
    // The comments this machine's own account posted are marked, so no pack takes them for a person's.
    const self = await site.identity().then((me) => me.accountId, () => null);
    for (const issue of page.issues.map((i) => markMine(i, self))) {
      pass.check();
      const id = issueId(site.site, issue.key);
      // The ticket machine's scope narrows the repo's JQL: an issue that is not assigned to me or my team is ignored, silently.
      if (scope && !inScope(canonicalTicketOf({ tool: "jira", issue }), scope.tickets)) continue;
      if (scope && !settled(issue.updated, scope.now, scope.tickets.debounce_seconds)) continue;
      if (this.answered.has(id) && this.answered.get(id) === issue.updated) continue;
      if (this.taken.has(id)) {
        run.left = true;
        continue;
      }
      this.taken.add(id);
      try {
        // Asked once the issue is taken: a card that another pass was making is there by now.
        if (await run.pipeline.findByJiraKey(issue.key, site.site)) continue;
        if (await this.spokeLast(run, issue)) {
          pass.check();
          this.answered.set(id, issue.updated);
          continue;
        }
        if (route && run.tickets) {
          await this.hold(run, issue, repoPath);
          continue;
        }
        await this.consider(run, issue, repoPath, comments);
      } catch (error) {
        if (isFenced(error) || error instanceof JiraAuthError || error instanceof JiraRateLimitError) throw error;
        pass.check();
        console.warn(`jira intake: ${issue.key} on ${site.site}: ${jiraWhy(error)}`);
      } finally {
        this.taken.delete(id);
      }
    }
  }

  /** The issue's last comment is the machine's own and nothing moved since: `updated` is no later
   *  than that comment (give or take the seconds Jira takes to stamp it). An edit after the
   *  comment, an answer written into the description say, reads as new. */
  private async spokeLast({ site }: Run, issue: JiraIssue): Promise<boolean> {
    const last = issue.comments.at(-1);
    if (!last?.authorId) return false;
    if (last.authorId !== (await site.identity()).accountId) return false;
    const updated = Date.parse(issue.updated ?? "");
    const commented = Date.parse(last.created);
    if (Number.isNaN(updated) || Number.isNaN(commented)) return true;
    return updated <= commented + COMMENT_STAMP_SLACK_MS;
  }

  /** The ticket machine's path: the issue becomes a ticket object with its drafts. Nothing is written to Jira and no card is made. */
  private async hold(run: Run, fetched: JiraIssue, repoPath: string): Promise<void> {
    const { site, pass } = run;
    const screen = await this.held(run, fetched, repoPath);
    if (screen.held) return;
    const issue = screenedIssue(fetched);
    const id = issueId(site.site, issue.key);
    const classification = (await run.classifier?.classify(issueContext(issue)).catch(() => null)) ?? null;
    pass.check();
    if (await this.requested(run, issue, classification)) {
      pass.check();
      // A questionnaire is not a ticket: it lives in the Compliance view.
      this.answered.set(id, issue.updated);
      this.log(`jira intake: ${issue.key} is a compliance request: went to the Compliance view, no ticket`);
      return;
    }
    const overrides = (await this.options.mapping.for(repoPath)).decisions.triage_signals ?? {};
    await run.tickets!.ingest(canonicalTicketOf({ tool: "jira", issue: fetched }), { repoPath, question: confidentQuestion(classification, overrides), ...(screen.hash ? { screened: { hash: screen.hash } } : {}), pass });
    pass.check();
    this.answered.set(id, issue.updated);
  }

  /**
   * The safety screen, before the classifier or anything else reads the text of the issue.
   * An issue that is not safe has a held ticket row and goes no further: no brief, no comment and no card.
   * Without a ticket machine, nothing is screened here, because the ticket machine keeps the row.
   * The intake remembers a held issue by `updated`, like an answered one, so an edit reads it again.
   * It does not remember an issue held only because the screen could not answer, so the next poll tries again.
   */
  private async held(run: Run, issue: JiraIssue, repoPath: string): Promise<{ held: boolean; hash?: string }> {
    const out = await run.tickets?.screenAndHold?.(canonicalTicketOf({ tool: "jira", issue }), { repoPath });
    run.pass.check();
    if (!out?.held) return { held: false, ...(out?.hash ? { hash: out.hash } : {}) };
    if (!out.failed) this.answered.set(issueId(run.site.site, issue.key), issue.updated);
    this.log(`jira intake: ${issue.key} held by the safety screen`);
    return { held: true };
  }

  private async consider(run: Run, fetched: JiraIssue, repoPath: string, comments: "none" | "milestones" | "gates"): Promise<void> {
    const { site, pass } = run;
    if ((await this.held(run, fetched, repoPath)).held) return;
    // From here on, the issue is what the screen read of it. The classifier, the triager and the card never see a character past it.
    const issue = screenedIssue(fetched);
    const id = issueId(site.site, issue.key);
    const classification = (await run.classifier?.classify(issueContext(issue))) ?? null;
    if (await this.requested(run, issue, classification)) {
      pass.check();
      // A questionnaire is not agent work: it lives in the Compliance view, not on the board.
      this.answered.set(id, issue.updated);
      this.log(`jira intake: ${issue.key} is a compliance request: went to the Compliance view, no card`);
      return;
    }
    const overrides = (await this.options.mapping.for(repoPath)).decisions.triage_signals ?? {};
    pass.check();
    if (confidentQuestion(classification, overrides)) {
      this.answered.set(id, issue.updated);
      await this.comment(run, issue, `Not for an agent: it reads as a question, not a change (${classificationLine(classification)}).`);
      this.log(`jira intake: ${issue.key} not for an agent: classified as a question (${classificationLine(classification)})`);
      return;
    }
    const answer: JiraIntakeAnswer = (await run.triager?.triage(issue, repoPath, classification)) ?? { verdict: "ready", reason: "imported as written" };
    pass.check();
    if (answer.verdict === "ready") {
      // Looked up again under the issue's lock: it may have been imported or linked while it was read.
      const task = await this.locks.run(id, async () => {
        if (await run.pipeline.findByJiraKey(issue.key, site.site)) return null;
        return run.pipeline.createTask({
          title: answer.title?.trim() || issue.summary,
          description: cardText(answer.description?.trim() || issue.description),
          criteria: answer.criteria?.length ? answer.criteria : parseChecklist(issue.description),
          repoPath,
          source: { kind: "jira", key: issue.key, url: issue.url, issueType: issue.issueType, site: site.site, ...(issue.labels.length > 0 ? { labels: issue.labels.slice(0, 50).map((l) => l.slice(0, 100)) } : {}) },
          ...(issue.reporter ? { reporter: { ...issue.reporter, channel: "jira" } } : {}),
          // The card's classification is triage's: intake's reading only routed a report (and rode into jira_intake as a hint).
        });
      });
      if (!task) return;
      // The card is made: that it came from the intake is recorded even when the pass has ended since.
      await this.options.pipeline.record(task.id, "jira.intake", { key: issue.key, verdict: "ready", reason: answer.reason });
      if (comments !== "none") await this.comment(run, issue, `Picked up as task #${task.id.slice(0, 8)} on the Luna board. ${answer.reason}`.trim());
      this.log(`jira intake: ${issue.key} -> task ${task.id}`);
      return;
    }
    this.answered.set(id, issue.updated);
    if (answer.verdict === "needs_brief") {
      await this.comment(run, issue, briefComment(answer));
      this.log(`jira intake: ${issue.key} needs a brief`);
      return;
    }
    await this.comment(run, issue, `Not for an agent: ${answer.reason}`);
    this.log(`jira intake: ${issue.key} not for an agent`);
  }

  /** A compliance request goes through the questionnaire job. True only when the job has a draft for it; a failure is a log line and false. */
  private async requested(run: Run, issue: JiraIssue, classification: { kind: string } | null): Promise<boolean> {
    if (classification?.kind !== "compliance_request" || !run.questionnaires) return false;
    try {
      return (await run.questionnaires.fromJira(issue, run.site.site)) != null;
    } catch (error) {
      if (isFenced(error)) throw error;
      this.log(`jira intake: questionnaire for ${issue.key} failed: ${jiraWhy(error)}`);
      return false;
    }
  }

  private async comment(run: Run, issue: JiraIssue, text: string): Promise<void> {
    try {
      await run.jira.comment(issue.key, text);
    } catch (error) {
      if (isFenced(error)) throw error;
      console.warn(`jira intake: comment on ${issue.key} failed: ${jiraWhy(error)}`);
    }
  }
}

/** What triage_signals reads of a Jira issue. */
export function issueContext(issue: JiraIssue): IssueContext {
  return { title: issue.summary, description: issue.description, labels: issue.labels, source: `jira:${issue.key}` };
}

/** The checkouts intake may look at: the repository map, the immediate children of the repos folder, the repos of existing tasks and the checkouts the machine's own
 *  scan found (`RepoMap.checkouts`, three levels down, so `work/orchid/gatherapp` is seen before any task uses it), each once. Whether one asks for an intake is the
 *  project settings' (`intakeCandidates`). */
export async function intakeCheckouts(options: { repoMap: readonly string[]; reposDir: string; taskPaths: readonly string[]; scanned?: readonly string[]; readdir: (dir: string) => Promise<string[]> }): Promise<string[]> {
  const names = await options.readdir(options.reposDir).catch(() => [] as string[]);
  const children = names.map((name) => `${options.reposDir.replace(/\/+$/, "")}/${name}`);
  return [...new Set([...options.repoMap, ...children, ...options.taskPaths, ...(options.scanned ?? [])])];
}

/** The checkouts intake looks at: those whose project settings ask for a Jira intake, each once. A checkout whose settings cannot be read is left out. */
export async function intakeCandidates(paths: readonly string[], intakeOf: (repoPath: string) => Promise<unknown>, active?: (repoPath: string) => Promise<boolean>): Promise<string[]> {
  const unique = [...new Set(paths)];
  const asks = await Promise.all(unique.map((path) => intakeOf(path).then(async (intake) => intake !== null && intake !== undefined && (!active || (await active(path).catch(() => true))), () => false)));
  return unique.filter((_, i) => asks[i]);
}
