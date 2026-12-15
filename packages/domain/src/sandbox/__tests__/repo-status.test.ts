import { describe, expect, it } from "vitest";

import { repoStatus } from "../repo-status.ts";

const now = new Date("2026-12-15T12:00:00Z");
const base = { approvalPending: false, buildFailed: false, recent: ["passed"] as const, lastRunAt: new Date("2026-12-14T12:00:00Z"), now };

describe("repoStatus", () => {
  it("is ready for a repo that runs well", () => {
    expect(repoStatus(base)).toBe("ready");
  });

  it("needs you first, even when a build failed", () => {
    expect(repoStatus({ ...base, approvalPending: true, buildFailed: true })).toBe("needs_you");
  });

  it("fails on a failed build or on 3 failed runs in a row", () => {
    expect(repoStatus({ ...base, buildFailed: true })).toBe("failing");
    expect(repoStatus({ ...base, recent: ["passed", "failed", "failed", "failed"] })).toBe("failing");
    expect(repoStatus({ ...base, recent: ["failed", "failed", "passed"] })).toBe("ready");
    expect(repoStatus({ ...base, recent: ["failed", "failed"] })).toBe("ready");
  });

  it("is idle with no run in 30 days", () => {
    expect(repoStatus({ ...base, recent: [], lastRunAt: null })).toBe("idle");
    expect(repoStatus({ ...base, lastRunAt: new Date("2026-11-10T12:00:00Z") })).toBe("idle");
    expect(repoStatus({ ...base, lastRunAt: new Date("2026-11-20T12:00:00Z") })).toBe("ready");
  });
});
