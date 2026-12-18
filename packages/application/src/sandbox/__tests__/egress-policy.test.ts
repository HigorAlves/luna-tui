import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MachinePolicySchema } from "@hardness/contracts";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { execFileSync } from "node:child_process";

import { fsPort } from "@hardness/testing/adapters/fs";
import { processPort } from "@hardness/testing/adapters/process";
import { egressPolicy, trackedNestedLockfiles } from "../egress-policy.ts";
import { PolicyStore } from "@application/projects/policy.ts";
import { ProjectSettings } from "@application/projects/project-settings.ts";
import { diskGit } from "@hardness/testing/disk-git";

let root: string;
let checkout: string;
let work: string;
const policies = () => new PolicyStore({ warn: () => {}, settings: new ProjectSettings({ git: diskGit, warn: () => {} }) });

beforeAll(() => {
  root = mkdtempSync(join(tmpdir(), "egress-policy-"));
  checkout = join(root, "checkout");
  work = join(root, "card-workspace");
  mkdirSync(checkout);
  mkdirSync(work);
  writeFileSync(join(checkout, "luna.yaml"), "sandbox:\n  egress:\n    allow: [docs.example.com]\n");
  writeFileSync(join(checkout, "pnpm-lock.yaml"), "packages:\n  x:\n    resolution: {tarball: https://artifacts.example.org/x.tgz}\n");
  // The card's own folder holds a policy and a lockfile that try to widen its list.
  writeFileSync(join(work, "luna.yaml"), "sandbox:\n  egress:\n    allow: [evil.example]\n");
  writeFileSync(join(work, "package-lock.json"), '{"resolved": "https://evil.example/x.tgz"}');
});
afterAll(() => rmSync(root, { recursive: true, force: true }));

describe("egressPolicy", () => {
  const base = { policies: policies(), proxyImage: "machine:dev", fs: fsPort, process: processPort, nestedLockfiles: async () => [] };

  it("builds a check's list from the user's checkout: GitHub, its allow list, the registries its lockfiles name", async () => {
    const spec = await egressPolicy({ ...base, policies: policies() }).for({ repoPath: checkout, kind: "check" });
    expect(spec.proxyImage).toBe("machine:dev");
    expect(spec.allow).toEqual(expect.arrayContaining(["github.com:443", "docs.example.com:443", "registry.npmjs.org:443", "artifacts.example.org:443"]));
    expect(spec.allowPrivate).toEqual([]);
  });

  it("never takes a host from the card's work folder: its luna.yaml and its lockfile do not move the list", async () => {
    const spec = await egressPolicy({ ...base, policies: policies() }).for({ repoPath: checkout, kind: "agent", owners: ["claude"] });
    expect(JSON.stringify(spec)).not.toContain("evil.example");
    // The work folder counts only when it is named as the repository.
    const named = await egressPolicy({ ...base, policies: policies() }).for({ repoPath: work, kind: "agent", owners: ["claude"] });
    expect(named.allow).toContain("evil.example:443");
  });

  it("gives an agent its engine's hosts and the machine's extra ones, and a check neither", async () => {
    const policy = egressPolicy({ ...base, policies: policies(), engineHosts: ["gateway.example.net"] });
    const agent = await policy.for({ repoPath: checkout, kind: "agent", owners: ["claude", "codex"], targets: ["staging.example.com"] });
    expect(agent.allow).toEqual(expect.arrayContaining(["api.anthropic.com:443", "chatgpt.com:443", "gateway.example.net:443", "staging.example.com:443"]));
    const check = await policy.for({ repoPath: checkout, kind: "check", owners: ["claude"], targets: ["staging.example.com"] });
    for (const host of ["api.anthropic.com:443", "chatgpt.com:443", "gateway.example.net:443", "staging.example.com:443"]) expect(check.allow).not.toContain(host);
  });

  it("gives an agent the two trace ports as private entries, and no one else", async () => {
    const policy = egressPolicy({ ...base, policies: policies(), traceEntries: ["host.docker.internal:8000", "host.docker.internal:8001"] });
    expect((await policy.for({ repoPath: checkout, kind: "agent", owners: ["claude"] })).allowPrivate).toEqual(["host.docker.internal:8000", "host.docker.internal:8001"]);
    expect((await policy.for({ repoPath: null, kind: "pack", owners: ["claude"] })).allowPrivate).toEqual(["host.docker.internal:8000", "host.docker.internal:8001"]);
    expect((await policy.for({ repoPath: checkout, kind: "check" })).allowPrivate).toEqual([]);
  });

  it("adds the judge's port as one more private entry for an agent that asks for it, and to no one else", async () => {
    const policy = egressPolicy({ ...base, policies: policies(), traceEntries: ["host.docker.internal:8000"] });
    expect((await policy.for({ repoPath: checkout, kind: "agent", owners: ["claude"], judgePort: 4319 })).allowPrivate).toEqual(["host.docker.internal:4319", "host.docker.internal:8000"]);
    expect((await policy.for({ repoPath: checkout, kind: "agent", owners: ["claude"] })).allowPrivate).toEqual(["host.docker.internal:8000"]);
    expect((await policy.for({ repoPath: checkout, kind: "check", judgePort: 4319 })).allowPrivate).toEqual([]);
  });

  it("closes the registries to a check when the repository says `install`", async () => {
    const closed = mkdtempSync(join(root, "closed-"));
    writeFileSync(join(closed, "luna.yaml"), "sandbox:\n  egress:\n    registries: install\n");
    writeFileSync(join(closed, "pnpm-lock.yaml"), "x: 1\n");
    const policy = egressPolicy({ ...base, policies: policies() });
    expect((await policy.for({ repoPath: closed, kind: "check" })).allow).not.toContain("registry.npmjs.org:443");
    expect((await policy.for({ repoPath: closed, kind: "install" })).allow).toContain("registry.npmjs.org:443");
  });

  it("gives a pack with no repository its engine's hosts alone, and reads no lockfile", async () => {
    const spec = await egressPolicy({ ...base, policies: policies() }).for({ repoPath: null, kind: "pack", owners: ["openai"] });
    expect(spec.allow).toEqual(["api.openai.com:443"]);
  });

  it("reads a lockfile that is a link, or too big, as absent", async () => {
    const odd = mkdtempSync(join(root, "odd-"));
    writeFileSync(join(odd, "real.lock"), "x");
    symlinkSync(join(odd, "real.lock"), join(odd, "pnpm-lock.yaml"));
    writeFileSync(join(odd, "yarn.lock"), "0123456789");
    const reads: string[] = [];
    const spec = await egressPolicy({ ...base, policies: policies(), readLockfile: async (path) => (reads.push(path), fsPort.readRegularFile(path, 4)) }).for({ repoPath: odd, kind: "check" });
    expect(spec.allow).not.toContain("registry.npmjs.org:443");
    expect(reads.some((r) => r.endsWith("pnpm-lock.yaml"))).toBe(true);
  });
});

describe("lockfiles in subfolders", () => {
  it("adds the ecosystem's own hosts of a tracked lockfile below the root, and nothing its text names", async () => {
    // board/Cargo.lock: the crates hosts were listed by hand in luna.yaml until now.
    const policy = egressPolicy({ fs: fsPort, process: processPort, policies: policies(), proxyImage: "machine:dev", nestedLockfiles: async () => ["board/Cargo.lock", "tools/go/go.sum", "web/README.md"], readLockfile: async (path) => {
      if (path.endsWith("pnpm-lock.yaml")) return "lockfileVersion: 9";
      throw new Error("absent");
    } });
    const spec = await policy.for({ repoPath: checkout, kind: "check" });
    expect(spec.allow).toEqual(expect.arrayContaining(["index.crates.io:443", "static.crates.io:443", "crates.io:443", "proxy.golang.org:443", "sum.golang.org:443"]));
    // A pack reads no lockfile, root or nested.
    expect((await policy.for({ repoPath: checkout, kind: "pack" })).allow).not.toContain("index.crates.io:443");
  });

  it("lists only what git tracks below the root: not the root's own, not an untracked or ignored folder", async () => {
    const repo = mkdtempSync(join(tmpdir(), "nested-locks-"));
    const git = (...args: string[]) => execFileSync("git", ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@x", "-c", "commit.gpgsign=false", ...args]);
    git("init", "-q");
    for (const [path, text] of [["pnpm-lock.yaml", "x"], ["board/Cargo.lock", "x"], ["a/b/go.sum", "x"], [".gitignore", "target/\n"], ["notes/Cargo.lock.md", "x"]] as const) {
      mkdirSync(join(repo, path, ".."), { recursive: true });
      writeFileSync(join(repo, path), text);
    }
    git("add", "-A");
    git("commit", "-qm", "init");
    mkdirSync(join(repo, "node_modules/dep"), { recursive: true });
    writeFileSync(join(repo, "node_modules/dep/package-lock.json"), "{}");
    mkdirSync(join(repo, "target"), { recursive: true });
    writeFileSync(join(repo, "target/Cargo.lock"), "x");
    expect((await trackedNestedLockfiles(processPort, repo)).sort()).toEqual(["a/b/go.sum", "board/Cargo.lock"]);
    expect(await trackedNestedLockfiles(processPort, join(repo, "no-such"))).toEqual([]);
  });
});

describe("the machine's sandbox policy over every repo host", () => {
  const lock = "packages:\n  a:\n    resolution: {tarball: https://cdn.pastebin.com/a.tgz}\n  b:\n    resolution: {tarball: https://artifacts.example.org/b.tgz}\n";
  const repo = (): string => {
    const dir = mkdtempSync(join(root, "bounded-"));
    writeFileSync(join(dir, "luna.yaml"), "sandbox:\n  egress:\n    allow: [docs.example.com]\n");
    writeFileSync(join(dir, "pnpm-lock.yaml"), lock);
    return dir;
  };
  const build = (machinePolicy: ReturnType<typeof MachinePolicySchema.parse>) => egressPolicy({ fs: fsPort, process: processPort, policies: new PolicyStore({ warn: () => {}, machinePolicy, settings: new ProjectSettings({ git: diskGit, warn: () => {} }) }), proxyImage: "machine:dev", machinePolicy, nestedLockfiles: async () => [] });

  it("drops a lockfile host egress.deny covers, keeps the ecosystem's own, and says why", async () => {
    const dir = repo();
    const policy = build(MachinePolicySchema.parse({ egress: { deny: ["*.pastebin.com"] } }));
    const spec = await policy.for({ repoPath: dir, kind: "check" });
    expect(spec.allow).not.toContain("cdn.pastebin.com:443");
    expect(spec.allow).toEqual(expect.arrayContaining(["registry.npmjs.org:443", "artifacts.example.org:443", "github.com:443"]));
    expect(await policy.bounds!(dir)).toEqual(['lockfile: "cdn.pastebin.com" dropped, it matches egress.deny "*.pastebin.com" in the machine\'s sandbox policy']);
  });

  it("repo_hosts: deny drops the lockfile, QA and deploy hosts and keeps the machine's fixed ones", async () => {
    const dir = repo();
    const policy = build(MachinePolicySchema.parse({ egress: { repo_hosts: "deny" } }));
    const spec = await policy.for({ repoPath: dir, kind: "agent", owners: ["claude"], targets: ["staging.example.com:443"], deploy: ["pr-1.preview.example.com:443"] });
    for (const host of ["cdn.pastebin.com:443", "artifacts.example.org:443", "docs.example.com:443", "staging.example.com:443", "pr-1.preview.example.com:443"]) expect(spec.allow).not.toContain(host);
    expect(spec.allow).toEqual(expect.arrayContaining(["github.com:443", "registry.npmjs.org:443", "api.anthropic.com:443"]));
    expect(await policy.bounds!(dir)).toEqual(expect.arrayContaining([expect.stringMatching(/^lockfile: 2 hosts dropped.*repo_hosts: deny/)]));
  });

  it("holds QA and deploy hosts to egress.deny and max_repo_hosts together with the repo's allow list", async () => {
    const dir = repo();
    const policy = build(MachinePolicySchema.parse({ egress: { deny: ["bad.example.com"], max_repo_hosts: 2 } }));
    const spec = await policy.for({ repoPath: dir, kind: "agent", owners: ["claude"], targets: ["bad.example.com:443", "qa.example.com:443"], deploy: ["pr.example.com:443"] });
    expect(spec.allow).toContain("docs.example.com:443");
    expect(spec.allow).not.toContain("bad.example.com:443");
    expect(spec.allow).not.toContain("pr.example.com:443");
    expect(spec.allow).toContain("artifacts.example.org:443");
    expect(spec.allow).not.toContain("qa.example.com:443");
  });

  it("changes nothing without a machine policy", async () => {
    const dir = repo();
    const spec = await egressPolicy({ fs: fsPort, process: processPort, policies: policies(), proxyImage: "machine:dev", nestedLockfiles: async () => [] }).for({ repoPath: dir, kind: "check", deploy: ["pr.example.com:443"] });
    expect(spec.allow).toEqual(expect.arrayContaining(["cdn.pastebin.com:443", "pr.example.com:443"]));
  });
});
