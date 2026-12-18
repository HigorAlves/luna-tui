// Replies where a task came from: a comment on the originating GitHub issue. Only the moments that
// matter get a line: picked up, needs you, escalated, paused, the PR, closed. Stage-to-stage
// progress stays on the board.
import { RUN_OR_GATE, WAITING_ON_USER, type TaskState } from "@hardness/contracts";

import { safe } from "@hardness/domain/shared";
import { archivedNotice } from "@hardness/domain/pipeline";
import { carriesSecret, isMachineNotice, postable } from "@hardness/domain/shared";
import { type Pass, Fence, isFenced } from "@application/ops/fence.ts";
import { type GitHub, messageOf } from "@application/shared/github.ts";
import { onePassOf } from "./routed-github.ts";
import type { EventRow, TaskRow } from "@hardness/domain/tasks";
import type { Pipeline } from "@application/pipeline/pipeline.ts";
import { ShippedEvent, isShippedKind, shippedSummary } from "@application/ship/ship-loop.ts";

export interface ThreadRepliesOptions {
  pipeline: Pick<Pipeline, "get" | "events" | "record">;
  /** `MACHINE_THREAD_REPLIES=off` turns every reply off. */
  enabled: boolean;
  /** Whether the machine may write by itself on an issue (`settings/tickets`) now; a person's tap does not ask. Absent: yes. */
  allowed?: (where: "issue") => boolean;
  /** Posts the issue comments. */
  github: GitHub;
}

/** What a gate asks of you, as the reply says it. */
const ASKS: Partial<Record<TaskState, string>> = {
  awaiting_answers: "answer triage's questions",
  awaiting_approval: "approve the plan",
  awaiting_test_check: "check the tests",
  awaiting_design: "sign off the design",
  awaiting_ship: "choose how to ship",
  reviewing_memory: "review the memory proposal",
};

/** A transition into a state that waits on a person; a state that holds a stage or a gate waits only when the step opened a gate (also when it stays in the state). */
export const needsYou = (to: TaskState, from: TaskState, gate: boolean): boolean => (RUN_OR_GATE.has(to) ? gate : WAITING_ON_USER.has(to) && to !== from);

export class ThreadReplies {
  private readonly pending = new Set<Promise<void>>();
  readonly fence = new Fence();
  /** PR urls already announced per task. */
  private readonly announced = new Map<string, Set<string>>();

  constructor(private readonly options: ThreadRepliesOptions) {}

  /** Reacts to one pipeline event. Never throws; failures are logged. Returns once sent. */
  handle(event: EventRow): Promise<void> {
    if (!this.options.enabled) return Promise.resolve();
    const run = this.react(event, this.fence.pass()).catch((error: unknown) => {
      if (!isFenced(error)) console.warn(`thread reply for task ${event.taskId} failed`, error);
    });
    this.pending.add(run);
    void run.finally(() => this.pending.delete(run));
    return run;
  }

  /** The account changed, or the writes were turned off: no reaction under way comments on an issue by itself any more. What a person tapped still goes out. */
  renew(): void {
    this.fence.renew();
  }

  /** Resolves once the reactions under way have ended. */
  settled(): Promise<void> {
    return this.idle();
  }

  /** Resolves once every reply in flight has been sent (tests). */
  async idle(): Promise<void> {
    while (this.pending.size > 0) await Promise.all([...this.pending]);
  }

  private async react(event: EventRow, pass: Pass): Promise<void> {
    const moment = this.momentOf(event);
    if (event.kind === "transition" || event.kind === "sla.reminder" || event.kind === "sla.escalated" || isShippedKind(event.kind) || event.kind === "stage.finished") {
      if (isShippedKind(event.kind)) return this.shipped(event, pass);
      if (event.kind === "stage.finished" && !moment) return;
      if (!moment) return;
      return this.reply(event.taskId, moment.text, pass);
    }
    // Triage's questions and a conversation outcome's answer: where the card came from, and nowhere else.
    if (event.kind === "task.reply" || event.kind === "task.questions") return typeof event.payload.body === "string" && event.payload.body ? this.toSource(event, event.payload.body, event.payload.secret === true, isMachineNotice(event.payload), event.payload.by === "person" ? null : pass) : undefined;
  }

  /** The moments that matter, as one line of fixed words. */
  private momentOf(event: EventRow): { text: string } | null {
    if (event.kind === "transition") {
      const to = event.payload.to as TaskState;
      const from = event.payload.from as TaskState;
      if (from === "draft" && event.payload.event === "start") return { text: "__open__" };
      if (to === "escalated") return { text: `Escalated: ${safe(String(event.payload.reason ?? "see the board"))}.` };
      if (to === "paused_rate_limit") return { text: "Paused on a usage limit; it resumes by itself." };
      if (to === "closed") return { text: "Closed." };
      if (to === "archived") return { text: archivedNotice(event.payload.archiveReason) };
      if (needsYou(to, from, event.payload.gate === true)) return { text: `Needs you: ${ASKS[to] ?? to}.` };
      return null;
    }
    // The watched PR's clocks: fixed lines with a number of days, no name and no model word. A standing line like any other: a comment on the issue.
    const days = (value: unknown) => Math.max(0, Math.min(365, Math.floor(Number(value) || 0)));
    if (event.kind === "sla.reminder" && event.payload.gate === "awaiting_ship" && event.payload.quietDays !== undefined) return { text: `The PR has been quiet for ${days(event.payload.quietDays)} days.` };
    if (event.kind === "sla.escalated" && event.payload.gate === "awaiting_ship") return { text: `The PR has waited ${days(event.payload.afterDays)} days; its release owners were told.` };
    if (event.kind === "sla.reminder") {
      const gate = event.payload.gate as TaskState;
      return { text: `Still waiting on you: ${ASKS[gate] ?? gate}.` };
    }
    // The names stay on the event and the board: nothing outward says who the owners are, or how many.
    if (event.kind === "sla.escalated") return { text: "The plan has waited too long for approval and was escalated to the code owners." };
    if (event.kind === "stage.finished") {
      const detail = event.payload.detail as { prUrl?: unknown } | undefined;
      const url = typeof detail?.prUrl === "string" ? detail.prUrl : null;
      if (!url) return null;
      const seen = this.announced.get(event.taskId) ?? new Set<string>();
      if (seen.has(url)) return null;
      seen.add(url);
      this.announced.set(event.taskId, seen);
      return { text: `PR opened: ${url}` };
    }
    return null;
  }

  /** Whether the machine may still write there by itself: asked again right before each write, as an area may be turned off while a reaction reads. */
  private may(where: "issue"): boolean {
    return this.options.allowed?.(where) ?? true;
  }

  /** Text a model or a person wrote, flattened with `postable`, to the card's own GitHub issue. Posted on a person's tap (an event stamped `by: "person"`) or by the machine itself. A card with no
   *  issue gets nothing; a Jira ticket is JiraSync's. Text that carries a token is not posted. */
  private async toSource(event: EventRow, text: string, secret: boolean, own: boolean, pass: Pass | null): Promise<void> {
    const taskId = event.taskId;
    const task = await this.options.pipeline.get(taskId);
    const body = own ? text.trim() : postable(text);
    if (!body) return;
    // Flattening redacts a token, but a text that carried one is a drafted answer nobody should post as it stands.
    if (secret || carriesSecret(text)) {
      console.warn(`not posting to the source of task ${taskId}: the text carried a secret-shaped token`);
      return;
    }
    if (task.source?.kind === "github") return this.comment(task, body, pass);
  }

  /** The PR merged: the summary on the issue. */
  private async shipped(event: EventRow, pass: Pass): Promise<void> {
    const parsed = ShippedEvent.safeParse(event.payload);
    if (!parsed.success) return;
    const text = shippedSummary(parsed.data);
    const task = await this.options.pipeline.get(event.taskId);
    await this.comment(task, text, pass);
  }

  /** The task was picked up: a first comment on its issue. */
  private async open(taskId: string, pass: Pass): Promise<void> {
    const task = await this.options.pipeline.get(taskId);
    const short = task.id.slice(0, 8);
    await this.comment(task, `Picked up by the pipeline as task #${short}: triage is planning it.`, pass);
  }

  private async reply(taskId: string, text: string, pass: Pass): Promise<void> {
    if (text === "__open__") return this.open(taskId, pass);
    const task = await this.options.pipeline.get(taskId);
    await this.comment(task, text, pass);
  }

  /** A comment on the originating GitHub issue, when the task came from one; `pass` is the reaction's, null for what a person tapped. */
  private async comment(task: TaskRow, body: string, pass: Pass | null): Promise<void> {
    const source = task.source;
    if (!source || source.kind !== "github") return;
    if (pass && !this.may("issue")) return;
    try {
      const github = pass ? pass.guard(onePassOf(this.options.github, pass)) : this.options.github;
      await github.commentOnIssue(source.repo, source.number, body);
    } catch (error) {
      if (isFenced(error)) return;
      console.warn(`issue comment failed for ${source.repo}#${source.number}: ${messageOf(error)}`);
    }
  }
}
