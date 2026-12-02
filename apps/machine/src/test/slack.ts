// A fake Slack port and an in-memory SlackStore for tests: every Slack method rejects as
// "unexpected" unless the test gives it an answer, and every call is recorded.
import { SlackSettings, type SlackTriageRun, type SlackWatch, type SlackWatchInput, type SlackWatchPatch, patchSlackSettings } from "@hardness/contracts";
import { vi } from "vitest";

import { type Slack, SlackError } from "../application/slack.ts";
import type { SlackMetricRow, SlackStore, SlackTriageRunInput } from "../application/slack-store.ts";
import type { SlackSettingsPort } from "../application/slack-settings.ts";
import type { SlackCursors, SlackIdentity, SlackWorkspaceState, SlackWorkspaceStore } from "../application/slack-workspaces.ts";
import type { SlackItemRow } from "../domain/slack-item.ts";
import type { LearnedPrior } from "../domain/slack-rules.ts";

type Methods = { [K in keyof Slack]: Slack[K] };

export type FakeSlack = { [K in keyof Slack]: ReturnType<typeof vi.fn<Methods[K]>> } & {
  /** Every call, as `[method, ...args]`. */
  calls: unknown[][];
};

const METHODS: Array<keyof Slack> = [
  "me",
  "searchMentions",
  "conversations",
  "history",
  "replies",
  "thread",
  "usergroups",
  "userInfo",
  "channelInfo",
  "members",
  "permalink",
  "postMessage",
  "mark",
  "openDm",
  "openSocket",
  "downloadFile",
];

export function fakeSlack(answers: Partial<{ [K in keyof Slack]: Methods[K] }> = {}): FakeSlack {
  const calls: unknown[][] = [];
  const fake = { calls } as unknown as FakeSlack;
  for (const method of METHODS) {
    const given = answers[method] as ((...args: unknown[]) => Promise<unknown>) | undefined;
    (fake as unknown as Record<string, unknown>)[method] = vi.fn(async (...args: unknown[]) => {
      calls.push([method, ...args]);
      if (!given) throw new SlackError(`unexpected slack.${method}(${args.map((a) => JSON.stringify(a)).join(", ")})`);
      return given(...args);
    });
  }
  return fake;
}

/** The store port in memory, with the rows exposed. */
export class MemorySlackStore implements SlackStore {
  readonly rows: Map<string, SlackItemRow>;
  readonly watchRows: SlackWatch[];
  private nextId = 1;

  /** With `workspace`, one workspace's view of the rows of `all`, as `PgSlackStore(db, workspace)` is. */
  constructor(
    readonly workspace?: string,
    all?: MemorySlackStore,
  ) {
    this.rows = all?.rows ?? new Map();
    this.watchRows = all?.watchRows ?? [];
  }

  private mine(row: { workspace?: string | null }): boolean {
    return this.workspace === undefined || (row.workspace ?? "") === this.workspace;
  }

  async items(doneSince: Date): Promise<SlackItemRow[]> {
    return [...this.rows.values()].filter((r) => this.mine(r)).filter((r) => !r.doneAt || new Date(r.doneAt) >= doneSince).sort((a, b) => b.ts.localeCompare(a.ts));
  }
  async item(id: string): Promise<SlackItemRow | null> {
    const row = this.rows.get(id);
    return row && this.mine(row) ? row : null;
  }
  async thread(ref: { workspace: string | null; channel: string; root: string }): Promise<SlackItemRow | null> {
    if (ref.workspace) return this.item(`${ref.workspace}:${ref.channel}:${ref.root}`);
    const bare = `${ref.channel}:${ref.root}`;
    const found = [...this.rows.values()].filter((r) => r.id === bare || (r.workspace && r.id === `${r.workspace}:${bare}`));
    return found.length === 1 ? found[0]! : null;
  }
  async save(rows: SlackItemRow[]): Promise<void> {
    for (const row of rows) this.rows.set(row.id, structuredClone(this.workspace ? { ...row, workspace: this.workspace } : row));
  }
  async itemByTask(taskId: string): Promise<SlackItemRow | null> {
    const found = [...this.rows.values()].filter((r) => r.linked.taskId === taskId).sort((a, b) => b.ts.localeCompare(a.ts))[0];
    return found ? structuredClone(found) : null;
  }
  async itemsLinkedTo(backlogId: string): Promise<SlackItemRow[]> {
    return [...this.rows.values()]
      .filter((r) => r.conversation?.relation?.type === "related_to_backlog" && r.conversation.relation.target === backlogId)
      .sort((a, b) => a.ts.localeCompare(b.ts))
      .map((r) => structuredClone(r));
  }
  async latestTs(): Promise<string | null> {
    const all = [...this.rows.values()].filter((r) => this.mine(r)).map((r) => r.slackTs);
    return all.length === 0 ? null : all.sort((a, b) => Number(a) - Number(b)).at(-1)!;
  }
  async prune(doneBefore: Date, runsBefore: Date | null): Promise<{ items: number; runs: number }> {
    let items = 0;
    for (const [id, row] of this.rows) {
      if (this.mine(row) && row.doneAt && new Date(row.doneAt) < doneBefore) {
        this.rows.delete(id);
        items++;
      }
    }
    let runs = 0;
    if (runsBefore) {
      for (let i = this.runs.length - 1; i >= 0; i--) {
        if (new Date(this.runs[i]!.startedAt) < runsBefore) {
          this.runs.splice(i, 1);
          runs++;
        }
      }
    }
    return { items, runs };
  }
  async metricRows(since: Date): Promise<SlackMetricRow[]> {
    return [...this.rows.values()]
      .filter((r) => this.mine(r) && new Date(r.arrivedAt) >= since)
      .map((r) => ({ ts: r.ts, arrivedAt: r.arrivedAt, repliedAt: r.repliedAt, priority: r.triage?.priority ?? null, expectsReply: r.triage?.expectsReply ?? false }));
  }
  async watches(): Promise<SlackWatch[]> {
    return structuredClone(this.watchRows.filter((w) => this.mine(w)));
  }
  async addWatch(input: SlackWatchInput & { label: string; builtin?: boolean }): Promise<SlackWatch> {
    if (this.watchRows.some((w) => this.mine(w) && w.kind === input.kind && w.value === input.value)) throw new Error("duplicate watch");
    const watch: SlackWatch = {
      id: `00000000-0000-0000-0000-${String(this.watchRows.length + this.nextId++).padStart(12, "0")}`,
      ...(this.workspace ? { workspace: this.workspace } : {}),
      kind: input.kind,
      value: input.value,
      label: input.label,
      channels: input.channels,
      enabled: true,
      builtin: input.builtin ?? false,
      priority: input.priority,
      createdAt: "2026-10-28T00:00:00.000Z",
    };
    this.watchRows.push(watch);
    return structuredClone(watch);
  }
  async patchWatch(id: string, patch: SlackWatchPatch): Promise<SlackWatch | null> {
    const at = this.watchRows.findIndex((w) => w.id === id && this.mine(w));
    if (at === -1) return null;
    const next = { ...this.watchRows[at]!, ...(patch.label !== undefined ? { label: patch.label } : {}), ...(patch.channels !== undefined ? { channels: patch.channels } : {}), ...(patch.priority !== undefined ? { priority: patch.priority } : {}), ...(patch.enabled !== undefined ? { enabled: patch.enabled } : {}) };
    this.watchRows[at] = next;
    return structuredClone(next);
  }
  async deleteWatch(id: string): Promise<void> {
    const at = this.watchRows.findIndex((w) => w.id === id && this.mine(w));
    if (at !== -1) this.watchRows.splice(at, 1);
  }
  readonly runs: SlackTriageRun[] = [];
  async recordTriageRun(run: SlackTriageRunInput): Promise<SlackTriageRun> {
    const saved = { id: `run-${this.runs.length + 1}`, ...run };
    this.runs.push(saved);
    return structuredClone(saved);
  }
  async triageRuns(since: Date): Promise<SlackTriageRun[]> {
    return this.runs.filter((r) => new Date(r.startedAt) >= since).sort((a, b) => b.startedAt.localeCompare(a.startedAt)).map((r) => structuredClone(r));
  }
}

/** The per-workspace state in memory; a new inbox over the same one is a restart. */
export class MemorySlackWorkspaces implements SlackWorkspaceStore {
  readonly states = new Map<string, SlackWorkspaceState & { digestDay: string | null }>();
  readonly priors = new Map<string, Record<string, LearnedPrior>>();
  readonly adoptions: Array<{ team: string; everything: boolean }> = [];

  async all(): Promise<SlackWorkspaceState[]> {
    return [...this.states.values()].map((s) => structuredClone(s));
  }
  async get(id: string): Promise<SlackWorkspaceState | null> {
    return structuredClone(this.states.get(id) ?? null);
  }
  async known(identity: SlackIdentity, credential: string, startedTs: string): Promise<SlackWorkspaceState> {
    const held = this.states.get(identity.teamId);
    const next = { startedTs, sinceTs: null, readToTs: null, channels: {}, polledAt: null, digestDay: null, ...held, id: identity.teamId, name: identity.teamName, url: identity.url, userId: identity.userId, userName: identity.userName, credential, removedAt: null };
    this.states.set(identity.teamId, next);
    return structuredClone(next);
  }
  async saveCursors(id: string, cursors: SlackCursors): Promise<void> {
    Object.assign(this.states.get(id)!, structuredClone(cursors));
  }
  async remove(id: string, at: Date): Promise<void> {
    const held = this.states.get(id);
    if (held) held.removedAt ??= at;
  }
  async claimDigest(id: string, day: string): Promise<boolean> {
    const held = this.states.get(id);
    if (!held || held.digestDay === day) return false;
    held.digestDay = day;
    return true;
  }
  async adopt(identity: SlackIdentity, { everything }: { everything: boolean }): Promise<number> {
    this.adoptions.push({ team: identity.teamId, everything });
    return 0;
  }
  async learned(workspace: string): Promise<Record<string, LearnedPrior>> {
    return structuredClone(this.priors.get(workspace) ?? {});
  }
  async learn(workspace: string, key: string, direction: LearnedPrior["direction"], label?: string): Promise<void> {
    const held = this.priors.get(workspace) ?? {};
    const n = held[key]?.direction === direction ? held[key].n + 1 : 1;
    this.priors.set(workspace, { ...held, [key]: { direction, n, ...(label ? { label } : {}) } });
  }
  async importLearned(workspace: string, priors: Record<string, LearnedPrior>): Promise<void> {
    this.priors.set(workspace, { ...structuredClone(priors), ...this.priors.get(workspace) });
  }
  async unlearn(workspace: string, key: string, direction: LearnedPrior["direction"]): Promise<void> {
    const held = this.priors.get(workspace) ?? {};
    const prior = held[key];
    if (prior?.direction !== direction) return;
    if (prior.n > 1) held[key] = { ...prior, n: prior.n - 1 };
    else delete held[key];
  }
}

/** The `slack` settings area in memory, with the rev rule of `PATCH /settings/{area}`. */
export class MemorySlackSettings implements SlackSettingsPort {
  rev = 1;
  enabled = true;
  values: unknown;
  writes = 0;
  private readonly listeners = new Set<() => void>();

  constructor(values: unknown = {}) {
    this.values = values;
  }
  async read() {
    return { rev: this.rev, enabled: this.enabled, values: structuredClone(this.values) };
  }
  async write(values: unknown, rev: number): Promise<boolean> {
    if (rev !== this.rev) return false;
    this.rev++;
    this.writes++;
    this.values = structuredClone(values);
    for (const l of this.listeners) l();
    return true;
  }
  onChange(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }
  /** What a person's PATCH does. */
  async patch(part: object): Promise<void> {
    await this.write(patchSlackSettings(SlackSettings.parse(this.values), part), this.rev);
  }
  async enable(on: boolean): Promise<void> {
    this.enabled = on;
    this.rev++;
    for (const l of this.listeners) l();
  }
}
