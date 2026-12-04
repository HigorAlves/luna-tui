// The rendering of every pack's prompt, with no foreign text in it: the header, the template with its
// fragments included and its placeholders filled. Goldens live in __golden__/<pack>.txt, byte for byte
// what renderPrompt returns. `UPDATE_GOLDEN=1` rewrites them: run it after a change to a prompt, a
// fragment or the header, and read the diff of the goldens before you commit it.
import { PACKS, type StageInput } from "@hardness/contracts";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { renderPrompt } from "../render.ts";

const dir = new URL("./__golden__/", import.meta.url);
const prompts = new URL("../../../../prompts/", import.meta.url);

const inputFor = (pack: keyof typeof PACKS): StageInput => ({
  schema: 3,
  stage: pack as never,
  pack: pack as never,
  attempt: 1,
  task: { id: "t1", title: "Fix the bug", description: "", criteria: [], repoPath: "/r", branch: "task/t1-fix", source: null },
  plan: null,
  decisions: [],
    bridge: [],
  priorFindings: [],
  context: { projectContext: null },
  limits: { maxTurns: 10, timeoutMs: 1000 },
  env: { LUNA_FACTORY: "1" },
});

const packs = readdirSync(prompts).filter((f) => f.endsWith(".md")).map((f) => f.slice(0, -3)).filter((id) => id in PACKS);

describe("every pack's prompt without foreign text", () => {
  it("covers the packs that have a template", () => {
    expect(packs.length).toBeGreaterThan(15);
  });

  for (const id of packs) {
    it(`${id}: renders as its golden`, () => {
      const template = readFileSync(new URL(`${id}.md`, prompts), "utf8");
      const rendered = renderPrompt({ pack: PACKS[id as keyof typeof PACKS] as never, input: inputFor(id as keyof typeof PACKS), template, projectContext: null });
      const golden = new URL(`${id}.txt`, dir);
      if (process.env.UPDATE_GOLDEN === "1") {
        mkdirSync(dir, { recursive: true });
        writeFileSync(golden, rendered);
      }
      expect(existsSync(golden), `golden for ${id}`).toBe(true);
      expect(rendered).toBe(readFileSync(golden, "utf8"));
    });
  }
});
