import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { AgentRole } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { readRole } from "../roles.ts";

const ROLES = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..", "roles");

describe("roles", () => {
  it("has a role folder with a description and a body for every role", () => {
    for (const role of AgentRole.options) {
      const { description, body } = readRole(ROLES, role);
      expect(description.length, role).toBeGreaterThan(20);
      expect(body.startsWith("---"), role).toBe(false);
      expect(body.length, role).toBeGreaterThan(200);
    }
  });

  it("names a revision for git shortlog: with none it reads stdin and the owners come back empty", () => {
    const prompt = readFileSync(join(ROLES, "..", "prompts", "code_map.md"), "utf8");
    // The command is in the prompt only: the role keeps the mapper's limits.
    expect(prompt).toContain("git shortlog -sn --since=6.months HEAD -- <files>");
    for (const text of [readRole(ROLES, "code-mapper").body, prompt]) expect(text).not.toMatch(/shortlog[^`]*months -- /);
  });

  it("gives the model the body as it follows the frontmatter, byte for byte", () => {
    const dir = mkdtempSync(join(tmpdir(), "factory-roles-"));
    mkdirSync(join(dir, "verifier"));
    writeFileSync(join(dir, "verifier", "role.md"), '---\ndescription: "Proves it: then reviews."\n---\nYou prove.\n\n---\nNot frontmatter.\n');
    expect(readRole(dir, "verifier")).toEqual({ description: "Proves it: then reviews.", body: "You prove.\n\n---\nNot frontmatter.\n" });
    writeFileSync(join(dir, "verifier", "role.md"), "---\ndescription: Plain text\n---\nBody\n");
    expect(readRole(dir, "verifier")).toEqual({ description: "Plain text", body: "Body\n" });
  });

  it("gives the CI investigator one rule for a flake, in its prompt only, and neither text asks for run history or says a flake never reaches it", () => {
    const role = readRole(ROLES, "ci-investigator").body;
    const prompt = readFileSync(join(ROLES, "..", "prompts", "ci_watch.md"), "utf8");
    for (const [name, text] of [["role", role], ["prompt", prompt]] as const) {
      expect(text, name).not.toMatch(/without run-history evidence/i);
      expect(text, name).not.toMatch(/check the run history/i);
      expect(text, name).not.toMatch(/never reaches you/i);
    }
    // One home for the verdicts (BV-018, SK-029): the prompt defines a flake; the role keeps the method only.
    expect(prompt).toMatch(/does not touch/);
    expect(prompt).toMatch(/Run history is not needed/);
    expect(role).not.toMatch(/Run history is not needed/);
    expect(role).not.toMatch(/`flake`:/);
  });
});
