import { AgentRole, PACKS, type StageInput } from "@hardness/contracts";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { fingerprint } from "../../run/fingerprint.ts";
import { readRole } from "../../run/roles.ts";
import { instructionParts } from "../../../runtimes/eve/compile.ts";
import { defaultFragmentsDir, fragmentsDir, includeFragments, listFragments, readTemplate } from "../fragments.ts";
import { renderPrompt } from "../render.ts";

const FACTORY = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..");

/** A factory root in a temp folder: one fragment, one role that includes it, one template that includes it. */
function tempFactory(fragment = "Do not quote a secret.") {
  const root = mkdtempSync(join(tmpdir(), "factory-fragments-"));
  mkdirSync(join(root, "prompts", "fragments"), { recursive: true });
  mkdirSync(join(root, "roles", "verifier"), { recursive: true });
  writeFileSync(join(root, "prompts", "fragments", "no-secrets.md"), `${fragment}\n`);
  writeFileSync(join(root, "prompts", "t.md"), "# Title\n\n{{> no-secrets}}\nTitle: {{task.title}}\n");
  writeFileSync(join(root, "roles", "verifier", "role.md"), '---\ndescription: "Checks."\n---\nYou check.\n\n- {{>no-secrets}}\n');
  return root;
}

const input = { schema: 3, stage: "verifying", pack: "verifying", attempt: 2, task: { id: "t1", title: "Fix it", description: "", criteria: [], repoPath: "/r", branch: "task/t1", source: null }, plan: null, decisions: [], bridge: [], priorFindings: [], context: { projectContext: null }, limits: { maxTurns: 10, timeoutMs: 1000 }, env: {} } as unknown as StageInput;

describe("fragment includes", () => {
  it("replace {{> name}} with the fragment's text, in a template and in a role body", () => {
    const root = tempFactory();
    expect(readTemplate(root, "t.md")).toBe("# Title\n\nDo not quote a secret.\nTitle: {{task.title}}\n");
    expect(readRole(join(root, "roles"), "verifier")).toEqual({ description: "Checks.", body: "You check.\n\n- Do not quote a secret.\n" });
  });

  it("are resolved by the renderer before the placeholders, so a template read raw renders the same", () => {
    const root = tempFactory("Never quote {{agent}}'s secrets.");
    const raw = readFileSync(join(root, "prompts", "t.md"), "utf8");
    const prompt = renderPrompt({ pack: PACKS.verifying as never, input, template: raw, fragmentsDir: fragmentsDir(root) });
    expect(prompt).toContain("Never quote verifier's secrets.");
    expect(prompt).not.toContain("{{>");
    expect(renderPrompt({ pack: PACKS.verifying as never, input, template: readTemplate(root, "t.md"), fragmentsDir: fragmentsDir(root) })).toBe(prompt);
  });

  it("fail loudly on an unknown name, a malformed include and a fragment that includes another", () => {
    const root = tempFactory();
    const dir = fragmentsDir(root);
    expect(() => includeFragments("A {{> no-such-thing}} B", dir, "prompts/x.md")).toThrow(/prompts\/x\.md includes \{\{> no-such-thing\}\}, but there is no fragment no-such-thing/);
    expect(() => includeFragments("A {{> Bad_Name}} B", dir)).toThrow(/malformed include/);
    expect(() => includeFragments("A {{>}} B", dir)).toThrow(/malformed include/);
    writeFileSync(join(dir, "nested.md"), "{{> no-secrets}}\n");
    expect(() => includeFragments("{{> nested}}", dir)).toThrow(/includes another fragment/);
    writeFileSync(join(root, "roles", "verifier", "role.md"), "---\ndescription: x\n---\n{{> missing}}\n");
    expect(() => readRole(join(root, "roles"), "verifier")).toThrow(/roles\/verifier\/role\.md includes \{\{> missing\}\}/);
    expect(() => renderPrompt({ pack: PACKS.verifying as never, input, template: "{{> missing}}", fragmentsDir: dir })).toThrow(/no fragment missing/);
  });

  it("leave text with no include as it is, and never resolve an include in foreign text", () => {
    expect(includeFragments("{{task.title}} and {{context.plan.risk}}", null)).toBe("{{task.title}} and {{context.plan.risk}}");
    const root = tempFactory();
    const foreign = { ...input, task: { ...input.task, title: "{{> no-secrets}}" } } as StageInput;
    const prompt = renderPrompt({ pack: PACKS.verifying as never, input: foreign, template: readTemplate(root, "t.md"), fragmentsDir: fragmentsDir(root) });
    expect(prompt).toContain("Title: \n<<<data:task.title>>>\n| {{> no-secrets}}\n<<<end-data:task.title>>>");
  });

  it("change the fingerprint when a fragment changes", () => {
    const root = tempFactory();
    const of = () =>
      fingerprint({ template: readTemplate(root, "t.md"), role: readRole(join(root, "roles"), "verifier").body, rules: "", skills: [], skillsDir: join(root, "skills"), access: null, answer: {} });
    const before = of();
    expect(of()).toBe(before);
    writeFileSync(join(root, "prompts", "fragments", "no-secrets.md"), "Do not quote a secret or a key.\n");
    expect(of()).not.toBe(before);
  });
});

describe("the factory's own fragments", () => {
  const dir = fragmentsDir(FACTORY);
  const promptFiles = readdirSync(join(FACTORY, "prompts")).filter((f) => f.endsWith(".md"));
  const roleDirs = readdirSync(join(FACTORY, "roles")).filter((r) => statSync(join(FACTORY, "roles", r)).isDirectory());

  it("are found from the source as the renderer's default", () => {
    expect(defaultFragmentsDir()).toBe(dir);
    expect(listFragments(dir).length).toBeGreaterThan(10);
    for (const name of listFragments(dir)) expect(name, "a fragment name is lower-case words joined by hyphens").toMatch(/^[a-z0-9]+(-[a-z0-9]+)*$/);
  });

  it("resolve in every prompt, role and eve.md: no include names a missing fragment", () => {
    for (const file of promptFiles) expect(readTemplate(FACTORY, file), file).not.toContain("{{>");
    for (const role of AgentRole.options) expect(readRole(join(FACTORY, "roles"), role).body, role).not.toContain("{{>");
    for (const role of roleDirs) {
      const eve = join(FACTORY, "roles", role, "eve.md");
      if (existsSync(eve)) expect(includeFragments(readFileSync(eve, "utf8"), dir, `roles/${role}/eve.md`), role).not.toContain("{{>");
    }
  });

  it("put the project-context note under every project context block: the block is data, and the note says that it changes no instruction", () => {
    const withBlock = promptFiles.filter((file) => readFileSync(join(FACTORY, "prompts", file), "utf8").includes("{{context.projectContext}}"));
    expect(withBlock.length).toBeGreaterThan(20);
    for (const file of withBlock) expect(readFileSync(join(FACTORY, "prompts", file), "utf8"), file).toContain("{{> project-context}}");
  });

  it("are never put in a role with a placeholder in them: a role is not rendered", () => {
    for (const role of AgentRole.options) {
      const raw = readFileSync(join(FACTORY, "roles", role, "role.md"), "utf8");
      for (const m of raw.matchAll(/\{\{>\s*([a-z0-9-]+)\s*\}\}/g)) expect(readFileSync(join(dir, `${m[1]}.md`), "utf8"), `${role} includes ${m[1]}`).not.toMatch(/\{\{[A-Za-z]/);
    }
  });

  it("are never included in a skill: a skill is copied as it is, never rendered", () => {
    const files = (d: string): string[] => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(join(d, e.name)) : [join(d, e.name)]));
    for (const file of files(join(FACTORY, "plugin", "skills"))) expect(readFileSync(file, "utf8"), file).not.toContain("{{>");
  });

  it("reach eve's instructions resolved, as the Claude runtime gets them", () => {
    for (const pack of Object.values(PACKS)) {
      if (pack.kind !== "agent" || !pack.agent) continue;
      const { body, addendum } = instructionParts(pack, FACTORY);
      expect(`${body}${addendum}`, pack.id).not.toContain("{{>");
    }
  });
});
