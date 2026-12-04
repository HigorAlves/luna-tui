import { describe, expect, it } from "vitest";

import { Fence, FencedError } from "@application/ops/fence.ts";
import { TrackedPass } from "../tracked-pass.ts";

describe("TrackedPass", () => {
  it("counts what went out and what was refused, a refusal that is swallowed included", async () => {
    const fence = new Fence();
    const tracked = new TrackedPass(fence.pass());
    const port = tracked.guard({ read: async () => "x", write: async () => {} });
    await port.read();
    await port.write();
    fence.renew();
    expect(await port.read().catch(() => null)).toBeNull();
    await tracked.call("decide", async () => {})().catch(() => {});
    expect([tracked.did("read"), tracked.did("write", "read"), tracked.did("decide"), tracked.refused]).toEqual([1, 2, 0, 2]);
  });

  it("refuses a push once the pass ended, as a failed command, and lets git put the branch back", async () => {
    const ran: string[][] = [];
    const fence = new Fence();
    const tracked = new TrackedPass(fence.pass());
    const git = tracked.git(async (_c, args) => (ran.push(args), { code: 0, stdout: "", stderr: "" }));
    await git("git", ["push", "origin", "b"]);
    fence.renew();
    expect(await git("git", ["-C", "/wt", "push", "origin", "b"])).toMatchObject({ code: 1, stderr: expect.stringContaining("stopped") });
    expect(await git("git", ["reset", "--hard", "abc"])).toMatchObject({ code: 0 });
    expect(ran).toEqual([["push", "origin", "b"], ["reset", "--hard", "abc"]]);
    expect([tracked.did("push"), tracked.refused]).toEqual([1, 1]);
  });

  it("takes a call the fence refused later, as it waited its turn, for refused: it never went out", async () => {
    const tracked = new TrackedPass(new Fence().pass());
    const port = tracked.guard({ write: async () => Promise.reject(new FencedError()), fail: async () => Promise.reject(new Error("502")) });
    await port.write().catch(() => {});
    await port.fail().catch(() => {});
    expect([tracked.did("write"), tracked.did("fail"), tracked.refused]).toEqual([0, 1, 1]);
  });

  it("does not count a push git itself refused", async () => {
    const tracked = new TrackedPass(new Fence().pass());
    await tracked.git(async () => ({ code: 1, stdout: "", stderr: "rejected" }))("git", ["push"]);
    expect([tracked.did("push"), tracked.refused]).toEqual([0, 0]);
  });
});
