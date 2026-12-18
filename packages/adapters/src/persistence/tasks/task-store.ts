// Postgres implementation of the TaskStore port. Pure code motion from pipeline.ts: every
// query here is the same TypeORM call pipeline.ts used to make directly.
import type { EngineId, PlanFields, TaskRefs, TaskState } from "@hardness/contracts";
import type { DataSource, EntityManager } from "typeorm";
import { In, IsNull, Not } from "typeorm";

import { randomUUID } from "node:crypto";

import { type ChangeLog, type Tx, noChangeLog } from "@hardness/application/tasks";
import { Refusal, idTaken } from "@hardness/application/tickets";
import type { BatchRow, ClaimOptions, StreamChange, TaskUsage, DecideApprovalInput, CardRows, GlanceRows, InsertStageRunInput, NewTaskRow, RecordEventInput, TaskStore, TaskTx, UpdateStageRunInput } from "@hardness/application/tasks";
import { type ApprovalRow, type ArtifactRow, type EventRow, type StageRunRow, type TaskRow, TaskNotFoundError } from "@hardness/domain/tasks";
import { CARD_FACT_KINDS, NO_RETRIES } from "@hardness/domain/tasks";
import { entityChangesSince, streamPosition } from "./stream-store.ts";
import { ApprovalEntity, ArtifactEntity, EventEntity, StageRunEntity, TaskEntity } from "../schemas.ts";
import { deleteChildren } from "../tickets/planner-store.ts";
import { lockCounter, lockNamed, nextNumber, planOfRow, type PlanRowSql, writePlan } from "./task-plan.ts";

/** Per task: dollars spent and milliseconds the stage runs took (a running one counts to now). */
const USAGE_SELECT =
  "sum(cost_usd) as usd, sum(extract(epoch from (coalesce(ended_at, now()) - started_at)) * 1000) as ms";
const USAGE_SQL = `select task_id, ${USAGE_SELECT} from stage_runs group by task_id`;
const USAGE_SQL_ONE = `select ${USAGE_SELECT} from stage_runs where task_id = $1`;

/** A unique index refused the row: which one. */
const violated = (error: unknown): string | null => {
  const driver = error as { code?: unknown; constraint?: unknown } | null;
  return driver?.code === "23505" && typeof driver.constraint === "string" ? driver.constraint : null;
};
const KEY_INDEX = "IDX_tasks_idempotency_key";

export class PgTaskStore implements TaskStore {
  private readonly changes: ChangeLog;

  constructor(
    private readonly db: DataSource,
    options: { changes?: ChangeLog } = {},
  ) {
    this.changes = options.changes ?? noChangeLog();
  }

  async createTask(input: NewTaskRow): Promise<TaskRow> {
    return this.db.transaction((tx) => this.insertIn(tx, input));
  }

  async createTaskOnce(input: NewTaskRow, key: string, requestHash: string): Promise<{ task: TaskRow; created: boolean }> {
    const byKey = (tx: EntityManager) => tx.getRepository(TaskEntity).findOneBy({ idempotencyKey: key });
    try {
      return await this.db.transaction(async (tx) => {
        // The key is looked at before the id: a retry of the order that made the task answers it.
        const made = await byKey(tx);
        return made ? { task: made, created: false } : { task: await this.insertIn(tx, input, { key, requestHash }), created: true };
      });
    } catch (error) {
      // The unique index decides between racing calls: the loser keeps nothing (its project number included) and reads the winner's row.
      const winner = violated(error) === KEY_INDEX || (error instanceof Refusal && error.code === "id_taken") ? await byKey(this.db.manager) : null;
      if (winner) return { task: winner, created: false };
      throw error;
    }
  }

  async createBatch(rows: readonly BatchRow[]): Promise<Array<{ task: TaskRow; created: boolean }>> {
    for (let attempt = 1; ; attempt++) {
      try {
        return await this.db.transaction((tx) => this.batchIn(tx, rows));
      } catch (error) {
        // The same batch at the same time made a row of this one first: read again, its tickets are answered.
        if (violated(error) !== KEY_INDEX || attempt >= 3) throw error;
      }
    }
  }

  private async batchIn(tx: EntityManager, rows: readonly BatchRow[]): Promise<Array<{ task: TaskRow; created: boolean }>> {
    const repo = tx.getRepository(TaskEntity);
    const found = new Map((await repo.findBy({ idempotencyKey: In(rows.map((r) => r.key)) })).map((t) => [t.idempotencyKey!, t]));
    for (const row of rows) {
      const made = found.get(row.key);
      if (made && made.requestHash !== row.hash) throw new Refusal(409, "idempotency_conflict", `${row.ref}: its idempotencyKey already made task ${made.id} from another body`, { taskId: made.id, ref: row.ref });
    }
    const idOf = new Map(rows.map((row) => [row.ref, found.get(row.key)?.id ?? row.id]));
    // A row that is made already keeps what it was made with; only a new one's references are looked up.
    const outside = [...new Set(rows.filter((row) => !found.has(row.key)).flatMap((row) => row.refs.filter((ref) => !idOf.has(ref))))];
    const before = new Map((outside.length > 0 ? await repo.findBy({ idempotencyKey: In(outside) }) : []).map((t) => [t.idempotencyKey!, t.id]));
    const made = rows.map((row) => {
      if (found.has(row.key)) return null;
      const dependsOn = row.refs.map((ref) => {
        const id = idOf.get(ref) ?? before.get(ref);
        if (id === undefined) throw new Refusal(400, "unknown_ref", `${row.ref}: ${ref} is neither a ref of this batch nor the key of a ticket made before`, { ref: row.ref });
        return id;
      });
      return { ...row.make(dependsOn), id: row.id };
    });
    // What the rows name, then every project's counter in one order, before the first row takes the sequence: two batches never wait for each other.
    await lockNamed(tx, ...made.flatMap((input) => (input?.plan ? [input.plan] : [])));
    for (const id of [...new Set(made.flatMap((input) => (input?.plan?.projectId ? [input.plan.projectId] : [])))].sort()) await lockCounter(tx, id);
    const out: Array<{ task: TaskRow; created: boolean }> = [];
    for (const [i, row] of rows.entries()) {
      const input = made[i];
      out.push(input ? { task: await this.insertIn(tx, input, { key: row.key, requestHash: row.hash }, row.ref), created: true } : { task: found.get(row.key)!, created: false });
    }
    return out;
  }

  /** The one way a task's row is made: its id is free, its project gives the number, and its plan starts with what came. */
  private async insertIn(tx: EntityManager, input: NewTaskRow, once?: { key: string; requestHash: string }, ref?: string): Promise<TaskRow> {
    const id = input.id ?? randomUUID();
    const named = ref === undefined ? "" : `${ref}: `;
    const projectId = input.plan?.projectId ?? null;
    if (input.plan && ref === undefined) await lockNamed(tx, input.plan);
    if (input.id !== undefined) {
      const used = (await tx.query("select 1 from tasks where id = $1 union all select 1 from task_tombstones where id = $1", [id])) as unknown[];
      if (used.length > 0) throw new Refusal(409, "id_taken", `${named}${idTaken(id).message}`, ref === undefined ? {} : { ref });
    }
    const number = projectId ? await nextNumber(tx, projectId) : null;
    try {
      await tx.getRepository(TaskEntity).insert({ ...this.newRow(input), id, number, ...(once ? { idempotencyKey: once.key, requestHash: once.requestHash } : {}) });
    } catch (error) {
      if (input.id !== undefined && violated(error) !== null && violated(error) !== KEY_INDEX) throw new Refusal(409, "id_taken", `${named}${idTaken(id).message}`, ref === undefined ? {} : { ref });
      throw error;
    }
    if (input.plan) await writePlan(tx, id, input.plan);
    return tx.getRepository(TaskEntity).findOneByOrFail({ id });
  }

  /** The address of a checkout on the rows that have none yet. Plain SQL: `updated_at` stays. */
  async addressRepo(repoPath: string, repo: string): Promise<void> {
    await this.db.query("update tasks set repo = $2 where repo_path = $1 and repo is null", [repoPath, repo]);
  }

  /** The checkouts whose rows have no address. */
  async unaddressedRepos(): Promise<string[]> {
    const rows = (await this.db.query("select distinct repo_path as path from tasks where repo is null and repo_path is not null")) as Array<{ path: string }>;
    return rows.map((r) => r.path);
  }

  async planRows(ids: readonly string[]): Promise<Map<string, PlanFields>> {
    if (ids.length === 0) return new Map();
    const rows = (await this.db.query("select * from task_plan where task_id = any($1::uuid[])", [ids])) as PlanRowSql[];
    return new Map(rows.map((row) => [row.task_id, planOfRow(row)]));
  }

  async refRows(ids: readonly string[]): Promise<Map<string, TaskRefs>> {
    if (ids.length === 0) return new Map();
    type Named = { task_id: string; id: string; value: Record<string, unknown> };
    const [projects, labels, counts] = (await Promise.all([
      this.db.query("select tp.task_id, pi.id, pi.value from task_plan tp join planner_items pi on pi.entity = 'project' and pi.id = tp.project_id::text and pi.deleted_at is null where tp.task_id = any($1::uuid[])", [ids]),
      this.db.query("select tp.task_id, pi.id, pi.value from task_plan tp cross join lateral jsonb_array_elements_text(tp.labels) with ordinality as l(id, ord) join planner_items pi on pi.entity = 'label' and pi.id = l.id and pi.deleted_at is null where tp.task_id = any($1::uuid[]) order by tp.task_id, l.ord", [ids]),
      this.db.query("select task_id, entity, count(*)::int as total, (count(*) filter (where value->>'done' = 'true'))::int as done from planner_items where entity in ('comment', 'subtask') and task_id = any($1::uuid[]) and deleted_at is null group by task_id, entity", [ids]),
    ])) as [Named[], Named[], Array<{ task_id: string; entity: string; total: number; done: number }>];
    return new Map(
      ids.map((id) => {
        const project = projects.find((row) => row.task_id === id);
        const total = (entity: string) => counts.find((row) => row.task_id === id && row.entity === entity);
        return [id, {
          projectRef: project ? { id: project.id, name: String(project.value.name), prefix: typeof project.value.prefix === "string" ? project.value.prefix : null, hue: Number(project.value.hue ?? 0) } : null,
          labelRefs: labels.filter((row) => row.task_id === id).map((row) => ({ id: row.id, name: String(row.value.name), hue: Number(row.value.hue ?? 0) })),
          commentCount: total("comment")?.total ?? 0,
          subtaskCount: total("subtask")?.total ?? 0,
          subtasksDone: total("subtask")?.done ?? 0,
        }];
      }),
    );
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
      repo: input.repo ?? null,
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
    return this.db.transaction(async (tx) => {
      // The row first, then what hangs on it: its comments and subtasks leave their own deletions in the stream.
      await tx.query("select 1 from tasks where id = $1 for update", [id]);
      await deleteChildren(tx as Tx, id, this.changes);
      await tx.getRepository(TaskEntity).delete({ id });
      // The ticket the card was made from is free again: it reads as not assessed yet, and a new card can be made from it.
      await tx.query("update tickets set card_id = null, card_claimed_at = null, machine_status = null, updated_at = now() where card_id = $1", [id]);
      const [row] = (await tx.query("select seq from task_tombstones where id = $1", [id])) as { seq: string }[];
      return Number(row?.seq ?? 0);
    });
  }

  async changesSince(since: number, sourceKind: string | null = null): Promise<StreamChange[]> {
    // One snapshot for every read: a delete committed between them would otherwise jump the cursor past a change the first read missed.
    const { tasks, tombstones, entities } = await this.db.transaction("REPEATABLE READ", async (manager) => {
      const query = manager.getRepository(TaskEntity).createQueryBuilder("task").where("task.seq > :since", { since }).orderBy("task.seq", "ASC");
      if (sourceKind) query.andWhere("task.source->>'kind' = :kind", { kind: sourceKind });
      const tasks = await query.getMany();
      const kind = sourceKind ? "and source->>'kind' = $2" : "";
      const tombstones = (await manager.query(`select id, seq from task_tombstones where seq > $1 ${kind} order by seq`, sourceKind ? [since, sourceKind] : [since])) as { id: string; seq: string }[];
      return { tasks, tombstones, entities: await entityChangesSince(this.db, manager, since) };
    });
    const changes: StreamChange[] = [
      ...tasks.map((task) => ({ seq: Number(task.seq), task })),
      ...tombstones.map((t) => ({ seq: Number(t.seq), deleted: t.id })),
      ...entities,
    ];
    return changes.sort((a, b) => a.seq - b.seq);
  }

  async lastSeq(): Promise<number> {
    return (await streamPosition(this.db)).last;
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
          // The database's clock, as a run's start and end have: the pipeline compares a decision with a run, and the process clock is another clock.
          const [{ now }] = (await manager.query("select clock_timestamp() as now")) as [{ now: Date }];
          await manager.save(ApprovalEntity, { ...open, ...decision, decidedAt: now });
        },
        async updateApprovalRequested(open: ApprovalRow, requested: Record<string, unknown>) {
          await manager.save(ApprovalEntity, { ...open, requested });
        },
        async insertApproval(input) {
          await manager.save(ApprovalEntity, manager.create(ApprovalEntity, input));
        },
        recordEvent(input: RecordEventInput) {
          return recordWithCard(manager, input);
        },
        listStageRuns(taskId) {
          return manager.find(StageRunEntity, { where: { taskId }, order: { startedAt: "ASC" } });
        },
        async noteSessionReport(taskId, sessionId, key) {
          const rows = (await manager.query("insert into session_reports (task_id, session_id, report_key) values ($1, $2, $3) on conflict do nothing returning 1", [taskId, sessionId, key])) as unknown[];
          return rows.length > 0;
        },
        listApprovals(taskId) {
          return manager.find(ApprovalEntity, { where: { taskId }, order: { createdAt: "ASC" } });
        },
        async sessionPrHolder(pr, exceptTaskId) {
          const key = `session-pr:${pr.repo.toLowerCase()}#${pr.number}`;
          await manager.query("select pg_advisory_xact_lock(hashtextextended($1, 0))", [key]);
          const rows = (await manager.query(
            "select id from tasks where state = 'in_session' and id <> $3 and lower(session->'pr'->>'repo') = lower($1) and session->'pr'->>'number' = $2::text limit 1",
            [pr.repo, pr.number, exceptTaskId],
          )) as Array<{ id: string }>;
          return rows[0]?.id ?? null;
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
    if (ids.length === 0) return { runs: [], gates: [], queued: [] };
    const [runs, gates, queued] = await Promise.all([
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
      this.db.query(`select id, repo_path as "repoPath" from tasks where id = any($1::uuid[]) and queued`, [ids]) as Promise<GlanceRows["queued"]>,
    ]);
    return { queued, runs: runs.map((run) => ({ ...run, endedAt: new Date(run.endedAt) })), gates };
  }

  async cardRows(ids: readonly string[]): Promise<CardRows> {
    if (ids.length === 0) return { tasks: [], approvals: [], verdicts: [], built: [], slices: [], rated: [], watches: [], activities: [], shipWaits: [], running: [] };
    const [tasks, approvals, verdicts, built, slices, rated, watches, activities, shipWaits, running] = (await Promise.all([
      this.db.query("select id, state, criteria, case when jsonb_typeof(evidence) = 'object' then evidence->>'commitSha' end as sha, case when jsonb_typeof(evidence) = 'object' then jsonb_array_length(coalesce(evidence->'media', '[]'::jsonb)) end as media, case when jsonb_typeof(evidence->'media') = 'array' then evidence->'media' end as files from tasks where id = any($1::uuid[])", [ids]),
      // The latest plan gate, the latest test-check gate and the latest gate that holds cases, per task (the three the plan and test views pick), and only what they read of each.
      this.db.query(
        `select task_id as "taskId", id, kind, created_at as "createdAt", jsonb_strip_nulls(jsonb_build_object('brief', requested->'brief', 'outcome', requested->'outcome', 'criteria', requested->'criteria', 'cases', requested->'cases', 'slices', requested->'slices', 'plan', jsonb_build_object('steps', requested->'plan'->'steps'))) as requested
         from approvals where id in (
           (select distinct on (task_id) id from approvals where task_id = any($1::uuid[]) and kind = 'awaiting_approval' and requested->>'outcome' is null and jsonb_typeof(requested->'brief') = 'string' order by task_id, created_at desc, id desc)
           union (select distinct on (task_id) id from approvals where task_id = any($1::uuid[]) and kind = 'awaiting_test_check' order by task_id, created_at desc, id desc)
           union (select distinct on (task_id) id from approvals where task_id = any($1::uuid[]) and kind = 'awaiting_approval' and jsonb_typeof(requested->'cases') = 'array' order by task_id, created_at desc, id desc))
         order by task_id, created_at, id`,
        [ids],
      ),
      this.db.query(
        // Not a Verify run that a build started after: its verdicts are of code that has changed since (as `testsViewOf` reads them for the detail).
        `select distinct on (task_id) task_id as "taskId", cases from stage_runs v
         where task_id = any($1::uuid[]) and stage = 'verifying' and jsonb_typeof(cases) = 'array' and jsonb_array_length(cases) > 0
           and not exists (select 1 from stage_runs b where b.task_id = v.task_id and b.stage = 'implementing' and b.started_at > v.started_at)
         order by task_id, started_at desc`,
        [ids],
      ),
      this.db.query("select distinct r.task_id as id from stage_runs r join tasks t on t.id = r.task_id where r.task_id = any($1::uuid[]) and r.stage = 'implementing' and t.route = 'feature'", [ids]),
      // The ui-designer's slices are the helper's, not Build's progress (as the Build report counts them). The plan gate's time bound is applied in `cardFactsOf`.
      this.db.query(
        `select task_id as "taskId", kind, payload->>'id' as slice, payload->>'title' as title, at from events
         where task_id = any($1::uuid[]) and kind in ('stage.slice.red', 'stage.slice.green', 'stage.slice.committed') and payload->>'by' is distinct from 'ui-designer' order by id`,
        [ids],
      ),
      this.db.query("select distinct task_id as \"taskId\", payload->>'sha' as sha from events where task_id = any($1::uuid[]) and kind = 'evidence.feedback' and payload->>'sha' is not null", [ids]),
      // The newest CI watch of each task and only the checks it kept.
      this.db.query(
        `select distinct on (task_id) task_id as "taskId", payload->'detail'->'checks' as checks from events
         where task_id = any($1::uuid[]) and kind = 'stage.finished' and payload->>'stage' = 'ci_watch' order by task_id, id desc`,
        [ids],
      ),
      // The newest activity line of each task; `cardFactsOf` keeps it only when the running stage said it.
      this.db.query(
        `select distinct on (task_id) task_id as "taskId", payload->>'label' as label, at from events
         where task_id = any($1::uuid[]) and kind = 'stage.activity' order by task_id, id desc`,
        [ids],
      ),
      // The newest word of each task's Ship watch; `cardFactsOf` keeps it only while the card is in Ship and the running watch said it.
      this.db.query(
        `select distinct on (task_id) task_id as "taskId", (payload->>'ready')::boolean as ready, coalesce(payload->>'why', '') as why, at from events
         where task_id = any($1::uuid[]) and kind = 'stage.ship_waiting' and jsonb_typeof(payload->'ready') = 'boolean' order by task_id, id desc`,
        [ids],
      ),
      this.db.query(`select task_id as "taskId", max(started_at) as "startedAt" from stage_runs where task_id = any($1::uuid[]) and status = 'running' group by task_id`, [ids]),
    ])) as [CardRows["tasks"], CardRows["approvals"], CardRows["verdicts"], Array<{ id: string }>, CardRows["slices"], CardRows["rated"], CardRows["watches"], Array<{ taskId: string; label: string | null; at: Date | string }>, Array<{ taskId: string; ready: boolean; why: string; at: Date | string }>, Array<{ taskId: string; startedAt: Date | string }>];
    return {
      tasks,
      approvals,
      verdicts,
      built: built.map((row) => row.id),
      slices,
      rated,
      watches,
      activities: activities.map((row) => ({ ...row, at: new Date(row.at) })),
      shipWaits: shipWaits.map((row) => ({ ...row, at: new Date(row.at) })),
      running: running.map((row) => ({ ...row, startedAt: new Date(row.startedAt) })),
    };
  }

  listStageRuns(taskId: string): Promise<StageRunRow[]> {
    return this.db.getRepository(StageRunEntity).find({ where: { taskId }, order: { startedAt: "ASC" } });
  }

  async queuePosition(taskId: string): Promise<number | null> {
    const [row] = (await this.db.query(
      `select 1 + (select count(*) from tasks o where o.queued and (coalesce(o.queued_at, 'infinity'), o.updated_at) < (coalesce(t.queued_at, 'infinity'), t.updated_at)) as place from tasks t where t.id = $1 and t.queued`,
      [taskId],
    )) as { place: string }[];
    return row ? Number(row.place) : null;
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
    return CARD_FACT_KINDS.has(input.kind) ? this.db.transaction((manager) => recordWithCard(manager, input)) : this.db.manager.save(EventEntity, this.db.manager.create(EventEntity, input));
  }
}

/** Stores an event; one that changes what the card shows moves the task's place in the stream too (the seq trigger stamps a new one), in the same transaction. */
async function recordWithCard(manager: EntityManager, input: RecordEventInput): Promise<EventRow> {
  const row = await manager.save(EventEntity, manager.create(EventEntity, input));
  if (CARD_FACT_KINDS.has(input.kind)) await manager.query("update tasks set seq = nextval('task_seq') where id = $1", [input.taskId]);
  return row;
}
