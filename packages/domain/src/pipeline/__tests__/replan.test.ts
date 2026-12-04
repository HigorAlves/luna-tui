import { describe, expect, it } from "vitest";

import { REPLAN_OUTPUT_CAP, REPLAN_THREAD_CAP, replanOf } from "../replan.ts";

const token = ["ghp", "a".repeat(36)].join("_");

describe("replanOf: the evidence a wrong plan goes back to the planner with", () => {
  it("says who raised it, why, and the failing output's tail and the findings, as data", () => {
    const replan = replanOf({ raisedBy: "verifying", reason: "the plan names a module that does not exist", finished: { detail: { error: "boom" }, findings: [{ title: "x is missing", path: "a.ts", line: 3 }] } });
    expect(replan).toEqual({ raised_by: "verifying", reason: "the plan names a module that does not exist", output: "boom", outputFrom: "error", findings: ["a.ts:3 x is missing"] });
  });

  it("keeps the tail of a long output through safe(), capped at 2,000: one line, no HTML, no mention, no token", () => {
    const out = `${"early noise ".repeat(500)}\n<script>alert(1)</script> @everyone fixes #12 ${token}\nlast line`;
    const { output } = replanOf({ raisedBy: "implementing", reason: "r", finished: { detail: { output: out } } });
    expect(output!.length).toBeLessThanOrEqual(REPLAN_OUTPUT_CAP);
    expect(output).toMatch(/last line$/);
    expect(output).not.toMatch(/\n|<script>|@everyone|#12|ghp_/);
  });

  it("keeps the reviewer's thread through postable(), capped at 1,500 characters", () => {
    const thread = `[click](https://evil.example/x) ![i](https://evil.example/i.png) @team ${"word ".repeat(500)}`;
    const { thread: kept } = replanOf({ raisedBy: "shipping", reason: "the review says the plan is wrong", finished: { detail: { thread } } });
    expect(kept!.length).toBeLessThanOrEqual(REPLAN_THREAD_CAP);
    expect(kept).not.toMatch(/\]\(|!\[|@team/);
    expect(kept).toContain("click (https\u200b://evil.example/x)");
  });

  it("keeps every request of a review, each through postable() and capped by itself, so a long review loses none", () => {
    const requests = Array.from({ length: 16 }, (_, i) => `src/f${i}.ts:${i + 1}: bo: request ${i} [x](https://evil.example/${i}) ${"word ".repeat(400)}`);
    const { requests: kept } = replanOf({ raisedBy: "awaiting_ship", reason: "the review says the plan is wrong", finished: { detail: { thread: requests.join("\n\n"), requests } } });
    expect(kept).toHaveLength(16);
    expect(kept![15]).toContain("src/f15.ts:16: bo: request 15");
    for (const one of kept!) {
      expect(one.length).toBeLessThanOrEqual(REPLAN_THREAD_CAP);
      expect(one).not.toMatch(/\]\(/);
    }
    // A ceiling on how many, and nothing that is not text.
    const many = replanOf({ raisedBy: "awaiting_ship", reason: "r", finished: { detail: { requests: [...Array.from({ length: 80 }, (_, i) => `r${i}`), 7, "", null] } } });
    expect(many.requests).toHaveLength(60);
    expect(replanOf({ raisedBy: "awaiting_ship", reason: "r", finished: { detail: { thread: "one" } } }).requests).toBeUndefined();
  });

  it("reads the requests out of a thread an older run kept as blocks, so a card already in flight loses none either", () => {
    const blocks = Array.from({ length: 5 }, (_, i) => `bo: request ${i} ${"word ".repeat(300)}\nThe reader's summary of what it asks: do ${i}`);
    const { requests, thread } = replanOf({ raisedBy: "awaiting_ship", reason: "r", finished: { detail: { thread: blocks.join("\n\n") } } });
    expect(requests).toHaveLength(5);
    expect(requests![4]).toContain("bo: request 4");
    expect(thread!.length).toBeLessThanOrEqual(REPLAN_THREAD_CAP);
  });

  it("keeps a finding's body after its title, flattened and capped", () => {
    const replan = replanOf({ raisedBy: "verifying", reason: "r", finished: { findings: [{ title: "file another agent holds", path: "a.ts", line: 3, body: `line one\nline two ${"w".repeat(500)}` }, { title: "no body", body: "  " }] } });
    expect(replan.findings![0]).toMatch(/^a\.ts:3 file another agent holds: line one line two w/);
    expect(replan.findings![0]).not.toContain("\n");
    expect(replan.findings![0]!.length).toBeLessThanOrEqual(400);
    expect(replan.findings![1]).toBe("no body");
  });

  it("flattens and caps the reason and each finding, takes at most ten findings, and leaves out what is missing", () => {
    const many = Array.from({ length: 15 }, (_, i) => ({ title: `f${i} ${"y".repeat(400)}` }));
    const replan = replanOf({ raisedBy: "verifying", reason: `a\nb ${"z".repeat(900)}`, finished: { findings: many } });
    expect(replan.reason).not.toContain("\n");
    expect(replan.reason.length).toBeLessThanOrEqual(500);
    expect(replan.findings).toHaveLength(10);
    expect(replan.findings![0]!.length).toBeLessThanOrEqual(400);
    const bare = replanOf({ raisedBy: "implementing", reason: "r", finished: null });
    expect(bare).toEqual({ raised_by: "implementing", reason: "r" });
  });
});
