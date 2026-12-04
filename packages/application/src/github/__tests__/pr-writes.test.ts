import { describe, expect, it } from "vitest";

import { fakeGitHub } from "@hardness/testing/github";
import { GitHubError, NoAccountError } from "@application/shared/github.ts";
import { NoFileInPrError, NoRunError, NoThreadError, PrWrites, RefusedBodyError } from "../pr-writes.ts";
import { NoPullError } from "../pulls.ts";
import { refusedBeforeSending } from "@application/ops/send-once.ts";

const link = (run: number, repo = "o/a") => `https://github.com/${repo}/actions/runs/${run}/job/1`;
const check = (name: string, state: string, url: string | null) => ({ name, state, link: url });

describe("PrWrites: a comment", () => {
  it("posts it on the PR and answers its id and address", async () => {
    const github = fakeGitHub({ commentOnIssue: async () => ({ id: "5", url: "u" }) });
    expect(await new PrWrites({ github }).comment("o/a", 3, "Hi")).toEqual({ id: "5", url: "u" });
    expect(github.calls).toEqual([["commentOnIssue", "o/a", 3, "Hi"]]);
  });

  it("never posts a lone /ship: that is the release approval", async () => {
    const github = fakeGitHub({ commentOnIssue: async () => {} });
    await expect(new PrWrites({ github }).comment("o/a", 3, " /SHIP\n")).rejects.toBeInstanceOf(RefusedBodyError);
    expect(github.calls).toEqual([]);
  });
});

describe("PrWrites: a thread, guarded by the PR it is on", () => {
  const on = (repo: string, number: number) => fakeGitHub({ threadPr: async () => ({ repo, number }), replyToThread: async () => ({ id: "7", url: "u" }), resolveThread: async () => {} });

  it("replies to and resolves a thread of that PR, whatever the case of its name, and polls after a resolve", async () => {
    const github = on("O/A", 3);
    const polled: string[] = [];
    const writes = new PrWrites({ github, repoll: async () => void polled.push("poll") });
    expect(await writes.reply("o/a", 3, "T1", "Done")).toEqual({ id: "7", url: "u" });
    await writes.resolve("o/a", 3, "T1");
    expect(github.calls.filter((c) => c[0] !== "threadPr")).toEqual([["replyToThread", "o/a", "T1", "Done"], ["resolveThread", "o/a", "T1"]]);
    expect(polled).toEqual(["poll"]);
  });

  it.each<[string, string, number]>([["another repository", "other/repo", 3], ["another PR", "o/a", 4]])("refuses a thread of %s: the account of one is never used to write in the other", async (_name, repo, number) => {
    const github = on(repo, number);
    const writes = new PrWrites({ github });
    await expect(writes.reply("o/a", 3, "T1", "Done")).rejects.toBeInstanceOf(NoThreadError);
    await expect(writes.resolve("o/a", 3, "T1")).rejects.toBeInstanceOf(NoThreadError);
    expect(github.replyToThread).not.toHaveBeenCalled();
    expect(github.resolveThread).not.toHaveBeenCalled();
  });

  it("refuses an id that is no thread", async () => {
    await expect(new PrWrites({ github: fakeGitHub({ threadPr: async () => null }) }).reply("o/a", 3, "x", "Done")).rejects.toBeInstanceOf(NoThreadError);
  });

  it("says no account is chosen before anything is written", async () => {
    const github = fakeGitHub({ threadPr: async () => Promise.reject(new NoAccountError("none")) });
    await expect(new PrWrites({ github }).resolve("o/a", 3, "T1")).rejects.toBeInstanceOf(NoAccountError);
  });
});

describe("PrWrites: re-running checks", () => {
  const github = (over: Parameters<typeof fakeGitHub>[0] = {}) =>
    fakeGitHub({
      prHeadSha: async () => "head",
      prChecks: async () => [check("lint", "FAILURE", link(1)), check("unit", "TIMED_OUT", link(2)), check("unit 2", "FAILURE", link(2)), check("build", "SUCCESS", link(3)), check("cla", "FAILURE", "https://cla.dev/x"), check("elsewhere", "FAILURE", link(9, "other/repo"))],
      rerunFailedJobs: async () => {},
      ...over,
    });
  const ran = (g: ReturnType<typeof fakeGitHub>) => g.calls.filter((c) => c[0] === "rerunFailedJobs").map((c) => c[2]);

  it("re-runs every failed run of the PR's head once, and no other repository's", async () => {
    const g = github();
    expect(await new PrWrites({ github: g }).rerun("o/a", 3)).toEqual(["1", "2"]);
    expect(ran(g)).toEqual(["1", "2"]);
    expect(g.calls).toContainEqual(["prChecks", "o/a", "head"]);
  });

  it("re-runs only the runs named, and refuses one that is not on the PR's head", async () => {
    const g = github();
    expect(await new PrWrites({ github: g }).rerun("o/a", 3, ["2", "2"])).toEqual(["2"]);
    await expect(new PrWrites({ github: g }).rerun("o/a", 3, ["1", "9"])).rejects.toBeInstanceOf(NoRunError);
    expect(ran(g)).toEqual(["2"]);
  });

  it("answers the runs that were re-run when another is refused, and the refusal when all are", async () => {
    const refuse = (id: string) => async (_slug: string, run: string) => {
      if (id === "*" || run === id) throw new GitHubError("already running", 403);
    };
    expect(await new PrWrites({ github: github({ rerunFailedJobs: refuse("1") }) }).rerun("o/a", 3)).toEqual(["2"]);
    await expect(new PrWrites({ github: github({ rerunFailedJobs: refuse("*") }) }).rerun("o/a", 3)).rejects.toThrow("already running");
  });

  it("says a re-run whose outcome is not known so, though another was refused before it: it may have run, so the key is not given back", async () => {
    let n = 0;
    const g = github({ rerunFailedJobs: async () => Promise.reject(++n === 1 ? new GitHubError("already running", 403) : new GitHubError("bad gateway", 502)) });
    const error = await new PrWrites({ github: g }).rerun("o/a", 3).catch((e: unknown) => e);
    expect((error as GitHubError).status).toBe(502);
    expect(refusedBeforeSending(error)).toBe(false);
  });

  it("answers what went out with what may have gone out as not known, rather than a list that leaves one out", async () => {
    let n = 0;
    const g = github({ rerunFailedJobs: async () => (++n === 2 ? Promise.reject(new GitHubError("bad gateway", 502)) : undefined) });
    await expect(new PrWrites({ github: g }).rerun("o/a", 3)).rejects.toThrow("bad gateway");
  });

  it("re-runs nothing when nothing failed, and 404s a PR with no head", async () => {
    expect(await new PrWrites({ github: github({ prChecks: async () => [check("build", "SUCCESS", link(3))] }) }).rerun("o/a", 3)).toEqual([]);
    await expect(new PrWrites({ github: github({ prHeadSha: async () => null }) }).rerun("o/a", 3)).rejects.toBeInstanceOf(NoPullError);
  });
});

describe("PrWrites.patch", () => {
  it("reads one file's patch, and refuses a file that is not in the PR", async () => {
    const patch = { path: "a.ts", previousPath: null, patch: "@@", truncated: false };
    const github = fakeGitHub({ prFilePatch: async (_s, _n, path) => (path === "a.ts" ? patch : null) });
    expect(await new PrWrites({ github }).patch("o/a", 3, "a.ts")).toEqual(patch);
    await expect(new PrWrites({ github }).patch("o/a", 3, "../etc/passwd")).rejects.toBeInstanceOf(NoFileInPrError);
  });
});
