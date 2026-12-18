// Test database helpers. Tests use their own database on the dev Postgres, so they never
// touch the data `pnpm dev` works with. Start Postgres first with `pnpm db:up`.
import { createHash } from "node:crypto";

import pg from "pg";
import type { DataSource } from "typeorm";

import { guardPool } from "./pool-guard.ts";
import { createDataSource } from "@hardness/adapters/persistence";

const BASE_DATABASE_URL = process.env.TEST_DATABASE_URL ?? "postgres://hardness:hardness@127.0.0.1:5433/hardness_test";

const MAX_NAME = 63;
const TEST_POOL_SIZE = 6;

/**
 * The database name: base, `TEST_DB_SUFFIX` (one per package), `TEST_DB_RUN` (one per run, so two runs of a package never share a
 * database) and `VITEST_POOL_ID` (one per vitest worker, so test files that run side by side never share one).
 * Postgres cuts a name at 63 bytes, so a longer one keeps its head and ends with a hash of the whole.
 */
export function testDatabaseName(base: string, parts: { suffix?: string; run?: string; worker?: string }): string {
  const clean = (part: string) => part.toLowerCase().replace(/[^a-z0-9_]/g, "_");
  const name = [base, parts.suffix, parts.run, parts.worker].filter((part): part is string => !!part).map(clean).join("_");
  if (name.length <= MAX_NAME) return name;
  const hash = createHash("sha1").update(name).digest("hex").slice(0, 8);
  return `${name.slice(0, MAX_NAME - hash.length - 1)}_${hash}`;
}

export function withWorkerDatabase(url: string, parts: { suffix?: string; run?: string; worker?: string }): string {
  if (!parts.suffix && !parts.run && !parts.worker) return url;
  const u = new URL(url);
  u.pathname = `/${testDatabaseName(u.pathname.slice(1), parts)}`;
  return u.toString();
}

export const TEST_DATABASE_URL = withWorkerDatabase(BASE_DATABASE_URL, {
  suffix: process.env.TEST_DB_SUFFIX,
  run: process.env.TEST_DB_RUN,
  worker: process.env.VITEST_POOL_ID,
});

/** Creates the test database if needed, empties it, and runs every migration. */
export async function freshTestDatabase(): Promise<DataSource> {
  const target = new URL(TEST_DATABASE_URL);
  const name = target.pathname.slice(1);
  const admin = new URL(TEST_DATABASE_URL);
  admin.pathname = "/postgres";

  const client = new pg.Client({ connectionString: admin.toString() });
  await client.connect();
  try {
    const found = await client.query("select 1 from pg_database where datname = $1", [name]);
    if (found.rowCount === 0) await client.query(`create database "${name}"`);
  } finally {
    await client.end();
  }

  // A worker runs one file at a time and this pool is lazy; the production size of 12 would put 4 workers x 3 packages near Postgres's 100 connections.
  const db = createDataSource(TEST_DATABASE_URL, TEST_POOL_SIZE);
  await db.initialize();
  await db.query("drop schema public cascade; create schema public");
  await db.runMigrations();
  return guardPool(db);
}
