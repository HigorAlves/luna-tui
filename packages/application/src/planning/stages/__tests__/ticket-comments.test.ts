import { describe, expect, it } from "vitest";

import { feedComments } from "../ticket-comments.ts";

describe("feedComments", () => {
  const c = (n: number, over = {}) => ({ id: `c${n}`, taskId: "t", author: "person" as const, name: "Ana", body: `body ${n}`, kind: "note" as const, at: `2026-12-01T00:${String(n).padStart(2, "0")}:00.000Z`, seq: n, ...over });
  it("feeds only people's comments: the last 12, oldest first, each cut to 800 and marked untrusted", () => {
    const rows = [...Array.from({ length: 15 }, (_, i) => c(i + 1)), c(16, { author: "session" }), c(17, { author: "machine" }), c(18, { body: "x".repeat(2000) })];
    const fed = feedComments(rows, 100_000);
    expect(fed).toHaveLength(12);
    expect(fed[0]!.at < fed[11]!.at).toBe(true);
    expect(fed.at(-1)!.body.startsWith("[untrusted")).toBe(true);
    expect(fed.at(-1)!.body.length).toBeLessThanOrEqual(800 + 200);
    expect(fed.some((f) => f.body.includes("body 3"))).toBe(false);
    expect(fed[0]!.author).toEqual({ kind: "person", name: "Ana" });
  });
  it("drops the oldest first when the text would not fit, never failing", () => {
    const rows = Array.from({ length: 12 }, (_, i) => c(i + 1, { body: "y".repeat(700) }));
    const fed = feedComments(rows, 3000);
    expect(fed.length).toBeLessThan(12);
    expect(fed.at(-1)!.at).toBe(rows.at(-1)!.at);
    expect(feedComments([], 3000)).toEqual([]);
  });
});
