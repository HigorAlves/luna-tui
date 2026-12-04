// The settings areas in Postgres. A write names the rev it was made on, so of two at once one is refused.
import type { SettingsArea } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import type { SettingsStore, StoredArea } from "@hardness/application/projects";

interface Row {
  area: SettingsArea;
  rev: number;
  enabled: boolean | null;
  values: Record<string, unknown>;
}
const toArea = (row: Row): StoredArea => ({ area: row.area, rev: row.rev, enabled: row.enabled, values: row.values });

export function pgSettings(db: Pick<DataSource, "query">): SettingsStore {
  return {
    all: async () => ((await db.query(`select area, rev, enabled, "values" from settings order by area`)) as Row[]).map(toArea),
    seed: async (areas) => {
      for (const { area, enabled } of areas) await db.query(`insert into settings (area, enabled) values ($1, $2) on conflict (area) do update set enabled = excluded.enabled, rev = settings.rev + 1, updated_at = now() where settings.enabled is null`, [area, enabled]);
    },
    write: async (area, rev, next) => {
      if (rev === 0) {
        const made = (await db.query(`insert into settings (area, enabled, "values") values ($1, $2, $3) on conflict (area) do nothing returning area, rev, enabled, "values"`, [area, next.enabled, JSON.stringify(next.values)])) as Row[];
        return made[0] ? toArea(made[0]) : null;
      }
      const [rows] = (await db.query(`update settings set rev = rev + 1, enabled = $3, "values" = $4, updated_at = now() where area = $1 and rev = $2 returning area, rev, enabled, "values"`, [area, rev, next.enabled, JSON.stringify(next.values)])) as [Row[], number];
      return rows[0] ? toArea(rows[0]) : null;
    },
  };
}

/** The database's identity: a wiped one gives another. `GET /health` shows it, and a client that sees another drops its cursor. */
export async function instanceIdOf(db: Pick<DataSource, "query">): Promise<string> {
  const [row] = (await db.query("select instance_id from stream_state")) as Array<{ instance_id: string }>;
  if (!row) throw new Error("stream_state has no row");
  return row.instance_id;
}
