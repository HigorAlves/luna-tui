import { TestPipeline } from "@hardness/testing/pipeline";
import type { PrSnapshot, PullRequest } from "@hardness/contracts";
import type { DataSource } from "typeorm";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { GitHubError } from "@hardness/application/shared";
import { Pipeline } from "@hardness/application/pipeline";
import { PrBusyError } from "@hardness/application/github";
import { CloneError, NoPullError, NotReadyError, type PullsPort } from "@hardness/application/github";
import { StubStages } from "@hardness/application/pipeline";
import { freshTestDatabase } from "@hardness/testing/database";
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

const pr = (number: number, split: PullRequest["split"]): PullRequest => ({
  repo: "o/a",
  number,
  title: `PR ${number}`,
  url: `https://github.com/o/a/pull/${number}`,
  author: "me",
  mine: true,
  reviewRequested: false,
  isDraft: false,
  headRef: `feat/${number}`,
  baseRef: "main",
  fromFork: false,
  reviewDecision: "APPROVED",
  mergeable: "MERGEABLE",
  mergeState: "CLEAN",
  checks: { state: "success", passed: 1, total: 1, failed: [], all: [{ name: "build", state: "SUCCESS", url: null }] },
  unresolvedThreads: 0,
  split,
  localPath: "/r/a",
  task: null,
  updatedAt: "2026-10-27T10:00:00Z",
  createdAt: "2026-10-26T10:00:00Z",
  reviewRequestedAt: null,
  threadsComplete: true,
  actions: [],
  headSha: null,
  headCommittedAt: null,
  myReview: null,
  updatedSinceMyReview: false,
  nodeId: null,
  body: null,
});

/** A fake poller: a fixed snapshot, and a log of what the routes asked it to do. */
function fakePulls(prs: PullRequest[], everyPr: PullRequest[] = prs): PullsPort & { did: string[] } {
  const snapshot: PrSnapshot = { prs, polledAt: "2026-10-27T10:00:00Z", error: null };
  const all: PrSnapshot = { prs: everyPr, polledAt: "2026-10-27T10:05:00Z", error: null };
  const did: string[] = [];
  return {
    did,
    get snapshot() {
      return snapshot;
    },
    get all() {
      return all;
    },
    async pollOnce() {
      did.push("poll");
      return snapshot;
    },
    async pollAllOnce() {
      did.push("poll all");
      return all;
    },
    refreshAll() {
      did.push("refresh all");
      return all;
    },
    async merge(repo, number) {
      const found = prs.find((p) => p.repo === repo && p.number === number);
      if (!found || found.split !== "ready_to_merge") throw new NotReadyError(repo, number);
      did.push(`merge ${repo}#${number}`);
    },
    async close(repo, number) {
      const found = prs.find((p) => p.repo === repo && p.number === number);
      if (!found) throw new NoPullError(repo, number);
      if (found.task) throw new PrBusyError(repo, number, found.task.id);
      did.push(`close ${repo}#${number}`);
    },
    async clone(repo, dest) {
      if (!dest.startsWith("/")) throw new CloneError("dest must be an absolute path");
      did.push(`clone ${repo} ${dest}`);
    },
  };
}

const post = (body: unknown) => ({ method: "POST", body: JSON.stringify(body), headers: { "content-type": "application/json" } });

describe("the PR inbox over HTTP", () => {
  it("serves the snapshot and polls on demand", async () => {
    const pulls = fakePulls([pr(1, "ready_to_merge")]);
    const app = createApp({ db, pipeline, bus: new Bus(), pulls });
    const got = await app.request("/github/prs");
    expect(got.status).toBe(200);
    expect(await got.json()).toMatchObject({ prs: [{ number: 1, split: "ready_to_merge" }], error: null });
    const refreshed = await app.request("/github/prs/refresh", { method: "POST" });
    expect(refreshed.status).toBe(200);
    expect(pulls.did).toEqual(["poll"]);
  });

  it("serves every open PR in your repos beside the inbox, and polls it on demand", async () => {
    const pulls = fakePulls([pr(1, "ready_to_merge")], [pr(1, "ready_to_merge"), { ...pr(7, "mine"), repo: "org/b", author: "them", mine: false }]);
    const app = createApp({ db, pipeline, bus: new Bus(), pulls });
    const inbox = await app.request("/github/prs");
    expect(((await inbox.json()) as PrSnapshot).prs).toHaveLength(1);
    const got = await app.request("/github/prs/all");
    expect(got.status).toBe(200);
    expect(await got.json()).toMatchObject({ prs: [{ number: 1 }, { number: 7, repo: "org/b" }], polledAt: "2026-10-27T10:05:00Z", error: null });
    // The poll reads every repo and takes a while: the refresh starts it and answers 202 with the list as it stands.
    const refreshed = await app.request("/github/prs/all/refresh", { method: "POST" });
    expect(refreshed.status).toBe(202);
    expect(((await refreshed.json()) as PrSnapshot).prs).toHaveLength(2);
    expect(pulls.did).toEqual(["refresh all"]);
  });

  it("merges only a ready PR", async () => {
    const pulls = fakePulls([pr(1, "ready_to_merge"), pr(2, "ci_running")]);
    const app = createApp({ db, pipeline, bus: new Bus(), pulls });
    const merged = await app.request("/github/prs/o/a/1/merge", post({}));
    expect(merged.status).toBe(200);
    expect(await merged.json()).toEqual({ merged: true });
    const refused = await app.request("/github/prs/o/a/2/merge", post({}));
    expect(refused.status).toBe(409);
    expect(await refused.json()).toMatchObject({ error: "not_ready" });
    expect(pulls.did).toEqual(["merge o/a#1"]);
  });

  it("closes a PR without a task, refuses one a task is working on, and 404s an unknown one", async () => {
    const busy = { ...pr(2, "ci_failed"), task: { id: "abcdef123456", state: "implementing", route: "ci_fix" as const } };
    const pulls = fakePulls([pr(1, "mine"), busy]);
    const app = createApp({ db, pipeline, bus: new Bus(), pulls });
    const closed = await app.request("/github/prs/o/a/1/close", post({}));
    expect(closed.status).toBe(200);
    expect(await closed.json()).toEqual({ closed: true });
    expect((await app.request("/github/prs/o/a/2/close", post({}))).status).toBe(409);
    const missing = await app.request("/github/prs/o/a/9/close", post({}));
    expect(missing.status).toBe(404);
    expect(await missing.json()).toMatchObject({ error: "no_pull" });
    expect(pulls.did).toEqual(["close o/a#1"]);
  });

  it("starts a clone and rejects a bad destination or repo", async () => {
    const pulls = fakePulls([]);
    const app = createApp({ db, pipeline, bus: new Bus(), pulls });
    const started = await app.request("/github/clone", post({ repo: "o/b", dest: "/r/b" }));
    expect(started.status).toBe(202);
    expect(await started.json()).toEqual({ repo: "o/b", dest: "/r/b", cloning: true });
    expect((await app.request("/github/clone", post({ repo: "o/b", dest: "r/b" }))).status).toBe(400);
    expect((await app.request("/github/clone", post({ repo: "nope", dest: "/r/b" }))).status).toBe(400);
  });

  it("answers GitHub's own refusals in its words, never as the machine failing", async () => {
    const refusing = (error: GitHubError): PullsPort => ({ ...fakePulls([pr(1, "ready_to_merge")]), merge: async () => Promise.reject(error) });
    const answer = async (error: GitHubError) => {
      const app = createApp({ db, pipeline, bus: new Bus(), pulls: refusing(error) });
      const got = await app.request("/github/prs/o/a/1/merge", post({}));
      return { status: got.status, body: (await got.json()) as { error: string; message: string } };
    };
    expect(await answer(new GitHubError("merging o/a#1 failed (422): Base branch was modified", 422))).toEqual({
      status: 502,
      body: { error: "github_failed", message: "merging o/a#1 failed (422): Base branch was modified" },
    });
    expect((await answer(new GitHubError("merging o/a#1 failed (401): Bad credentials", 401))).body.error).toBe("github_unauthorized");
    const limited = await answer(new GitHubError("merging o/a#1 failed (403): API rate limit exceeded", 403));
    expect(limited).toMatchObject({ status: 429, body: { error: "github_rate_limited" } });
    expect((await answer(new GitHubError("merging o/a#1 failed (429): slow down", 429))).status).toBe(429);
    // An error the machine raised itself, with no status from GitHub, is still the machine failing.
    expect((await answer(new GitHubError("GitHub answered no data"))).status).toBe(500);
  });

  it("answers 404 for the inbox when the poller is off", async () => {
    const app = createApp({ db, pipeline, bus: new Bus() });
    expect((await app.request("/github/prs")).status).toBe(404);
    expect((await app.request("/github/prs/all")).status).toBe(404);
  });
});
