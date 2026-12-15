// Polls GitHub for labelled issues and turns each new one into a task in Intake, through the
// GitHub port. With a Jev credential, triage_signals reads each new issue first: a question Jev is
// sure of on every answer becomes no task, and the issue hears why once (once per run of the
// machine: it keeps no record of the comment); anything else becomes a task as before, with the
// classification kept on it. A poll that is stopped half-way (a toggle, another account) writes nothing more.
import { classificationLine } from "@hardness/contracts";

import { HeldSafetyError } from "@application/tickets/ticket-refusals.ts";
import { type IssueClassifier, confidentQuestion } from "@application/agents/classify.ts";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import type { GhIssue, GitHub } from "@application/shared/github.ts";
import { onePassOf } from "./routed-github.ts";
import { canonicalTicketOf, cardText, contentHash } from "@hardness/domain/tickets";
import type { Pipeline } from "@application/pipeline/pipeline.ts";
import type { TicketIntake } from "@application/tickets/ticket-machine.ts";
import { rawOf } from "@application/tickets/ticket-screen.ts";

/** What an intake remembers of the issues it met. Handed to each intake of a machine, it outlives a stop, a toggle and an instance: an issue is told once. */
export interface IntakeMemory {
  /** Issues declined as questions, `owner/name#n`: not classified nor told again. */
  readonly declined: Set<string>;
  /** Issues already read, by ref and the hash of the text read (title and body). A re-poll does not read them again, and an edited issue is read and screened again. */
  readonly held: Set<string>;
  /** Issues something is being made of right now, by a poll that may have been stopped since: no other poll takes them. */
  readonly taking: Set<string>;
}
export const intakeMemory = (): IntakeMemory => ({ declined: new Set(), held: new Set(), taking: new Set() });

export interface GitHubIntakeOptions {
  /** The machine's one memory; absent, this intake's own. */
  memory?: IntakeMemory;
  pipeline: Pipeline;
  repos: string[];
  label: string;
  intervalMs: number;
  github: GitHub;
  /** The local checkout for `owner/name`, so an imported issue needs no hand edit; null when unknown. */
  resolveRepo?: (repo: string) => Promise<string | null>;
  /** triage_signals on Jev; absent or answering null, every new issue becomes a task as without it. */
  classifier?: IssueClassifier | null;
  /** The ticket machine. With it, unless `ticketsAuto` says the repo keeps the old behaviour, an issue is held as a ticket with drafts: no comment, no card, until a tap. */
  tickets?: TicketIntake | null;
  /** Whether the repo has `tickets.auto: on`; absent, off. */
  /** Whether the repository's project is on (`owner/name`); one that is off is not read. Absent, always. */
  active?: (repo: string) => Promise<boolean>;
  ticketsAuto?: (repoPath: string | null) => Promise<boolean>;
}

/** The items of an issue body's markdown checklist, e.g. `- [ ] text`. */
export function parseChecklist(body: string): string[] {
  const items: string[] = [];
  for (const line of body.split("\n")) {
    const match = /^\s*[-*]\s+\[[ xX]\]\s+(.*)$/.exec(line);
    const text = match?.[1]?.trim();
    if (text) items.push(text);
  }
  return items;
}

export class GitHubIntake {
  private timer: NodeJS.Timeout | undefined;
  private warnedAuth = false;
  private readonly memory: IntakeMemory;
  readonly fence = new Fence();
  /** The polls under way; one that was stopped may still be among them. */
  private readonly polls = new Set<Promise<void>>();

  constructor(private readonly options: GitHubIntakeOptions) {
    this.memory = options.memory ?? intakeMemory();
  }

  /** Polls now, then on every interval. Never throws. May be called again after `stop`. */
  start(): void {
    if (this.timer) return;
    this.fence.renew();
    const tick = () => void this.pollOnce().catch((error: unknown) => console.warn("github intake: poll failed", error));
    tick();
    this.timer = setInterval(tick, this.options.intervalMs);
    this.timer.unref();
  }

  /** Starts again on the interval as it is now, when it runs; a stopped intake stays stopped. */
  restart(): void {
    if (!this.timer) return;
    this.stop();
    this.start();
  }

  stop(): void {
    this.fence.renew();
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
  }

  /** Resolves once the polls under way have ended. */
  async settled(): Promise<void> {
    while (this.polls.size > 0) await Promise.allSettled([...this.polls]);
  }

  pollOnce(): Promise<void> {
    const poll = this.poll(this.fence.pass());
    this.polls.add(poll);
    return poll.finally(() => this.polls.delete(poll));
  }

  private async poll(pass: Pass): Promise<void> {
    const github = pass.guard(onePassOf(this.options.github, pass));
    for (const repo of this.options.repos) {
      if (pass.ended) return;
      try {
        if (this.options.active && !(await this.options.active(repo).catch(() => true))) continue;
        await this.pollRepo(repo, pass, github);
      } catch (error) {
        if (isFenced(error)) return;
        console.warn(`github intake: ${repo}: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
  }

  private async pollRepo(repo: string, pass: Pass, github: GitHub): Promise<void> {
    const pipeline = pass.guard(this.options.pipeline);
    let issues;
    try {
      issues = await github.listReadyIssues(repo, this.options.label);
    } catch (error) {
      if (isFenced(error)) throw error;
      const message = error instanceof Error ? error.message : String(error);
      if (/auth|token|401|403/i.test(message)) {
        if (this.warnedAuth) return;
        this.warnedAuth = true;
      }
      throw error;
    }
    let repoPath: string | null = null;
    if (issues.length > 0 && this.options.resolveRepo) {
      repoPath = await this.options.resolveRepo(repo).catch(() => null);
    }
    for (const issue of issues) {
      const ref = `${repo}#${issue.number}`;
      const { declined, taking } = this.memory;
      if (declined.has(ref) || taking.has(ref) || (await pipeline.findBySource(repo, issue.number))) continue;
      // Read again after the await, and taken with nothing awaited between: a poll of another start may have met the issue meanwhile.
      pass.check();
      if (declined.has(ref) || taking.has(ref)) continue;
      taking.add(ref);
      try {
        await this.take(repo, ref, issue, repoPath, pass, github);
      } finally {
        taking.delete(ref);
      }
    }
  }

  /** One new issue: held as a ticket, declined as a question, or made a card. */
  private async take(repo: string, ref: string, issue: GhIssue, repoPath: string | null, pass: Pass, github: GitHub): Promise<void> {
    const { tickets, ticketsAuto, classifier } = this.options;
    const { declined, held } = this.memory;
    const ticket = canonicalTicketOf({ tool: "github", slug: repo, issue });
    // Everything after the screen reads the text of the canonical ticket: the classifier and the card. So they read no more than the screen read.
    const body = cardText(ticket.description);
    const seen = `${ref}@${contentHash(rawOf(ticket))}`;
    if (held.has(seen)) return;
    // The safety screen reads the issue before anything else does, the classifier included. An issue that is not safe has a held ticket row and goes no further.
    // A screen that failed is not remembered, so the next poll tries again.
    const screened = tickets ? ((await pass.guard(tickets).screenAndHold?.(ticket, { repoPath })) ?? null) : null;
    pass.check();
    if (screened?.held) {
      if (!screened.failed) held.add(seen);
      console.log(`github intake: ${ref} held by the safety screen`);
      return;
    }
    const classify = async () => {
      const read = classifier ? await pass.guard(classifier).classify({ title: ticket.title, description: body, labels: issue.labels ?? [], source: issue.url }) : null;
      pass.check();
      return read ?? null;
    };
    if (tickets && !(await ticketsAuto?.(repoPath).catch(() => false))) {
      const asked = await classify().catch((error: unknown) => {
        if (isFenced(error)) throw error;
        return null;
      });
      await pass.guard(tickets).ingest(ticket, { repoPath, question: confidentQuestion(asked), ...(screened?.hash ? { screened: { hash: screened.hash } } : {}) });
      held.add(seen);
      return;
    }
    const classification = await classify();
    if (confidentQuestion(classification)) {
      // Before the call and with nothing awaited between: one that is on its way when the poll is stopped is not sent again by the next.
      declined.add(ref);
      const line = classificationLine(classification);
      try {
        await github.commentOnIssue(repo, issue.number, `Not for an agent: it reads as a question, not a change (${line}).`);
      } catch (error) {
        if (isFenced(error)) {
          // It was never sent: the next poll tells the issue.
          declined.delete(ref);
          throw error;
        }
        console.warn(`github intake: comment on ${ref} failed: ${error instanceof Error ? error.message : String(error)}`);
      }
      console.log(`github intake: ${ref} not for an agent: classified as a question (${line})`);
      return;
    }
    let task;
    try {
      task = await pass.guard(this.options.pipeline).createTask({
        title: ticket.title,
        description: body,
        criteria: parseChecklist(body),
        repoPath,
        source: { kind: "github", repo, number: issue.number, url: issue.url, ...(issue.authorAssociation ? { authorAssociation: issue.authorAssociation } : {}), ...((issue.labels ?? []).length > 0 ? { labels: (issue.labels ?? []).slice(0, 50).map((l) => l.slice(0, 100)) } : {}) },
        ...(issue.author ? { reporter: { id: issue.author, channel: "github" } } : {}),
        // The card's classification is triage's: intake's reading only routed a report.
      });
    } catch (error) {
      // The ticket machine holds this issue: it makes no card. The rest of the repository goes on, and the next poll does not ask again of the same text.
      if (!(error instanceof HeldSafetyError)) throw error;
      held.add(seen);
      console.log(`github intake: ${ref} held by the safety screen`);
      return;
    }
    console.log(`github intake: ${repo}#${issue.number} -> task ${task.id}`);
  }
}
