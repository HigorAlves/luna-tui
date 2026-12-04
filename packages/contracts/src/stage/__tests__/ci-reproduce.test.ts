import { describe, expect, it } from "vitest";

import { CiWatchAnswer } from "../../index.ts";

const finding = { path: "a.ts", line: 1, severity: "test", title: "coverage below its floor", body: "functions 88.9% < 90%", confidence: 0.9 };
const answer = (extra: Record<string, unknown>) => ({ verdict: "fixable", classification: "test", summary: "s", findings: [{ ...finding, ...extra }] });

describe("a CI finding's reproduce", () => {
  it("is optional, and carries a command and a working directory from the failing job's steps", () => {
    expect(CiWatchAnswer.safeParse(answer({})).success).toBe(true);
    const parsed = CiWatchAnswer.parse(answer({ reproduce: { command: "pnpm coverage:check", cwd: "packages/api" } }));
    expect(parsed.findings[0]).toMatchObject({ reproduce: { command: "pnpm coverage:check", cwd: "packages/api" } });
  });

  it("refuses an empty command and a command over 300 characters", () => {
    expect(CiWatchAnswer.safeParse(answer({ reproduce: { command: "", cwd: "." } })).success).toBe(false);
    expect(CiWatchAnswer.safeParse(answer({ reproduce: { command: "x".repeat(301), cwd: "." } })).success).toBe(false);
  });
});
