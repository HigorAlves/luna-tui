import { PACKS, type StageInput } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { checkCall } from "../../guards/guards.ts";
import { guardPolicy } from "../../../runtimes/claude/run.ts";
import { CLAUDE_TOOL_NAMES, factoryRules } from "../../render/render.ts";
import { packForRun } from "../run-pack.ts";

const of = (pack: StageInput["pack"], context: Partial<StageInput["context"]>) => ({ pack, context: { projectContext: null, ...context } }) as Pick<StageInput, "pack" | "context">;

describe("packForRun", () => {
  it("makes a fix round's verifying run read-only, with no git add and no git commit", () => {
    const run = packForRun(PACKS.verifying, of("verifying", { fixDelta: { base: "b4f0e1c", request: "Rename the flag" } }));
    if (run.kind !== "agent") throw new Error("verifying is an agent pack");
    expect(run.writable).toBe(false);
    expect(run.access.commands).not.toContain("git commit");
    expect(run.access.commands).not.toContain("git add");
    expect(run.access.commands).toContain("git diff");
    // The rules then say nothing about commits the machine takes.
    expect(factoryRules(CLAUDE_TOOL_NAMES, run)).not.toContain("It also takes the commits that you make.");
    // The guard refuses a commit even when a runtime offers the shell.
    const policy = guardPolicy({ pack: run, input: { task: { branch: "task/t1" }, context: {} } as never, paths: { factoryRoot: "/f", work: "/work", out: "/out", input: "/in", scratch: "/tmp/s" } });
    expect(checkCall({ tool: "bash", input: { command: "git commit -m 'test: add'" } }, policy).allow).toBe(false);
    expect(checkCall({ tool: "write", input: { path: "/work/a.test.ts" } }, policy).allow).toBe(false);
  });
  it("leaves a full verifying run and every other pack as they are", () => {
    expect(packForRun(PACKS.verifying, of("verifying", {}))).toBe(PACKS.verifying);
    expect(packForRun(PACKS.implementing, of("implementing", { fixDelta: { base: "b4f0e1c", request: "x" } }))).toBe(PACKS.implementing);
  });
});
