// Postgres implementation of the TaskStore port. Pure code motion from pipeline.ts: every
// query here is the same TypeORM call pipeline.ts used to make directly.
import type { EngineId, TaskState } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { In, IsNull, Not } from "typeorm";

import type {
  ClaimOptions,
  TaskChange,
  TaskUsage,
  DecideApprovalInput,
  GlanceRows,
  InsertStageRunInput,
  NewTaskRow,
  RecordEventInput,
  TaskStore,
  TaskTx,
  UpdateStageRunInput,
} from "../../application/task-store.ts";
import { type ApprovalRow, type ArtifactRow, type EventRow, type StageRunRow, type TaskRow, TaskNotFoundError } from "../../domain/task.ts";
import { NO_RETRIES } from "../../domain/transition.ts";
import { ApprovalEntity, ArtifactEntity, EventEntity, StageRunEntity, TaskEntity } from "./schemas.ts";

/** Per task: dollars spent and milliseconds the stage runs took (a running one counts to now). */
const USAGE_SELECT =
  "sum(cost_usd) as usd, sum(extract(epoch from (coalesce(ended_at, now()) - started_at)) * 1000) as ms";
const USAGE_SQL = `select task_id, ${USAGE_SELECT} from stage_runs group by task_id`;
const USAGE_SQL_ONE = `select ${USAGE_SELECT} from stage_runs where task_id = $1`;

export class PgTaskStore implements TaskStore {
  constructor(private readonly db: DataSource) {}

  async createTask(input: NewTaskRow): Promise<TaskRow> {
    return this.db.getRepository(TaskEntity).save(this.newRow(input));
  }

  async createTaskOnce(input: NewTaskRow, key: string, requestHash: string): Promise<{ task: TaskRow; created: boolean }> {
    // The unique index decides between racing calls: the loser inserts nothing and reads the winner's row.
    const inserted = await this.db
      .getRepository(TaskEntity)
      .createQueryBuilder()
      .insert()
      .values({ ...this.newRow(input), idempotencyKey: key, requestHash })
      .orIgnore()
      .returning("id")
      .execute();
    const created = inserted.raw.length > 0;
    const task = await this.db.getRepository(TaskEntity).findOneByOrFail({ idempotencyKey: key });
    return { task, created };
  }

  async taskByKey(key: string): Promise<TaskRow | null> {
    return this.db.getRepository(TaskEntity).findOneBy({ idempotencyKey: key });
  }

  private newRow(input: NewTaskRow): Partial<TaskRow> {
    return {
      title: input.title,
      description: input.description,
      criteria: input.criteria,
      repoPath: input.repoPath,
      source: input.source,
      route: input.route ?? "feature",
      branch: input.branch ?? null,
      worktreePath: input.worktreePath ?? null,
      state: "draft",
      retries: { ...NO_RETRIES },
      resumeTo: null,
      reason: null,
      archiveReason: null,
      jira: input.jira ?? null,
      stages: input.stages ?? {},
      classification: input.classification ?? null,
      record: input.record ?? null,
      evidence: input.evidence ?? null,
      card: input.card ?? null,
      stateSince: new Date(),
    };
  }

  listTasks(): Promise<TaskRow[]> {
    return this.db.getRepository(TaskEntity).find({ order: { createdAt: "ASC" } });
  }

  getTask(id: string): Promise<TaskRow | null> {
    return this.db.getRepository(TaskEntity).findOneBy({ id });
  }

  findTaskBySource(repo: string, number: number, kind: "github" | "github_pr" = "github"): Promise<TaskRow | null> {
    return this.db
      .getRepository(TaskEntity)
      .createQueryBuilder("task")
      .where("task.source->>'repo' = :repo", { repo })
      .andWhere("(task.source->>'number')::int = :number", { number })
      .andWhere("task.source->>'kind' = :kind", { kind })
      .orderBy("task.created_at", "DESC")
      .getOne();
  }

  findOpenTasksBySource(repo: string, number: number, kind: "github" | "github_pr" = "github"): Promise<TaskRow[]> {
    return this.db
      .getRepository(TaskEntity)
      .createQueryBuilder("task")
      .where("task.source->>'repo' = :repo", { repo })
      .andWhere("(task.source->>'number')::int = :number", { number })
      .andWhere("task.source->>'kind' = :kind", { kind })
      .andWhere("task.state not in ('closed', 'archived')")
      .orderBy("task.created_at", "DESC")
      .getMany();
  }

  /** The latest task linked to the issue: by its `jira` column, as an intake import (`source.key`), or as a notch task's `jiraKey`. With `site`, only one
   *  whose link or source is on that site: its own `site`, else its url's host. One that says neither (a notch task's key, a row with no url) matches any
   *  site, so an issue is never taken in twice. */
  findTaskByJiraKey(key: string, site: string | null = null): Promise<TaskRow | null> {
    const on = (column: string): string => `(cast(:site as text) is null or lower(coalesce(nullif(${column}->>'site', ''), split_part(coalesce(${column}->>'url', ''), '/', 3))) in (:site, ''))`;
    return this.db
      .getRepository(TaskEntity)
      .createQueryBuilder("task")
      .where(
        `(task.jira->>'key' = :key and ${on("task.jira")}) or (task.source->>'kind' = 'jira' and task.source->>'key' = :key and ${on("task.source")}) or (task.source->>'kind' = 'notch' and task.source->>'jiraKey' = :key)`,
        { key, site },
      )
      .orderBy("task.created_at", "DESC")
      .getOne();
  }

  async updateTask(id: string, patch: Partial<TaskRow>): Promise<void> {
    await this.db.getRepository(TaskEntity).update({ id }, patch);
  }

  async deleteTask(id: string): Promise<number> {
    await this.db.getRepository(TaskEntity).delete({ id });
    const [row] = (await this.db.query("select seq from task_tombstones where id = $1", [id])) as { seq: string }[];
    return Number(row?.seq ?? 0);
  }

  async changesSince(since: number, sourceKind: string | null = null): Promise<TaskChange[]> {
    // One snapshot for both reads: a delete committed between them would otherwise jump the cursor past a change the first read missed.
    const { tasks, tombstones } = await this.db.transaction("REPEATABLE READ", async (manager) => {
      const query = manager.getRepository(TaskEntity).createQueryBuilder("task").where("task.seq > :since", { since }).orderBy("task.seq", "ASC");
      if (sourceKind) query.andWhere("task.source->>'kind' = :kind", { kind: sourceKind });
      const tasks = await query.getMany();
      const kind = sourceKind ? "and source->>'kind' = $2" : "";
      const tombstones = (await manager.query(`select id, seq from task_tombstones where seq > $1 ${kind} order by seq`, sourceKind ? [since, sourceKind] : [since])) as { id: string; seq: string }[];
      return { tasks, tombstones };
    });
    const changes: TaskChange[] = [
      ...tasks.map((task) => ({ seq: Number(task.seq), task })),
      ...tombstones.map((t) => ({ seq: Number(t.seq), deleted: t.id })),
    ];
    return changes.sort((a, b) => a.seq - b.seq);
  }

  async lastSeq(): Promise<number> {
    const [row] = (await this.db.query("select greatest((select max(seq) from tasks), (select max(seq) from task_tombstones)) as seq")) as { seq: string | null }[];
    return Number(row?.seq ?? 0);
  }

  findStuckTasks(running: ReadonlySet<TaskState>): Promise<TaskRow[]> {
    return this.db
      .getRepository(TaskEntity)
      .find({ where: { state: In([...running]) }, order: { updatedAt: "ASC" } });
  }

  findStackedOn(id: string): Promise<TaskRow[]> {
    return this.db
      .getRepository(TaskEntity)
      .createQueryBuilder("task")
      .where("task.card->'base'->>'card' = :id", { id })
      .andWhere("task.state not in ('closed', 'archived')")
      .orderBy("task.createdAt", "ASC")
      .getMany();
  }

  async markRunningStageRunsAborted(except: readonly string[] = []): Promise<void> {
    await this.db
      .getRepository(StageRunEntity)
      .update(
        except.length > 0 ? { status: "running", id: Not(In([...except])) } : { status: "running" },
        { status: "aborted", endedAt: () => "clock_timestamp()" },
      );
  }

  async markStageRunStarted(id: string, facts: { containerId: string; inputCommit: string | null; engine?: EngineId | null }): Promise<void> {
    const runs = this.db.getRepository(StageRunEntity);
    await runs.update({ id }, facts);
    // The first container's commit stays as the run's base, whatever a later container of the run started from.
    if (facts.inputCommit) await runs.update({ id, baseCommit: IsNull() }, { baseCommit: facts.inputCommit });
  }

  async claimNextQueuedTask(options: ClaimOptions): Promise<TaskRow | null> {
    // Candidates oldest first by the time they joined the queue (a ticket edited while it
    // waits keeps its place), then the repo with the fewest running tasks goes first and a
    // repo at its cap waits; pick unlocked, then re-check under a row lock so two slots
    // freeing at once cannot both claim the same task.
    const repo = this.db.getRepository(TaskEntity);
    const queued = await repo.find({
      where: { queued: true },
      order: { queuedAt: { direction: "ASC", nulls: "LAST" }, updatedAt: "ASC" },
    });
    if (queued.length === 0) return null;
    const active = await repo.find({ where: { queued: false, state: In([...options.running]) } });
    const runningBy = new Map<string | null, number>();
    const runningStage = new Map<string, number>();
    for (const task of active) {
      runningBy.set(task.repoPath, (runningBy.get(task.repoPath) ?? 0) + 1);
      runningStage.set(task.state, (runningStage.get(task.state) ?? 0) + 1);
    }
    const load = (task: TaskRow) => runningBy.get(task.repoPath) ?? 0;
    const repoCap = (task: TaskRow) => (task.repoPath ? options.repoCaps?.get(task.repoPath) : undefined) ?? options.maxPerRepo;
    const stageCap = (task: TaskRow) => options.maxPerStage?.[task.state] ?? null;
    const candidate = queued
      .filter((task) => repoCap(task) === null || load(task) < repoCap(task)!)
      .filter((task) => stageCap(task) === null || (runningStage.get(task.state) ?? 0) < stageCap(task)!)
      .filter((task) => task.repoPath === null || !options.excludeRepos?.has(task.repoPath))
      .filter((task) => !options.excludeTasks?.has(task.id))
      .sort((a, b) => load(a) - load(b))[0];
    if (!candidate) return null;
    return this.db.transaction(async (tx) => {
      const locked = await tx
        .getRepository(TaskEntity)
        .createQueryBuilder("task")
        .where("task.id = :id", { id: candidate.id })
        .andWhere("task.queued = :queued", { queued: true })
        .setLock("pessimistic_write")
        .getOne();
      if (!locked) return null;
      await tx.update(TaskEntity, { id: locked.id }, { queued: false });
      return locked;
    });
  }

  async withTaskLock<T>(id: string, fn: (task: TaskRow, tx: TaskTx) => Promise<T>): Promise<T> {
    return this.db.transaction(async (manager) => {
      const task = await manager.findOne(TaskEntity, { where: { id }, lock: { mode: "pessimistic_write" } });
      if (!task) throw new TaskNotFoundError(id);

      const tx: TaskTx = {
        async updateTask(id, patch) {
          await manager.update(TaskEntity, { id }, patch);
        },
        findOpenApproval(taskId) {
          return manager.findOneBy(ApprovalEntity, { taskId, decision: IsNull() });
        },
        async decideApproval(open: ApprovalRow, decision: DecideApprovalInput) {
          await manager.save(ApprovalEntity, { ...open, ...decision, decidedAt: new Date() });
        },
        async updateApprovalRequested(open: ApprovalRow, requested: Record<string, unknown>) {
          await manager.save(ApprovalEntity, { ...open, requested });
        },
        async insertApproval(input) {
          await manager.save(ApprovalEntity, manager.create(ApprovalEntity, input));
        },
        recordEvent(input: RecordEventInput) {
          return manager.save(EventEntity, manager.create(EventEntity, input));
        },
        listStageRuns(taskId) {
          return manager.find(StageRunEntity, { where: { taskId }, order: { startedAt: "ASC" } });
        },
        listApprovals(taskId) {
          return manager.find(ApprovalEntity, { where: { taskId }, order: { createdAt: "ASC" } });
        },
      };
      return fn(task, tx);
    });
  }

  async runningStageStarts(): Promise<Map<string, Date>> {
    const rows = (await this.db.query("select task_id, max(started_at) as started_at from stage_runs where status = 'running' group by task_id")) as { task_id: string; started_at: Date | string }[];
    return new Map(rows.map((r) => [r.task_id, new Date(r.started_at)]));
  }

  async glanceRows(ids: readonly string[]): Promise<GlanceRows> {
    if (ids.length === 0) return { runs: [], gates: [] };
    const [runs, gates] = await Promise.all([
      this.db.query(
        `select distinct on (r.task_id) r.task_id as "taskId", r.stage, r.engine, r.outcome, r.status, r.ended_at as "endedAt",
           (select e.payload from events e where e.task_id = r.task_id and e.stage_run_id = r.id and e.kind = 'stage.finished' order by e.id desc limit 1) as finished
         from stage_runs r where r.task_id = any($1::uuid[]) and r.ended_at is not null
         order by r.task_id, r.ended_at desc, r.started_at desc`,
        [ids],
      ) as Promise<GlanceRows["runs"]>,
      this.db.query(
        `select distinct on (task_id) id, task_id as "taskId", kind, requested from approvals
         where task_id = any($1::uuid[]) and decision is null order by task_id, created_at desc`,
        [ids],
      ) as Promise<GlanceRows["gates"]>,
    ]);
    return { runs: runs.map((run) => ({ ...run, endedAt: new Date(run.endedAt) })), gates };
  }

  listStageRuns(taskId: string): Promise<StageRunRow[]> {
    return this.db.getRepository(StageRunEntity).find({ where: { taskId }, order: { startedAt: "ASC" } });
  }

  async taskSpendUsd(taskId: string): Promise<number> {
    const [row] = (await this.db.query("select coalesce(sum(cost_usd), 0) as usd from stage_runs where task_id = $1", [taskId])) as { usd: string }[];
    return Number(row?.usd ?? 0);
  }

  async usageByTask(): Promise<Map<string, TaskUsage>> {
    const rows = (await this.db.query(USAGE_SQL)) as { task_id: string; usd: string | null; ms: string | null }[];
    return new Map(rows.map((r) => [r.task_id, { spentUsd: Number(r.usd ?? 0), workedMs: Math.round(Number(r.ms ?? 0)) }]));
  }

  async taskUsage(taskId: string): Promise<TaskUsage> {
    const [row] = (await this.db.query(`${USAGE_SQL_ONE}`, [taskId])) as { usd: string | null; ms: string | null }[];
    return { spentUsd: Number(row?.usd ?? 0), workedMs: Math.round(Number(row?.ms ?? 0)) };
  }

  /** Every run's cost since then: the stage runs and the `POST /runs` calls (pack_runs). */
  async spendSinceUsd(since: Date): Promise<number> {
    const [row] = (await this.db.query(
      `select (select coalesce(sum(cost_usd), 0) from stage_runs where started_at >= $1)
            + (select coalesce(sum(cost_usd), 0) from pack_runs where started_at >= $1) as usd`,
      [since],
    )) as { usd: string }[];
    return Number(row?.usd ?? 0);
  }

  async engineSpendSinceUsd(since: Date, repo?: string): Promise<Map<string, number>> {
    const rows = (await this.db.query(
      repo === undefined
        ? `select engine, coalesce(sum(cost_usd), 0) as usd from (
             select engine, cost_usd from stage_runs where started_at >= $1
             union all select engine, cost_usd from pack_runs where started_at >= $1
             union all select engine, cost_usd from slack_triage_runs where started_at >= $1
           ) runs where engine is not null group by engine`
        : `select r.engine, coalesce(sum(r.cost_usd), 0) as usd from stage_runs r join tasks t on t.id = r.task_id
            where t.repo_path = $2 and r.started_at >= $1 and r.engine is not null group by r.engine`,
      repo === undefined ? [since] : [since, repo],
    )) as { engine: string; usd: string }[];
    return new Map(rows.map((row) => [row.engine, Number(row.usd)]));
  }

  async repoSpendSinceUsd(repoPath: string, since: Date): Promise<number> {
    const [row] = (await this.db.query(
      `select coalesce(sum(r.cost_usd), 0) as usd from stage_runs r join tasks t on t.id = r.task_id
        where t.repo_path = $1 and r.started_at >= $2`,
      [repoPath, since],
    )) as { usd: string }[];
    return Number(row?.usd ?? 0);
  }

  countStageRunAttempts(taskId: string, stage: TaskState): Promise<number> {
    return this.db.getRepository(StageRunEntity).countBy({ taskId, stage });
  }

  async insertStageRun(input: InsertStageRunInput): Promise<string> {
    const inserted = await this.db.getRepository(StageRunEntity).insert({
      ...input,
      status: "running",
      startedAt: () => "clock_timestamp()",
    });
    return String(inserted.identifiers[0]?.id);
  }

  async updateStageRun(id: string, patch: UpdateStageRunInput): Promise<void> {
    const { ended, ...rest } = patch;
    await this.db
      .getRepository(StageRunEntity)
      .update({ id }, { ...rest, ...(ended ? { endedAt: () => "clock_timestamp()" } : {}) });
  }

  listApprovals(taskId: string): Promise<ApprovalRow[]> {
    return this.db.getRepository(ApprovalEntity).find({ where: { taskId }, order: { createdAt: "ASC" } });
  }

  listArtifacts(taskId: string): Promise<ArtifactRow[]> {
    return this.db.getRepository(ArtifactEntity).find({ where: { taskId }, order: { createdAt: "ASC" } });
  }

  async insertArtifact(input: Omit<ArtifactRow, "id" | "createdAt">): Promise<void> {
    await this.db.getRepository(ArtifactEntity).insert(input);
  }

  listEvents(taskId: string): Promise<EventRow[]> {
    return this.db.getRepository(EventEntity).find({ where: { taskId }, order: { id: "ASC" } });
  }

  findFinishedEvents(taskId: string): Promise<EventRow[]> {
    return this.db
      .getRepository(EventEntity)
      .find({ where: { taskId, kind: "stage.finished" }, order: { id: "DESC" } });
  }

  recordEvent(input: RecordEventInput): Promise<EventRow> {
    return this.db.manager.save(EventEntity, this.db.manager.create(EventEntity, input));
  }
}
