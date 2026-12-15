import { FACTORY_DEFAULTS } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { DEFAULT_POLICY, parsePolicy, settingsOfPolicyFile } from "../policy.ts";

const file = (front: string) => `---\n${front}\n---\n\n# How this repo wants the pipeline to behave\n`;

describe("parsePolicy", () => {
  it("reads every key from the front matter and leaves the rest at its default", () => {
    const policy = parsePolicy(
      file("qa: none\nmonthly_budget_usd: 40\nauto_approve_plan_minutes: 15\nmax_concurrent: 1\nholdout_cases: true"),
    );
    expect(policy).toEqual({
      qa: "none",
      monthlyBudgetUsd: 40,
      autoApprovePlanMinutes: 15,
      maxConcurrent: 1,
      holdoutCases: true,
      autoResolve: "safe",
      graph: true,
      qaTargets: [],
      checks: null,
      services: {},
      toolchains: {},
      jira: null,
      sla: {},
      engines: {},
      engineBudgets: {},
      evidenceRetentionDays: null,
      freeze: [],
      decisions: {},
      factory: FACTORY_DEFAULTS,
    });
  });

  it("approves a plan by itself after 10 minutes unless the file says `off` or another number", () => {
    expect(parsePolicy("").autoApprovePlanMinutes).toBe(10);
    expect(parsePolicy(file("auto_approve_plan_minutes: off")).autoApprovePlanMinutes).toBeNull();
    expect(parsePolicy(file("auto_approve_plan_minutes: 3")).autoApprovePlanMinutes).toBe(3);
    expect(settingsOfPolicyFile(file("auto_approve_plan_minutes: off"))).toEqual({ policy: { auto_approve_plan_minutes: "off" } });
    expect(settingsOfPolicyFile(file("auto_approve_plan_minutes: 10"))).toEqual({});
  });

  it("is all defaults for an empty file, no front matter, or prose only", () => {
    expect(parsePolicy("")).toEqual(DEFAULT_POLICY);
    expect(parsePolicy("# Just notes\n")).toEqual(DEFAULT_POLICY);
    expect(parsePolicy(file(""))).toEqual(DEFAULT_POLICY);
    expect(DEFAULT_POLICY).toEqual({
      qa: "web",
      monthlyBudgetUsd: null,
      autoApprovePlanMinutes: 10,
      maxConcurrent: null,
      holdoutCases: false,
      autoResolve: "safe",
      graph: true,
      qaTargets: [],
      checks: null,
      services: {},
      toolchains: {},
      jira: null,
      sla: {},
      engines: {},
      engineBudgets: {},
      evidenceRetentionDays: null,
      freeze: [],
      decisions: {},
      factory: FACTORY_DEFAULTS,
    });
  });

  it("reads qa_target lines as named targets with a credential reference, never a value", () => {
    const policy = parsePolicy(file("qa_target: local http://127.0.0.1:3000\nqa_target: staging https://stg.example.com env:QA_PASSWORD"));
    expect(policy.qaTargets).toEqual([
      { name: "local", baseUrl: "http://127.0.0.1:3000", credential: null },
      { name: "staging", baseUrl: "https://stg.example.com", credential: "env:QA_PASSWORD" },
    ]);
    expect(() => parsePolicy(file("qa_target: staging"))).toThrow(/qa_target must be/);
    expect(() => parsePolicy(file("qa_target: staging stg.example.com"))).toThrow(/base url must start with http/);
    expect(() => parsePolicy(file("qa_target: staging https://stg.example.com hunter2"))).toThrow(/credential must be a reference/);
  });

  it("ignores comments, blank lines and keys it does not know", () => {
    expect(parsePolicy(file("# a comment\n\nqa: none\nsomething_else: 3"))).toEqual({ ...DEFAULT_POLICY, qa: "none" });
  });

  it("refuses a value it cannot read, naming the key", () => {
    expect(() => parsePolicy(file("qa: mobile"))).toThrow(/qa must be web or none/);
    expect(() => parsePolicy(file("monthly_budget_usd: lots"))).toThrow(/monthly_budget_usd must be a positive amount/);
    expect(() => parsePolicy(file("auto_approve_plan_minutes: 0"))).toThrow(/auto_approve_plan_minutes must be a positive integer/);
    expect(() => parsePolicy(file("max_concurrent: -1"))).toThrow(/max_concurrent must be a positive integer/);
    expect(() => parsePolicy(file("holdout_cases: maybe"))).toThrow(/holdout_cases must be true or false/);
    expect(() => parsePolicy(file("qa none"))).toThrow(/line 2: expected key: value/);
  });
});

describe("settingsOfPolicyFile", () => {
  it("is a PIPELINE.md's keys as settings, only what the file sets", () => {
    expect(settingsOfPolicyFile(file("qa: none\nmax_concurrent: 2\nmonthly_budget_usd: 40\nauto_approve_plan_minutes: 15\nholdout_cases: true\nqa_target: staging https://stg.example.com env:QA_PASSWORD"))).toEqual({
      policy: { qa: "none", max_concurrent: 2, monthly_budget_usd: 40, auto_approve_plan_minutes: 15, holdout_cases: true },
      qa_targets: [{ name: "staging", url: "https://stg.example.com", credential: "env:QA_PASSWORD" }],
    });
    expect(settingsOfPolicyFile("")).toEqual({});
    expect(() => settingsOfPolicyFile(file("max_concurrent: lots"))).toThrow(/max_concurrent/);
  });
});
