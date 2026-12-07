// Caps grow with the work (RFC 0014, Caps): each pack whose work can grow names the count that measures it, a step and a bound; the rest keep their cap.
import { PACK_LIMITS, type PackId } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { WORK_SCALING, limitsFor } from "../stage-input.ts";

const MINUTE = 60_000;
const at = (pack: PackId, work: Parameters<typeof limitsFor>[0]["work"], over: Partial<Parameters<typeof limitsFor>[0]> = {}) => limitsFor({ pack, approvals: [], ...(work ? { work } : {}), ...over });

describe("limits that grow with the work", () => {
  it("scales Verify by the scenarios it judges, one step per ten, at most four", () => {
    expect(at("verifying", { scenarios: 5 })).toEqual({ maxTurns: 60, timeoutMs: 20 * MINUTE, by: "default" });
    expect(at("verifying", { scenarios: 25 })).toEqual({ maxTurns: 180, timeoutMs: 60 * MINUTE, by: "scenarios×3" });
    expect(at("verifying", { scenarios: 400 })).toEqual({ maxTurns: 240, timeoutMs: 80 * MINUTE, by: "scenarios×4" });
  });

  it("scales the tests step and the test designer by what they write and read", () => {
    expect(at("build_tests", { scenarios: 17 })).toEqual({ maxTurns: 120, timeoutMs: 45 * MINUTE, by: "scenarios×3" });
    expect(at("test_design", { criteria: 17 })).toEqual({ maxTurns: 120, timeoutMs: 45 * MINUTE, by: "criteria×3" });
    expect(at("plan", { criteria: 17 })).toEqual({ maxTurns: 180, timeoutMs: 60 * MINUTE, by: "criteria×3" });
  });

  it("scales the code map by the card's criteria, CI's watch by its failing checks and Evidence's time by its scenarios", () => {
    expect(at("code_map", { criteria: 13 })).toEqual({ maxTurns: 24, timeoutMs: 15 * MINUTE, by: "criteria×3" });
    expect(at("ci_watch", { checks: 7 })).toEqual({ maxTurns: 90, timeoutMs: 30 * MINUTE, by: "checks×3" });
    // Evidence runs no turns: only its time grows.
    expect(at("evidence", { scenarios: 25 })).toEqual({ maxTurns: 0, timeoutMs: 15 * MINUTE, by: "scenarios×3" });
  });

  it("scales the review and each of its passes by the files of the change", () => {
    expect(at("reviewing", { files: 130 })).toEqual({ maxTurns: 120, timeoutMs: 45 * MINUTE, by: "files×3" });
    for (const pack of ["review_security", "review_migration", "review_iac", "review_second", "review_supply", "review_privacy", "review_patterns"] as const) {
      expect(at(pack, { files: 130 }).by, pack).toBe("files×3");
      expect(at(pack, { files: 130 }).maxTurns, pack).toBe(PACK_LIMITS[pack].maxTurns * 3);
      expect(at(pack, { files: 10 }).by, pack).toBe("default");
    }
  });

  it("scales the browser and UI packs by the scenarios or captures they cover", () => {
    expect(at("e2e", { scenarios: 17 })).toMatchObject({ maxTurns: 180, by: "scenarios×3" });
    expect(at("a11y_audit", { scenarios: 17 })).toMatchObject({ maxTurns: 180, by: "scenarios×3" });
    expect(at("design_parity", { captures: 30 })).toEqual({ maxTurns: 120, timeoutMs: 45 * MINUTE, by: "captures×3" });
  });

  it("keeps the larger of the work's factor and the card's size or review requests, and says which won", () => {
    const sized = [{ est_loc: 5000 }];
    expect(at("verifying", { scenarios: 5 }, { slices: sized })).toMatchObject({ maxTurns: 120, by: "size×2" });
    expect(at("verifying", { scenarios: 25 }, { slices: sized })).toMatchObject({ maxTurns: 180, by: "scenarios×3" });
    expect(at("addressing", {}, { requests: 7 })).toMatchObject({ maxTurns: 180, by: "requests×3" });
  });

  it("lets luna.yaml's own limit win, as before", () => {
    expect(at("verifying", { scenarios: 400 }, { repo: { verifying: { maxTurns: 70 } } })).toMatchObject({ maxTurns: 70, by: "luna.yaml" });
  });

  it("gives a retry the next step, even past the bound", () => {
    expect(at("verifying", { scenarios: 5 }, { bump: 1 })).toEqual({ maxTurns: 120, timeoutMs: 40 * MINUTE, by: "retry×2" });
    expect(at("verifying", { scenarios: 400 }, { bump: 1 })).toEqual({ maxTurns: 300, timeoutMs: 100 * MINUTE, by: "retry×5" });
    expect(at("plan", undefined, { bump: 1 })).toEqual({ maxTurns: 120, timeoutMs: 40 * MINUTE, by: "retry×2" });
  });

  it("leaves a pack whose work does not grow at its own cap, whatever the counts say", () => {
    const grown = { scenarios: 500, criteria: 500, checks: 500, files: 5000, captures: 500 };
    for (const pack of ["setup", "triage", "council_security", "council_second", "design_spec", "question_council", "plan_fast", "test_design_fast", "ui_design", "video_script", "recording", "video_qa", "video_fix", "reviewing_memory", "pr_reply", "docs_drift", "jira_intake", "slack_triage"] as const) {
      expect(at(pack, grown), pack).toMatchObject({ maxTurns: PACK_LIMITS[pack].maxTurns, timeoutMs: PACK_LIMITS[pack].timeoutMs });
      expect(WORK_SCALING[pack], pack).toBeUndefined();
    }
  });
});
