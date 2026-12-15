// The golden test for the Claude tool lists: __fixtures__/pack-tools.json holds, for every pack,
// the `allowedTools` and `tools` the SDK got before packs declared a runtime-neutral access. The
// mapping from `access` must give exactly those. They compare sorted: the SDK reads both lists
// as sets, so their order carries no meaning.
import { AGENT_PACKS, NO_ACCESS } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import fixture from "./__fixtures__/pack-tools.json" with { type: "json" };
import { claudeTools } from "../access.ts";

const golden = fixture as Record<string, { allowedTools: string[]; tools: string[] }>;
const sorted = (list: string[]) => [...list].sort();

describe("access as Claude tools", () => {
  it("covers every pack a role or a script runs", () => {
    expect(Object.keys(golden).sort()).toEqual(AGENT_PACKS.map((p) => p.id).sort());
  });

  it.each(AGENT_PACKS.map((p) => [p.id, p] as const))("%s: gives the tool lists the fixture pins", (id, pack) => {
    const { tools, allowedTools } = claudeTools(pack.access);
    expect(sorted(allowedTools)).toEqual(sorted(golden[id]!.allowedTools));
    expect(sorted(tools)).toEqual(sorted(golden[id]!.tools));
  });

  it("lets the build stage run a Python repo's checks", () => {
    const { allowedTools } = claudeTools(AGENT_PACKS.find((p) => p.id === "implementing")!.access);
    expect(allowedTools).toEqual(expect.arrayContaining(["Bash(python:*)", "Bash(python3:*)", "Bash(ruff:*)", "Bash(uv:*)", "Bash(poetry:*)"]));
  });

  it("adds a command the machine granted for this run, and nothing when none was granted", () => {
    const access = { ...NO_ACCESS, read: true, commands: ["npm"] };
    expect(claudeTools(access, "/work", [], ["bash"]).allowedTools).toContain("Bash(bash:*)");
    expect(claudeTools(access, "/work", []).allowedTools).not.toContain("Bash(bash:*)");
    // A grant to a pack that runs no shell gives it the shell for that command only.
    expect(claudeTools(NO_ACCESS, "/work", [], ["make"])).toEqual({ tools: ["Bash"], allowedTools: ["Bash(make:*)"] });
  });

  it("gives `tools` bare names only: a scoped rule such as Bash(git add:*) would drop Bash", () => {
    expect(claudeTools({ ...NO_ACCESS, read: true, commands: ["git add", "npm"] })).toEqual({ tools: ["Read", "Glob", "Grep", "Bash"], allowedTools: ["Read", "Glob", "Grep", "Bash(git add:*)", "Bash(git -C /work add:*)", "Bash(npm:*)"] });
    expect(claudeTools(NO_ACCESS)).toEqual({ tools: [], allowedTools: [] });
  });
});

describe("git -C on Claude", () => {
  it("allows each listed git command in the form `git -C /work <sub>` too, and only for the worktree", () => {
    const { allowedTools } = claudeTools({ ...NO_ACCESS, read: true, commands: ["git log", "git branch --show-current", "npm", "gh pr view"] });
    expect(allowedTools).toEqual(expect.arrayContaining(["Bash(git log:*)", "Bash(git -C /work log:*)", "Bash(git -C /work branch --show-current:*)"]));
    expect(allowedTools.filter((t) => t.includes("-C"))).toHaveLength(2);
    expect(claudeTools({ ...NO_ACCESS, commands: ["git log"] }, "/w").allowedTools).toEqual(["Bash(git log:*)", "Bash(git -C /w log:*)"]);
  });
});

describe("the ticket reply pack on Claude", () => {
  it("has an empty tool list: it reads hostile ticket text", async () => {
    const { PACKS } = await import("@hardness/contracts");
    expect(claudeTools(PACKS.ticket_reply.access)).toEqual({ tools: [], allowedTools: [] });
  });

  it("allows the bridged luna tools the stage was given", () => {
    const { tools, allowedTools } = claudeTools({ ...NO_ACCESS, luna: ["step"] }, "/work", ["figma_get_screenshot"]);
    expect(allowedTools).toEqual(["mcp__luna__step", "mcp__luna__figma_get_screenshot"]);
    expect(tools).toEqual(["mcp__luna__step", "mcp__luna__figma_get_screenshot"]);
  });
});
