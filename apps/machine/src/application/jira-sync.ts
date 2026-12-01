// Jira follows the board. On each pipeline event, for a task linked to an issue whose repo's
// luna.yaml declares what that task state means in Jira, the machine moves the issue: it reads
// the transitions available now, performs the one whose target status matches the declared
// name (case does not matter), with the declared fields filled in. Already there: nothing. No
// way there from where the issue is: a `jira.blocked` event and a mark on the link, never a
// retry loop and never a fake status. Comments go out at the moments ThreadReplies already
// writes about (`milestones`), at every gate too (`gates`), or never (`none`). Reactions for
// one task run one after another, in the order the events came: two quick transitions read
// Jira in turn, so the later one lands last. A stepping stone the task has already left is
// skipped when the newer status is reachable directly. Nothing here ever throws into the
// pipeline; a failure is a warning and, where it fits, a blocked mark.
import { type JiraLink, type TaskState } from "@hardness/contracts";

import { safe } from "../domain/evidence-markdown.ts";
import { jiraOf } from "../domain/jira-link.ts";
import { archivedNotice } from "../domain/notices.ts";
import { carriesSecret, isMachineNotice, postable } from "../domain/postable.ts";
import type { JiraPolicy, Policy } from "../domain/policy.ts";
import type { ArtifactRow, EventRow, StageRunRow, TaskRow } from "../domain/task.ts";
import { Fence, type Pass, isFenced } from "./fence.ts";
import { type Jira, messageOf } from "./jira.ts";
import { ShippedEvent, isShippedKind, shippedSummary } from "./ship-loop.ts";
import { needsYou } from "./threads.ts";

export interface JiraSyncOptions {
  pipeline: {
    get(id: string): Promise<TaskRow>;
    events(id: string): Promise<EventRow[]>;
    stageRuns(id: string): Promise<StageRunRow[]>;
    artifacts(id: string): Promise<ArtifactRow[]>;
    record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>;
    setJira(id: string, link: JiraLink | null): Promise<TaskRow>;
    policyFor(repoPath: string | null): Promise<Policy>;
  };
  jira: Jira;
  /** False when Jira is not configured or its writes are off: every event is ignored, and a reaction under way writes nothing more. Read before each write. */
  enabled: boolean;
  /** Whether Jira is configured at all, for what a person tapped, which does not ask for `enabled`; absent, as `enabled`. */
  configured?: boolean;
  /** Where the board is reached, for `{board_url}` in declared fields; null leaves it empty. */
  boardUrl?: string | null;
  now?: () => Date;
}

/** What a gate asks of you, as the comment says it. */
const ASKS: Partial<Record<TaskState, string>> = {
  awaiting_setup: "approve the proposed luna.yaml",
  awaiting_answers: "answer triage's questions",
  awaiting_approval: "approve the plan",
  awaiting_test_check: "check the tests",
  awaiting_design: "sign off the design",
  awaiting_ship: "choose how to ship",
  reviewing_memory: "review the memory proposal",
};

const same = (a: string | null | undefined, b: string) => (a ?? "").trim().toLowerCase() === b.trim().toLowerCase();

/** A reaction's own ports: bound to one client, and shut once the writes are off or the fence is renewed (another site). */
type On = Pick<JiraSyncOptions, "pipeline" | "jira"> & {
  /** For what was sent already: its record is kept though the writes are off by then, or it would be sent again. */
  kept: JiraSyncOptions["pipeline"];
};

export class JiraSync {
  readonly fence = new Fence();
  private readonly pending = new Set<Promise<void>>();
  /** The tail of each task's chain of reactions; the next one waits for it. */
  private readonly chains = new Map<string, Promise<void>>();
  private readonly now: () => Date;

  constructor(private readonly options: JiraSyncOptions) {
    this.now = options.now ?? (() => new Date());
  }

  /** Reacts to one pipeline event. Never throws; failures are logged. Resolves once done. */
  handle(event: EventRow): Promise<void> {
    // A person's tap does not ask for the area's switch: only for a Jira to write to.
    const wanted = (event.kind === "task.reply" || event.kind === "task.questions") && event.payload.by === "person" ? () => this.options.configured ?? this.options.enabled : () => this.options.enabled;
    if (!wanted()) return Promise.resolve();
    return this.enqueue(event.taskId, wanted, (on) => this.react(event, on));
  }

  /** Tries again the declared transition a task's link is marked blocked on (JiraWatch calls this
   *  while the issue answers): the issue may have been moved by hand to where a route exists, or
   *  be there already. Still no way there: the mark stays as it is, with no new event. A mark
   *  for a state the task has left is cleared. Never throws. */
  retry(task: TaskRow): Promise<void> {
    if (!this.options.enabled) return Promise.resolve();
    return this.enqueue(task.id, () => this.options.enabled, async (on) => {
      const fresh = await on.pipeline.get(task.id);
      const link = jiraOf(fresh);
      if (!link?.blocked) return;
      const policy = (await on.pipeline.policyFor(fresh.repoPath)).jira;
      if (!policy) return;
      const wanted = policy.on[fresh.state];
      if (!wanted) {
        await on.pipeline.setJira(fresh.id, { ...link, blocked: null });
        return;
      }
      const issue = await on.jira.issue(link.key);
      if (!same(issue.status, wanted)) {
        const transitions = await on.jira.transitions(link.key);
        if (!transitions.some((t) => same(t.to.name, wanted))) return;
      }
      await this.move(on, fresh, link, policy, fresh.state, wanted);
    });
  }

  /** Runs `fn` after everything already queued for the task, so reactions never interleave. */
  private enqueue(taskId: string, wanted: () => boolean, fn: (on: On) => Promise<void>): Promise<void> {
    const previous = this.chains.get(taskId) ?? Promise.resolve();
    // The fence is the one of the event's moment; the client is bound once the reaction begins, not while it waits its turn.
    const pass: Pass = this.fence.pass(wanted);
    const run = previous
      .then(async () => {
        pass.check();
        await fn({ pipeline: pass.guard(this.options.pipeline), jira: pass.guard(this.options.jira), kept: this.options.pipeline });
      })
      .catch((error: unknown) => {
        if (!isFenced(error)) console.warn(`jira sync for task ${taskId} failed: ${messageOf(error)}`);
      });
    this.chains.set(taskId, run);
    this.pending.add(run);
    void run.finally(() => {
      this.pending.delete(run);
      if (this.chains.get(taskId) === run) this.chains.delete(taskId);
    });
    return run;
  }

  /** Resolves once every reaction in flight has finished (tests). */
  async idle(): Promise<void> {
    while (this.pending.size > 0) await Promise.all([...this.pending]);
  }

  private async react(event: EventRow, on: On): Promise<void> {
    if (event.kind !== "transition" && event.kind !== "stage.finished" && event.kind !== "sla.reminder" && event.kind !== "task.reply" && event.kind !== "task.questions" && !isShippedKind(event.kind)) return;
    const task = await on.pipeline.get(event.taskId);
    const link = jiraOf(task);
    if (!link) return;
    const policy = (await on.pipeline.policyFor(task.repoPath)).jira;
    if (!policy) return;

    if (isShippedKind(event.kind)) {
      // Once per task: the record, not memory, says whether the summary was posted.
      const parsed = ShippedEvent.safeParse(event.payload);
      if (!parsed.success || policy.comments === "none") return;
      const events = await on.pipeline.events(task.id);
      if (events.some((e) => e.kind === "jira.commented" && e.payload.kind === "shipped")) return;
      if (await this.comment(on, link, shippedSummary(parsed.data))) await on.kept.record(task.id, "jira.commented", { kind: "shipped", number: parsed.data.number });
      return;
    }

    if (event.kind === "task.reply" || event.kind === "task.questions") {
      // Flattened like every outward text, and only onto the ticket the card came from (`jiraOf(task)` is its own link).
      const raw = typeof event.payload.body === "string" ? event.payload.body : "";
      const body = isMachineNotice(event.payload) ? raw.trim() : postable(raw);
      const refused = event.payload.secret === true || carriesSecret(raw);
      // Onto the issue the card came from: its source's key, never a manual link that names another one.
      if (policy.comments !== "none" && task.source?.kind === "jira" && body && !refused) await this.comment(on, { ...link, key: task.source.key }, body);
      return;
    }

    if (event.kind === "sla.reminder") {
      // One line per gate entry (the tick records one); only for a repo that asked for gate comments.
      if (policy.comments === "gates") await this.comment(on, link, `Reminder: waiting at ${String(event.payload.gate)} since ${(task.stateSince ?? task.createdAt).toISOString()}.`);
      return;
    }

    if (event.kind === "stage.finished") {
      const detail = event.payload.detail as { prUrl?: unknown } | undefined;
      const url = typeof detail?.prUrl === "string" ? detail.prUrl : null;
      if (!url || policy.comments === "none") return;
      // The record, not memory, says whether this url was announced: a restart does not repeat it.
      const events = await on.pipeline.events(task.id);
      if (events.some((e) => e.kind === "jira.commented" && e.payload.url === url)) return;
      if (await this.comment(on, link, `PR opened: ${url}`)) await on.kept.record(task.id, "jira.commented", { url });
      return;
    }

    const to = event.payload.to as TaskState;
    const from = event.payload.from as TaskState;
    if (policy.comments !== "none") {
      // An intake import was already told "Picked up" by JiraIntake when the ticket was made.
      if (from === "draft" && event.payload.event === "start" && task.source?.kind !== "jira") await this.comment(on, link, `Picked up as task #${task.id.slice(0, 8)} on the Luna board.`);
      else if (to === "closed") await this.comment(on, link, await this.closing(on, task));
      else if (to === "archived") await this.comment(on, link, archivedNotice(event.payload.archiveReason));
      else if (policy.comments === "gates" && needsYou(to, from, event.payload.gate === true)) {
        await this.comment(on, link, to === "escalated" ? `Escalated: ${safe(String(event.payload.reason ?? "see the board"))}.` : `Needs you: ${ASKS[to] ?? to}.`);
      }
    }
    const wanted = policy.on[to];
    if (wanted) await this.move(on, task, link, policy, to, wanted);
  }

  /** Moves the issue to `wanted`, or marks the link blocked saying why. */
  private async move(on: On, task: TaskRow, link: JiraLink, policy: JiraPolicy, state: TaskState, wanted: string): Promise<void> {
    const { jira, pipeline } = on;
    let current: string | null = link.status;
    try {
      current = (await jira.issue(link.key)).status;
      if (same(current, wanted)) {
        if (link.blocked || !same(link.status, wanted)) await pipeline.setJira(task.id, { ...link, status: current, syncedAt: this.now().toISOString(), blocked: null });
        return;
      }
      const transitions = await jira.transitions(link.key);
      const match = transitions.find((t) => same(t.to.name, wanted));
      if (!match) return this.blocked(on, task, link, wanted, current, `no transition to "${wanted}" from "${current ?? "unknown"}"`);
      // The task may have moved on while this reaction waited its turn: when its state now wants
      // another status that the issue can reach directly, this one is a stepping stone nobody needs.
      const latest = await pipeline.get(task.id);
      const newer = policy.on[latest.state];
      if (latest.state !== state && newer && !same(newer, wanted) && transitions.some((t) => same(t.to.name, newer))) return;
      const fields = await this.fields(on, task, policy.fields[state]);
      await jira.transition(link.key, match.id, fields);
      await on.kept.record(task.id, "jira.transitioned", { from: current, to: match.to.name, ...(fields ? { fields: Object.keys(fields) } : {}) });
      await on.kept.setJira(task.id, { ...link, status: match.to.name, syncedAt: this.now().toISOString(), blocked: null });
    } catch (error) {
      if (isFenced(error)) throw error;
      await this.blocked(on, task, link, wanted, current, messageOf(error));
    }
  }

  private async blocked(on: On, task: TaskRow, link: JiraLink, wanted: string, current: string | null, why: string): Promise<void> {
    const at = this.now().toISOString();
    await on.pipeline.record(task.id, "jira.blocked", { wanted, current, why });
    await on.pipeline.setJira(task.id, { ...link, status: current ?? link.status, blocked: { wanted, current, why, at } });
  }

  /** The declared fields for a state with their placeholders filled; undefined when none. */
  private async fields(on: On, task: TaskRow, declared: Record<string, string> | undefined): Promise<Record<string, unknown> | undefined> {
    if (!declared || Object.keys(declared).length === 0) return undefined;
    const prUrl = (await this.prUrl(on, task.id)) ?? "";
    const values: Record<string, string> = {
      "{pr_url}": prUrl,
      "{task_id}": task.id,
      "{branch}": task.branch ?? "",
      "{board_url}": this.options.boardUrl ?? "",
    };
    return Object.fromEntries(
      Object.entries(declared).map(([field, template]) => [field, Object.entries(values).reduce((text, [key, value]) => text.split(key).join(value), template)]),
    );
  }

  /** The PR the task opened, from the latest stage that reported one. */
  private async prUrl(on: On, taskId: string): Promise<string | null> {
    const events = await on.pipeline.events(taskId);
    const finished = events.findLast((e) => e.kind === "stage.finished" && typeof (e.payload.detail as { prUrl?: unknown } | undefined)?.prUrl === "string");
    return finished ? ((finished.payload.detail as { prUrl: string }).prUrl ?? null) : null;
  }

  /** The closing comment: the PR, the criteria with verifying's verdicts, the evidence left. */
  private async closing(on: On, task: TaskRow): Promise<string> {
    const lines = [`Closed on the Luna board as task #${task.id.slice(0, 8)}.`];
    const prUrl = await this.prUrl(on, task.id);
    if (prUrl) lines.push("", `PR: ${prUrl}`);
    if (task.criteria.length > 0) lines.push("", "Criteria:", ...task.criteria.map((c) => `- ${c}`));
    const runs = await on.pipeline.stageRuns(task.id);
    const verifying = runs.findLast((r) => r.stage === "verifying" && r.cases && r.cases.length > 0);
    if (verifying?.cases) {
      const passed = verifying.cases.filter((c) => c.ok).length;
      lines.push("", `Verifying: ${passed} of ${verifying.cases.length} cases passed`, ...verifying.cases.map((c) => `- ${c.ok ? "pass" : "fail"}: ${c.title}`));
    }
    const artifacts = await on.pipeline.artifacts(task.id);
    const evidence = artifacts.filter((a) => a.kind === "screenshot" || a.kind === "video" || a.kind === "qa-manifest" || a.kind === "report" || a.kind === "har").map((a) => a.label || a.path);
    if (evidence.length > 0) lines.push("", "Evidence:", ...evidence.map((e) => `- ${e}`));
    return lines.join("\n");
  }

  /** Posts a comment; false (and a warning) when Jira refused. */
  private async comment(on: On, link: JiraLink, text: string): Promise<boolean> {
    try {
      await on.jira.comment(link.key, text);
      return true;
    } catch (error) {
      if (isFenced(error)) throw error;
      console.warn(`jira comment on ${link.key} failed: ${messageOf(error)}`);
      return false;
    }
  }
}
