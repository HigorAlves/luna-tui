import { describe, expect, it } from "vitest";

import { DiffSummary, DiffSummaryAnswer } from "../reports.ts";
import { BuildReport, TaskReports, VerifyReport } from "../reports.ts";
import { EvidencePack } from "../stage.ts";

const build = {
  branch: "luna/x",
  base: null,
  headSha: "abc",
  envHash: null,
  diffSummary: { added: 12, removed: 3, files: ["src/a.ts"] },
  declaredFiles: [{ path: "src/b.ts", reason: "shared type" }],
  tests: [],
  runs: [{ attempt: 1, outcome: "pass", engine: "claude:sonnet", durationMs: 90_000 }],
  tokens: null,
  minutes: 1.5,
  scopeCheck: { clean: true, issues: [] },
  version: 2,
};

const verify = {
  prNumber: 7,
  headSha: "abc",
  findings: [{ path: "src/a.ts", line: 3, severity: "bug", title: "t", body: "b", confidence: 0.8, id: "F1", resolution: { status: "fixed", by: "implementer", commit: "def" } }],
  tests: { passed: 4, total: 4 },
  coverageDelta: { files: [], total: { added: 10, covered: 9 }, report: "coverage/lcov.info" },
  e2e: { verdict: "pass", scenarios: [{ text: "s", result: "pass" }], artifacts: [] },
  envReproduction: null,
  overrides: [],
  version: 2,
};

describe("the v2.2 reports", () => {
  it("round-trips a Build Report, nulls for what no wave fills yet", () => {
    expect(BuildReport.parse(JSON.parse(JSON.stringify(build)))).toEqual(build);
    expect(BuildReport.safeParse({ ...build, scopeCheck: { clean: "yes" } }).success).toBe(false);
  });

  it("round-trips a Verify Report with v2 findings and a resolution", () => {
    expect(VerifyReport.parse(JSON.parse(JSON.stringify(verify)))).toEqual(verify);
    expect(VerifyReport.safeParse({ ...verify, findings: [{ path: "x" }] }).success).toBe(false);
  });

  it("carries the design block of the last browser run, and a report from before it still parses (RFC 0013)", () => {
    const design = { wcag: "AA", a11y: null, parity: null, findings: [], gate: { fires: false, why: [] } };
    expect(VerifyReport.parse({ ...verify, design })).toEqual({ ...verify, design });
    expect(VerifyReport.parse({ ...verify, design: null }).design).toBeNull();
    expect(VerifyReport.safeParse({ ...verify, design: { wcag: "AA" } }).success).toBe(false);
    expect(VerifyReport.parse(verify)).not.toHaveProperty("design");
  });

  it("holds both under reports, each nullable", () => {
    expect(TaskReports.parse({ build, verify: null })).toEqual({ build, verify: null });
  });
});

describe("evidence pack v2", () => {
  const v1 = {
    summary: "s",
    format: "captures",
    scenarios: [{ text: "a", test: null, result: "pass" }],
    findings: [],
    outOfMap: [],
    risk: "low",
    rollback: "revert",
    howToVerify: "run it",
    commitSha: "abc",
    media: [{ kind: "screenshot", label: "one", url: "/tmp/one.png" }],
    at: "2026-11-01T00:00:00.000Z",
  };

  it("parses a pack made before v2.2 unchanged", () => {
    expect(EvidencePack.parse(v1)).toEqual(v1);
  });

  it("accepts results, findingsDetail, previewUrl, a local path and a version", () => {
    const v2 = {
      ...v1,
      media: [{ ...v1.media[0], localPath: "/tmp/one.png" }],
      results: { unit: { passed: 4, total: 4 }, integration: null, e2e: { verdict: "pass", passed: 1, total: 1 }, coverageDelta: { added: 10, covered: 9 } },
      findingsDetail: [{ id: "F1", title: "t", severity: "bug", resolution: "fixed" }],
      previewUrl: "https://preview.example/x",
      version: 2,
    };
    expect(EvidencePack.parse(v2)).toEqual(v2);
  });
});

describe("the Diff Summary", () => {
  it("reads the implementer's object, every list optional", () => {
    const parsed = DiffSummaryAnswer.parse({ what: "Adds CSV export", why: "C1", files: [{ path: "web/cart.tsx", reason: "the button" }], risks_noticed: ["a large cart"] });
    expect(parsed).toMatchObject({ what: "Adds CSV export", files: [{ path: "web/cart.tsx" }] });
    expect(DiffSummaryAnswer.parse({ what: "x" })).toMatchObject({ what: "x" });
  });

  it("reads a plain string, as an answer from before this wave gave it, as `what`", () => {
    expect(DiffSummaryAnswer.parse("Adds CSV export")).toEqual({ what: "Adds CSV export" });
  });

  it("is what the machine stores: git's facts beside the agent's words", () => {
    const stored = DiffSummary.parse({ what: "w", why: "y", files: [{ path: "a.ts", reason: null, in_code_map: true }], flags_added: [], migrations: [], risks_noticed: [], deps_added: ["left-pad"], todos: [] });
    expect(stored.files[0]).toEqual({ path: "a.ts", reason: null, in_code_map: true });
  });
});

describe("the complete Build Report", () => {
  it("still validates a report assembled before this wave: none of the new fields is required", () => {
    expect(BuildReport.safeParse(build).success).toBe(true);
  });

  it("carries the iteration log, the tests with their file, the Diff Summary, the severities, the budget limits and what the tests step and the sweep did", () => {
    const full = {
      ...build,
      base: "main",
      tokens: 175_000,
      iterations: [{ kind: "red", ref: "slice 1", sha: null }, { kind: "green", ref: "slice 1", sha: "abc" }, { kind: "sweep", ref: "lint", sha: null }],
      tests: [{ scenario: "S1", file: "web/cart.test.ts", before: "fail", after: "pass" }],
      summary: { what: "w", why: "y", files: [], flags_added: [], migrations: [], risks_noticed: [], deps_added: [], todos: [] },
      scopeCheck: { clean: false, issues: ["dependency the plan did not name: left-pad"], severities: [{ severity: "should_fix", kind: "new_dependency", text: "dependency the plan did not name: left-pad" }] },
      limits: { max_iterations: 15, max_tokens: 2_000_000, max_minutes: 90 },
      testsStep: { status: "skipped", why: "holdout_cases" },
      sweep: { status: "passed", ran: ["lint"] },
    };
    expect(BuildReport.parse(full)).toMatchObject({ iterations: [{ kind: "red" }, { kind: "green" }, { kind: "sweep" }], tests: [{ file: "web/cart.test.ts" }], limits: { max_iterations: 15 } });
  });
});
