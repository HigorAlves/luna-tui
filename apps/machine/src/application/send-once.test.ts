import { describe, expect, it, vi } from "vitest";

import { GitHubError, NoAccountError } from "./github.ts";
import { PendingKeyError, ReusedKeyError, memorySendOnce } from "./send-once.ts";

const input = { route: "POST /x", key: "k", request: { body: "a" } };

describe("memorySendOnce", () => {
  it("sends once and answers the first answer to every retry", async () => {
    const once = memorySendOnce();
    const send = vi.fn(async () => ({ status: 201, body: { id: "1" } }));
    expect(await once.run(input, send)).toEqual({ status: 201, body: { id: "1" } });
    expect(await once.run({ ...input, request: { body: "a" } }, send)).toEqual({ status: 201, body: { id: "1" } });
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("refuses another body under the key, and takes the same key on another route", async () => {
    const once = memorySendOnce();
    const send = vi.fn(async () => ({ status: 201, body: {} }));
    await once.run(input, send);
    await expect(once.run({ ...input, request: { body: "b" } }, send)).rejects.toBeInstanceOf(ReusedKeyError);
    await once.run({ ...input, route: "POST /y" }, send);
    expect(send).toHaveBeenCalledTimes(2);
  });

  it("never sends again by itself while the outcome is unknown: in flight, or a failure that may have been after the send", async () => {
    const once = memorySendOnce();
    let settle = () => {};
    const slow = once.run(input, () => new Promise<{ status: number; body: object }>((resolve) => (settle = () => resolve({ status: 201, body: {} }))));
    await expect(once.run(input, async () => ({ status: 201, body: {} }))).rejects.toBeInstanceOf(PendingKeyError);
    settle();
    await slow;
    for (const error of [new GitHubError("boom", 502), new Error("socket hang up")]) {
      const key = { ...input, key: error.message };
      await expect(once.run(key, async () => Promise.reject(error))).rejects.toBe(error);
      await expect(once.run(key, async () => ({ status: 201, body: {} }))).rejects.toBeInstanceOf(PendingKeyError);
    }
  });

  it("lets a request that was refused before it was sent be tried again", async () => {
    const once = memorySendOnce();
    for (const error of [new GitHubError("Validation Failed", 422), new GitHubError("rate limit", 429), new NoAccountError("none"), Object.assign(new Error("no such PR"), { refused: true })]) {
      await expect(once.run(input, async () => Promise.reject(error))).rejects.toBe(error);
    }
    expect(await once.run(input, async () => ({ status: 201, body: {} }))).toEqual({ status: 201, body: {} });
  });
});
