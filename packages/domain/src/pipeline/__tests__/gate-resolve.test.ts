import { describe, expect, it } from "vitest";

import { type ResolveInput, resolveGate } from "../gate-resolve.ts";

const answer = (action: string, command = "bash", confidence = 0.9) => ({ action: { choice: action, confidence }, command: { choice: command, confidence } });
const input = (over: Partial<ResolveInput> = {}): ResolveInput => ({ mode: "safe", kind: "other", answer: answer("grant"), verdict: "proceed", resolvedBefore: false, ...over });

describe("resolveGate", () => {
  it("grants one allowlisted command for one run", () => {
    expect(resolveGate(input())).toEqual({ action: "grant", commands: ["bash"] });
  });

  it("retries when the decision says retry", () => {
    expect(resolveGate(input({ answer: answer("retry") }))).toEqual({ action: "retry" });
  });

  it("never grants a command outside the allowlist", () => {
    for (const command of ["git push", "docker", "ssh", "nc", "curl"]) {
      expect(resolveGate(input({ answer: answer("grant", command) })).action).toBe("person");
    }
  });

  it("sends back to Plan only when the repo allows wide resolving", () => {
    expect(resolveGate(input({ answer: answer("replan") })).action).toBe("person");
    expect(resolveGate(input({ mode: "wide", answer: answer("replan") }))).toEqual({ action: "replan" });
  });

  it("leaves to a person every stop the table keeps for a person", () => {
    for (const kind of ["budget", "run_cap", "loop_cap", "plan_wrong", "guard_blocked", "ship", "pr_route", "merge_conflict", "too_complex"] as const) {
      expect(resolveGate(input({ kind })).action).toBe("person");
    }
  });

  it("answers the stops a retry or a grant can fix", () => {
    for (const kind of ["env_broken", "other", "stage_failed", "crash", "loop_guard", "no_progress"] as const) {
      expect(resolveGate(input({ kind })).action).toBe("grant");
    }
  });

  it("asks a person when it is off, or the decision says so", () => {
    expect(resolveGate(input({ mode: "off" })).action).toBe("person");
    expect(resolveGate(input({ answer: answer("person") })).action).toBe("person");
  });

  it("falls back to the table's own retry when the decision is unsure or did not run: it never answers less than the machine did before", () => {
    expect(resolveGate(input({ verdict: "flag" })).action).toBe("retry");
    expect(resolveGate(input({ verdict: "skipped" })).action).toBe("retry");
    expect(resolveGate(input({ answer: null })).action).toBe("retry");
  });

  it("asks a person when the same stop came back after a resolution: never a third identical try", () => {
    const out = resolveGate(input({ resolvedBefore: true }));
    expect(out.action).toBe("person");
    expect(out).toMatchObject({ why: expect.stringContaining("came back") });
  });
});
