// GitHub's accounts and which one each repository uses, and what a person does to a PR from a client. Every write names its repository and goes as its account,
// or is refused; a request that posts carries an `Idempotency-Key`.
import type { ApiError, PrSnapshot } from "@hardness/contracts";
import type { Context } from "hono";

import type { GitHubAccountStore, GitHubPicks } from "../../../application/github-accounts.ts";
import { GitHubError, NoAccountError, RepositoryMovedError } from "../../../application/github.ts";
import { NoBranchError, UnsupportedHostError } from "../../../application/pr-desk.ts";
import { NoFileInPrError, NoRunError, NoThreadError, type PrWrites, RefusedBodyError } from "../../../application/pr-writes.ts";
import { PendingKeyError, ReusedKeyError, type SendOnce } from "../../../application/send-once.ts";
import { GITHUB_HOST, parseRepo } from "../../../domain/github-routing.ts";
import { createOpenApiRouter } from "../openapi/router.ts";
import { accountsRoute, commentRoute, patchRoute, pickOwnerRoute, pickRepoRoute, replyRoute, rerunRoute, resolveRoute } from "./github-area.openapi.ts";
import { BadRequest, IDEMPOTENCY_KEY_MAX, prParams } from "./kit.ts";

/** What the area needs of the PR lists. */
export interface PullsAccounts {
  readonly snapshot: PrSnapshot;
  readonly all: PrSnapshot;
  /** The login an account was found to have, when it was asked. */
  loginOf(id: string): string | null;
  accountsChanged(): Promise<void>;
  pollOnce(): Promise<unknown>;
}

export interface GitHubAreaRoutesDeps {
  store: GitHubAccountStore;
  picks: GitHubPicks;
  pulls: PullsAccounts;
  writes: PrWrites;
  once: SendOnce;
}

/** 404 for a pick of an account that is not there. */
class NoSuchAccountError extends Error {
  constructor(id: string) {
    super(`no GitHub account by the id "${id.slice(0, 80)}"`);
  }
}
/** 428: a route that sends, without its key. */
class KeyRequiredError extends Error {
  constructor() {
    super("Idempotency-Key is required: a retry without it would send twice");
  }
}

/** The area's own errors, as answers. */
export function githubErrors(error: Error, c: Context): Response | null {
  const answer = (status: 400 | 404 | 409 | 428 | 429 | 502, code: string) => c.json<ApiError, typeof status>({ error: code, message: error.message }, status);
  if (error instanceof NoAccountError) return answer(409, "no_account");
  if (error instanceof RepositoryMovedError) return answer(409, "repository_moved");
  if (error instanceof UnsupportedHostError) return answer(400, "unsupported_host");
  if (error instanceof RefusedBodyError) return answer(400, "invalid_request");
  if (error instanceof NoBranchError) return answer(409, "no_branch");
  if (error instanceof NoThreadError) return answer(404, "no_thread");
  if (error instanceof NoRunError) return answer(404, "no_run");
  if (error instanceof NoFileInPrError) return answer(404, "no_file");
  if (error instanceof NoSuchAccountError) return answer(404, "not_found");
  if (error instanceof KeyRequiredError) return answer(428, "precondition_required");
  if (error instanceof ReusedKeyError) return answer(409, "idempotency_conflict");
  if (error instanceof PendingKeyError) return answer(409, "idempotency_pending");
  return null;
}

/** The repository's slug of a route's path, for github.com alone. */
function names(host: string, owner: string, name = "x"): void {
  if (host.toLowerCase() !== GITHUB_HOST) throw new UnsupportedHostError(host);
  if (!parseRepo(`${GITHUB_HOST}/${owner}/${name}`)) throw new BadRequest("not a GitHub owner or repository name");
}

export function githubAreaRoutes({ store, picks, pulls, writes, once }: GitHubAreaRoutesDeps) {
  const app = createOpenApiRouter();

  const accounts = async () => {
    const [list, chosen] = await Promise.all([store.list(), picks.all()]);
    const stateOf = (id: string) => [pulls.snapshot, pulls.all].map((s) => s.accounts?.find((a) => a.id === id)).filter((a) => a !== undefined);
    return {
      accounts: list.map(({ id, host, login }) => {
        const states = stateOf(id);
        const polledAt = states.map((s) => s.polledAt).filter((at) => at !== null).sort().at(-1) ?? null;
        // What the snapshots hold under the account, once each (a PR is in both lists); unknown until a read of it ended.
        const seen = new Map([pulls.snapshot, pulls.all].flatMap((s) => s.prs).filter((pr) => pr.account === id).map((pr) => [`${pr.repo}#${pr.number}`, pr.repo]));
        return {
          id,
          host,
          login: login ?? pulls.loginOf(id),
          // Every account is a token: the environment's (`GITHUB_TOKEN`) or one the machine keeps. The machine reads no CLI sign-in and runs no app.
          kind: "token" as const,
          openPrCount: polledAt === null ? null : seen.size,
          repoCount: polledAt === null ? null : new Set(seen.values()).size,
          polledAt,
          error: states.map((s) => s.error).find((e) => e !== null) ?? null,
        };
      }),
      owners: { ...chosen.owners },
      repos: { ...chosen.repos },
    };
  };
  const choose = async (account: string | null, set: () => Promise<void>) => {
    if (account !== null && !(await store.list()).some((a) => a.id === account && a.host === GITHUB_HOST)) throw new NoSuchAccountError(account);
    await set();
    void pulls.accountsChanged().catch((error: unknown) => console.warn("github prs: poll after a choice of account failed", error));
    return accounts();
  };

  app.openapi(accountsRoute, async (c) => c.json(await accounts(), 200));
  app.openapi(pickOwnerRoute, async (c) => {
    const { host, owner } = c.req.valid("param");
    names(host, owner);
    const { account } = c.req.valid("json");
    return c.json(await choose(account, () => picks.setOwner(GITHUB_HOST, owner, account)), 200);
  });
  app.openapi(pickRepoRoute, async (c) => {
    const { host, owner, name } = c.req.valid("param");
    names(host, owner, name);
    const { account } = c.req.valid("json");
    return c.json(await choose(account, () => picks.setRepo(GITHUB_HOST, owner, name, account)), 200);
  });

  const pr = (c: Context) => {
    const { owner, name, number } = prParams(c);
    return { repo: `${owner}/${name}`, number };
  };
  /** Sends once under the request's key; the route and everything sent are what the key stands for. */
  const keyed = async <T>(c: Context, route: { method: string; path: string }, request: object, send: () => Promise<T>): Promise<T> => {
    const key = c.req.header("idempotency-key");
    if (key === undefined) throw new KeyRequiredError();
    if (key.length === 0 || key.length > IDEMPOTENCY_KEY_MAX) throw new BadRequest(`Idempotency-Key must be 1 to ${IDEMPOTENCY_KEY_MAX} characters`);
    const { body } = await once.run({ route: `${route.method.toUpperCase()} ${route.path}`, key, request }, async () => ({ status: 200, body: await send() }));
    return body;
  };

  app.openapi(commentRoute, async (c) => {
    const { repo, number } = pr(c);
    const { body } = c.req.valid("json");
    return c.json(await keyed(c, commentRoute, { repo, number, body }, () => writes.comment(repo, number, body)), 201);
  });
  app.openapi(replyRoute, async (c) => {
    const { repo, number } = pr(c);
    const { threadId } = c.req.valid("param");
    const { body } = c.req.valid("json");
    return c.json(await keyed(c, replyRoute, { repo, number, threadId, body }, () => writes.reply(repo, number, threadId, body)), 201);
  });
  app.openapi(resolveRoute, async (c) => {
    const { repo, number } = pr(c);
    await writes.resolve(repo, number, c.req.valid("param").threadId);
    return c.json({ resolved: true as const }, 200);
  });
  app.openapi(rerunRoute, async (c) => {
    const { repo, number } = pr(c);
    const { runIds } = c.req.valid("json");
    return c.json({ rerun: await keyed(c, rerunRoute, { repo, number, runIds: runIds ?? null }, () => writes.rerun(repo, number, runIds)) }, 202);
  });
  app.openapi(patchRoute, async (c) => {
    const { repo, number } = pr(c);
    return c.json(await writes.patch(repo, number, c.req.valid("query").path), 200);
  });
  return app;
}
