// What the machine already holds goes into the prompt as data; the agent does not spend turns to fetch it.
import { PACKS, type StageInput } from "@hardness/contracts";
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { renderPrompt } from "../render.ts";

const prompts = new URL("../../../../prompts/", import.meta.url);

const base = (pack: string, context: Record<string, unknown> = {}): StageInput =>
  ({
    schema: 3,
    stage: pack,
    pack,
    attempt: 1,
    task: { id: "t1", title: "Fix the bug", description: "", criteria: [], repoPath: "/r", branch: "task/t1-fix", source: null },
    plan: null,
    decisions: [],
    bridge: [],
    priorFindings: [],
    context: { projectContext: null, ...context },
    limits: { maxTurns: 10, timeoutMs: 1000 },
    env: { LUNA_FACTORY: "1" },
  }) as unknown as StageInput;

const render = (pack: keyof typeof PACKS, context?: Record<string, unknown>) => {
  const def = PACKS[pack] as { template: string };
  return renderPrompt({ pack: PACKS[pack] as never, input: base(pack, context), template: readFileSync(new URL(def.template, prompts), "utf8"), projectContext: null });
};

describe("the blast radius in the review prompts", () => {
  for (const pack of ["reviewing", "review_security"] as const) {
    it(`${pack}: shows the files the machine computed and keeps a fallback`, () => {
      expect(render(pack, { blastRadius: ["src/caller.ts"] })).toContain("- src/caller.ts");
      expect(render(pack)).toMatch(/graphify affected/);
    });
  }

  it("reviewing: the agent runs the command only for a symbol the list does not cover", () => {
    expect(render("reviewing", { blastRadius: ["src/caller.ts"] })).toMatch(/does not cover/);
  });
});

describe("the test command in the test design prompts", () => {
  for (const pack of ["test_design", "test_design_fast"] as const) {
    it(`${pack}: shows the checks the machine knows and tells the agent to look only when none is known`, () => {
      const known = render(pack, { checks: [{ name: "unit", run: "make test" }] });
      expect(known).toContain("unit: `make test`");
      expect(known).toMatch(/lists no check/);
      expect(render(pack)).toContain("(none declared; detect the suite from the worktree)");
    });
  }
});

describe("the code owners in the code map prompt", () => {
  it("leaves CODEOWNERS to the machine and keeps the git fallback", () => {
    const prompt = render("code_map");
    expect(prompt).toMatch(/machine sets `owners` from CODEOWNERS/);
    expect(prompt).toContain("git shortlog");
  });
});
