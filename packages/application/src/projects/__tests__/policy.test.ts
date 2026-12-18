import { mkdtempSync, writeFileSync, rmSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { MachinePolicySchema } from "@hardness/contracts";
import { afterEach, describe, expect, it } from "vitest";

import { DEFAULT_POLICY } from "@hardness/domain/projects";
import { CONFIG_FILE } from "@hardness/domain/projects";
import { PolicyStore } from "../policy.ts";
import { ProjectSettings, StaleSettingsError, memoryProjectSettings } from "../project-settings.ts";
import { diskGit } from "@hardness/testing/disk-git";

const POLICY_FILE = "PIPELINE.md";
const dirs: string[] = [];
const repo = () => {
  const dir = mkdtempSync(join(tmpdir(), "policy-"));
  dirs.push(dir);
  return dir;
};
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

const NOW = new Date("2026-12-02T10:00:00Z");

describe("PolicyStore", () => {
  it("is the defaults for a repo with no settings and no file, and for no repo at all", async () => {
    const store = new PolicyStore();
    expect(await store.for(repo())).toEqual(DEFAULT_POLICY);
    expect(await store.for(null)).toEqual(DEFAULT_POLICY);
  });

  it("imports the repo's luna.yaml once, the first time it sees the repo, and never reads the file again", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: none, max_concurrent: 2 }\n");
    const rows = memoryProjectSettings();
    const settings = new ProjectSettings({ git: diskGit, store: rows, now: () => NOW });
    const store = new PolicyStore({ settings });
    expect(await store.for(dir)).toMatchObject({ qa: "none", maxConcurrent: 2 });
    const [row] = await rows.list();
    expect(row).toMatchObject({ rev: 1, source: "imported", importedAt: NOW.toISOString(), values: { policy: { qa: "none", max_concurrent: 2 } } });
    // An edit of the file changes nothing: not now, and not after a restart (a new store over the same rows).
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: web, max_concurrent: 5 }\n");
    expect(await store.for(dir)).toMatchObject({ qa: "none", maxConcurrent: 2 });
    const restarted = new PolicyStore({ settings: new ProjectSettings({ git: diskGit, store: rows }) });
    expect(await restarted.for(dir)).toMatchObject({ qa: "none", maxConcurrent: 2 });
    expect(await rows.list()).toHaveLength(1);
  });

  it("reads a repo with no file as the defaults, makes no row for it, and sees a luna.yaml that appears later (once a row exists the file is never read again)", async () => {
    const dir = repo();
    const rows = memoryProjectSettings();
    const settings = new ProjectSettings({ git: diskGit, store: rows });
    const store = new PolicyStore({ settings });
    expect((await store.for(dir)).qa).toBe(DEFAULT_POLICY.qa);
    expect(await settings.hasSettings(dir)).toBe(false);
    expect(await rows.list()).toEqual([]);
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: none }\n");
    expect((await store.for(dir)).qa).toBe("none");
    expect(await settings.hasSettings(dir)).toBe(true);
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: web }\n");
    expect((await store.for(dir)).qa).toBe("none");
  });

  it("warns once per version of a luna.yaml that does not load, and imports the fixed one when it appears", async () => {
    const dir = repo();
    const warnings: string[] = [];
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), warn: (message) => warnings.push(message) });
    const store = new PolicyStore({ settings });
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: sometimes }\n");
    await store.for(dir);
    await store.for(dir);
    expect(warnings).toHaveLength(1);
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: sometimes, max_concurrent: 1 }\n");
    await store.for(dir);
    expect(warnings).toHaveLength(2);
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: none }\n");
    expect((await store.for(dir)).qa).toBe("none");
    expect(await settings.importProblem(dir)).toBeNull();
  });

  it("never reads a luna.yaml over 256 KB or a link: it is a file that does not load", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), `# ${"x".repeat(300 * 1024)}\npolicy: { qa: none }\n`);
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), warn: () => {} });
    expect((await new PolicyStore({ settings }).for(dir)).qa).toBe(DEFAULT_POLICY.qa);
    expect(await settings.importProblem(dir)).toMatch(/too big|256/);
    expect(await settings.hasSettings(dir)).toBe(true);
  });

  it("keeps a checkout under the github key it had, when git cannot say its address for a moment, and makes no local row", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: none }\n");
    let address: string | "fail" = "github.com/acme/app";
    const rows = memoryProjectSettings();
    const settings = new ProjectSettings({ git: diskGit, store: rows, addressOf: async () => { if (address === "fail") throw new Error("git failed"); return address; }, checkoutOf: async () => dir, warn: () => {} });
    expect(await settings.keyOf(dir)).toBe("github.com/acme/app");
    address = "fail";
    expect(await settings.keyOf(dir)).toBe("github.com/acme/app");
    await new PolicyStore({ settings }).for(dir);
    expect((await rows.list()).map((row) => row.repo)).toEqual(["github.com/acme/app"]);
  });

  it("follows a definitive answer of git (origin gone or moved off github.com) and keeps the last address only when git fails", async () => {
    const dir = repo();
    let answer: string | null | "fail" = "github.com/acme/app";
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), addressOf: async () => { if (answer === "fail") throw new Error("git failed"); return answer; }, warn: () => {} });
    expect(await settings.keyOf(dir)).toBe("github.com/acme/app");
    answer = "fail";
    expect(await settings.keyOf(dir)).toBe("github.com/acme/app");
    answer = null;
    expect((await settings.keyOf(dir)).startsWith("local:")).toBe(true);
    answer = "fail";
    expect((await settings.keyOf(dir)).startsWith("local:")).toBe(true);
    answer = "github.com/acme/moved";
    expect(await settings.keyOf(dir)).toBe("github.com/acme/moved");
  });

  it("does not look again for a few seconds at a repo with no config or a bad one whose files have not changed, and sees a change at once", async () => {
    const dir = repo();
    let looks = 0;
    let clock = Date.parse("2026-12-02T10:00:00Z");
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), addressOf: async () => "github.com/acme/app", checkoutOf: async () => (looks++, dir), now: () => new Date(clock), warn: () => {} });
    const store = new PolicyStore({ settings });
    await store.for(dir);
    await store.for(dir);
    await store.for(dir);
    expect(looks).toBe(1);
    clock += 6_000;
    await store.for(dir);
    expect(looks).toBe(2);
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: none }\n");
    expect((await store.for(dir)).qa).toBe("none");
    // A bad file: read once per version, not at every stage.
    const bad = repo();
    writeFileSync(join(bad, CONFIG_FILE), "policy: { qa: sometimes }\n");
    const again = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), addressOf: async () => "github.com/acme/bad", checkoutOf: async () => (looks++, bad), now: () => new Date(clock), warn: () => {} });
    const before = looks;
    await new PolicyStore({ settings: again }).for(bad);
    await new PolicyStore({ settings: again }).for(bad);
    expect(looks - before).toBe(1);
    writeFileSync(join(bad, CONFIG_FILE), "policy: { qa: none }\n");
    expect((await new PolicyStore({ settings: again }).for(bad)).qa).toBe("none");
  });

  it("never imports from a folder under the work folders when the machine has no checkout of the address", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: none }\n");
    const rows = memoryProjectSettings();
    const settings = new ProjectSettings({ git: diskGit, store: rows, addressOf: async () => "github.com/acme/app", checkoutOf: async () => null, workFolder: (path) => path === dir, warn: () => {} });
    expect((await new PolicyStore({ settings }).for(dir)).qa).toBe(DEFAULT_POLICY.qa);
    expect(await rows.list()).toEqual([]);
  });

  it("imports nothing from a file that does not load, says so once, and runs on the defaults", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), "policy: { max_concurrent: lots }\n");
    const warnings: string[] = [];
    const rows = memoryProjectSettings();
    const store = new PolicyStore({ settings: new ProjectSettings({ git: diskGit, store: rows, warn: (message) => warnings.push(message) }) });
    expect((await store.for(dir)).maxConcurrent).toBeNull();
    expect((await store.for(dir)).maxConcurrent).toBeNull();
    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toMatch(/luna\.yaml.*policy\.max_concurrent.*not imported/);
    expect(await rows.list()).toEqual([]);
  });

  it("reads a change of the settings at once: the cached policy is dropped", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), "policy: { max_concurrent: 2 }\n");
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings() });
    const store = new PolicyStore({ settings });
    expect((await store.for(dir)).maxConcurrent).toBe(2);
    const key = await settings.keyOf(dir);
    await settings.write(key, 1, { policy: { max_concurrent: 3 } });
    expect((await store.for(dir)).maxConcurrent).toBe(3);
    await expect(settings.write(key, 1, {})).rejects.toBeInstanceOf(StaleSettingsError);
    await expect(settings.write(key, 2, { policy: { max_concurrent: -1 } })).rejects.toThrow(/policy\.max_concurrent/);
  });

  it("saves what the setup gate approved as the repo's settings, made or replaced", async () => {
    const dir = repo();
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings() });
    const store = new PolicyStore({ settings });
    expect(await store.for(dir)).toEqual(DEFAULT_POLICY);
    const key = await settings.keyOf(dir);
    expect(await settings.save(key, { checks: [{ name: "t", run: "make test" }] }, "setup")).toMatchObject({ rev: 1, source: "setup", importedAt: null });
    expect(await settings.hasSettings(dir)).toBe(true);
    expect((await store.for(dir)).checks).toEqual([{ name: "t", run: "make test" }]);
    expect(await settings.save(key, { policy: { qa: "none" } }, "setup")).toMatchObject({ rev: 2, values: { policy: { qa: "none" } } });
    expect((await store.for(dir)).checks).toBeNull();
  });

  it("imports a PIPELINE.md once when there is no luna.yaml, with its deprecation said once; luna.yaml wins when both are there", async () => {
    const dir = repo();
    writeFileSync(join(dir, POLICY_FILE), "---\nqa: none\nmax_concurrent: 2\n---\n");
    const warnings: string[] = [];
    const rows = memoryProjectSettings();
    const store = new PolicyStore({ settings: new ProjectSettings({ git: diskGit, store: rows, warn: (message) => warnings.push(message) }) });
    expect(await store.for(dir)).toMatchObject({ qa: "none", maxConcurrent: 2 });
    expect(await store.for(dir)).toMatchObject({ qa: "none", maxConcurrent: 2 });
    expect(warnings).toEqual([expect.stringMatching(/PIPELINE\.md is deprecated/)]);
    expect((await rows.list())[0]).toMatchObject({ source: "pipeline_md", values: { policy: { qa: "none", max_concurrent: 2 } } });
    // Still without a config of its own, as before: it goes through setup, and a proposal over it is refused until a luna.yaml or settings are saved.
    const settings = store.settings;
    expect(await settings.hasSettings(dir)).toBe(false);
    expect(await settings.legacyOnly(dir)).toBe(true);
    await settings.save(await settings.keyOf(dir), { policy: { qa: "none" } }, "setup");
    expect(await settings.hasSettings(dir)).toBe(true);
    expect(await settings.legacyOnly(dir)).toBe(false);
    const both = repo();
    writeFileSync(join(both, POLICY_FILE), "---\nqa: none\nmax_concurrent: 2\n---\n");
    writeFileSync(join(both, CONFIG_FILE), "policy: { qa: web }\n");
    expect(await store.for(both)).toMatchObject({ qa: "web", maxConcurrent: null });
  });

  it("counts a PIPELINE.md that does not load as no config either, and keeps it legacy for the refusal", async () => {
    const dir = repo();
    writeFileSync(join(dir, POLICY_FILE), "---\nmax_concurrent: lots\n---\n");
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), warn: () => {} });
    expect((await new PolicyStore({ settings }).for(dir)).maxConcurrent).toBeNull();
    expect(await settings.hasSettings(dir)).toBe(false);
    expect(await settings.legacyOnly(dir)).toBe(true);
  });

  it("counts a luna.yaml that does not load as there, as before: no setup, the defaults, and the problem kept for whoever asks", async () => {
    const dir = repo();
    writeFileSync(join(dir, CONFIG_FILE), "policy: { qa: sometimes }\n");
    const settings = new ProjectSettings({ git: diskGit, store: memoryProjectSettings(), warn: () => {} });
    expect((await new PolicyStore({ settings }).for(dir)).qa).toBe(DEFAULT_POLICY.qa);
    expect(await settings.hasSettings(dir)).toBe(true);
    expect(await settings.importProblem(dir)).toMatch(/policy\.qa/);
    expect((await settings.forCheckout(dir)).row).toBeNull();
  });

  it("keeps one row per repository address, whichever folder asks, and imports the file of the machine's own checkout, never a card's work folder", async () => {
    const checkout = repo();
    writeFileSync(join(checkout, CONFIG_FILE), "learning:\n  records: false\n  context: answers\n  traces: metadata\n");
    const work = join(checkout, ".orc", "worktrees", "card-1");
    mkdirSync(work, { recursive: true });
    writeFileSync(join(work, CONFIG_FILE), "learning:\n  records: true\n  context: full\n  traces: host\n");
    const rows = memoryProjectSettings();
    const settings = new ProjectSettings({ git: diskGit, store: rows, addressOf: async () => "github.com/Acme/App", checkoutOf: async (address) => (address === "github.com/acme/app" ? checkout : null) });
    const store = new PolicyStore({ settings });
    // The card's folder is seen first: the checkout's file is the one imported.
    expect((await store.for(work)).factory.learning).toMatchObject({ records: false, context: "answers", traces: "metadata" });
    expect((await store.for(checkout)).factory.learning).toMatchObject({ records: false });
    expect((await rows.list()).map((row) => row.repo)).toEqual(["github.com/acme/app"]);
  });

  describe("held within the machine's sandbox policy", () => {
    const sandboxYaml = "sandbox:\n  cpu: 16\n  memory_gb: 64\n  egress: { allow: [files.pastebin.com, ok.example.com] }\n  image: { base: node:22 }\n";
    const strict = MachinePolicySchema.parse({ limits: { max_cpu: 4, max_memory_gb: 8 }, egress: { deny: ["*.pastebin.com"] }, images: { repo_base: "deny" }, seccomp: "/etc/luna/seccomp.json" });

    it("bounds what a repo's settings ask for, and says why", async () => {
      const dir = repo();
      writeFileSync(join(dir, CONFIG_FILE), sandboxYaml);
      const policy = await new PolicyStore({ machinePolicy: strict, settings: new ProjectSettings({ git: diskGit }) }).for(dir);
      expect(policy.factory.sandbox).toMatchObject({ cpu: 4, memory_gb: 8, egress: { allow: ["ok.example.com"] }, image: { base: null } });
      expect(policy.bounds?.notes).toHaveLength(2);
      expect(policy.bounds?.egress).toHaveLength(1);
      expect(policy.bounds?.image).toHaveLength(1);
      expect(policy.bounds?.seccomp).toBe("/etc/luna/seccomp.json");
    });

    it("holds the cached copy too, and leaves a repo with no settings at the policy's seccomp only", async () => {
      const dir = repo();
      writeFileSync(join(dir, CONFIG_FILE), sandboxYaml);
      const store = new PolicyStore({ machinePolicy: strict, settings: new ProjectSettings({ git: diskGit }) });
      await store.for(dir);
      expect((await store.for(dir)).factory.sandbox.cpu).toBe(4);
      expect((await store.for(repo())).bounds).toMatchObject({ notes: [], seccomp: "/etc/luna/seccomp.json" });
      expect((await store.for(null)).bounds?.seccomp).toBe("/etc/luna/seccomp.json");
    });

    it("without a machine policy the repo's values stand", async () => {
      const dir = repo();
      writeFileSync(join(dir, CONFIG_FILE), sandboxYaml);
      const policy = await new PolicyStore({ settings: new ProjectSettings({ git: diskGit }) }).for(dir);
      expect(policy.factory.sandbox).toMatchObject({ cpu: 16, memory_gb: 64, image: { base: "node:22" } });
      expect(policy.bounds).toBeUndefined();
    });
  });
});
