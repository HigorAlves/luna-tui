import { describe, expect, it } from "vitest";

import { VerifyingAnswer } from "../packs.ts";
import { VerifyResult } from "../../stage/stage.ts";

describe("a verification result left to the machine's checks", () => {
  const row = { title: "lint passes", criterion: "C3", approach: "proved by the machine's checks", outcome: "pass" as const };

  it("may say it is proved by the machine's checks and name the check", () => {
    expect(VerifyResult.safeParse({ ...row, proved_by: "machine_checks", check: "lint" }).success).toBe(true);
    expect(VerifyingAnswer.safeParse({ verdict: "pass", summary: "ok", findings: [], results: [{ ...row, proved_by: "machine_checks", check: "lint" }] }).success).toBe(true);
  });

  it("is still valid without either, and refuses any other way of being proved", () => {
    expect(VerifyResult.safeParse(row).success).toBe(true);
    expect(VerifyResult.safeParse({ ...row, proved_by: "the reviewer" }).success).toBe(false);
  });
});
