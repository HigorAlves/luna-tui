import { type StageGuard, type StageInput } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { BRIDGE_BLOCKED, bridgeGuard } from "../bridge-guard.ts";

const input = { schema: 3, stage: "triage", pack: "triage", attempt: 1, task: { id: "t", title: "t", description: "", criteria: [], repoPath: "", branch: "", source: null }, plan: null, decisions: [], priorFindings: [], limits: { maxTurns: 1, timeoutMs: 1000 }, env: {}, context: { projectContext: null } } as unknown as StageInput;
const policy = (over: Partial<StageGuard> = {}): StageGuard => ({ trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true, ...over });
// A placeholder key, joined at runtime so secret scanners do not flag the source.
const SECRET = { text: ["OPENAI_API_KEY=sk", "proj", "abcdefghijklmnopqrstuvwxyz0123456789ABCD"].join("-") };

describe("the machine's scan of a bridged call", () => {
  it("has no guard when the run has no policy or the mode is off", () => {
    expect(bridgeGuard(null, input)).toBeNull();
    expect(bridgeGuard(policy({ mode: "off" }), input)).toBeNull();
  });

  it("refuses a call whose arguments hold a secret, in fixed words, and records it with source machine", () => {
    const guard = bridgeGuard(policy(), input)!;
    expect(guard.screen({ server: "figma", tool: "get_file", args: SECRET })).toBe(BRIDGE_BLOCKED);
    expect(guard.entries).toMatchObject([{ id: 1, verdict: "blocked", source: "machine", tool: "figma.get_file" }]);
    expect(JSON.stringify(guard.entries)).not.toContain("sk-proj");
  });

  it("lets a clean call through and records nothing", () => {
    const guard = bridgeGuard(policy(), input)!;
    expect(guard.screen({ server: "figma", tool: "get_file", args: { fileKey: "abc123" } })).toBeNull();
    expect(guard.entries).toEqual([]);
  });

  it("only flags in log mode: the call goes on", () => {
    const guard = bridgeGuard(policy({ mode: "log" }), input)!;
    expect(guard.screen({ server: "figma", tool: "get_file", args: SECRET })).toBeNull();
    expect(guard.entries).toMatchObject([{ verdict: "flagged", source: "machine" }]);
  });
});
