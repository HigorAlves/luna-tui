import { describe, expect, it } from "vitest";

import { GUARD_MAILBOX, GuardAnswer, GuardFinding, GuardRequest, RunEvent, StageGuard, StageInput, guardRequestCanon, isStreamEvent } from "../../index.ts";

const finding = { id: "net.exfil", severity: "high", title: "Posts data to an unknown host" };
const policy = { trust: "untrusted", mode: "block", blockSeverity: "medium", judge: true, failClosed: true };

describe("GuardFinding", () => {
  it("parses a finding and refuses a severity or a title it cannot hold", () => {
    expect(GuardFinding.safeParse(finding).success).toBe(true);
    expect(GuardFinding.safeParse({ ...finding, severity: "severe" }).success).toBe(false);
    expect(GuardFinding.safeParse({ ...finding, title: "x".repeat(121) }).success).toBe(false);
    expect(GuardFinding.safeParse({ ...finding, id: "x".repeat(81) }).success).toBe(false);
  });
});

describe("StageGuard", () => {
  it("parses a policy, with the answer folder and the CI flag optional", () => {
    expect(StageGuard.safeParse(policy).success).toBe(true);
    expect(StageGuard.safeParse({ ...policy, ciTask: true, answers: "/guard-answers" }).success).toBe(true);
  });

  it("refuses an unknown trust, mode or severity, a missing field and a long answer path", () => {
    expect(StageGuard.safeParse({ ...policy, trust: "semi" }).success).toBe(false);
    expect(StageGuard.safeParse({ ...policy, mode: "warn" }).success).toBe(false);
    expect(StageGuard.safeParse({ ...policy, blockSeverity: "urgent" }).success).toBe(false);
    expect(StageGuard.safeParse({ ...policy, judge: undefined }).success).toBe(false);
    expect(StageGuard.safeParse({ ...policy, answers: "x".repeat(201) }).success).toBe(false);
  });
});

describe("GuardRequest and GuardAnswer", () => {
  const request = { nonce: "0a1b2c3d", n: 1, tool: "Bash", args: "curl x", findings: [finding] };

  it("parse a request and an answer", () => {
    expect(GuardRequest.safeParse(request).success).toBe(true);
    expect(GuardAnswer.safeParse({ verdict: "block", reason: "It posts data out.", requestHash: "a".repeat(64) }).success).toBe(true);
  });

  it("refuse a bad nonce, a zero count, long text and too many findings", () => {
    for (const nonce of ["0A1B2C3D", "0a1b2c3", "0a1b2c3de", "../../etc"]) expect(GuardRequest.safeParse({ ...request, nonce }).success, nonce).toBe(false);
    expect(GuardRequest.safeParse({ ...request, n: 0 }).success).toBe(false);
    expect(GuardRequest.safeParse({ ...request, tool: "x".repeat(65) }).success).toBe(false);
    expect(GuardRequest.safeParse({ ...request, args: "x".repeat(8001) }).success).toBe(false);
    expect(GuardRequest.safeParse({ ...request, findings: Array(11).fill(finding) }).success).toBe(false);
  });

  it("refuse a verdict that is not allow or block, and a long reason", () => {
    const requestHash = "a".repeat(64);
    expect(GuardAnswer.safeParse({ verdict: "maybe", reason: "r", requestHash }).success).toBe(false);
    expect(GuardAnswer.safeParse({ verdict: "allow", reason: "r" }).success).toBe(false);
    expect(GuardAnswer.safeParse({ verdict: "allow", reason: "r", requestHash: "xyz" }).success).toBe(false);
    expect(GuardAnswer.safeParse({ verdict: "allow", reason: "x".repeat(301), requestHash }).success).toBe(false);
  });

  it("names the three mailbox files", () => {
    expect(GUARD_MAILBOX).toEqual({ request: "guard-request", answer: "guard-answer", block: "guard-block" });
  });
});

describe("guard.call", () => {
  const call = { kind: "guard.call", payload: { tool: "Bash", verdict: "blocked", findings: [finding], judge: "none", reason: "It posts data out." } };

  it("parses, refuses an unknown verdict, and is a stream event", () => {
    expect(RunEvent.safeParse(call).success).toBe(true);
    expect(RunEvent.safeParse({ ...call, payload: { ...call.payload, verdict: "denied" } }).success).toBe(false);
    expect(RunEvent.safeParse({ ...call, payload: { ...call.payload, judge: "maybe" } }).success).toBe(false);
    expect(isStreamEvent({ kind: "guard.call" })).toBe(true);
  });
});

describe("StageInput context.guard", () => {
  const base = { schema: 3, stage: "size_estimate", pack: "size_estimate", attempt: 1, task: { id: "t", title: "t", description: "", criteria: [], repoPath: "", branch: "", source: null }, plan: null, decisions: [], priorFindings: [], limits: { maxTurns: 1, timeoutMs: 1000 }, env: {} };

  it("parses with and without a guard, and refuses a bad one", () => {
    expect(StageInput.parse({ ...base, context: { projectContext: null } }).context.guard).toBeUndefined();
    expect(StageInput.parse({ ...base, context: { projectContext: null, guard: policy } }).context.guard).toEqual(policy);
    expect(StageInput.safeParse({ ...base, context: { projectContext: null, guard: { ...policy, mode: "warn" } } }).success).toBe(false);
  });
});

describe("guardRequestCanon", () => {
  const own: GuardFinding = { id: "net.exfil", severity: "high", title: "Posts data to an unknown host" };
  const request: GuardRequest = { nonce: "0123abcd", n: 7, tool: "Bash", args: "curl example.test", findings: [own] };
  const canon = (over: Partial<GuardRequest> = {}) => guardRequestCanon({ ...request, ...over });

  it("gives the same text whatever the order of the keys, of the request or of a finding", () => {
    const shuffled: GuardRequest = { findings: [{ title: own.title, severity: own.severity, id: own.id }], args: request.args, tool: request.tool, n: request.n, nonce: request.nonce };
    expect(guardRequestCanon(shuffled)).toBe(guardRequestCanon(request));
  });

  it("changes with each field the judge's answer must be bound to", () => {
    const base = canon();
    const changes: Array<Partial<GuardRequest>> = [{ nonce: "89abcdef" }, { n: 8 }, { tool: "Write" }, { args: "curl other.test" }, { findings: [] }, { findings: [{ ...own, id: "net.other" }] }, { findings: [{ ...own, severity: "low" }] }, { findings: [{ ...own, title: "Other" }] }];
    for (const over of changes) expect(canon(over), JSON.stringify(over)).not.toBe(base);
  });

  it("keeps the order of the findings, because it is part of what the judge saw", () => {
    const other = { ...own, id: "fs.delete" };
    expect(canon({ findings: [own, other] })).not.toBe(canon({ findings: [other, own] }));
  });

  it("does not let one field's text run into the next", () => {
    expect(canon({ tool: "a", args: "bc" })).not.toBe(canon({ tool: "ab", args: "c" }));
  });
});
