// The GitHub area of RFC 0015: the accounts and which one each repository uses, and a client's own writes on a PR.
import type { Context } from "hono";

import { githubAreaRoutes, githubErrors, type PullsAccounts } from "../../adapters/http/routes/github-area.routes.ts";
import { githubRefusal } from "../../adapters/http/routes/kit.ts";
import type { GitHubAccountStore, GitHubPicks } from "../../application/github-accounts.ts";
import { type GitHub, GitHubError } from "../../application/github.ts";
import { NoPullError } from "../../application/pulls.ts";
import { PrWrites } from "../../application/pr-writes.ts";
import type { SendOnce } from "../../application/send-once.ts";
import { GITHUB_HOST } from "../../domain/github-routing.ts";

export interface GitHubAreaDeps {
  store: GitHubAccountStore;
  picks: GitHubPicks;
  /** The routed port: each call goes to its repository's account. */
  github: GitHub;
  pulls: PullsAccounts;
  once: SendOnce;
  /** `settings/github.enabled`; absent, on. */
  enabled?: () => boolean | Promise<boolean>;
  /** What the area runs beside its routes (git's credential socket). */
  loops?: ReadonlyArray<{ name: string; start(): void | Promise<void>; stop(): void | Promise<void> }>;
}

export function githubArea({ store, picks, github, pulls, once, enabled = () => true, loops = [] }: GitHubAreaDeps) {
  return {
    id: "github",
    routes: githubAreaRoutes({ store, picks, pulls, once, writes: new PrWrites({ github, repoll: () => pulls.pollOnce() }) }),
    loops,
    capabilities: async () => ({ id: "github", enabled: await enabled(), accounts: (await store.list()).filter((a) => a.host === GITHUB_HOST).map((a) => a.id) }),
    onError: (error: Error, c: Context): Response | null => {
      const own = githubErrors(error, c);
      if (own) return own;
      if (error instanceof NoPullError) return c.json({ error: "no_pull", message: error.message }, 404);
      if (error instanceof GitHubError && (error.status !== undefined || error.graphqlType !== undefined)) return githubRefusal(c, error);
      return null;
    },
  };
}
