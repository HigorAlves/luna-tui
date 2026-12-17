import { describe, expect, it } from "vitest";

import { AGENT_PACKS, NO_ACCESS, PACKS, access, readOnly } from "../../index.ts";

describe("access", () => {
  it("joins fragments: a capability any fragment grants, every command and luna tool once", () => {
    const read = access({ read: true, skills: true, commands: ["cat", "ls"], luna: ["step"] });
    expect(access(read, { write: true, commands: ["ls", "git add"], luna: ["step", "slice_set"] })).toEqual({ ...NO_ACCESS, read: true, write: true, skills: true, commands: ["cat", "ls", "git add"], luna: ["step", "slice_set"] });
    expect(access()).toEqual(NO_ACCESS);
  });

  it("narrows an access to read-only: no writes, subagents, skills or luna tools, and only the commands that read", () => {
    const parent = access({ read: true, write: true, agent: true, skills: true, web: true, commands: ["cat", "git diff", "git log", "git add", "git commit", "npm"], luna: ["step", "slice_list"] });
    expect(readOnly(parent)).toEqual({ ...NO_ACCESS, read: true, web: true, commands: ["cat", "git diff", "git log"] });
    expect(readOnly(NO_ACCESS)).toEqual(NO_ACCESS);
  });

  it("lets a helper keep the graphify read verbs, and gives every read-only agent pack the same five", () => {
    const verbs = ["graphify query", "graphify explain", "graphify path", "graphify affected", "graphify god-nodes"];
    expect(readOnly(access({ read: true, commands: [...verbs, "graphify extract", "npm"] })).commands).toEqual(verbs);
    for (const id of ["triage", "plan", "implementing", "reviewing", "addressing", "setup"]) {
      const pack = AGENT_PACKS.find((p) => p.id === id)!;
      expect(pack.access.commands, id).toEqual(expect.arrayContaining(verbs));
    }
  });

  it("lets every read-only agent pack read the repo's history, and its helpers keep that reading", () => {
    const reads = ["git status", "git show", "git log", "git diff", "git ls-files"];
    for (const id of ["triage", "plan", "implementing", "reviewing", "addressing", "setup", "verifying", "code_map"]) {
      const pack = AGENT_PACKS.find((p) => p.id === id)!;
      expect(pack.access.commands, id).toEqual(expect.arrayContaining(reads));
    }
    expect(readOnly(PACKS.verifying.access).commands).toEqual(expect.arrayContaining(reads));
  });

  it("lets the packs that edit files restore one from a revision, and never lists a bare git checkout", () => {
    for (const id of ["implementing", "addressing", "build_tests"] as const) expect(PACKS[id].access.commands, id).toContain("git restore");
    for (const pack of AGENT_PACKS) expect(pack.access.commands, pack.id).not.toContain("git checkout");
  });

  it("lets the implementer move and delete files, because a change that renames or removes one has no other way to", () => {
    expect(PACKS.implementing.access.commands).toEqual(expect.arrayContaining(["git mv", "git rm", "mv", "rm"]));
  });

  it("merges bridge grants by server, each tool once", () => {
    const a = access({ bridge: [{ server: "figma", tools: ["a"] }] }, { bridge: [{ server: "figma", tools: ["b", "a"] }, { server: "mobbin", tools: ["search_screens"] }] });
    expect(a.bridge).toEqual([{ server: "figma", tools: ["a", "b"] }, { server: "mobbin", tools: ["search_screens"] }]);
  });

  it("keeps bridge grants in readOnly: every bridged tool reads", () => {
    const a = access({ write: true, bridge: [{ server: "figma", tools: ["a"] }] });
    expect(readOnly(a).bridge).toEqual([{ server: "figma", tools: ["a"] }]);
  });

  it("grants no bridge by default", () => {
    expect(NO_ACCESS.bridge).toEqual([]);
  });
});

describe("pack grants that the text uses (SK-007, BV-081, PQ-040, PL-077, SK-072)", () => {
  it("turns skills off for the four packs that load none", async () => {
    const { PACKS } = await import("../packs.ts");
    for (const id of ["council_security", "council_second", "design_spec", "design_parity"] as const) {
      const pack = PACKS[id];
      expect(pack.kind === "agent" && pack.access.skills, id).toBe(false);
    }
  });
  it("gives addressing the step tool and run_checks, and no ledger", async () => {
    const { PACKS } = await import("../packs.ts");
    expect(PACKS.addressing.kind === "agent" && PACKS.addressing.access.luna).toEqual(["step", "run_checks"]);
  });
  it("drops decision_get where the prompt prints no decisions, slice_list from reviewing_memory, and web and gh from the test designers", async () => {
    const { PACKS } = await import("../packs.ts");
    const luna = (id: keyof typeof PACKS) => { const p = PACKS[id]; return p.kind === "agent" ? p.access.luna : []; };
    expect(luna("build_tests")).not.toContain("decision_get");
    expect(luna("ui_design")).not.toContain("decision_get");
    expect(luna("reviewing_memory")).not.toContain("slice_list");
    for (const id of ["test_design", "test_design_fast"] as const) {
      const p = PACKS[id];
      expect(p.kind === "agent" && p.access.web, id).toBe(false);
      expect(p.kind === "agent" && p.access.commands, id).not.toContain("gh issue view");
    }
  });
  it("loads no code-discovery for ticket_chat, which has no graph", async () => {
    const { PACKS } = await import("../packs.ts");
    expect(PACKS.ticket_chat.kind === "agent" && PACKS.ticket_chat.skills).not.toContain("code-discovery");
  });
});

describe("a repository's shell tests", () => {
  it("may run them: bash is one of the commands that run a project's checks", () => {
    for (const id of ["build_tests", "implementing", "ui_design", "verifying", "addressing"] as const) {
      const pack = PACKS[id];
      expect(pack.kind === "agent" && pack.access.commands, id).toContain("bash");
    }
  });
});
