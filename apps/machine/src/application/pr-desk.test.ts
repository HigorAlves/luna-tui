import { mkdirSync, mkdtempSync, realpathSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { PrNode } from "../domain/pull-request.ts";
import { fakeGitHub } from "../test/github.ts";
import { OutsideReposError, PrDesk, PushFailedError } from "./pr-desk.ts";
import { NoPullError } from "./pulls.ts";

const node = (number: number): PrNode => ({
  number,
  title: `PR ${number}`,
  url: `https://github.com/o/a/pull/${number}`,
  isDraft: false,
  updatedAt: "2026-11-27T10:00:00Z",
  baseRefName: "main",
  headRefName: `feat/${number}`,
  author: { login: "me" },
  headRepository: { nameWithOwner: "o/a" },
  reviewDecision: null,
  mergeable: "MERGEABLE",
  reviewRequests: { nodes: [] },
  reviewThreads: { nodes: [] },
  commits: { nodes: [{ commit: { statusCheckRollup: null } }] },
});

function repos() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "desk-")));
  const inside = join(root, "Developer", "a");
  mkdirSync(inside, { recursive: true });
  const outside = join(root, "elsewhere");
  mkdirSync(outside);
  return { reposDir: join(root, "Developer"), inside, outside, root };
}

describe("PrDesk.detail: one PR read now, for a client's PR tab", () => {
  it("reads its facts, state, threads with the resolved ones, reviews and files", async () => {
    const github = fakeGitHub({
      viewer: async () => ({ login: "me", teams: [] }),
      prFacts: async () => node(7),
      prMerged: async () => ({ merged: false, mergedSha: null, state: "open", mergedAt: null }),
      prThreads: async () => [{ id: "T1", path: "a.ts", line: 3, resolved: false, outdated: false, comments: [{ id: 1, author: "r", body: "why?", at: "2026-11-27T09:00:00Z", association: "MEMBER" }] }],
      prReviews: async () => [{ author: "r", state: "CHANGES_REQUESTED", commitId: "abc", at: "2026-11-27T09:00:00Z", association: "MEMBER" }],
      prFiles: async () => [{ path: "a.ts", additions: 3, deletions: 1 }],
    });
    const desk = new PrDesk({ github, reposDir: "/r" });
    const got = await desk.detail("o/a", 7);
    expect(got).toMatchObject({
      repo: "o/a",
      number: 7,
      state: "open",
      facts: { number: 7, title: "PR 7", mine: true },
      threads: [{ id: "T1", path: "a.ts", line: 3, resolved: false, outdated: false, comments: [{ author: "r", body: "why?", at: "2026-11-27T09:00:00Z" }] }],
      reviews: [{ author: "r", state: "CHANGES_REQUESTED", at: "2026-11-27T09:00:00Z" }],
      files: [{ path: "a.ts", additions: 3, deletions: 1 }],
    });
    expect(github.calls.find((c) => c[0] === "prThreads")).toEqual(["prThreads", "o/a", 7, { includeResolved: true }]);
  });

  it("says merged for a merged PR, and 404s one GitHub no longer shows", async () => {
    const merged = fakeGitHub({
      viewer: async () => ({ login: "me", teams: [] }),
      prFacts: async () => node(7),
      prMerged: async () => ({ merged: true, mergedSha: "abc", state: "closed", mergedAt: "2026-11-27T09:00:00Z" }),
      prThreads: async () => [],
      prReviews: async () => [],
      prFiles: async () => [],
    });
    expect((await new PrDesk({ github: merged, reposDir: "/r" }).detail("o/a", 7)).state).toBe("merged");
    const gone = fakeGitHub({ viewer: async () => ({ login: "me", teams: [] }), prFacts: async () => null });
    await expect(new PrDesk({ github: gone, reposDir: "/r" }).detail("o/a", 9)).rejects.toBeInstanceOf(NoPullError);
  });
});

describe("PrDesk: ready, lookup, search", () => {
  it("marks a draft ready and polls the inbox again", async () => {
    const polled: string[] = [];
    const github = fakeGitHub({ markPrReady: async () => undefined });
    await new PrDesk({ github, reposDir: "/r", repoll: async () => void polled.push("poll") }).ready("o/a", 7);
    expect(github.calls).toEqual([["markPrReady", "o/a", 7]]);
    expect(polled).toEqual(["poll"]);
  });

  it("finds a branch's open PR, or none", async () => {
    const github = fakeGitHub({ findPr: async (_slug, branch) => (branch === "feat/x" ? { url: "https://github.com/o/a/pull/3", number: 3, isDraft: true } : null) });
    const desk = new PrDesk({ github, reposDir: "/r" });
    expect(await desk.lookup("o/a", "feat/x")).toEqual({ url: "https://github.com/o/a/pull/3", number: 3, isDraft: true });
    expect(await desk.lookup("o/a", "feat/y")).toBeNull();
  });

  it("searches a repository's PRs or issues", async () => {
    const github = fakeGitHub({ searchIssues: async () => [{ number: 4, title: "Crash on open", url: "https://github.com/o/a/issues/4", state: "open", author: "r" }] });
    expect(await new PrDesk({ github, reposDir: "/r" }).search("o/a", "issue", "crash")).toEqual([{ number: 4, title: "Crash on open", url: "https://github.com/o/a/issues/4", state: "open", author: "r" }]);
    expect(github.calls).toEqual([["searchIssues", "o/a", "issue", "crash"]]);
  });
});

describe("PrDesk.openPr: push a local branch and open its PR", () => {
  it("pushes, opens the PR on the checkout's own repository, and hands back a PR that is already open", async () => {
    const { reposDir, inside } = repos();
    const pushed: string[] = [];
    const github = fakeGitHub({
      defaultBranch: async () => "main",
      findPr: async () => null,
      openPr: async (_slug, pr) => ({ url: "https://github.com/o/a/pull/5", number: 5, isDraft: pr.draft }),
    });
    const desk = new PrDesk({ github, reposDir, originOf: async () => "o/a", push: async (branch, cwd) => {
      pushed.push(`${branch}@${cwd}`);
      return null;
    } });
    const got = await desk.openPr({ path: inside, branch: "feat/x", title: "Feat", body: "Body", draft: false });
    expect(got).toEqual({ url: "https://github.com/o/a/pull/5", number: 5, isDraft: false });
    expect(pushed).toEqual([`feat/x@${inside}`]);
    expect(github.calls.find((c) => c[0] === "openPr")).toEqual(["openPr", "o/a", { title: "Feat", body: "Body", head: "feat/x", draft: false }]);
    const existing = fakeGitHub({ defaultBranch: async () => "main", findPr: async () => ({ url: "https://github.com/o/a/pull/2", number: 2, isDraft: false }) });
    const again = new PrDesk({ github: existing, reposDir, originOf: async () => "o/a", push: async () => null });
    expect(await again.openPr({ path: inside, branch: "feat/x", title: "Feat", body: "Body", draft: false })).toMatchObject({ number: 2 });
  });

  it("refuses a folder outside the repositories the machine sees, a symlink out included, and says why a push failed", async () => {
    const { reposDir, inside, outside, root } = repos();
    const github = fakeGitHub({ defaultBranch: async () => "main", findPr: async () => null });
    const desk = new PrDesk({ github, reposDir, originOf: async () => "o/a", push: async () => "git push failed: rejected" });
    await expect(desk.openPr({ path: outside, branch: "b", title: "t", body: "", draft: false })).rejects.toBeInstanceOf(OutsideReposError);
    const link = join(reposDir, "sneaky");
    symlinkSync(join(root, "elsewhere"), link);
    await expect(desk.openPr({ path: link, branch: "b", title: "t", body: "", draft: false })).rejects.toBeInstanceOf(OutsideReposError);
    await expect(desk.openPr({ path: inside, branch: "b", title: "t", body: "", draft: false })).rejects.toThrow(PushFailedError);
  });

  it("never hands git a branch it would read as an option, and refuses a sibling folder sharing the name's start", async () => {
    const { reposDir, root } = repos();
    const pushed: string[] = [];
    const desk = new PrDesk({ github: fakeGitHub({ findPr: async () => null }), reposDir, originOf: async () => "o/a", push: async (b) => { pushed.push(b); return null; } });
    await expect(desk.openPr({ path: join(reposDir, "a"), branch: "--mirror", title: "t", body: "", draft: false })).rejects.toThrow(PushFailedError);
    expect(pushed).toEqual([]);
    mkdirSync(join(root, "Developer2"));
    await expect(desk.inside(join(root, "Developer2"))).rejects.toBeInstanceOf(OutsideReposError);
    await expect(desk.inside(join(reposDir, "a", "..", ".."))).rejects.toBeInstanceOf(OutsideReposError);
  });

  it("refuses a folder with no GitHub origin", async () => {
    const { reposDir, inside } = repos();
    const desk = new PrDesk({ github: fakeGitHub(), reposDir, originOf: async () => null, push: async () => null });
    await expect(desk.openPr({ path: inside, branch: "b", title: "t", body: "", draft: false })).rejects.toThrow(/no GitHub origin/);
  });
});

describe("PrDesk.openPr: refused before anything is pushed", () => {
  const input = { title: "Feat", body: "", draft: false };
  const setup = (defaultBranch: () => Promise<string | null> = async () => "trunk") => {
    const { reposDir, inside } = repos();
    const pushed: string[] = [];
    const github = fakeGitHub({ defaultBranch, findPr: async () => null, openPr: async () => ({ url: "u", number: 1, isDraft: false }) });
    const desk = new PrDesk({ github, reposDir, originOf: async () => "o/a", push: async (branch) => (pushed.push(branch), null) });
    return { desk, inside, pushed };
  };

  it("refuses the default branch, however it is spelled, and HEAD", async () => {
    const { desk, inside, pushed } = setup();
    for (const branch of ["trunk", "Trunk", "HEAD", "head", "@", "refs/heads/trunk", "heads/trunk", "+trunk"]) {
      await expect(desk.openPr({ ...input, path: inside, branch }), branch).rejects.toBeInstanceOf(PushFailedError);
    }
    expect(pushed).toEqual([]);
  });

  it("refuses a branch that is its own base", async () => {
    const { desk, inside, pushed } = setup();
    await expect(desk.openPr({ ...input, path: inside, branch: "release", base: "release" })).rejects.toThrow(/base/);
    expect(pushed).toEqual([]);
  });

  it("pushes nothing when the default branch cannot be read", async () => {
    for (const unread of [async () => null, async () => Promise.reject(new Error("boom"))]) {
      const { desk, inside, pushed } = setup(unread);
      await expect(desk.openPr({ ...input, path: inside, branch: "feat/x" })).rejects.toThrow();
      expect(pushed).toEqual([]);
    }
  });
});

describe("PrDesk.cloneDest: where a clone may be made", () => {
  const setup = () => {
    const { reposDir, root, inside, outside } = repos();
    const desk = new PrDesk({ github: fakeGitHub(), reposDir });
    return { desk, reposDir, root, inside, outside };
  };

  it("takes a plain folder under the repositories, one whose parent is missing included", async () => {
    const { desk, reposDir } = setup();
    expect(await desk.cloneDest(join(reposDir, "new"))).toBe(join(reposDir, "new"));
    // A parent that is not there is the clone's to refuse, in its own words: it is not "outside".
    expect(await desk.cloneDest(join(reposDir, "missing", "new"))).toBe(join(reposDir, "missing", "new"));
  });

  it("refuses a path git would walk differently than it reads: `..` after a symlink out", async () => {
    const { desk, reposDir, outside } = setup();
    mkdirSync(join(outside, "deep"));
    symlinkSync(join(outside, "deep"), join(reposDir, "link"));
    for (const dest of [`${reposDir}/link/../x`, `${reposDir}/a/./x`, `${reposDir}/x/`, `${reposDir}//x`, "relative/x"]) {
      await expect(desk.cloneDest(dest), dest).rejects.toBeInstanceOf(OutsideReposError);
    }
  });

  it("refuses a folder that resolves outside: through a symlinked parent, a symlink itself, or a missing parent out there", async () => {
    const { desk, reposDir, outside, root } = setup();
    symlinkSync(outside, join(reposDir, "out"));
    symlinkSync(join(root, "nowhere"), join(reposDir, "dangling"));
    for (const dest of [join(reposDir, "out", "x"), join(reposDir, "out"), join(reposDir, "dangling"), join(outside, "missing", "x"), join(root, "x"), reposDir]) {
      await expect(desk.cloneDest(dest), dest).rejects.toBeInstanceOf(OutsideReposError);
    }
  });
});

describe("PrDesk.openPr: two asks for one branch", () => {
  it("shares the one in flight, and asks again once it has ended", async () => {
    const { reposDir, inside } = repos();
    let open: { url: string; number: number; isDraft: boolean } | null = null;
    let creates = 0;
    const pushed: string[] = [];
    const github = fakeGitHub({
      defaultBranch: async () => "main",
      findPr: async () => open,
      openPr: async () => {
        await new Promise((resolve) => setTimeout(resolve, 5));
        if (open) throw new Error("422 a pull request already exists");
        creates++;
        return (open = { url: "u", number: 5, isDraft: false });
      },
    });
    const desk = new PrDesk({ github, reposDir, originOf: async () => "o/a", push: async (branch) => (pushed.push(branch), null) });
    const input = { path: inside, branch: "feat/x", title: "t", body: "", draft: false };
    const [a, b] = await Promise.all([desk.openPr(input), desk.openPr(input)]);
    expect([a.number, b.number, creates, pushed.length]).toEqual([5, 5, 1, 1]);
    expect((await desk.openPr(input)).number).toBe(5);
    expect(pushed).toHaveLength(2);
  });
});
