// RFC 0015, B9: what `settings/jira.repos` maps for a repository moves into that repository's own `jira` settings, laid over what its luna.yaml said (as it
// was read before), and the entry leaves settings/jira. It moves only when the repository has settings that came from a file or a person: an entry whose
// repository has no checkout, or no luna.yaml yet, stays in settings/jira (shown, and read over the policy as ever) and moves when the file has been imported,
// at the next boot or the moment it appears. Moving never makes a row for a repository that has none, so a repository is never marked set up by it. The project
// is saved before the entry goes: a stop in between moves the same entry again, to the same result.
import { JiraRepoMapping } from "@hardness/contracts";

import { jiraConfigOver } from "@hardness/domain/jira";
import type { ProjectSettings } from "@application/projects/project-settings.ts";
import type { SettingsPort } from "@application/projects/settings.ts";

export interface JiraReposMoveDeps {
  port: SettingsPort;
  settings: ProjectSettings;
  /** The machine's checkout of `host/owner/name`; null when it has none. */
  checkoutOf: (repo: string) => Promise<string | null>;
  warn?: (message: string) => void;
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);
const reposOf = (stored: Record<string, unknown>): Record<string, unknown> => (isObject(stored.repos) ? stored.repos : {});
const moving = new Set<string>();

/** Takes `name` out of settings/jira's `repos`, on the rev it was read at. */
async function leave(port: SettingsPort, name: string): Promise<void> {
  for (let tries = 0; tries < 5; tries++) {
    const area = await port.read();
    const stored = (await port.raw?.()) ?? (area.values as Record<string, unknown>);
    const { [name]: _gone, ...rest } = reposOf(stored);
    const next = Object.fromEntries(Object.entries(stored).filter(([key]) => key !== "repos"));
    if (Object.keys(rest).length > 0) next.repos = rest;
    if (await port.write(next, area.rev)) return;
  }
  throw new Error("settings/jira kept changing while its repos were moved");
}

/** Moves the entry of `repo` (`github.com/owner/name`, any case) if its repository has settings from a file or a person; true when it moved. With `force` (a
 *  person is editing that repository's Jira) it moves whatever the repository has: no row makes one, as the person's own. */
export async function moveJiraRepo(deps: JiraReposMoveDeps, repo: string, options: { force?: boolean } = {}): Promise<boolean> {
  const key = repo.toLowerCase();
  if (moving.has(key)) return false;
  moving.add(key);
  try {
    const stored = (await deps.port.raw?.()) ?? ((await deps.port.read()).values as Record<string, unknown>);
    const found = Object.entries(reposOf(stored)).find(([name]) => name.toLowerCase() === key);
    if (!found) return false;
    const mapping = JiraRepoMapping.safeParse(found[1]);
    if (!mapping.success) {
      (deps.warn ?? ((message: string) => console.warn(message)))(`settings/jira: the mapping of ${key.slice(0, 200)} does not read any more; not moved`);
      return false;
    }
    const row = await deps.settings.get(key);
    if (!options.force && (!row || row.source === "pipeline_md")) return false;
    const values = row?.values ?? {};
    await deps.settings.save(key, { ...values, jira: jiraConfigOver(values.jira as never, mapping.data) }, row?.source ?? "person", row?.importedAt ?? null);
    await leave(deps.port, found[0]);
    return true;
  } finally {
    moving.delete(key);
  }
}

/** At boot: every entry whose repository has a checkout is looked at, which imports its luna.yaml (and moves the entry then) when it has one; the others stay. */
export async function moveJiraRepos(deps: JiraReposMoveDeps): Promise<number> {
  const before = Object.keys(reposOf((await deps.port.raw?.()) ?? ((await deps.port.read()).values as Record<string, unknown>)));
  for (const name of before) {
    if (await moveJiraRepo(deps, name)) continue;
    const checkout = await deps.checkoutOf(name.toLowerCase()).catch(() => null);
    if (checkout) await deps.settings.forCheckout(checkout);
  }
  const after = Object.keys(reposOf((await deps.port.raw?.()) ?? ((await deps.port.read()).values as Record<string, unknown>)));
  const moved = before.length - after.length;
  if (moved > 0) console.log(`settings/jira: the Jira mapping of ${moved} repositor${moved === 1 ? "y" : "ies"} moved into their project settings${after.length > 0 ? `; ${after.length} wait for a checkout or a luna.yaml` : ""}`);
  return moved;
}
