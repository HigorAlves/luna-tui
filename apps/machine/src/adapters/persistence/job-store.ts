// Postgres implementation of the jobs' store.
import type { Job } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import type { JobStore } from "../../application/job-store.ts";

interface Row {
  id: string;
  kind: Job["kind"];
  state: Job["state"];
  created_at: Date;
  started_at: Date | null;
  finished_at: Date | null;
  error: Job["error"];
  result: unknown;
}
const jobOf = (r: Row): Job => ({ id: r.id, kind: r.kind, state: r.state, createdAt: r.created_at.toISOString(), startedAt: r.started_at?.toISOString() ?? null, finishedAt: r.finished_at?.toISOString() ?? null, error: r.error, result: r.result });

const COLUMNS = "id, kind, state, created_at, started_at, finished_at, error, result";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const json = (value: unknown) => (value === undefined || value === null ? null : JSON.stringify(value));

export class PgJobStore implements JobStore {
  constructor(private readonly db: DataSource) {}

  async insert({ id, kind, at }: Parameters<JobStore["insert"]>[0]): Promise<Job> {
    const [row] = (await this.db.query(`insert into jobs (id, kind, created_at) values ($1, $2, $3) returning ${COLUMNS}`, [id, kind, at])) as Row[];
    return jobOf(row!);
  }

  async update(id: string, from: ReadonlyArray<Job["state"]>, change: Parameters<JobStore["update"]>[2]): Promise<Job | null> {
    // An UPDATE ... RETURNING answers [rows, affected] on this driver.
    const [rows] = (await this.db.query(
      `update jobs set state = coalesce($3, state), started_at = coalesce($4, started_at), finished_at = coalesce($5, finished_at), error = coalesce($6::jsonb, error), result = coalesce($7::jsonb, result) where id = $1 and state = any($2) returning ${COLUMNS}`,
      [id, from, change.state ?? null, change.startedAt ?? null, change.finishedAt ?? null, json(change.error), json(change.result)],
    )) as [Row[], number];
    return rows[0] ? jobOf(rows[0]) : null;
  }

  async get(id: string): Promise<Job | null> {
    if (!UUID.test(id)) return null;
    const [row] = (await this.db.query(`select ${COLUMNS} from jobs where id = $1`, [id])) as Row[];
    return row ? jobOf(row) : null;
  }

  async list(since: Date): Promise<Job[]> {
    return ((await this.db.query(`select ${COLUMNS} from jobs where created_at > $1 order by created_at desc, id`, [since])) as Row[]).map(jobOf);
  }

  async failLeft(at: Date, error: NonNullable<Job["error"]>): Promise<string[]> {
    const [rows] = (await this.db.query("update jobs set state = 'failed', finished_at = $1, error = $2::jsonb where state in ('queued', 'running') returning id", [at, JSON.stringify(error)])) as [Array<{ id: string }>, number];
    return rows.map((r) => r.id);
  }

  async prune(before: Date): Promise<void> {
    await this.db.query("delete from jobs where created_at < $1", [before]);
  }
}
