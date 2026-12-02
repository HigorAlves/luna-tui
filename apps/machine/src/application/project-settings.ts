// A repository's settings (RFC 0015, B9): what its luna.yaml held, kept in the machine's database by the repository's address and set from Luna.
// This module is the port and an in-memory store; the service that imports a file once and answers the policy is `PolicyStore` (policy.ts).
export const SETTINGS_SOURCES = ["imported", "setup", "person"] as const;
/** Where a row's values came from: the repository's luna.yaml, read once (`imported`), the setup gate (`setup`), or a person through the API. */
export type SettingsSource = (typeof SETTINGS_SOURCES)[number];

export interface ProjectSettingsRow {
  /** The repository's address, lowercased: `github.com/owner/name`. A checkout with no GitHub origin is kept as `local:<real path>`, never on the wire. */
  repo: string;
  /** In LunaConfig's shape (snake_case, as luna.yaml), validated when written. */
  values: Record<string, unknown>;
  rev: number;
  source: SettingsSource;
  importedAt: string | null;
}

export type ProjectSettingsWrite = Pick<ProjectSettingsRow, "values" | "source" | "importedAt">;

export interface ProjectSettingsStore {
  get(repo: string): Promise<ProjectSettingsRow | null>;
  list(): Promise<ProjectSettingsRow[]>;
  /** Makes the row at rev 1 unless the repository has one; answers the row there now, and whether this call made it. */
  create(repo: string, next: ProjectSettingsWrite): Promise<{ row: ProjectSettingsRow; made: boolean }>;
  /** Taken only while the row is at `rev`, and answered at the next one; null when it moved or is not there. */
  write(repo: string, rev: number, next: ProjectSettingsWrite): Promise<ProjectSettingsRow | null>;
}

/** The key a repository is kept under: its address lowercased. */
export const settingsKey = (repo: string): string => repo.toLowerCase();

/** A store in memory: the default of a `PolicyStore` built without a database (tests, tools). */
export function memoryProjectSettings(): ProjectSettingsStore {
  const rows = new Map<string, ProjectSettingsRow>();
  const copy = (row: ProjectSettingsRow): ProjectSettingsRow => structuredClone(row);
  return {
    get: async (repo) => {
      const row = rows.get(settingsKey(repo));
      return row ? copy(row) : null;
    },
    list: async () => [...rows.values()].sort((a, b) => a.repo.localeCompare(b.repo)).map(copy),
    create: async (repo, next) => {
      const key = settingsKey(repo);
      const there = rows.get(key);
      if (there) return { row: copy(there), made: false };
      const row: ProjectSettingsRow = { repo: key, rev: 1, ...structuredClone(next) };
      rows.set(key, row);
      return { row: copy(row), made: true };
    },
    write: async (repo, rev, next) => {
      const key = settingsKey(repo);
      const there = rows.get(key);
      if (!there || there.rev !== rev) return null;
      const row: ProjectSettingsRow = { repo: key, rev: rev + 1, ...structuredClone(next) };
      rows.set(key, row);
      return copy(row);
    },
  };
}
