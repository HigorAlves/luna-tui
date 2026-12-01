// The budgets a person sees and sets (RFC 0014). What a budget does to a run is the pipeline's; where the limits are kept is the store's.
import type { Budget, BudgetScope } from "@hardness/contracts";

import type { TaskRow } from "../domain/task.ts";
import { type BudgetStore, type StoredBudget, TODAY } from "./budget-store.ts";
import { type PlannerNews, silent, updated } from "./entity-messages.ts";
import type { Pipeline } from "./pipeline.ts";
import type { PlannerStore } from "./planner-store.ts";
import { Refusal, notFound } from "./refusal.ts";

export interface BudgetsOptions {
  store: BudgetStore;
  pipeline: Pick<Pipeline, "get" | "taskUsage" | "spentTodayUsd" | "dayLimitUsd" | "taskLimitUsd" | "projectSpentUsd" | "repoBudget" | "raiseTicketBudget" | "budgetsChanged">;
  planner: Pick<PlannerStore, "get" | "list">;
  /** The repositories with an address, for what their luna.yaml says. */
  repos?: () => Promise<Array<{ path: string; repo: string }>>;
  news?: PlannerNews;
}

const WINDOW = { ticket: "total", project: "month", day: "day", repo: "month" } as const;

export class Budgets {
  private readonly news: PlannerNews;

  constructor(private readonly options: BudgetsOptions) {
    this.news = options.news ?? silent();
  }

  /** The day's, each project's, each ticket's that has its own, and each repository's that has one. */
  async list(): Promise<Budget[]> {
    const { store, planner, pipeline } = this.options;
    const stored = await store.list();
    const projects = (await planner.list("project")).rows.filter((row) => row.value.archived !== true || stored.some((b) => b.scope === "project" && b.id === row.id));
    const tickets = stored.filter((b) => b.scope === "ticket" && b.limitUsd !== null);
    const repos: Budget[] = [];
    for (const { path, repo } of (await this.options.repos?.()) ?? []) {
      const budget = await pipeline.repoBudget(path);
      if (budget) repos.push({ scope: "repo", id: repo, ...budget, window: WINDOW.repo, rev: 0 });
    }
    return [await this.read("day", TODAY), ...(await Promise.all(projects.map((p) => this.read("project", p.id)))), ...(await Promise.all(tickets.map((t) => this.read("ticket", t.id)))), ...repos];
  }

  /** One budget as it is now. */
  async read(scope: StoredBudget["scope"], id: string): Promise<Budget> {
    const { store, pipeline } = this.options;
    const rev = (await store.get(scope, id))?.rev ?? 0;
    const base = { scope, id, window: WINDOW[scope], rev };
    if (scope === "day") return { ...base, limitUsd: await pipeline.dayLimitUsd(), spentUsd: await pipeline.spentTodayUsd() };
    if (scope === "project") return { ...base, limitUsd: (await store.get("project", id))?.limitUsd ?? null, spentUsd: await pipeline.projectSpentUsd(id) };
    return { ...base, limitUsd: await pipeline.taskLimitUsd(id), spentUsd: (await pipeline.taskUsage(id)).spentUsd };
  }

  async set(scope: BudgetScope, id: string, limitUsd: number | null, rev: number): Promise<Budget> {
    const own = await this.writable(scope, id);
    await this.options.store.set(own, id, limitUsd, rev).catch(async (error: unknown) => {
      if (error instanceof Refusal && error.code === "stale_rev") throw new Refusal(409, "stale_rev", error.message, { current: await this.read(own, id) });
      throw error;
    });
    await this.changed(own, id);
    return this.read(own, id);
  }

  /** Above what was spent; a ticket's raise is also the approval of the gate its spent budget opened. */
  async raise(scope: BudgetScope, id: string, limitUsd: number, gate: string | undefined): Promise<{ budget: Budget; task: TaskRow | null }> {
    const own = await this.writable(scope, id);
    if (own === "ticket") {
      const task = await this.options.pipeline.raiseTicketBudget(id, limitUsd, gate);
      await this.changed(own, id);
      return { budget: await this.read(own, id), task };
    }
    const { spentUsd } = await this.read(own, id);
    if (limitUsd <= spentUsd) throw new Refusal(409, "limit_too_low", `$${spentUsd.toFixed(2)} is spent: raise it above that`);
    await this.options.store.set(own, id, limitUsd, null);
    await this.changed(own, id);
    return { budget: await this.read(own, id), task: null };
  }

  private async writable(scope: BudgetScope, id: string): Promise<StoredBudget["scope"]> {
    if (scope === "repo") throw new Refusal(400, "invalid_request", "a repository's budget is in its luna.yaml");
    if (scope === "day" && id !== TODAY) throw notFound(`day budget ${id}`);
    if (scope === "project" && !(await this.options.planner.get("project", id))) throw notFound(`project ${id}`);
    if (scope === "ticket") await this.options.pipeline.get(id);
    return scope;
  }

  /** The pipeline looks at what waited, and the stream hears of it. */
  private async changed(scope: StoredBudget["scope"], id: string): Promise<void> {
    this.news.send({ type: "budgets.changed", scope, id });
    if (scope === "ticket") await this.news.task(id);
    if (scope === "project") {
      const row = await this.options.planner.get("project", id);
      if (row) this.news.send(updated(row));
    }
    await this.options.pipeline.budgetsChanged();
  }
}
