// The budgets a person sees and sets (RFC 0015). What a budget does to a run is the pipeline's; where the limits are kept is the store's.
import { type Budget, type BudgetScope, isTerminal } from "@hardness/contracts";

import { type BudgetStore, type StoredBudget, TODAY } from "./budget-store.ts";
import { type PlannerNews, silent, updated } from "./entity-messages.ts";
import type { Pipeline } from "@application/pipeline/pipeline.ts";
import type { PlannerStore } from "./planner-store.ts";
import { Refusal, notFound } from "./refusal.ts";

export interface BudgetsOptions {
  store: BudgetStore;
  pipeline: Pick<Pipeline, "list" | "usageByTask" | "budgetOf" | "spentTodayUsd" | "dayLimitUsd" | "projectSpentUsd" | "repoBudget" | "budgetsChanged">;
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

  /** The day's and each project's, and two views: each open ticket's with a ceiling in force or an exemption, and each repository's that has one. */
  async list(): Promise<Budget[]> {
    const { store, planner, pipeline } = this.options;
    const stored = await store.list();
    const projects = (await planner.list("project")).rows.filter((row) => row.value.archived !== true || stored.some((b) => b.scope === "project" && b.id === row.id));
    const usage = await pipeline.usageByTask();
    const tickets = (await pipeline.list())
      .filter((row) => !isTerminal(row.state))
      .flatMap((row): Budget[] => {
        const { ceilingUsd: limitUsd, exempt, grantedUsd } = pipeline.budgetOf(row);
        if (limitUsd === null && !exempt) return [];
        return [{ scope: "ticket", id: row.id, limitUsd, spentUsd: usage.get(row.id)?.spentUsd ?? 0, window: WINDOW.ticket, exempt, grantedUsd, rev: null }];
      });
    const repos: Budget[] = [];
    for (const { path, repo } of (await this.options.repos?.()) ?? []) {
      const budget = await pipeline.repoBudget(path);
      if (budget) repos.push({ scope: "repo", id: repo, ...budget, window: WINDOW.repo, rev: null });
    }
    return [await this.read("day", TODAY), ...(await Promise.all(projects.map((p) => this.read("project", p.id)))), ...tickets, ...repos];
  }

  /** One budget as it is now. */
  async read(scope: StoredBudget["scope"], id: string): Promise<Budget> {
    const { store, pipeline } = this.options;
    const rev = (await store.get(scope, id))?.rev ?? 0;
    const base = { scope, id, window: WINDOW[scope], rev };
    if (scope === "day") return { ...base, limitUsd: await pipeline.dayLimitUsd(), spentUsd: await pipeline.spentTodayUsd() };
    return { ...base, limitUsd: (await store.get("project", id))?.limitUsd ?? null, spentUsd: await pipeline.projectSpentUsd(id) };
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

  /** Above what was spent; what waited for it goes on. */
  async raise(scope: BudgetScope, id: string, limitUsd: number): Promise<Budget> {
    const own = await this.writable(scope, id);
    const { spentUsd } = await this.read(own, id);
    if (limitUsd <= spentUsd) throw new Refusal(409, "limit_too_low", `$${spentUsd.toFixed(2)} is spent: raise it above that`);
    await this.options.store.set(own, id, limitUsd, null);
    await this.changed(own, id);
    return this.read(own, id);
  }

  private async writable(scope: BudgetScope, id: string): Promise<StoredBudget["scope"]> {
    if (scope === "ticket") throw new Refusal(400, "invalid_request", "a ticket's ceiling is set by POST /tasks/{id}/budget, and an approve at its gate grants one more");
    if (scope === "repo") throw new Refusal(400, "invalid_request", "a repository's budget is in its luna.yaml");
    if (scope === "day" && id !== TODAY) throw notFound(`day budget ${id}`);
    if (scope === "project" && !(await this.options.planner.get("project", id))) throw notFound(`project ${id}`);
    return scope;
  }

  /** The pipeline looks at what waited, and the stream hears of it. */
  private async changed(scope: StoredBudget["scope"], id: string): Promise<void> {
    this.news.send({ type: "budgets.changed", scope, id });
    if (scope === "project") {
      const row = await this.options.planner.get("project", id);
      if (row) this.news.send(updated(row));
    }
    await this.options.pipeline.budgetsChanged();
  }
}
