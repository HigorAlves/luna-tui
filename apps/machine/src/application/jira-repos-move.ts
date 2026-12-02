// Once, at boot (RFC 0015, B9): what `settings/jira.repos` mapped for each repository is laid over that repository's own `jira` settings, and the key is taken
// out of settings/jira, whose other values stay. A repository not seen before has its luna.yaml imported first, so the mapping lands over what the file said,
// as it was read before. Each project is saved before the key goes: a stop in between moves the same mappings again, to the same result.
import { JiraRepoMapping } from "@hardness/contracts";

import { jiraConfigOver } from "../domain/jira-mapping.ts";
import type { ProjectSettings } from "./project-settings.ts";
import type { SettingsPort } from "./settings.ts";

export interface JiraReposMoveDeps {
  port: SettingsPort;
  settings: ProjectSettings;
  /** The machine's checkout of `host/owner/name`, whose luna.yaml a repository not seen before is imported from. */
  checkoutOf: (repo: string) => Promise<string | null>;
  warn?: (message: string) => void;
}

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

/** How many repositories' mappings were moved. */
export async function moveJiraRepos(deps: JiraReposMoveDeps): Promise<number> {
  const warn = deps.warn ?? ((message: string) => console.warn(message));
  for (let tries = 0; tries < 5; tries++) {
    // The raw values: the area's read leaves `repos` out.
    const area = await deps.port.read();
    const stored = (await deps.port.raw?.()) ?? (area.values as Record<string, unknown>);
    const repos = isObject(stored.repos) ? stored.repos : null;
    if (!repos) return 0;
    let moved = 0;
    for (const [repo, entry] of Object.entries(repos)) {
      const mapping = JiraRepoMapping.safeParse(entry);
      if (!mapping.success) {
        warn(`settings/jira: the mapping of ${repo.slice(0, 200)} does not read any more; not moved`);
        continue;
      }
      const key = repo.toLowerCase();
      const checkout = await deps.checkoutOf(key).catch(() => null);
      const row = checkout ? (await deps.settings.forCheckout(checkout)).row : await deps.settings.get(key);
      const values = row?.values ?? {};
      const jira = jiraConfigOver(values.jira as never, mapping.data);
      await deps.settings.save(key, { ...values, jira }, row?.source ?? "person", row?.importedAt ?? null);
      moved += 1;
    }
    const rest = Object.fromEntries(Object.entries(stored).filter(([name]) => name !== "repos"));
    if (await deps.port.write(rest, area.rev)) {
      if (moved > 0) console.log(`settings/jira: the Jira mapping of ${moved} repositor${moved === 1 ? "y" : "ies"} moved into their project settings`);
      return moved;
    }
  }
  throw new Error("settings/jira kept changing while its repos were moved");
}
