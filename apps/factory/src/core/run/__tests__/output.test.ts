import { LOOP_STUCK, PACKS, StageOutput } from "@hardness/contracts";
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { EMPTY_RUN, budgetSpent, type RunRecord, finish, outcomeOf, scanArtifacts, settle } from "../output.ts";

const state = (over: Partial<RunRecord> = {}): RunRecord => ({ ledger: { schema: 1, slices: [] }, events: [], ...over });
const outDir = () => mkdtempSync(join(tmpdir(), "factory-out-"));
const read = (dir: string, name: string) => JSON.parse(readFileSync(join(dir, name), "utf8"));

describe("outcomeOf", () => {
  it("maps the answer's kind to the outcome the machine acts on", () => {
    expect(outcomeOf({ ...EMPTY_RUN, ok: true, structured: { kind: "brief" } })).toBe("pass");
    expect(outcomeOf({ ...EMPTY_RUN, ok: true, structured: { kind: "questions", questions: [{ question: "q", recommended: "a" }] } })).toBe("needs_input");
    expect(outcomeOf({ ...EMPTY_RUN, ok: true, structured: { kind: "done", questions: [{ question: "q", recommended: null }] } })).toBe("needs_input");
    expect(outcomeOf({ ...EMPTY_RUN, ok: true, structured: { kind: "test_change" } })).toBe("test_change");
    expect(outcomeOf({ ...EMPTY_RUN, ok: true, structured: { kind: "escalated" } })).toBe("escalated");
    expect(outcomeOf({ ...EMPTY_RUN, ok: false, structured: null })).toBe("fail");
  });
});

describe("settle", () => {
  const brief = { kind: "brief", summary: "plan" };

  it("keeps a structured answer the pack's schema accepts", () => {
    expect(settle({ ...EMPTY_RUN, ok: true, structured: brief }, PACKS.triage)).toMatchObject({ ok: true, structured: brief, error: null });
  });

  it("takes an answer given as JSON text when the pack's schema accepts it", () => {
    expect(settle({ ...EMPTY_RUN, ok: true, text: JSON.stringify(brief) }, PACKS.triage)).toMatchObject({ ok: true, structured: brief });
  });

  it("fails an answer off the pack's schema, with the issue, structured or as JSON text", () => {
    const off = { kind: "maybe", summary: "plan" };
    for (const run of [{ ...EMPTY_RUN, ok: true, structured: off }, { ...EMPTY_RUN, ok: true, text: JSON.stringify(off) }]) {
      const settled = settle(run, PACKS.triage);
      expect(settled).toMatchObject({ ok: false, structured: null, error: expect.stringMatching(/^answer off the triage schema: kind: /) });
    }
  });

  it("fails a run that answered nothing", () => {
    expect(settle({ ...EMPTY_RUN, ok: true }, PACKS.triage)).toMatchObject({ ok: false, error: "no structured output" });
  });

  // The reviewer's settle probe: each of these was a pass with no answer.
  it.each(['{"kind":"brief","summary":"x"} trailing', '```json\n{"kind":"brief","summary":"x"}\n```', "Done.", "{not json"])("fails a run that ended with text no schema accepts: %j", (text) => {
    expect(settle({ ...EMPTY_RUN, ok: true, text }, PACKS.triage)).toMatchObject({ ok: false, structured: null, error: expect.stringMatching(/^no answer the triage schema accepts: the run ended with text/) });
  });

  it("marks a usage or rate limit error as rate limited", () => {
    expect(settle({ ...EMPTY_RUN, error: "You've hit your usage limit" }, PACKS.triage).rateLimited).toBe(true);
    expect(settle({ ...EMPTY_RUN, error: "model error" }, PACKS.triage).rateLimited).toBe(false);
  });

  // A pack that spends its own budget is not paused for a provider's reset: nothing would ever
  // resume it, and a rate limit with no resetsAt latches the machine's queue.
  it("does not take the pack's own spent budget for a rate limit", () => {
    expect(settle({ ...EMPTY_RUN, error: budgetSpent("the session reached its usage limit") }, PACKS.triage)).toMatchObject({ ok: false, rateLimited: false, error: expect.stringMatching(/own budget/) });
  });
});

describe("finish: tokens", () => {
  it("writes the runtime's own token count, and null when the runtime could not count", () => {
    const dir = outDir();
    finish(dir, PACKS.implementing, { ...EMPTY_RUN, ok: true, structured: { kind: "done", summary: "s" }, tokens: { input: 1200, output: 340, cached: 9000 } }, state({}));
    expect(read(dir, "result.json")).toMatchObject({ usage: { tokens: { input: 1200, output: 340, cached: 9000 } } });
    const none = outDir();
    finish(none, PACKS.implementing, { ...EMPTY_RUN, ok: true, structured: { kind: "done", summary: "s" } }, state({}));
    expect(read(none, "result.json")).toMatchObject({ usage: { tokens: null } });
  });
});

describe("finish", () => {
  it("writes a schema-3 result the machine's contract accepts, with the ledger and the session", () => {
    const dir = outDir();
    const ledger = { schema: 1 as const, slices: [{ id: 1, title: "s", status: "committed" as const, commit: "abc" }, { id: 2, title: "t", status: "red" as const, commit: null }] };
    const result = finish(dir, PACKS.implementing, { ...EMPTY_RUN, ok: true, structured: { kind: "done", summary: "did it", commit: "abc" }, turns: 7, costUsd: 0.5, durationMs: 1234.6, model: "sonnet", sessionId: "sess-1" }, state({ ledger, events: [{ kind: "step", payload: { label: "x", n: 0, of: 0 } }] }));
    expect(StageOutput.safeParse(result).error).toBeUndefined();
    expect(read(dir, "result.json")).toMatchObject({ schema: 3, ok: true, outcome: "pass", summary: "did it", commit: "abc", slices: { done: 1, total: 2 }, usage: { turns: 7, costUsd: 0.5, durationMs: 1235, model: "sonnet" }, ledger, sessionId: "sess-1" });
    const events = readFileSync(join(dir, "events.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(events).toEqual([{ kind: "step", payload: { label: "x", n: 0, of: 0 } }, { kind: "note", at: expect.stringMatching(/^\d{4}-\d\d-\d\dT/), payload: { phase: "stage_end", outcome: "pass", pack: "implementing" } }]);
  });

  it("carries questions, requested actions and findings out of the answer", () => {
    const dir = outDir();
    const questions = [{ question: "which db?", recommended: "sqlite" }];
    const findings = [{ path: "a.ts", line: 1, severity: "bug", title: "t", body: "b", confidence: 0.9 }];
    const requested = [{ kind: "publish", target: "escalation", payload: { x: 1 } }];
    const result = finish(dir, PACKS.triage, { ...EMPTY_RUN, ok: true, structured: { kind: "questions", summary: "s", questions, findings, requested } }, state());
    expect(result).toMatchObject({ outcome: "needs_input", needsInput: questions, findings, requested });
    expect(StageOutput.safeParse(result).error).toBeUndefined();
  });

  it("leaves an audit's own findings in the answer: they are not review findings, and the envelope would refuse them", () => {
    const dir = outDir();
    const finding = { criterion: "1.4.3", level: "AA", source: "axe", rule: "color-contrast", impact: "serious", page: "/", state: "default", selector: "a", summary: "s", evidence: [], fix: null, confidence: 1 };
    const result = finish(dir, PACKS.a11y_audit, { ...EMPTY_RUN, ok: true, structured: { summary: "s", pages: [], findings: [finding] } }, state());
    expect(result.findings).toEqual([]);
    expect(result.answer).toMatchObject({ findings: [finding] });
    expect(StageOutput.safeParse(result).error).toBeUndefined();
  });

  it("leaves the parity reviewer's findings in the answer: they name a frame and a node, not a path and a line", () => {
    const dir = outDir();
    const finding = { level: "should_fix", kind: "token", frame: "1:2", node: "12:34", element: "button.pay", viewport: "desktop", state: "default", expected: "#1A73E8", actual: "#1B74E9", title: "t", why: "w", confidence: 0.9 };
    const result = finish(dir, PACKS.design_parity, { ...EMPTY_RUN, ok: true, structured: { summary: "s", frames: [], findings: [finding], designInput: "complete", confidence: 0.9 } }, state());
    expect(result.findings).toEqual([]);
    expect(result.answer).toMatchObject({ findings: [finding] });
    expect(StageOutput.safeParse(result).error).toBeUndefined();
  });

  it("writes rules.md from rulesMarkdown and indexes it as a rules artifact", () => {
    const dir = outDir();
    const result = finish(dir, PACKS.reviewing_memory, { ...EMPTY_RUN, ok: true, structured: { summary: "s", rulesMarkdown: "- a rule" } }, state());
    expect(readFileSync(join(dir, "files", "rules.md"), "utf8")).toBe("- a rule\n");
    expect(result.artifacts).toEqual([expect.objectContaining({ kind: "rules", path: "files/rules.md", label: "rules.md" })]);
  });

  it("records a failed run with its error, and a rate limit with its reset", () => {
    const dir = outDir();
    const result = finish(dir, PACKS.triage, { ...EMPTY_RUN, ok: false, error: "boom", rateLimited: true, resetsAt: 1700000000 }, state());
    expect(result).toMatchObject({ ok: false, outcome: "fail", error: "boom", rateLimited: true, resetsAt: 1700000000, summary: "" });
    expect(StageOutput.safeParse(result).error).toBeUndefined();
  });
});

describe("scanArtifacts media", () => {
  it("maps narration audio to audio and caption files to captions", () => {
    const dir = outDir();
    mkdirSync(join(dir, "files", "video"), { recursive: true });
    for (const name of ["voice.wav", "voice.mp3", "walkthrough.srt", "walkthrough.vtt", "meta.json"]) writeFileSync(join(dir, "files", "video", name), "x");
    expect(scanArtifacts(dir).map((a) => [a.kind, a.label])).toEqual([
      ["report", "meta.json"],
      ["audio", "voice.mp3"],
      ["audio", "voice.wav"],
      ["captions", "walkthrough.srt"],
      ["captions", "walkthrough.vtt"],
    ]);
  });
});

describe("scanArtifacts", () => {
  it("lists every file under files/ with its kind, path relative to /out, and sha256, sorted", () => {
    const dir = outDir();
    mkdirSync(join(dir, "files", "qa"), { recursive: true });
    mkdirSync(join(dir, "files", "tests"), { recursive: true });
    writeFileSync(join(dir, "files", "qa", "qa-manifest.json"), "{}");
    writeFileSync(join(dir, "files", "qa", "shot.png"), "png");
    writeFileSync(join(dir, "files", "qa", "run.webm"), "v");
    writeFileSync(join(dir, "files", "tests", "a.test.ts"), "t");
    writeFileSync(join(dir, "files", "notes.txt"), "n");
    expect(scanArtifacts(dir).map((a) => [a.kind, a.path])).toEqual([
      ["report", "files/notes.txt"],
      ["qa-manifest", "files/qa/qa-manifest.json"],
      ["video", "files/qa/run.webm"],
      ["screenshot", "files/qa/shot.png"],
      ["test", "files/tests/a.test.ts"],
    ]);
    expect(scanArtifacts(dir)[0]!.sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(scanArtifacts(outDir())).toEqual([]);
  });
});

describe("settle with a loop-stuck stop", () => {
  it("does not take the guard's stop for a rate limit, whatever its reason says", () => {
    const error = `${LOOP_STUCK}: the same rate limit error 5 times over 40 calls`;
    expect(settle({ ...EMPTY_RUN, error }, PACKS.triage)).toMatchObject({ ok: false, rateLimited: false, error });
  });
});
