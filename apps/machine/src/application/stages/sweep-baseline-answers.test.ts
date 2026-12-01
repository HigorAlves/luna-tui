// Build's comparison with the base keeps what the base answered, and shares it with Verify's.
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import { baseAnswerStore } from "../../adapters/fs/base-answer-store.ts";
import { baseAnswerKey } from "../../domain/base-answers.ts";
import { checkCommand } from "../../domain/checks.ts";
import { confirmOnBase } from "./sweep-baseline.ts";

const BASE = "a".repeat(40);
const baseLint = ["packages/domain/src/Task/index.ts:8:1 assist/source/organizeImports FIXABLE", "  × The imports and exports are not sorted.", "Checked 900 files in 2.1s. Found 24 errors."].join("\n");
const checks = [{ name: "lint", run: "yarn lint" }];
const outcome = { status: "failed" as const, ran: ["lint"], failed: [{ name: "lint", tail: baseLint }] };

function rig(stateDir: string) {
  const clone = vi.fn(async (_sha: string) => ({ path: "/clones/base" }));
  const run = vi.fn(async (commands: Array<{ name: string }>, _cwd: string) => ({ reports: commands.map((c) => ({ name: c.name, ok: false, tail: baseLint })) }));
  const events: Array<Record<string, unknown>> = [];
  const cache = baseAnswerStore(stateDir).forRepo("/repos/app");
  const deps = { checks, base: async () => BASE, clone, remove: async () => {}, run: run as never, answers: { cache, image: "sha256:image", onAnswer: (e: Record<string, unknown>) => void events.push(e) } };
  return { deps, clone, run, events, cache };
}

describe("Build's comparison with the base", () => {
  it("asks the base once: the same failing check on the same base, a round later, is answered from the store with no clone and no run", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-answers-"));
    const first = rig(stateDir);
    expect((await confirmOnBase(outcome, first.deps)).redOnBase).toEqual(["lint"]);
    expect(first.run).toHaveBeenCalledTimes(1);
    const second = rig(stateDir);
    const result = await confirmOnBase(outcome, second.deps);
    expect(result.redOnBase).toEqual(["lint"]);
    expect(second.clone).not.toHaveBeenCalled();
    expect(second.run).not.toHaveBeenCalled();
  });

  it("says in its events whether each answer was asked (miss) or kept (hit)", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-answers-"));
    const first = rig(stateDir);
    await confirmOnBase(outcome, first.deps);
    const second = rig(stateDir);
    await confirmOnBase(outcome, second.deps);
    expect(first.events).toEqual([{ check: "lint", base: BASE, result: "miss", red: true }]);
    expect(second.events).toEqual([{ check: "lint", base: BASE, result: "hit", red: true }]);
  });

  it("reads an answer Verify wrote for the same question (one store, one key), and asks only for the checks that have none", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-answers-"));
    const { deps, cache, run } = rig(stateDir);
    const twoChecks = [...checks, { name: "types", run: "yarn types" }];
    await cache.set(baseAnswerKey({ commit: BASE, image: "sha256:image", name: "lint", command: checkCommand(twoChecks[0]!).argv.join(" "), files: [] }), { red: true, at: Date.now(), steady: true, output: baseLint });
    const result = await confirmOnBase({ ...outcome, ran: ["lint", "types"], failed: [{ name: "lint", tail: baseLint }, { name: "types", tail: "error TS2322" }] }, { ...deps, checks: twoChecks });
    expect(run.mock.calls.map((c) => c[0].map((x) => x.name))).toEqual([["types"]]);
    expect(result.redOnBase).toEqual(["lint"]);
  });

  it("keeps no answer from a check the budget cut short: it says nothing about the base", async () => {
    const stateDir = mkdtempSync(join(tmpdir(), "sweep-answers-"));
    const first = rig(stateDir);
    first.run.mockResolvedValue({ reports: [{ name: "lint", ok: false, tail: "skipped: the checks budget ran out" }] });
    await confirmOnBase(outcome, first.deps);
    const second = rig(stateDir);
    await confirmOnBase(outcome, second.deps);
    expect(second.run).toHaveBeenCalledTimes(1);
  });
});
