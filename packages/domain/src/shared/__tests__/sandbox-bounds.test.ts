import { DEFAULT_MACHINE_POLICY, FACTORY_DEFAULTS, MachinePolicySchema } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { boundRepoHosts, boundSandbox, baseRefusal, fitToHost, guardOf, sandboxSizeOf, stageGuardPolicy } from "../sandbox-bounds.ts";

const sandbox = (over: Partial<(typeof FACTORY_DEFAULTS)["sandbox"]> = {}) => ({ ...structuredClone(FACTORY_DEFAULTS.sandbox), ...over });
const policy = (input: unknown) => MachinePolicySchema.parse(input);

describe("boundSandbox", () => {
  it("changes nothing under the default policy", () => {
    const repo = sandbox({ cpu: 16, memory_gb: 64, egress: { allow: ["a.example.com", "*.b.example.com"], registries: "always" }, image: { base: "node:22" } });
    const out = boundSandbox(repo, DEFAULT_MACHINE_POLICY);
    expect(out.sandbox).toEqual(repo);
    expect(out.bounds).toEqual({ notes: [], egress: [], image: [], seccomp: null, runtime: { default: "runc", untrusted: "runc" }, maxPids: 1024, splitCache: true, guard: { trusted: "log", untrusted: "log", blockSeverity: "high" } });
  });

  it("caps cpu and memory at the policy's maximums, with a note each", () => {
    const out = boundSandbox(sandbox({ cpu: 16, memory_gb: 64 }), policy({ limits: { max_cpu: 4, max_memory_gb: 8 } }));
    expect(out.sandbox).toMatchObject({ cpu: 4, memory_gb: 8 });
    expect(out.bounds.notes).toEqual([
      "sandbox.cpu 16 is capped at 4 by the machine's sandbox policy (limits.max_cpu)",
      "sandbox.memory_gb 64 is capped at 8 by the machine's sandbox policy (limits.max_memory_gb)",
    ]);
  });

  it("leaves a request within the maximum alone, with no note", () => {
    const out = boundSandbox(sandbox({ cpu: 2, memory_gb: 4 }), policy({ limits: { max_cpu: 4, max_memory_gb: 8 } }));
    expect(out.sandbox).toMatchObject({ cpu: 2, memory_gb: 4 });
    expect(out.bounds.notes).toEqual([]);
  });

  it("drops repo egress hosts matching egress.deny, naming each", () => {
    const repo = sandbox({ egress: { allow: ["files.pastebin.com", "pastebin.com", "ok.example.com", "*.pastebin.com:8443", "*.cdn.pastebin.com", "notpastebin.com"], registries: "always" } });
    const out = boundSandbox(repo, policy({ egress: { deny: ["*.pastebin.com", "pastebin.com"] } }));
    expect(out.sandbox.egress.allow).toEqual(["ok.example.com", "notpastebin.com"]);
    expect(out.bounds.egress).toHaveLength(4);
    expect(out.bounds.egress[0]).toBe('sandbox.egress.allow: "files.pastebin.com" dropped, it matches egress.deny "*.pastebin.com" in the machine\'s sandbox policy');
  });

  describe("a repo wildcard against a narrower deny", () => {
    const bound = (allow: string[], deny: string[]) => boundSandbox(sandbox({ egress: { allow, registries: "always" } }), policy({ egress: { deny } })).sandbox.egress.allow;
    it("drops a wildcard over a denied exact host", () => expect(bound(["*.githubusercontent.com", "ok.example.com"], ["gist.githubusercontent.com"])).toEqual(["ok.example.com"]));
    it("drops a wildcard over a denied exact host one level below", () => expect(bound(["*.example.com"], ["a.b.example.com"])).toEqual([]));
    it("drops a wildcard over a denied wildcard", () => expect(bound(["*.githubusercontent.com"], ["*.gist.githubusercontent.com"])).toEqual([]));
    it("drops a wildcard whose suffix is the denied host itself", () => expect(bound(["*.pastebin.com"], ["pastebin.com"])).toEqual([]));
    it("keeps a wildcard the deny does not sit under", () => expect(bound(["*.gist.example.com", "*.example.org"], ["example.com", "gist.example.org.evil.com"])).toEqual(["*.gist.example.com", "*.example.org"]));
    it("compares case-insensitively", () => expect(bound(["*.GitHubUserContent.com"], ["Gist.githubusercontent.COM"])).toEqual([]));
    it("ignores a trailing dot on the repo's entry", () => expect(bound(["*.githubusercontent.com.", "pastebin.com."], ["gist.githubusercontent.com", "pastebin.com"])).toEqual([]));
    it("ignores a port on either side", () => expect(bound(["*.githubusercontent.com:8443"], ["gist.githubusercontent.com"])).toEqual([]));
    it("ignores a port on the deny", () => expect(bound(["*.githubusercontent.com"], ["gist.githubusercontent.com:443"])).toEqual([]));
  });

  it("repo_hosts: deny drops every repo host, with one reason", () => {
    const out = boundSandbox(sandbox({ egress: { allow: ["a.example.com", "b.example.com"], registries: "install" } }), policy({ egress: { repo_hosts: "deny" } }));
    expect(out.sandbox.egress).toEqual({ allow: [], registries: "install" });
    expect(out.bounds.egress).toEqual(["sandbox.egress.allow: 2 hosts dropped, the machine's sandbox policy allows no repo hosts (egress.repo_hosts: deny)"]);
  });

  it("keeps at most max_repo_hosts, first listed first", () => {
    const out = boundSandbox(sandbox({ egress: { allow: ["a.example.com", "b.example.com", "c.example.com"], registries: "always" } }), policy({ egress: { max_repo_hosts: 2 } }));
    expect(out.sandbox.egress.allow).toEqual(["a.example.com", "b.example.com"]);
    expect(out.bounds.egress).toEqual(["sandbox.egress.allow: 1 host dropped past egress.max_repo_hosts 2 in the machine's sandbox policy"]);
  });

  it("images.repo_base: deny removes the base, with a reason", () => {
    const out = boundSandbox(sandbox({ image: { base: "node:22" } }), policy({ images: { repo_base: "deny" } }));
    expect(out.sandbox.image.base).toBeNull();
    expect(out.bounds.image).toEqual(['sandbox.image.base "node:22" is refused by the machine\'s sandbox policy (images.repo_base: deny); the machine\'s image runs']);
    expect(boundSandbox(sandbox(), policy({ images: { repo_base: "deny" } })).bounds.image).toEqual([]);
  });

  it("carries a seccomp profile path, not the word default", () => {
    expect(boundSandbox(sandbox(), policy({ seccomp: "/etc/luna/seccomp.json" })).bounds.seccomp).toBe("/etc/luna/seccomp.json");
    expect(boundSandbox(sandbox(), policy({ seccomp: "default" })).bounds.seccomp).toBeNull();
  });

  it("does not mutate its input", () => {
    const repo = sandbox({ cpu: 16 });
    boundSandbox(repo, policy({ limits: { max_cpu: 4 } }));
    expect(repo.cpu).toBe(16);
  });
});

describe("sandboxSizeOf", () => {
  const base = { notes: [], egress: [], image: [], seccomp: null, runtime: { default: "runc" as const, untrusted: "runc" as const }, maxPids: 1024, splitCache: true, guard: { trusted: "log" as const, untrusted: "log" as const, blockSeverity: "high" as const } };
  it("is the bounded cpu and memory, plus the seccomp path when the policy names one", () => {
    const plain = { factory: { sandbox: sandbox({ cpu: 3, memory_gb: 6 }) } };
    expect(sandboxSizeOf(plain)).toEqual({ cpu: 3, memoryGb: 6, pids: 1024, cacheTrust: "trusted" });
    expect(sandboxSizeOf({ ...plain, bounds: { ...base, seccomp: "/p.json" } })).toEqual({ cpu: 3, memoryGb: 6, pids: 1024, cacheTrust: "trusted", seccomp: "/p.json" });
  });

  it("carries the policy's process limit, and the runtime and cache split of the card's trust", () => {
    const plain = { factory: { sandbox: sandbox({ cpu: 3, memory_gb: 6 }) } };
    const bounds = { ...base, maxPids: 256, runtime: { default: "runc" as const, untrusted: "runsc" as const } };
    expect(sandboxSizeOf({ ...plain, bounds })).toMatchObject({ pids: 256, cacheTrust: "trusted" });
    expect(sandboxSizeOf({ ...plain, bounds }).runtime).toBeUndefined();
    expect(sandboxSizeOf({ ...plain, bounds }, "untrusted")).toMatchObject({ pids: 256, runtime: "runsc", cacheTrust: "untrusted" });
    expect(sandboxSizeOf({ ...plain, bounds: { ...bounds, splitCache: false } }, "untrusted").cacheTrust).toBe("trusted");
    expect(sandboxSizeOf({ ...plain, bounds: { ...bounds, runtime: { default: "runsc", untrusted: "runc" } } }).runtime).toBe("runsc");
  });

  it("takes the process limit, the split and the runtimes from the machine policy", () => {
    const out = boundSandbox(sandbox(), policy({ limits: { max_pids: 200 }, cache: { split_by_trust: false }, runtime: { untrusted: "runsc" } })).bounds;
    expect(out).toMatchObject({ maxPids: 200, splitCache: false, runtime: { default: "runc", untrusted: "runsc" } });
  });
});

describe("fitToHost", () => {
  const host = { cpus: 10, memoryGb: 16 };

  it("leaves a size the host can give as it is, and says nothing was clamped", () => {
    expect(fitToHost({ cpu: 4, memoryGb: 8, pids: 1024 }, host)).toEqual({ size: { cpu: 4, memoryGb: 8, pids: 1024 }, clamped: null });
  });

  it("holds cpu and memory below the host's, with a reserve, and reports asked, given and the host", () => {
    const fitted = fitToHost({ cpu: 12, memoryGb: 24, pids: 400 }, host);
    expect(fitted.size).toEqual({ cpu: 9, memoryGb: 14, pids: 400 });
    expect(fitted.clamped).toEqual({ asked: { cpu: 12, memoryGb: 24 }, given: { cpu: 9, memoryGb: 14 }, host });
  });

  it("never gives less than one CPU or one gigabyte, and does nothing when the host could not be read", () => {
    expect(fitToHost({ cpu: 4, memoryGb: 4 }, { cpus: 1, memoryGb: 1 }).size).toEqual({ cpu: 1, memoryGb: 1 });
    expect(fitToHost({ cpu: 128, memoryGb: 1024 }, null)).toEqual({ size: { cpu: 128, memoryGb: 1024 }, clamped: null });
  });
});

describe("boundRepoHosts", () => {
  it("keeps everything under the default policy", () => {
    expect(boundRepoHosts(["a.example.com", "b.example.com:8443"], DEFAULT_MACHINE_POLICY, "lockfile")).toEqual({ kept: ["a.example.com", "b.example.com:8443"], reasons: [] });
  });

  it("drops a host egress.deny covers, naming the source and the rule", () => {
    const out = boundRepoHosts(["cdn.pastebin.com", "ok.example.com"], policy({ egress: { deny: ["*.pastebin.com"] } }), "lockfile");
    expect(out.kept).toEqual(["ok.example.com"]);
    expect(out.reasons).toEqual(['lockfile: "cdn.pastebin.com" dropped, it matches egress.deny "*.pastebin.com" in the machine\'s sandbox policy']);
  });

  it("drops a QA host with a port when its name is denied", () => {
    expect(boundRepoHosts(["staging.example.com:8443"], policy({ egress: { deny: ["staging.example.com"] } }), "qa_targets").kept).toEqual([]);
  });

  it("repo_hosts: deny drops every host, with one reason", () => {
    const out = boundRepoHosts(["a.example.com", "b.example.com"], policy({ egress: { repo_hosts: "deny" } }), "deploy.url_pattern");
    expect(out.kept).toEqual([]);
    expect(out.reasons).toEqual(["deploy.url_pattern: 2 hosts dropped, the machine's sandbox policy allows no repo hosts (egress.repo_hosts: deny)"]);
  });

  it("counts the hosts already taken against max_repo_hosts", () => {
    const out = boundRepoHosts(["a.example.com", "b.example.com", "c.example.com"], policy({ egress: { max_repo_hosts: 3 } }), "lockfile", 2);
    expect(out.kept).toEqual(["a.example.com"]);
    expect(out.reasons).toEqual(["lockfile: 2 hosts dropped past egress.max_repo_hosts 3 in the machine's sandbox policy"]);
  });
});

describe("baseRefusal", () => {
  it("is the reason when the policy refused the repo's base, so approving one is refused too, and null otherwise", () => {
    const refused = boundSandbox(sandbox({ image: { base: "node:22" } }), policy({ images: { repo_base: "deny" } }));
    expect(baseRefusal(refused)).toMatch(/images\.repo_base: deny/);
    expect(baseRefusal(boundSandbox(sandbox({ image: { base: "node:22" } }), DEFAULT_MACHINE_POLICY))).toBeNull();
    expect(baseRefusal({ bounds: undefined })).toBeNull();
  });
});

describe("the guard bounds", () => {
  const guarded = (repo: Record<string, string> | undefined, machine: unknown) => boundSandbox(sandbox({ guard: repo } as never), policy({ guard: machine }));

  it("takes the policy's guard when the repo names none", () => {
    const out = guarded(undefined, { untrusted: "block", block_severity: "medium" });
    expect(out.bounds.guard).toEqual({ trusted: "log", untrusted: "block", blockSeverity: "medium" });
    expect(out.bounds.notes).toEqual([]);
  });

  it("keeps the policy's block when the repo asks for off, with a note", () => {
    const out = guarded({ untrusted: "off" }, { untrusted: "block" });
    expect(out.bounds.guard.untrusted).toBe("block");
    expect(out.bounds.notes).toEqual(["sandbox.guard.untrusted \"off\" is held at \"block\" by the machine's sandbox policy (guard.untrusted)"]);
  });

  it("lets a repo ask for a stricter mode than the policy", () => {
    const out = guarded({ trusted: "block" }, { trusted: "log" });
    expect(out.bounds.guard.trusted).toBe("block");
    expect(out.bounds.notes).toEqual([]);
  });

  it("lets a repo block at a lower severity, and holds one that is higher", () => {
    expect(guarded({ block_severity: "medium" }, { block_severity: "high" }).bounds.guard.blockSeverity).toBe("medium");
    const held = guarded({ block_severity: "critical" }, { block_severity: "high" });
    expect(held.bounds.guard.blockSeverity).toBe("high");
    expect(held.bounds.notes).toEqual(["sandbox.guard.block_severity \"critical\" is held at \"high\" by the machine's sandbox policy (guard.block_severity)"]);
  });
});

describe("guardOf", () => {
  const bounds = boundSandbox(sandbox(), policy({ guard: { trusted: "off", untrusted: "block", block_severity: "medium" } })).bounds;
  it("reads the mode for the trust, and fails closed only for untrusted", () => {
    expect(guardOf(bounds, "trusted")).toEqual({ mode: "off", blockSeverity: "medium", failClosed: false });
    expect(guardOf(bounds, "untrusted")).toEqual({ mode: "block", blockSeverity: "medium", failClosed: true });
  });
});

describe("stageGuardPolicy", () => {
  const bounds = boundSandbox(sandbox(), policy({ guard: { trusted: "log", untrusted: "block", block_severity: "high" } })).bounds;
  it("sets the judge only in block mode with a judge on hand", () => {
    expect(stageGuardPolicy(bounds, "untrusted", true).judge).toBe(true);
    expect(stageGuardPolicy(bounds, "untrusted", false).judge).toBe(false);
    expect(stageGuardPolicy(bounds, "trusted", true).judge).toBe(false);
  });
  it("lowers high to medium for an untrusted card with no judge", () => {
    expect(stageGuardPolicy(bounds, "untrusted", false).blockSeverity).toBe("medium");
    expect(stageGuardPolicy(bounds, "untrusted", true).blockSeverity).toBe("high");
    expect(stageGuardPolicy(bounds, "trusted", false).blockSeverity).toBe("high");
  });
  it("keeps a severity that is not high, and carries the mode, the trust and fail-closed", () => {
    const critical = boundSandbox(sandbox(), policy({ guard: { trusted: "log", untrusted: "block", block_severity: "critical" } })).bounds;
    expect(stageGuardPolicy(critical, "untrusted", false)).toEqual({ trust: "untrusted", mode: "block", blockSeverity: "critical", judge: false, failClosed: true });
    expect(stageGuardPolicy(bounds, "trusted", false)).toEqual({ trust: "trusted", mode: "log", blockSeverity: "high", judge: false, failClosed: false });
  });
  it("marks a ci_fix run, and no other route", () => {
    expect(stageGuardPolicy(bounds, "trusted", false, "ci_fix").ciTask).toBe(true);
    expect(stageGuardPolicy(bounds, "trusted", false, "feature").ciTask).toBeUndefined();
    expect(stageGuardPolicy(bounds, "trusted", false).ciTask).toBeUndefined();
  });
});
