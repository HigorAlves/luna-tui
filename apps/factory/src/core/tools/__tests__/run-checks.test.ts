import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import { LUNA_TOOLS, lunaHandlers } from "../luna-tools.ts";

const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-c", "user.email=t@t", "-c", "user.name=t", ...args], { cwd, encoding: "utf8" }).trim();

let work: string;
let base: string;
beforeEach(() => {
  work = mkdtempSync(join(tmpdir(), "luna-run-checks-"));
  git(work, "init", "-q");
  mkdirSync(join(work, "web"));
  writeFileSync(join(work, "web", "a.ts"), "one\n");
  writeFileSync(join(work, "keep.txt"), "x\n");
  git(work, "add", ".");
  git(work, "commit", "-q", "-m", "base");
  base = git(work, "rev-parse", "HEAD");
});

const make = (checks: unknown, extra: Record<string, unknown> = {}) =>
  lunaHandlers({ ledgerPath: join(work, "..", `ledger-${Date.now()}-${Math.random()}.json`), decisions: [], emit: () => {}, work, checks: checks as never, baseCommit: base, commands: ["sh", "echo", "exit", "node"], ...extra } as never);

const web = { name: "web", run: "echo web ok", paths: ["web/**"] };
const docs = { name: "docs", run: "echo docs ok", paths: ["docs/**"] };
const lint = { name: "lint", run: "echo lint ok" };

describe("run_checks", () => {
  it("is described for the runtimes", () => {
    expect(Object.keys(LUNA_TOOLS)).toContain("run_checks");
  });

  it("selects by the files changed against the base, committed, edited and new", async () => {
    writeFileSync(join(work, "web", "a.ts"), "two\n");
    const r = (await make([web, docs, lint]).call("run_checks", {})) as { ran: { name: string; passed: boolean }[]; skipped: { name: string; reason: string }[] };
    expect(r.ran.map((c) => [c.name, c.passed])).toEqual([["web", true], ["lint", true]]);
    expect(r.skipped).toEqual([{ name: "docs", reason: "no change under docs/**" }]);
    mkdirSync(join(work, "docs"));
    writeFileSync(join(work, "docs", "n.md"), "n\n");
    const again = (await make([web, docs, lint]).call("run_checks", {})) as { ran: { name: string }[] };
    expect(again.ran.map((c) => c.name)).toEqual(["web", "docs", "lint"]);
  });

  it("uses the files that the call names instead, and always runs a ci check", async () => {
    const ci = { name: "ci: build", run: "echo ci", paths: ["nothing/**"] };
    const r = (await make([web, docs, ci]).call("run_checks", { files: ["docs/x.md"] })) as { ran: { name: string }[] };
    expect(r.ran.map((c) => c.name)).toEqual(["docs", "ci: build"]);
  });

  it("reports a failure with its failing tests and a bounded tail", async () => {
    writeFileSync(join(work, "fail.sh"), "echo ' FAIL  src/a.test.ts > suite > name'\ni=0\nwhile [ $i -lt 400 ]; do echo line-$i; i=$((i+1)); done\nexit 3\n");
    const run = "sh fail.sh";
    const r = (await make([{ name: "unit", run }]).call("run_checks", {})) as { ran: { passed: boolean; failingTests: string[]; tail: string; seconds: number }[] };
    expect(r.ran[0]).toMatchObject({ passed: false, failingTests: ["src/a.test.ts > suite > name"] });
    expect(r.ran[0]!.tail.length).toBeLessThanOrEqual(3000);
    expect(r.ran[0]!.tail).toContain("line-399");
    expect(typeof r.ran[0]!.seconds).toBe("number");
  });

  it("runs in the directory of the check and stops at the time limit", async () => {
    const r = (await make([{ name: "cwd", run: "ls a.ts", cwd: "web" }, { name: "slow", run: "sleep 5" }], { checkTimeoutMs: 200, commands: ["ls", "sleep"] }).call("run_checks", {})) as { ran: { name: string; passed: boolean; timedOut?: boolean }[] };
    expect(r.ran[0]).toMatchObject({ name: "cwd", passed: true });
    expect(r.ran[1]).toMatchObject({ name: "slow", passed: false, timedOut: true });
  });

  it("skips a check that the pack's shell would refuse, and one that the machine runs", async () => {
    const r = (await make([{ name: "bad", run: "curl http://x" }, { name: "sec", run: "echo s", secrets: ["TOKEN"] }, { name: "off", run: "rm -rf x" }]).call("run_checks", {})) as { ran: unknown[]; skipped: { name: string; reason: string }[] };
    expect(r.ran).toEqual([]);
    expect(r.skipped.map((s) => s.name)).toEqual(["bad", "sec", "off"]);
    expect(r.skipped[1]!.reason).toContain("machine");
  });

  it("answers an error when no checks are declared", async () => {
    expect(await make(undefined).call("run_checks", {})).toMatchObject({ error: expect.stringContaining("no checks") });
  });
});

describe("slice_set actualLoc", () => {
  it("takes the lines added and deleted from git when the call names a commit", async () => {
    writeFileSync(join(work, "web", "a.ts"), "one\ntwo\nthree\n");
    writeFileSync(join(work, "keep.txt"), "");
    git(work, "commit", "-q", "-am", "slice");
    const sha = git(work, "rev-parse", "HEAD");
    const luna = make([]);
    await luna.call("slice_init", { slices: [{ id: 1, title: "a" }] });
    const r = await luna.call("slice_set", { id: 1, status: "committed", commit: sha, actualLoc: 999 });
    expect(r).toMatchObject({ actualLoc: 3, commit: sha });
  });

  it("keeps the number of the agent when git cannot answer", async () => {
    const luna = make([]);
    await luna.call("slice_init", { slices: [{ id: 1, title: "a" }] });
    expect(await luna.call("slice_set", { id: 1, status: "committed", commit: "deadbeef", actualLoc: 7 })).toMatchObject({ actualLoc: 7 });
  });
});
