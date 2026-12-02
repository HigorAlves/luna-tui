// A planner table as a later PR makes one: its own row, its `seq` and `field_seq`, and the stream's trigger.
import type { DataSource } from "typeorm";

import { registerEntity } from "../adapters/persistence/stream-store.ts";

/** Creates `test_labels`, streamed as the entity `label`. */
export async function labelTable(db: DataSource): Promise<void> {
  await db.query(`create table test_labels (id text primary key, name text not null, hue int not null default 0, seq bigint, field_seq jsonb not null default '{}', updated_at timestamptz not null default now())`);
  await db.query(`create trigger test_labels_seq before insert or update on test_labels for each row execute function entity_seq_stamp('label')`);
  await db.query(`create trigger test_labels_gone after delete on test_labels for each row execute function entity_seq_stamp('label')`);
  registerEntity(db, "label", async (manager, ids) => {
    const rows = (await manager.query("select id, name, hue, seq from test_labels where id = any($1)", [ids])) as Array<{ id: string; name: string; hue: number; seq: string }>;
    return new Map(rows.map((r) => [r.id, { id: r.id, name: r.name, hue: r.hue, seq: Number(r.seq) }]));
  });
}

export const putLabel = (db: DataSource, id: string, name: string) =>
  db.query("insert into test_labels (id, name) values ($1, $2) on conflict (id) do update set name = excluded.name", [id, name]);
