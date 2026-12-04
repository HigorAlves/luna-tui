// The planner's one clock (RFC 0015): when the day turns in the client's time zone, what was left open rolls onto it and the recurrences' copies are made.
// Each pass looks at what is there, so a pass that is missed, run twice or cut off by a restart ends where one pass does.
import { type PlanFieldsInput, type PlannerSettings, RecurrenceRule } from "@hardness/contracts";

import { type Recurrence, addDays, dueOccurrences, msToNextDay, occurrenceId, RECUR_AHEAD_DAYS, rollover, todayIn } from "@hardness/domain/tickets";
import { type PlannerNews, silent, updated } from "./entity-messages.ts";
import type { Pipeline } from "@application/pipeline/pipeline.ts";
import type { PlannerRow, PlannerStore } from "./planner-store.ts";

export interface PlannerClockOptions {
  /** `settings/planner.enabled`; absent, on. Off, nothing is rolled or made, whoever asks for a pass: the client does it. */
  enabled?: () => boolean;
  store: PlannerStore;
  pipeline: Pick<Pipeline, "createTaskOnce">;
  settings(): Promise<PlannerSettings>;
  news?: PlannerNews;
  now?: () => Date;
  /** The longest wait between two passes: a Mac that slept through midnight, or a time zone that changed, is seen this late. */
  everyMs?: number;
  warn?: (message: string) => void;
}

interface Due extends Recurrence {
  atMinute: number | null;
  templateId: string;
}

const recurrenceOf = (row: PlannerRow): Due | null => {
  const rule = RecurrenceRule.safeParse(row.value.rule);
  if (!rule.success) return null;
  return { id: row.id, rule: rule.data, startDay: String(row.value.startDay), stoppedAfter: (row.value.stoppedAfter as string | null) ?? null, atMinute: (row.value.atMinute as number | null) ?? null, templateId: String(row.value.templateId) };
};

export class PlannerClock {
  private timer: NodeJS.Timeout | undefined;
  private stopped = true;
  private running: Promise<void> | null = null;
  private again = false;
  private readonly news: PlannerNews;
  private readonly now: () => Date;
  private readonly warn: (message: string) => void;

  constructor(private readonly options: PlannerClockOptions) {
    this.news = options.news ?? silent();
    this.now = options.now ?? (() => new Date());
    this.warn = options.warn ?? ((message) => console.warn(message));
  }

  start(): void {
    if (!this.stopped) return;
    this.stopped = false;
    void this.wake();
  }

  stop(): void {
    this.stopped = true;
    clearTimeout(this.timer);
  }

  /** Resolves once no pass is under way. */
  async settled(): Promise<void> {
    await this.running;
  }

  private async wake(): Promise<void> {
    await this.pass();
    if (this.stopped) return;
    const { timeZone } = await this.options.settings().catch(() => ({ timeZone: "UTC" }));
    // A moment past the turn, so a timer that fires early never looks at the day before.
    const wait = Math.min(msToNextDay(timeZone, this.now()) + 1000, this.options.everyMs ?? 15 * 60_000);
    this.timer = setTimeout(() => void this.wake(), Math.max(1000, wait));
    this.timer.unref();
  }

  /** One pass; a call while one runs asks it to go round once more. Never throws. */
  pass(): Promise<void> {
    if (this.running) {
      this.again = true;
      return this.running;
    }
    this.running = (async () => {
      try {
        do {
          this.again = false;
          await this.turn().catch((error: unknown) => this.warn(`planner clock: ${error instanceof Error ? error.message : String(error)}`));
        } while (this.again);
      } finally {
        this.running = null;
      }
    })();
    return this.running;
  }

  private async turn(): Promise<void> {
    if (this.options.enabled?.() === false) return;
    const settings = await this.options.settings();
    const today = todayIn(settings.timeZone, this.now());
    for (const id of await this.options.store.roll(rollover(await this.options.store.planned(), today, settings))) await this.news.task(id);
    await this.recur(today);
  }

  private async recur(today: string): Promise<void> {
    const { store } = this.options;
    const recurrences = (await store.list("recurrence")).rows.flatMap((row) => recurrenceOf(row) ?? []);
    if (recurrences.length === 0) return;
    const days = Array.from({ length: RECUR_AHEAD_DAYS + 1 }, (_, ahead) => addDays(today, ahead));
    const taken = await store.takenIds(recurrences.flatMap((r) => days.map((day) => occurrenceId(r.id, day))));
    // The ticket a recurrence was made from is that day's copy already.
    for (const ticket of await store.planned()) if (ticket.recurrenceId && ticket.day) taken.add(occurrenceId(ticket.recurrenceId, ticket.day));
    for (const due of dueOccurrences(recurrences, today, taken)) {
      await this.make(due.recurrence, due.day, due.id).catch((error: unknown) => this.warn(`recurrence ${due.recurrence.id} on ${due.day}: ${error instanceof Error ? error.message : String(error)}`));
    }
  }

  private async make(recurrence: Due, day: string, id: string): Promise<void> {
    const { store, pipeline } = this.options;
    const template = await store.get("template", recurrence.templateId);
    if (!template) throw new Error(`its template ${recurrence.templateId} is gone`);
    const { title, brief, subtasks, labels, projectId, estimateMinutes, manualPriority } = template.value as { title: string; brief: string; subtasks: string[]; labels: string[]; projectId: string | null; estimateMinutes: number | null; manualPriority: PlanFieldsInput["manualPriority"] };
    const project = projectId ? await store.get("project", projectId) : null;
    const plan: PlanFieldsInput = { projectId: project && project.value.archived !== true ? projectId : null, labels, estimateMinutes, manualPriority, day, startMinute: recurrence.atMinute, recurrenceId: recurrence.id };
    const { task, created } = await pipeline.createTaskOnce({ id, title, description: brief, source: { kind: "luna", by: "person" }, ...(project?.value.repo ? { repo: String(project.value.repo) } : {}), ...plan }, `recurrence:${recurrence.id}:${day}`);
    if (!created) return;
    if (subtasks.length > 0) for (const row of await store.addSubtasks(task.id, subtasks.map((text, i) => ({ id: occurrenceId(id, `subtask-${i}`), text })))) this.news.send(updated(row));
    await this.news.task(task.id);
  }
}
