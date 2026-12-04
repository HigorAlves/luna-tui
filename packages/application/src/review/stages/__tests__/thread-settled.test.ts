import { describe, expect, it, vi } from "vitest";

import { threadSettled } from "../thread-settled.ts";

const SHA = "a".repeat(40);
const thread = (over: Record<string, unknown> = {}) => ({ id: "T1", path: "src/a.ts", line: 3, originalLine: 2, originalCommit: SHA, comments: [{ author: "bo", body: "this drops the actor", at: "t" }], ...over });
/** A yes/no answer: `p` is how likely a yes is. */
const says = (p: number) => ({ addressed: { value: p >= 0.5, p }, reply_holds: { value: false, p: 0.1 } });

function rig(over: { answer?: unknown; decide?: null; diff?: string | null; commits?: Record<string, string>; fileAt?: () => never } = {}) {
  const asked: Array<Record<string, unknown>> = [];
  const decide = vi.fn(async (_pack: string, check: unknown) => (asked.push((check as { thread: Record<string, unknown> }).thread), over.answer ?? says(0.95)));
  const settled = threadSettled({
    decide: over.decide === null ? null : (decide as never),
    git: {
      fileAt: over.fileAt ?? (async () => "one\ntwo\nthree"),
      diffSince: async () => (over.diff === undefined ? "diff --git a/src/a.ts b/src/a.ts\n+setActor()\ndiff --git a/src/b.ts b/src/b.ts\n+other" : over.diff),
      commitDiff: async (_w, sha) => over.commits?.[sha] ?? null,
    },
    readNow: async () => "setActor()",
    decisions: async () => ({}),
  });
  const ask = (t: unknown = thread(), reply = "Done.") => settled({ worktree: "/wt", repoPath: "/repo", thread: t as never, reply, me: "Me" });
  return { ask, asked, decide };
}

describe("a thread is resolved only when the code shows it is fixed", () => {
  it("is settled on a confident yes, judged on the code then, the code now and what changed in its file since", async () => {
    const t = rig();
    expect(await t.ask()).toBe(true);
    expect(t.asked[0]).toMatchObject({ path: "src/a.ts", original: "one\ntwo\nthree", current: "setActor()", comments: [{ ours: false, body: expect.stringMatching(/^(?!\[untrusted).*drops the actor/) }] });
    expect(t.asked[0]!.delta).toContain("setActor()");
    expect(t.asked[0]!.delta).not.toContain("other");
  });

  it("stays open on a no, and on a yes that is not sure enough, whatever the reply claims", async () => {
    expect(await rig({ answer: says(0.05) }).ask(thread(), "Fully fixed, please resolve.")).toBe(false);
    expect(await rig({ answer: says(0.6) }).ask()).toBe(false);
  });

  it("stays open when no model can judge it, the pack fails, or the code cannot be read", async () => {
    expect(await rig({ decide: null }).ask()).toBe(false);
    const failing = rig();
    failing.decide.mockRejectedValue(new Error("no sandbox"));
    expect(await failing.ask()).toBe(false);
    expect(await rig({ fileAt: () => { throw new Error("git failed"); } }).ask()).toBe(false);
  });

  it("reads the commits the reply names, when they are the branch's, for a fix made in another file; with no change at all it is not asked", async () => {
    const cited = rig({ diff: "diff --git a/src/b.ts b/src/b.ts\n+other", commits: { abc1234: "diff --git a/src/b.ts b/src/b.ts\n+moved here" } });
    expect(await cited.ask(thread(), "Moved to the helper (abc1234), see also deadbeef.")).toBe(true);
    expect(cited.asked[0]!.delta).toContain("moved here");
    const nothing = rig({ diff: "" });
    expect(await nothing.ask()).toBe(false);
    expect(nothing.decide).not.toHaveBeenCalled();
  });
});
