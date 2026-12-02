// A repository's settings in Postgres (`project_settings`). A write names the rev it was read at, so of two at once one is refused.
import type { DataSource } from "typeorm";

import { type ProjectSettingsRow, type ProjectSettingsStore, type SettingsSource, settingsKey } from "../../application/project-settings.ts";

interface Row {
  repo: string;
  values: Record<string, unknown>;
  rev: number;
  source: SettingsSource;
  imported_at: Date | null;
}
const COLUMNS = `repo, "values", rev, source, imported_at`;
const toRow = (row: Row): ProjectSettingsRow => ({ repo: row.repo, values: row.values, rev: row.rev, source: row.source, importedAt: row.imported_at ? row.imported_at.toISOString() : null });

export function pgProjectSettings(db: Pick<DataSource, "query">): ProjectSettingsStore {
  const get = async (repo: string): Promise<ProjectSettingsRow | null> => {
    const [row] = (await db.query(`select ${COLUMNS} from project_settings where repo = $1`, [settingsKey(repo)])) as Row[];
    return row ? toRow(row) : null;
  };
  return {
    get,
    list: async () => ((await db.query(`select ${COLUMNS} from project_settings order by repo`)) as Row[]).map(toRow),
    create: async (repo, next) => {
      const [made] = (await db.query(`insert into project_settings (repo, "values", source, imported_at) values ($1, $2, $3, $4) on conflict (repo) do nothing returning ${COLUMNS}`, [settingsKey(repo), JSON.stringify(next.values), next.source, next.importedAt])) as Row[];
      if (made) return { row: toRow(made), made: true };
      const there = await get(repo);
      if (!there) throw new Error(`project settings of ${repo}: neither made nor there`);
      return { row: there, made: false };
    },
    write: async (repo, rev, next) => {
      const [rows] = (await db.query(`update project_settings set rev = rev + 1, "values" = $3, source = $4, imported_at = $5, updated_at = now() where repo = $1 and rev = $2 returning ${COLUMNS}`, [settingsKey(repo), rev, JSON.stringify(next.values), next.source, next.importedAt])) as [Row[], number];
      return rows[0] ? toRow(rows[0]) : null;
    },
  };
}
