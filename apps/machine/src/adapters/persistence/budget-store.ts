// Postgres implementation of the budgets. A project's ceiling is also on the project itself (`budgetUsd`), in the same transaction, so the stream carries it.
import type { DataSource } from "typeorm";

import type { BudgetStore, StoredBudget } from "../../application/budget-store.ts";
import { type ChangeLog, type Tx, noChangeLog } from "../../application/changes.ts";
import { Refusal, notFound } from "../../application/refusal.ts";

interface Raw {
  scope: StoredBudget["scope"];
  id: string;
  limit_usd: string | null;
  rev: number;
}

const rowOf = (r: Raw): StoredBudget => ({ scope: r.scope, id: r.id, limitUsd: r.limit_usd === null ? null : Number(r.limit_usd), rev: r.rev });

/** Writes a ceiling in an open transaction, whatever its `rev`. */
export async function setBudgetIn(tx: Tx, scope: string, id: string, limitUsd: number | null): Promise<void> {
  await tx.query("insert into budgets (scope, id, limit_usd) values ($1, $2, $3) on conflict (scope, id) do update set limit_usd = excluded.limit_usd, rev = budgets.rev + 1, updated_at = now()", [scope, id, limitUsd]);
}

export class PgBudgetStore implements BudgetStore {
  constructor(
    private readonly db: DataSource,
    private readonly changes: ChangeLog = noChangeLog(),
  ) {}

  async get(scope: StoredBudget["scope"], id: string): Promise<StoredBudget | null> {
    const [row] = (await this.db.query("select scope, id, limit_usd, rev from budgets where scope = $1 and id = $2", [scope, id])) as Raw[];
    return row ? rowOf(row) : null;
  }

  async list(): Promise<StoredBudget[]> {
    return ((await this.db.query("select scope, id, limit_usd, rev from budgets order by scope, id")) as Raw[]).map(rowOf);
  }

  set(scope: StoredBudget["scope"], id: string, limitUsd: number | null, rev: number | null): Promise<StoredBudget> {
    return this.db.transaction(async (tx) => {
      let projectSeq: string | null = null;
      // The project first (the lock order), then the one advisory lock two first writes of a budget share.
      if (scope === "project") {
        const [project] = (await tx.query("select seq from planner_items where entity = 'project' and id = $1 and deleted_at is null for update", [id])) as Array<{ seq: string }>;
        if (!project) throw notFound(`project ${id}`);
        projectSeq = project.seq;
      }
      await tx.query("select pg_advisory_xact_lock(hashtext($1))", [`budget:${scope}:${id}`]);
      const [before] = (await tx.query("select scope, id, limit_usd, rev from budgets where scope = $1 and id = $2 for update", [scope, id])) as Raw[];
      if (rev !== null && rev !== (before?.rev ?? 0)) throw new Refusal(409, "stale_rev", `the ${scope} budget changed after ${rev}`);
      await setBudgetIn(tx, scope, id, limitUsd);
      if (scope === "project") {
        const [[item]] = (await tx.query("update planner_items set value = value || jsonb_build_object('budgetUsd', $2::float8) where entity = 'project' and id = $1 returning seq", [id, limitUsd])) as [Array<{ seq: string }>, number];
        if (item!.seq !== projectSeq) await this.changes.record(tx, { entity: "project", id, op: "updated", seq: Number(item!.seq) });
      }
      const [after] = (await tx.query("select scope, id, limit_usd, rev from budgets where scope = $1 and id = $2", [scope, id])) as Raw[];
      return rowOf(after!);
    });
  }

  async projectOf(taskId: string): Promise<string | null> {
    return (await this.projectsOf([taskId])).get(taskId) ?? null;
  }

  async projectsOf(taskIds: readonly string[]): Promise<Map<string, string>> {
    if (taskIds.length === 0) return new Map();
    const found = (await this.db.query("select task_id, project_id from task_plan where task_id = any($1::uuid[]) and project_id is not null", [taskIds])) as Array<{ task_id: string; project_id: string }>;
    return new Map(found.map((r) => [r.task_id, r.project_id]));
  }

  async projectSpendSinceUsd(projectId: string, since: Date): Promise<number> {
    const [row] = (await this.db.query("select coalesce(sum(r.cost_usd), 0) as usd from stage_runs r join task_plan p on p.task_id = r.task_id where p.project_id = $1 and r.started_at >= $2", [projectId, since])) as Array<{ usd: string }>;
    return Number(row?.usd ?? 0);
  }
}
