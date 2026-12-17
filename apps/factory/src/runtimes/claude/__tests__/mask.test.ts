// A mask on the Claude runtime: the pack's tool lists, subagents and skills are narrowed before the SDK sees them; with none, the options are what they were.
import type { Options, Query } from "@anthropic-ai/claude-agent-sdk";
import { PACKS, type PackId, type ToolMask, StageInput, resolveEngine } from "@hardness/contracts";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { CLAUDE_TOOL_NAMES, factoryRules } from "../../../core/render/render.ts";
import { claudeRuntime, guardPolicy } from "../run.ts";

const FACTORY = join(import.meta.dirname, "..", "..", "..", "..");

/** What the SDK was given for one run of `pack`, by a transport that ends the stream at once. */
async function optionsFor(pack: PackId, mask?: ToolMask, dry = false) {
  const root = mkdtempSync(join(tmpdir(), "mask-"));
  const seen: { options?: Options }[] = [];
  const events: { kind: string; payload: Record<string, unknown> }[] = [];
  try {
    const input = StageInput.parse({
      schema: 3, stage: pack, pack, attempt: 1,
      task: { id: "t", title: "x", description: "y", criteria: [], repoPath: "/r", branch: "task/x", source: null },
      plan: null, decisions: [], priorFindings: [], context: { projectContext: null, ...(mask ? { economy: { mask } } : {}) },
      limits: { maxTurns: 3, timeoutMs: 10_000 }, env: {},
    });
    const transport = (params: { prompt: string; options?: Options }) => {
      seen.push({ options: params.options });
      return (async function* () {})() as unknown as Query;
    };
    const paths = { factoryRoot: FACTORY, work: root, out: root, input: root, scratch: root };
    await claudeRuntime(transport).run({ pack: PACKS[pack], engine: resolveEngine("claude:sonnet"), input, prompt: "x", paths, luna: { call: async () => null }, dry, emit: (e) => void events.push(e as never) });
    return { options: seen[0]?.options, events };
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

describe("the Claude runtime with a mask", () => {
  it("without one, loads the pack's tools, subagents and skills, and offers only the pack's own skills, as eve does (SK-008)", async () => {
    const { options } = await optionsFor("triage");
    expect(options?.tools).toEqual(expect.arrayContaining(["WebFetch", "Agent", "Skill", "mcp__luna__card_search"]));
    expect(Object.keys(options!.agents!)).toEqual(["triage-planner", "reply-drafter"]);
    expect(options?.skills).toEqual(PACKS.triage.skills.map((skill) => `luna-factory:${skill}`));
  });

  it("names the stage input, the output and the scratch folder as additional directories, so a shell read of /in matches the SDK's scope", async () => {
    const { options } = await optionsFor("plan");
    expect(options?.additionalDirectories).toHaveLength(3);
    expect(new Set(options?.additionalDirectories).size).toBe(1);
  });

  it("hands the verifying pack the declared checks as commands the machine runs itself, and no other pack", () => {
    const paths = { factoryRoot: FACTORY, work: "/work", out: "/out", input: "/in", scratch: "/tmp/s" };
    const input = { task: { branch: "x" }, context: { checks: [{ name: "unit", run: "pnpm test" }] } } as never;
    expect(guardPolicy({ pack: PACKS.verifying, input, paths }).machineChecks).toEqual([["pnpm", "test"]]);
    expect(guardPolicy({ pack: PACKS.plan, input, paths }).machineChecks).toEqual([]);
  });

  it("lets a pack read its run's saved tool results: the SDK writes a big output there and tells the model to read it", () => {
    const old = process.env.CLAUDE_CONFIG_DIR;
    const paths = { factoryRoot: FACTORY, work: "/work", out: "/out", input: "/in", scratch: "/tmp/s" };
    const policy = () => guardPolicy({ pack: PACKS.plan, input: { task: { branch: "x" }, context: {} } as never, paths });
    try {
      process.env.CLAUDE_CONFIG_DIR = "/session";
      expect(policy().roots?.read).toContain("/session/projects/*/*/tool-results");
      expect(policy().roots?.read).not.toContain("/session");
      delete process.env.CLAUDE_CONFIG_DIR;
      expect(policy().roots?.read?.some((root) => root.includes("tool-results"))).toBe(false);
    } finally {
      if (old === undefined) delete process.env.CLAUDE_CONFIG_DIR;
      else process.env.CLAUDE_CONFIG_DIR = old;
    }
  });

  it("tells the model which commands its shell may run, and that a refusal naming none does not mean the shell is broken", async () => {
    const { options } = await optionsFor("plan");
    const append = (options?.systemPrompt as { append: string }).append;
    // The scratch folder by its real path: the Claude shell expands no `$TMPDIR` (RM-017).
    expect(append).toMatch(/You can write in \/out and in the scratch folder \/\S+\. A guard refuses/);
    expect(append).not.toContain("the TMPDIR of your commands");
    expect(append).toContain(factoryRules(CLAUDE_TOOL_NAMES, PACKS.plan).split("\n")[0]!);
    expect(append).toContain("git log, git diff");
    expect(append).toContain("It does not mean that Bash is broken.");
    const none = (await optionsFor("ticket_reply")).options;
    expect((none?.systemPrompt as { append: string }).append).not.toContain("Bash");
  });

  it("registers only the luna tools the pack's access lists, so a pack is never offered a tool it is refused", async () => {
    const { options } = await optionsFor("plan");
    const registered = Object.keys((options?.mcpServers?.luna as { instance?: { _registeredTools?: Record<string, unknown> } }).instance?._registeredTools ?? {});
    expect(registered.sort()).toEqual([...PACKS.plan.access.luna].sort());
    expect(registered).not.toContain("card_search");
  });

  it("with one, leaves out the masked tool, the subagents and the luna tool, and filters the skills", async () => {
    const { options } = await optionsFor("triage", { web: true, agent: true, luna: ["card_search"], skills: ["code-discovery"] });
    for (const list of [options?.tools, options?.allowedTools]) {
      expect(list).not.toContain("WebFetch");
      expect(list).not.toContain("Agent");
      expect(list).not.toContain("mcp__luna__card_search");
      expect(list).not.toContain("Skill");
      expect(list).toContain("mcp__luna__decision_get");
      expect(list).toContain("Read");
    }
    // The masked luna tool is not registered on the server, so its definition is not sent at all.
    const registered = Object.keys((options?.mcpServers?.luna as { instance?: { _registeredTools?: Record<string, unknown> } }).instance?._registeredTools ?? {});
    expect(registered).toContain("decision_get");
    expect(registered).not.toContain("card_search");
    expect(Object.keys(options!.agents!)).toEqual(["triage-planner"]);
    expect(options?.agents?.["triage-planner"]?.skills).toEqual([]);
    expect(options?.skills).toEqual([]);
  });

  it("filters the skills the SDK offers when only some are masked", async () => {
    const { options } = await optionsFor("verifying", { skills: ["caveman-review"] });
    expect(options?.skills).toEqual(["luna-factory:review-contract"]);
    expect(options?.tools).toContain("Skill");
  });

  it("refuses a fetch once the web is masked, and the dry run shows the narrowed lists", async () => {
    const { options, events } = await optionsFor("triage", { web: true }, true);
    expect(options).toBeUndefined();
    const printed = JSON.parse(String(events[0]!.payload.text)) as { tools: string[] };
    expect(printed.tools).not.toContain("WebFetch");
  });
});
