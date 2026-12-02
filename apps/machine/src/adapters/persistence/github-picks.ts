// The `github_picks` table behind `GitHubPicks`: which account each owner and repository uses. An account's removal leaves its picks: a repository whose account is
// gone refuses until a person chooses again, it does not change account by itself.
import type { DataSource } from "typeorm";

import type { GitHubPicks } from "../../application/github-accounts.ts";
import { type Picks, ownerKey, repoKey } from "../../domain/github-routing.ts";

export class PgGitHubPicks implements GitHubPicks {
  constructor(private readonly db: DataSource) {}

  async all(): Promise<Picks> {
    const rows = (await this.db.query("select key, scope, account from github_picks order by key")) as Array<{ key: string; scope: "owner" | "repo"; account: string }>;
    const of = (scope: "owner" | "repo") => Object.fromEntries(rows.filter((r) => r.scope === scope).map((r) => [r.key, r.account]));
    return { owners: of("owner"), repos: of("repo") };
  }

  setOwner(host: string, owner: string, account: string | null): Promise<void> {
    return this.set(ownerKey(host, owner), "owner", account);
  }

  setRepo(host: string, owner: string, name: string, account: string | null): Promise<void> {
    return this.set(repoKey(host, owner, name), "repo", account);
  }

  async forget(account: string): Promise<void> {
    await this.db.query("delete from github_picks where account = $1", [account]);
  }

  private async set(key: string, scope: "owner" | "repo", account: string | null): Promise<void> {
    if (account === null) await this.db.query("delete from github_picks where key = $1", [key]);
    else await this.db.query("insert into github_picks (key, scope, account) values ($1, $2, $3) on conflict (key) do update set account = excluded.account, updated_at = now()", [key, scope, account]);
  }
}
