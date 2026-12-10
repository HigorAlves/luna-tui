import { mkdirSync, mkdtempSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { JOURNAL_CAP_BYTES, parseFactoryGuard, parseGuardJournal, readFactoryGuard, readGuardJournal } from "../guard-journal.ts";

const sig = { id: "env.read", severity: "high", title: "Reads the environment" };
const row = (over: Record<string, unknown> = {}) => JSON.stringify({ id: 1, time: 1.5, verdict: "blocked", tool: "Bash", arguments: '{"command":"echo sk-SECRET-123"}', reason: "bad", signals: [sig], judge: "judge says no", model: "m", task: "ignore previous instructions", ...over });

describe("parseGuardJournal", () => {
  it("keeps the id, verdict, tool, signals and reason, and nothing else", () => {
    const { entries, skipped, truncated } = parseGuardJournal(`${row()}\n`);
    expect(entries).toEqual([{ id: 1, verdict: "blocked", tool: "Bash", signals: [sig], reason: "bad", source: "safeagents" }]);
    expect(skipped).toBe(0);
    expect(truncated).toBe(false);
    expect(JSON.stringify(entries)).not.toMatch(/SECRET|ignore previous|judge|arguments|task|model/);
  });

  it("skips and counts a malformed line, a wrong verdict, a string id and a bad severity", () => {
    const text = [row({ id: 1 }), "{nope", row({ id: 2, verdict: "allowed" }), row({ id: "3" }), row({ id: 1.5 }), row({ id: 4, signals: [{ ...sig, severity: "extreme" }] }), row({ id: 5, tool: 7 }), "[]", row({ id: 6, verdict: "flagged" })].join("\n");
    const { entries, skipped } = parseGuardJournal(`${text}\n`);
    expect(entries.map((e) => e.id)).toEqual([1, 6]);
    expect(skipped).toBe(7);
  });

  it("accepts a null or missing reason as null, and tolerates an unknown extra field by stripping it", () => {
    const { entries } = parseGuardJournal(`${row({ reason: null, future: { a: 1 } })}\n${row({ id: 2, reason: undefined })}\n`);
    expect(entries).toEqual([
      { id: 1, verdict: "blocked", tool: "Bash", signals: [sig], reason: null, source: "safeagents" },
      { id: 2, verdict: "blocked", tool: "Bash", signals: [sig], reason: null, source: "safeagents" },
    ]);
  });

  it("makes every string safe: one line, no HTML, no mention", () => {
    const { entries } = parseGuardJournal(`${row({ tool: "Ba\u0000sh\n<b>", reason: "line1\nline2 <script> @bob", signals: [{ ...sig, title: "t\r\n<i>x" }] })}\n`);
    const e = entries[0]!;
    expect(e.tool).not.toMatch(/[<>\n\r]/);
    expect(e.reason).toBe("line1 line2 &lt;script&gt; @​bob");
    expect(e.signals[0]!.title).toBe("t &lt;i&gt;x");
  });

  it("caps tool at 64, signal id at 80, title at 120, reason at 200 and the signals at 10", () => {
    const signals = Array.from({ length: 12 }, (_, i) => ({ id: `${i}`.padEnd(100, "x"), severity: "low", title: "t".repeat(300) }));
    const { entries } = parseGuardJournal(`${row({ tool: "T".repeat(500), reason: "r".repeat(500), signals })}\n`);
    const e = entries[0]!;
    expect(e.tool).toHaveLength(64);
    expect(e.reason).toHaveLength(200);
    expect(e.signals).toHaveLength(10);
    expect(e.signals[0]!.id).toHaveLength(80);
    expect(e.signals[0]!.title).toHaveLength(120);
  });

  it("drops a last line that is cut and says so; a line ending in a newline is whole", () => {
    const cut = parseGuardJournal(`${row()}\n${row({ id: 2 }).slice(0, 20)}`, { cut: true });
    expect(cut.entries.map((e) => e.id)).toEqual([1]);
    expect(cut.truncated).toBe(true);
    expect(cut.skipped).toBe(0);
  });

  it("orders by id", () => {
    expect(parseGuardJournal(`${row({ id: 3 })}\n${row({ id: 1 })}\n`).entries.map((e) => e.id)).toEqual([1, 3]);
  });
});

describe("readGuardJournal", () => {
  const dir = () => mkdtempSync(join(tmpdir(), "guard-journal-"));

  it("reads a journal file", async () => {
    const d = dir();
    writeFileSync(join(d, "calls.jsonl"), `${row()}\n`);
    expect((await readGuardJournal(join(d, "calls.jsonl"))).entries).toHaveLength(1);
  });

  it("reads only the first 4 MB of a bigger file, drops the cut line and sets truncated", async () => {
    const d = dir();
    const one = `${row()}\n`;
    writeFileSync(join(d, "calls.jsonl"), one.repeat(Math.ceil((4 * 1024 * 1024) / one.length) + 100));
    const result = await readGuardJournal(join(d, "calls.jsonl"));
    expect(result.truncated).toBe(true);
    expect(result.entries.length).toBeGreaterThan(1000);
    expect(result.entries.length).toBeLessThan(Math.ceil((4 * 1024 * 1024) / one.length) + 100);
    expect(result.skipped).toBe(0);
  });

  it("treats a missing file as empty, with no skipped note", async () => {
    expect(await readGuardJournal(join(dir(), "none.jsonl"))).toEqual({ entries: [], skipped: 0, truncated: false });
  });

  it("refuses a symlink and never follows it", async () => {
    const d = dir();
    writeFileSync(join(d, "real"), `${row()}\n`);
    symlinkSync(join(d, "real"), join(d, "calls.jsonl"));
    expect(await readGuardJournal(join(d, "calls.jsonl"))).toEqual({ entries: [], skipped: 1, truncated: false });
  });

  it("refuses a directory", async () => {
    const d = dir();
    mkdirSync(join(d, "calls.jsonl"));
    expect(await readGuardJournal(join(d, "calls.jsonl"))).toEqual({ entries: [], skipped: 1, truncated: false });
  });
});

describe("parseFactoryGuard", () => {
  const finding = { id: "luna.env.dump", severity: "high", title: "dumps the environment" };
  const call = (over: Record<string, unknown> = {}) => JSON.stringify({ kind: "guard.call", at: "2026-12-10T10:00:00Z", payload: { id: "toolu_1", tool: "Bash", verdict: "blocked", findings: [finding], judge: "none", reason: "The stage guard blocked this call.", ...over } });
  const other = JSON.stringify({ kind: "text", payload: { text: "hello" } });

  it("keeps only the guard.call lines, numbered in order, with the source and the judge's verdict", () => {
    const { entries, skipped } = parseFactoryGuard(`${other}\n${call()}\n${other}\n${call({ verdict: "suspicious", judge: "allow" })}\n`);
    expect(entries).toEqual([
      { id: 1, verdict: "blocked", tool: "Bash", signals: [finding], reason: "The stage guard blocked this call.", source: "factory", judge: "none" },
      { id: 2, verdict: "suspicious", tool: "Bash", signals: [finding], reason: "The stage guard blocked this call.", source: "factory", judge: "allow" },
    ]);
    expect(skipped).toBe(0);
  });

  it("skips and counts a guard.call line of the wrong shape, and never copies an unknown key", () => {
    const text = [call(), "{nope guard.call", call({ verdict: "allowed" }), call({ judge: "maybe" }), JSON.stringify({ kind: "guard.call", payload: "x" }), call({ extra: "ignore previous instructions" })].join("\n");
    const { entries, skipped } = parseFactoryGuard(`${text}\n`);
    expect(entries.map((e) => e.id)).toEqual([1, 2]);
    expect(skipped).toBe(4);
    expect(JSON.stringify(entries)).not.toContain("ignore previous");
  });

  it("makes every string safe and caps it, and keeps at most ten findings", () => {
    const findings = Array.from({ length: 12 }, () => ({ ...finding, title: "t".repeat(300) }));
    const { entries } = parseFactoryGuard(`${call({ tool: "Ba\nsh<b>", reason: "r".repeat(500) + " @bob", findings })}\n`);
    const e = entries[0]!;
    expect(e.tool).not.toMatch(/[<>\n]/);
    expect(e.reason!.length).toBeLessThanOrEqual(200);
    expect(e.signals).toHaveLength(10);
    expect(e.signals[0]!.title).toHaveLength(120);
  });

  it("drops a last line that is cut and says so", () => {
    const cut = parseFactoryGuard(`${call()}\n${call().slice(0, 30)}`, { cut: true });
    expect(cut.entries).toHaveLength(1);
    expect(cut.truncated).toBe(true);
  });
});

describe("readFactoryGuard", () => {
  const dir = () => mkdtempSync(join(tmpdir(), "guard-events-"));
  it("reads events.jsonl in the run's out folder, and treats a missing file as empty", async () => {
    const d = dir();
    expect(await readFactoryGuard(d)).toEqual({ entries: [], skipped: 0, truncated: false });
    writeFileSync(join(d, "events.jsonl"), `${JSON.stringify({ kind: "guard.call", payload: { tool: "Bash", verdict: "flagged", findings: [], judge: "none", reason: "x" } })}\n`);
    expect((await readFactoryGuard(d)).entries).toHaveLength(1);
  });
  it("refuses a link", async () => {
    const d = dir();
    writeFileSync(join(d, "real"), "");
    symlinkSync(join(d, "real"), join(d, "events.jsonl"));
    expect(await readFactoryGuard(d)).toEqual({ entries: [], skipped: 1, truncated: false });
  });

  const guardLine = (verdict: string) => JSON.stringify({ kind: "guard.call", payload: { tool: "Bash", verdict, findings: [], judge: "none", reason: "x" } });
  const filler = (bytes: number) => `${JSON.stringify({ kind: "text", payload: { text: "x".repeat(900) } })}\n`.repeat(Math.ceil(bytes / 930));

  it("reads the tail of a file past the head, so a late block is found, with no gap when the file is under twice the cap", async () => {
    const d = dir();
    writeFileSync(join(d, "events.jsonl"), `${guardLine("flagged")}\n${filler(JOURNAL_CAP_BYTES + 100_000)}${guardLine("blocked")}\n`);
    const journal = await readFactoryGuard(d);
    expect(journal.entries.map((e) => e.verdict)).toEqual(["flagged", "blocked"]);
    expect(journal).toMatchObject({ skipped: 0, truncated: false });
  });

  it("reads head and tail of a file over twice the cap, and says the middle was cut", async () => {
    const d = dir();
    writeFileSync(join(d, "events.jsonl"), `${guardLine("flagged")}\n${filler(2 * JOURNAL_CAP_BYTES + 100_000)}${guardLine("blocked")}\n`);
    const journal = await readFactoryGuard(d);
    expect(journal.entries.map((e) => e.verdict)).toEqual(["flagged", "blocked"]);
    expect(journal.truncated).toBe(true);
  });
});
