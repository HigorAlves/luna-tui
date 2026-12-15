import { TestPipeline } from "@hardness/testing/pipeline";
import type { IssueHit, OpenPrInput, PrDetail, PrLink } from "@hardness/contracts";
import { mkdirSync, mkdtempSync, realpathSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { GitHubError } from "@hardness/application/shared";
import { OctokitGitHub, type OctokitLike } from "@adapters/github/octokit.ts";
import { Pipeline } from "@hardness/application/pipeline";
import { OutsideReposError, PrDesk, type PrDeskPort, PushFailedError } from "@hardness/application/github";
import { GitHubPulls, NoPullError } from "@hardness/application/github";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
import { fakeGitHub } from "@hardness/testing/github";
import { createApp } from "../../../app.ts";
import { Bus } from "../../../bus.ts";

let db: DataSource;
let pipeline: Pipeline;

beforeAll(async () => {
  db = await freshTestDatabase();
});
afterAll(async () => {
  await db.destroy();
});
beforeEach(async () => {
  await db.query("truncate tasks cascade");
  pipeline = new TestPipeline(db, new StubStages().runnerFor, { inline: true });
});

const detail: PrDetail = {
  repo: "o/a",
  number: 7,
  state: "open",
  facts: {
    repo: "o/a",
    number: 7,
    title: "PR 7",
    url: "https://github.com/o/a/pull/7",
    author: "me",
    mine: true,
    reviewRequested: false,
    isDraft: true,
    headRef: "feat/7",
    baseRef: "main",
    fromFork: false,
    reviewDecision: null,
    mergeable: "MERGEABLE",
    mergeState: "DRAFT",
    checks: { state: "none", passed: 0, total: 0, failed: [], all: [] },
    unresolvedThreads: 0,
    updatedAt: "2026-11-27T10:00:00Z",
    createdAt: "2026-11-26T10:00:00Z",
    reviewRequestedAt: null,
    threadsComplete: true,
    headSha: null,
    headCommittedAt: null,
    myReview: null,
    updatedSinceMyReview: false,
    nodeId: null,
    body: null,
  },
  threads: [{ id: "T1", path: "a.ts", line: 3, resolved: false, outdated: false, comments: [{ author: "r", body: "why?", at: "2026-11-27T09:00:00Z" }] }],
  reviews: [{ author: "r", state: "COMMENTED", at: "2026-11-27T09:00:00Z" }],
  files: [{ path: "a.ts", additions: 3, deletions: 1 }],
};

/** A fake desk: fixed answers, and a log of what the routes asked. */
function fakeDesk(): PrDeskPort & { did: string[] } {
  const did: string[] = [];
  return {
    did,
    async detail(repo, number) {
      if (number !== 7) throw new NoPullError(repo, number);
      return detail;
    },
    async light(repo, number) {
      if (number !== 7) throw new NoPullError(repo, number);
      return { state: detail.state, facts: detail.facts };
    },
    async ready(repo, number) {
      if (number === 8) throw new GitHubError("marking o/a#8 ready failed (422): not a draft", 422);
      did.push(`ready ${repo}#${number}`);
    },
    async lookup(_repo, branch): Promise<PrLink | null> {
      return branch === "feat/7" ? { url: "https://github.com/o/a/pull/7", number: 7, isDraft: true } : null;
    },
    async search(repo, kind, query): Promise<IssueHit[]> {
      did.push(`search ${repo} ${kind} ${query}`);
      return [{ number: 4, title: "Crash on open", url: "https://github.com/o/a/issues/4", state: "open", author: "r" }];
    },
    async openPr(input: OpenPrInput): Promise<PrLink> {
      if (!input.path.startsWith("/repos/")) throw new OutsideReposError(input.path, "/repos");
      if (input.branch === "rejected") throw new PushFailedError("git push failed: rejected");
      did.push(`open ${input.path} ${input.branch} draft=${input.draft}`);
      return { url: "https://github.com/o/a/pull/9", number: 9, isDraft: input.draft };
    },
    async openBranch(input) {
      return { url: "https://github.com/o/a/pull/9", number: 9, isDraft: input.draft };
    },
    async cloneByName() {
      return { slug: "o/b", dest: "/repos/b" };
    },
    async cloneDest(dest) {
      if (!dest.startsWith("/repos/")) throw new OutsideReposError(dest, "/repos");
      return dest;
    },
    async inside(path) {
      if (!path.startsWith("/repos/")) throw new OutsideReposError(path, "/repos");
      return path;
    },
  };
}

const post = (body: unknown) => ({ method: "POST", body: JSON.stringify(body), headers: { "content-type": "application/json" } });

describe("one PR on demand over HTTP", () => {
  it("serves a PR's detail, and 404s one GitHub no longer shows", async () => {
    const app = createApp({ db, pipeline, bus: new Bus(), prDesk: fakeDesk() });
    const got = await app.request("/github/prs/o/a/7");
    expect(got.status).toBe(200);
    expect(await got.json()).toMatchObject({ number: 7, state: "open", threads: [{ id: "T1" }], files: [{ path: "a.ts" }] });
    const missing = await app.request("/github/prs/o/a/9");
    expect(missing.status).toBe(404);
    expect(await missing.json()).toMatchObject({ error: "no_pull" });
  });

  it("marks a draft ready, and answers GitHub's refusal in its words", async () => {
    const desk = fakeDesk();
    const app = createApp({ db, pipeline, bus: new Bus(), prDesk: desk });
    const ready = await app.request("/github/prs/o/a/7/ready", post({}));
    expect(ready.status).toBe(200);
    expect(await ready.json()).toEqual({ ready: true });
    expect(desk.did).toEqual(["ready o/a#7"]);
    const refused = await app.request("/github/prs/o/a/8/ready", post({}));
    expect(refused.status).toBe(502);
    expect(await refused.json()).toMatchObject({ error: "github_failed" });
  });

  it("finds a branch's PR, or answers null", async () => {
    const app = createApp({ db, pipeline, bus: new Bus(), prDesk: fakeDesk() });
    expect(await (await app.request("/github/prs/lookup?repo=o/a&branch=feat/7")).json()).toEqual({ pr: { url: "https://github.com/o/a/pull/7", number: 7, isDraft: true } });
    expect(await (await app.request("/github/prs/lookup?repo=o/a&branch=feat/none")).json()).toEqual({ pr: null });
    expect((await app.request("/github/prs/lookup?repo=nope&branch=x")).status).toBe(400);
  });

  it("searches a repository's PRs or issues", async () => {
    const desk = fakeDesk();
    const app = createApp({ db, pipeline, bus: new Bus(), prDesk: desk });
    const got = await app.request("/github/search?repo=o/a&kind=issue&q=crash");
    expect(got.status).toBe(200);
    expect(await got.json()).toEqual({ items: [{ number: 4, title: "Crash on open", url: "https://github.com/o/a/issues/4", state: "open", author: "r" }] });
    expect(desk.did).toEqual(["search o/a issue crash"]);
    expect((await app.request("/github/search?repo=o/a&kind=wiki&q=x")).status).toBe(400);
  });

  it("pushes a branch and opens its PR; refuses a folder the machine can't see, and says why a push failed", async () => {
    const desk = fakeDesk();
    const app = createApp({ db, pipeline, bus: new Bus(), prDesk: desk });
    const opened = await app.request("/github/pr", post({ path: "/repos/a", branch: "feat/x", title: "Feat" }));
    expect(opened.status).toBe(201);
    expect(await opened.json()).toEqual({ url: "https://github.com/o/a/pull/9", number: 9, isDraft: false });
    expect(desk.did).toEqual(["open /repos/a feat/x draft=false"]);
    const outside = await app.request("/github/pr", post({ path: "/elsewhere/a", branch: "feat/x", title: "Feat" }));
    expect(outside.status).toBe(400);
    expect(await outside.json()).toMatchObject({ error: "outside_repos" });
    const rejected = await app.request("/github/pr", post({ path: "/repos/a", branch: "rejected", title: "Feat" }));
    expect(rejected.status).toBe(422);
    expect(await rejected.json()).toMatchObject({ error: "push_failed", message: "git push failed: rejected" });
    expect((await app.request("/github/pr", post({ path: "/repos/a", branch: "has space", title: "Feat" }))).status).toBe(400);
    // A branch git would read as an option (`--mirror` deletes the remote's other branches) never reaches git.
    for (const branch of ["--mirror", "-f", "a..b", "feat/", "x.lock"]) {
      expect((await app.request("/github/pr", post({ path: "/repos/a", branch, title: "Feat" }))).status, branch).toBe(400);
    }
    expect(desk.did).toEqual(["open /repos/a feat/x draft=false"]);
  });

  it("refuses a clone into a folder outside the one the machine sees, a `..` name included", async () => {
    const pulls = { clone: async () => undefined } as never;
    const app = createApp({ db, pipeline, bus: new Bus(), prDesk: new PrDesk({ github: fakeGitHub(), reposDir: "/repos" }), pulls });
    for (const dest of ["/elsewhere/b", "/repos/..", "/repos/a/.."]) {
      const got = await app.request("/github/clone", post({ repo: "o/b", dest }));
      expect(got.status, dest).toBe(400);
      expect(await got.json()).toMatchObject({ error: "outside_repos" });
    }
  });

  it("clones nothing through a symlink and `..`, and says a missing parent is missing", async () => {
    const root = realpathSync(mkdtempSync(join(tmpdir(), "clone-")));
    const reposDir = join(root, "repos");
    mkdirSync(join(root, "out", "deep"), { recursive: true });
    mkdirSync(reposDir);
    symlinkSync(join(root, "out", "deep"), join(reposDir, "link"));
    const ran: string[][] = [];
    const pulls = new GitHubPulls({
      github: fakeGitHub(),
      process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) },
      intervalMs: 1,
      allIntervalMs: 1,
      resolveRepo: async () => null,
      findTask: async () => null,
      publish: () => {},
      publishAll: () => {},
      exec: async (_command, args) => (ran.push(args), { code: 0, stdout: "", stderr: "" }),
    });
    const app = createApp({ db, pipeline, bus: new Bus(), pulls, prDesk: new PrDesk({ github: fakeGitHub(), reposDir }) });
    const escape = await app.request("/github/clone", post({ repo: "o/b", dest: `${reposDir}/link/../x` }));
    expect(escape.status).toBe(400);
    expect(await escape.json()).toMatchObject({ error: "outside_repos" });
    const missing = await app.request("/github/clone", post({ repo: "o/b", dest: `${reposDir}/missing/x` }));
    expect(missing.status).toBe(400);
    expect(await missing.json()).toMatchObject({ error: "invalid_request", message: expect.stringContaining("parent") });
    expect(ran).toEqual([]);
  });

  it("answers 404 for every desk route when the machine has none", async () => {
    const app = createApp({ db, pipeline, bus: new Bus() });
    expect((await app.request("/github/prs/o/a/7")).status).toBe(404);
    expect((await app.request("/github/search?repo=o/a&kind=pr&q=x")).status).toBe(404);
  });

  it("says on /health which folder the machine sees, for a client's clone and push", async () => {
    const app = createApp({ db, pipeline, bus: new Bus(), reposDir: "/Users/me/Developer" });
    expect(await (await app.request("/health")).json()).toMatchObject({ ok: true, reposDir: "/Users/me/Developer" });
  });
});

describe("a GraphQL refusal, which carries no HTTP status", () => {
  /** What Octokit throws for a GraphQL answer with errors. */
  const refusing = (type: string | undefined, message: string) => {
    const throws = async () => {
      throw Object.assign(new Error(`Request failed due to following response errors:\n - ${message}`), { name: "GraphqlResponseError", errors: [{ type, message }] });
    };
    const github = new OctokitGitHub({ graphql: throws, rest: { users: { getAuthenticated: async () => ({ data: { login: "me" } }) }, teams: {} }, paginate: async () => [] } as unknown as OctokitLike);
    return createApp({ db, pipeline, bus: new Bus(), prDesk: new PrDesk({ github, reposDir: "/r" }) });
  };
  const answer = async (type: string | undefined, message: string) => {
    const got = await refusing(type, message).request("/github/prs/o/a/9");
    return [got.status, ((await got.json()) as { error: string }).error];
  };

  it("404s a PR that is not there", async () => {
    expect(await answer("NOT_FOUND", "Could not resolve to a PullRequest with the number of 9.")).toEqual([404, "no_pull"]);
  });

  it("429s a spent budget", async () => {
    expect(await answer("RATE_LIMITED", "API rate limit exceeded")).toEqual([429, "github_rate_limited"]);
    expect(await answer("RATE_LIMIT", "slow down")).toEqual([429, "github_rate_limited"]);
  });

  it("502s anything else as GitHub's refusal", async () => {
    expect(await answer("FORBIDDEN", "Resource not accessible by personal access token")).toEqual([502, "github_failed"]);
    expect(await answer(undefined, "Something went wrong")).toEqual([502, "github_failed"]);
  });
});
