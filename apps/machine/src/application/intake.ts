// Polls GitHub for labelled issues and turns each new one into a task in Intake, through the
// GitHub port. With a Jev credential, triage_signals reads each new issue first: a question Jev is
// sure of on every answer becomes no task, and the issue hears why once (once per run of the
// machine: it keeps no record of the comment); anything else becomes a task as before, with the
// classification kept on it.
import { classificationLine } from "@hardness/contracts";

import { Fence, type Pass, isFenced } from "./fence.ts";
import { type IssueClassifier, confidentQuestion } from "./classify.ts";
import type { GitHub } from "./github.ts";
import { canonicalTicketOf } from "../domain/ticket.ts";
import type { Pipeline } from "./pipeline.ts";
import type { TicketIntake } from "./ticket-machine.ts";

export interface GitHubIntakeOptions {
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

type Issue = Awaited<ReturnType<GitHub["listReadyIssues"]>>[number];

/** A pass's own ports: bound to one client, and shut once the pass is stopped. */
type On = Pick<GitHubIntakeOptions, "pipeline" | "github" | "classifier" | "tickets"> & { pass: Pass };

export class GitHubIntake {
  readonly fence = new Fence();
  private running: Promise<void> | null = null;
  private readonly passes = new Set<Promise<void>>();
  /** Issues a pass is on now: one that hangs past a stop is not taken up beside it by the next run. */
  private readonly taken = new Set<string>();
  private timer: NodeJS.Timeout | undefined;
  private warnedAuth = false;
  /** Issues declined as questions, `owner/name#n`: not classified nor told again. */
  private readonly declined = new Set<string>();
  /** Issues already held as tickets, by `updated`-less ref: a re-poll does not read them again. */
  private readonly held = new Set<string>();

  constructor(private readonly options: GitHubIntakeOptions) {}

  /** Polls now, then on every interval. Never throws. May be called again after `stop`; what was declined and held is still known. */
  start(): void {
    if (this.timer) return;
    const tick = () => void this.pollOnce().catch((error: unknown) => console.warn("github intake: poll failed", error));
    tick();
    this.timer = setInterval(tick, this.options.intervalMs);
    this.timer.unref();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = undefined;
    this.fence.renew();
    this.running = null;
  }

  /** Resolves once every pass under way has ended, those of a run before included. */
  async settled(): Promise<void> {
    while (this.passes.size > 0) await Promise.allSettled([...this.passes]);
  }

  /** One pass; a pass already running is shared. */
  pollOnce(): Promise<void> {
    if (!this.running) {
      const { pipeline, github, classifier, tickets } = this.options;
      const pass = this.fence.pass();
      const on: On = { pass, pipeline: pass.guard(pipeline), github: pass.guard(github), classifier: classifier && pass.guard(classifier), tickets: tickets && pass.guard(tickets) };
      const run: Promise<void> = this.pass(on).finally(() => {
        this.passes.delete(run);
        if (this.running === run) this.running = null;
      });
      this.running = run;
      this.passes.add(run);
    }
    return this.running;
  }

  private async pass(on: On): Promise<void> {
    for (const repo of this.options.repos) {
      try {
        await this.pollRepo(repo, on);
      } catch (error) {
        if (isFenced(error)) return;
        console.warn(`github intake: ${repo}: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
  }

  private async pollRepo(repo: string, on: On): Promise<void> {
    let issues: Issue[];
    try {
      issues = await on.github.listReadyIssues(repo, this.options.label);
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
      if (this.taken.has(ref) || this.declined.has(ref)) continue;
      this.taken.add(ref);
      try {
        // Asked once the issue is taken: a card that another pass was making is there by now.
        if (await on.pipeline.findBySource(repo, issue.number)) continue;
        await this.consider(repo, ref, issue, repoPath, on);
      } finally {
        this.taken.delete(ref);
      }
    }
  }

  private async consider(repo: string, ref: string, issue: Issue, repoPath: string | null, on: On): Promise<void> {
    const body = issue.body ?? "";
    if (on.tickets && !(await this.options.ticketsAuto?.(repoPath).catch(() => false))) {
      if (this.held.has(ref)) return;
      const asked = (await on.classifier?.classify({ title: issue.title, description: body, labels: issue.labels ?? [], source: issue.url }).catch(() => null)) ?? null;
      await on.tickets.ingest(canonicalTicketOf({ tool: "github", slug: repo, issue }), { repoPath, question: confidentQuestion(asked) });
      on.pass.check();
      this.held.add(ref);
      return;
    }
    const classification = (await on.classifier?.classify({ title: issue.title, description: body, labels: issue.labels ?? [], source: issue.url })) ?? null;
    if (confidentQuestion(classification)) {
      on.pass.check();
      this.declined.add(ref);
      const line = classificationLine(classification);
      await on.github.commentOnIssue(repo, issue.number, `Not for an agent: it reads as a question, not a change (${line}).`).catch((error: unknown) => {
        console.warn(`github intake: comment on ${ref} failed: ${error instanceof Error ? error.message : String(error)}`);
      });
      console.log(`github intake: ${ref} not for an agent: classified as a question (${line})`);
      return;
    }
    const task = await on.pipeline.createTask({
      title: issue.title,
      description: body,
      criteria: parseChecklist(body),
      repoPath,
      source: { kind: "github", repo, number: issue.number, url: issue.url, ...(issue.authorAssociation ? { authorAssociation: issue.authorAssociation } : {}), ...((issue.labels ?? []).length > 0 ? { labels: (issue.labels ?? []).slice(0, 50).map((l) => l.slice(0, 100)) } : {}) },
      ...(issue.author ? { reporter: { id: issue.author, channel: "github" } } : {}),
      // The card's classification is triage's: intake's reading only routed a report.
    });
    console.log(`github intake: ${repo}#${issue.number} -> task ${task.id}`);
  }
}
