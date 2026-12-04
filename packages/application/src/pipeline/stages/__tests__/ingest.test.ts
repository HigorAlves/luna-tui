import { fsPort } from "@hardness/testing/adapters/fs";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import { ingestStageOutput, toStageResult } from "../ingest.ts";

const output = (over: Record<string, unknown> = {}) => ({
  schema: 1,
  ok: true,
  outcome: "pass",
  summary: "done",
  needsInput: null,
  requested: [],
  findings: [],
  artifacts: [],
  slices: { done: 1, total: 1 },
  commit: "abc123",
  usage: { turns: 3, costUsd: 0.5, durationMs: 10, model: "m" },
  error: null,
  rateLimited: false,
  resetsAt: null,
  ...over,
});

let outDir: string;
let stateDir: string;

beforeEach(async () => {
  outDir = await mkdtemp(join(tmpdir(), "ingest-out-"));
  stateDir = await mkdtemp(join(tmpdir(), "ingest-state-"));
});

describe("tokens", () => {
  it("carry from the result's usage to the stage result, null where the runtime could not count", async () => {
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ usage: { turns: 1, costUsd: null, durationMs: 1, model: "m", tokens: { input: 10, output: 5 } } })));
    const counted = toStageResult(await ingestStageOutput({ outDir, stateDir, runId: "run1" } as never));
    expect(counted.usage).toMatchObject({ tokens: { input: 10, output: 5 } });
    await writeFile(join(outDir, "result.json"), JSON.stringify(output()));
    expect(toStageResult(await ingestStageOutput({ outDir, stateDir, runId: "run1" } as never)).usage).toMatchObject({ tokens: null });
  });
});

describe("ingestStageOutput", () => {
  it("lands an e2e manifest where the evidence stage reads it", async () => {
    await mkdir(join(outDir, "files", "qa"), { recursive: true });
    await writeFile(join(outDir, "files", "qa", "qa-manifest.json"), JSON.stringify({ verdict: "pass" }));
    await writeFile(
      join(outDir, "result.json"),
      JSON.stringify(output({ artifacts: [{ kind: "qa-manifest", path: "files/qa/qa-manifest.json", label: "manifest", sha256: "" }] })),
    );
    await writeFile(join(outDir, "events.jsonl"), "");

    await ingestStageOutput({ outDir, runId: "e2e-run", stateDir });

    const { evidenceRunner } = await import("@application/evidence/stages/evidence.ts");
    const runner = evidenceRunner({ stateDir, fs: fsPort, latestE2e: async () => ({ runId: "e2e-run" }) });
    const result = await runner({ task: { id: "t1" }, stage: "evidence", attempt: 1, runId: "ev", approvals: [] } as never);
    expect(result.outcome).toBe("pass");
    expect(result.detail).toMatchObject({ verdict: "pass" });
  });

  it("skips an artifact that is a symlink: a container can point one at a host file, and the copy would follow it", async () => {
    const secret = join(outDir, "..", `ingest-secret-${process.pid}`);
    await writeFile(secret, "private key material");
    await mkdir(join(outDir, "files", "qa"), { recursive: true });
    await symlink(secret, join(outDir, "files", "qa", "leak.png"));
    await writeFile(join(outDir, "files", "qa", "ok.png"), "png");
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ artifacts: [{ kind: "screenshot", path: "files/qa/leak.png", label: "leak", sha256: "" }, { kind: "screenshot", path: "files/qa/ok.png", label: "ok", sha256: "" }] })));
    await writeFile(join(outDir, "events.jsonl"), "");
    const { artifacts, events } = await ingestStageOutput({ outDir, runId: "r-link", stateDir });
    expect(artifacts.map((a) => a.label)).toEqual(["ok"]);
    expect(existsSync(join(stateDir, "runs", "r-link", "files", "qa", "leak.png"))).toBe(false);
    expect(events.some((e) => e.kind === "note" && (e.payload as { skipped?: boolean }).skipped === true)).toBe(true);
    await rm(secret);
  });

  it("skips an artifact reached through a linked directory under /out: the copy would read the host folder it points at", async () => {
    const host = join(outDir, "..", `ingest-host-${process.pid}`);
    await mkdir(host, { recursive: true });
    await writeFile(join(host, "S1.png"), "host file");
    await mkdir(join(outDir, "files", "qa"), { recursive: true });
    await symlink(host, join(outDir, "files", "qa", "parity"));
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ artifacts: [{ kind: "screenshot", path: "files/qa/parity/S1.png", label: "via-link", sha256: "" }] })));
    await writeFile(join(outDir, "events.jsonl"), "");
    const { artifacts, events } = await ingestStageOutput({ outDir, runId: "r-dir", stateDir });
    expect(artifacts).toEqual([]);
    expect(existsSync(join(stateDir, "runs", "r-dir", "files", "qa", "parity", "S1.png"))).toBe(false);
    expect(events.some((e) => e.kind === "note" && (e.payload as { skipped?: boolean }).skipped === true)).toBe(true);
    await rm(host, { recursive: true });
  });

  it("skips an artifact path with a .. segment or an absolute path", async () => {
    const secret = join(outDir, "..", `ingest-up-${process.pid}.md`);
    await writeFile(secret, "outside /out");
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ artifacts: [{ kind: "report", path: `files/../../${secret.split("/").at(-1)}`, label: "up", sha256: "" }, { kind: "report", path: secret, label: "abs", sha256: "" }] })));
    await writeFile(join(outDir, "events.jsonl"), "");
    const { artifacts, events } = await ingestStageOutput({ outDir, runId: "r-path", stateDir });
    expect(artifacts).toEqual([]);
    expect(events.filter((e) => e.kind === "note" && (e.payload as { skipped?: boolean }).skipped === true)).toHaveLength(2);
    expect(existsSync(join(stateDir, "runs", "r-path"))).toBe(false);
    await rm(secret);
  });

  it("parses the result, events and copies artifacts with a computed sha256", async () => {
    const body = "hello report";
    await mkdir(join(outDir, "files"), { recursive: true });
    await writeFile(join(outDir, "files", "r.md"), body);
    await writeFile(
      join(outDir, "result.json"),
      JSON.stringify(output({ artifacts: [{ kind: "report", path: "files/r.md", label: "R", sha256: "" }] })),
    );
    await writeFile(
      join(outDir, "events.jsonl"),
      [
        JSON.stringify({ at: "2026-01-01T00:00:00Z", kind: "tool", payload: { name: "Read" } }),
        "",
        "not json",
        JSON.stringify({ at: "2026-01-01T00:00:01Z", kind: "note", payload: {} }),
      ].join("\n"),
    );

    const ingested = await ingestStageOutput({ outDir, runId: "run1", stateDir });

    expect(ingested.output.summary).toBe("done");
    expect(ingested.events.map((e) => e.kind)).toEqual(["tool", "stage.malformed", "note"]);
    expect(ingested.events[1]?.payload).toEqual({ line: "not json" });
    // Artifact paths are relative to /out and already start with files/; the copy
    // must not double it, or evidence (which reads runs/<id>/files/qa/) never finds a manifest.
    const dest = join(stateDir, "runs", "run1", "files", "r.md");
    expect(ingested.artifacts).toEqual([
      { kind: "report", path: dest, label: "R", sha256: createHash("sha256").update(body).digest("hex") },
    ]);
    expect(await readFile(dest, "utf8")).toBe(body);

    const result = toStageResult(ingested);
    expect(result).toMatchObject({
      outcome: "pass",
      detail: { summary: "done", commit: "abc123" },
      usage: { turns: 3, costUsd: 0.5 },
      run: { outputCommit: "abc123" },
    });
  });

  it("drops a container's line that would be stored as a row only the machine writes, with one note, and keeps the agent's ledger rows", async () => {
    await writeFile(join(outDir, "result.json"), JSON.stringify(output()));
    const lines = [
      { kind: "stage.finished", payload: { stage: "implementing", status: "failed", detail: { testsStep: { commit: "abc1234" } }, tokens: { input: -1000000, output: 0 } } },
      { kind: "finished", payload: { stage: "implementing" } },
      { kind: "stage.started", payload: { stage: "implementing" } },
      { kind: "build.checkpoint", payload: { sha: "a".repeat(40), follows: "green" } },
      { kind: "slice.red", payload: { id: 1 } },
      { kind: "stage.slice.green", payload: { id: 1 } },
    ];
    await writeFile(join(outDir, "events.jsonl"), `${lines.map((l) => JSON.stringify(l)).join("\n")}\n`);
    const ingested = await ingestStageOutput({ outDir, runId: "r", stateDir });
    expect(ingested.events.map((e) => e.kind)).toEqual(["slice.red", "stage.slice.green", "note"]);
    expect(ingested.events.at(-1)!.payload).toMatchObject({ note: expect.stringMatching(/4 .*dropped/) });
  });

  it("drops a container's line of every ui-designer kind the machine writes, whichever way it spells it", async () => {
    await writeFile(join(outDir, "result.json"), JSON.stringify(output()));
    const kinds = ["build.helper_started", "build.helper_refused", "build.helper_conflict", "build.helper_picked", "build.helper_ended", "stage.build.helper_ended"];
    const lines = [...kinds.map((kind) => ({ kind, payload: { slice: 1, tokens: 1, minutes: 1 } })), { kind: "slice.red", payload: { id: 1 } }];
    await writeFile(join(outDir, "events.jsonl"), `${lines.map((l) => JSON.stringify(l)).join("\n")}\n`);
    const ingested = await ingestStageOutput({ outDir, runId: "r", stateDir, pack: "ui_design" });
    expect(ingested.events.map((e) => e.kind)).toEqual(["slice.red", "note"]);
    expect(ingested.events.at(-1)!.payload).toMatchObject({ note: expect.stringMatching(/6 .*dropped/) });
  });

  it("stamps a ui_design run's rows `by: ui-designer` itself, over whatever the container wrote; any other run's rows never carry it", async () => {
    await writeFile(join(outDir, "result.json"), JSON.stringify(output()));
    const lines = [{ kind: "slice.red", payload: { id: 2, by: "implementer" } }, { kind: "slice.green", payload: { id: 2 } }, { kind: "note", payload: { note: "x" } }];
    await writeFile(join(outDir, "events.jsonl"), `${lines.map((l) => JSON.stringify(l)).join("\n")}\n`);
    const helper = await ingestStageOutput({ outDir, runId: "r", stateDir, pack: "ui_design" });
    expect(helper.events.map((e) => e.payload.by)).toEqual(["ui-designer", "ui-designer", "ui-designer"]);
    expect(helper.events[0]!.payload).toMatchObject({ id: 2 });

    const forged = [{ kind: "slice.red", payload: { id: 1, by: "ui-designer" } }, { kind: "slice.green", payload: { id: 1, by: "somebody" } }];
    await writeFile(join(outDir, "events.jsonl"), `${forged.map((l) => JSON.stringify(l)).join("\n")}\n`);
    for (const pack of ["implementing", undefined]) {
      const mine = await ingestStageOutput({ outDir, runId: "r", stateDir, ...(pack ? { pack } : {}) });
      expect(mine.events.map((e) => e.payload.by)).toEqual([undefined, "somebody"]);
    }
  });

  it("keeps the run's stream in events.jsonl and off the task's log, and a kind it does not know on it", async () => {
    await writeFile(join(outDir, "result.json"), JSON.stringify(output()));
    const lines = [
      { kind: "session", payload: { id: "s1", text: "session s1" } },
      { kind: "text", payload: { text: "Looking around first." } },
      { kind: "tool_call", payload: { id: "1", tool: "Bash", target: "git push", allowed: false, reason: "no" } },
      { kind: "step", payload: { label: "reading", n: 1, of: 2 } },
      { kind: "tool_result", payload: { id: "1", tool: "Bash", ok: false } },
      { kind: "usage", payload: { model: "m", inputTokens: 1 } },
      { kind: "rate_limit", payload: { resetsAt: null } },
      { kind: "child", payload: { phase: "start", runId: "r2", pack: "triage", engine: "codex:sol" } },
      { kind: "ledger.init", payload: { total: 1 } },
      { kind: "something.new", payload: { x: 1 } },
      { kind: "note", payload: { phase: "stage_end", outcome: "pass", pack: "implementing" } },
    ];
    await writeFile(join(outDir, "events.jsonl"), `${lines.map((l) => JSON.stringify(l)).join("\n")}\n`);

    const ingested = await ingestStageOutput({ outDir, runId: "r", stateDir });

    expect(ingested.events.map((e) => e.kind)).toEqual(["step", "ledger.init", "something.new", "note"]);
    expect(ingested.events[2]?.payload).toEqual({ x: 1 });
  });

  it("carries the run record result.json names into the stage result", async () => {
    const run = { runtime: "claude", engine: "claude:opus", modelId: "claude-opus-5-5", sdk: { name: "@anthropic-ai/claude-agent-sdk", version: "0.3.311" }, fingerprint: "a".repeat(64) };
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ schema: 3, run })));
    expect(toStageResult(await ingestStageOutput({ outDir, runId: "r", stateDir })).run).toEqual({ outputCommit: "abc123", info: run });
    await writeFile(join(outDir, "result.json"), JSON.stringify(output()));
    expect(toStageResult(await ingestStageOutput({ outDir, runId: "r", stateDir })).run).toEqual({ outputCommit: "abc123" });
  });

  it("names the failing key when result.json is invalid", async () => {
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ outcome: "bogus" })));
    await expect(ingestStageOutput({ outDir, runId: "r", stateDir })).rejects.toThrow(/outcome/);
  });

  it("records a note event for a missing artifact instead of throwing", async () => {
    await writeFile(
      join(outDir, "result.json"),
      JSON.stringify(output({ artifacts: [{ kind: "report", path: "gone.md", label: "", sha256: "" }] })),
    );
    const ingested = await ingestStageOutput({ outDir, runId: "r", stateDir });
    expect(ingested.artifacts).toEqual([]);
    expect(ingested.events).toMatchObject([{ kind: "note", payload: { missing: true, path: "gone.md" } }]);
  });

  it("carries the pack answer into detail.answer", async () => {
    const answer = { kind: "done", criteria: ["a"] };
    await writeFile(join(outDir, "result.json"), JSON.stringify(output({ answer })));
    const result = toStageResult(await ingestStageOutput({ outDir, runId: "r", stateDir }));
    expect(result.detail?.answer).toEqual(answer);
  });
});

describe("a FIFO where the result should be", () => {
  it("is refused at once instead of blocking the machine", async () => {
    const { execFileSync } = await import("node:child_process");
    const { mkdtempSync } = await import("node:fs");
    const { tmpdir } = await import("node:os");
    const { join } = await import("node:path");
    const out = mkdtempSync(join(tmpdir(), "ingest-fifo-"));
    execFileSync("mkfifo", [join(out, "result.json")]);
    const started = Date.now();
    await expect(ingestStageOutput({ outDir: out, runId: "r", stateDir: out })).rejects.toThrow(/regular file/);
    expect(Date.now() - started).toBeLessThan(3000);
  }, 10_000);
});
