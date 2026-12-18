import { DEFAULT_MACHINE_POLICY, type MachinePolicy } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { fsPort } from "@hardness/testing/adapters/fs";
import { repoImageSource } from "../repo-image-source.ts";

const policyOf = (base: string | null, bounds?: { image: string[]; egress: string[] }) => async () => ({ factory: { sandbox: { image: { base } } }, ...(bounds ? { bounds } : {}) });
const COMMIT = "c0ffee0000000000000000000000000000000000";
/** A git with one default commit holding `map` (repo-relative path to text); a `null` ref means no default branch. */
const gitOf = (map: Record<string, string>, ref: string | null = "refs/remotes/origin/main", calls: string[] = []) => ({
  defaultBranchCommit: async () => (ref ? { ref, commit: COMMIT } : null),
  blobAt: async (_repo: string, commit: string, path: string) => {
    calls.push(`${commit}:${path}`);
    if (path in map) return { kind: "file" as const, text: map[path]! };
    return Object.keys(map).some((k) => k.startsWith(`${path}/`)) ? { kind: "tree" as const } : { kind: "absent" as const };
  },
});
const machine = (images: Partial<MachinePolicy["images"]> = {}): MachinePolicy => ({ ...DEFAULT_MACHINE_POLICY, images: { ...DEFAULT_MACHINE_POLICY.images, ...images } });

describe("the repository's image source", () => {
  it("reads the devcontainer image from the default branch when luna.yaml names no base", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({ ".devcontainer/devcontainer.json": '{ // c\n "image": "node:22",\n "containerEnv": {"A":"1"},\n}' }) });
    expect(await source.for("/repo")).toMatchObject({ base: "node:22", origin: "devcontainer", containerEnv: { A: "1" } });
  });

  it("falls back to .devcontainer.json at the root", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({ ".devcontainer.json": '{"image":"go:1"}' }) });
    expect(await source.for("/repo")).toMatchObject({ base: "go:1", origin: "devcontainer" });
  });

  it("lets luna.yaml's base win over the devcontainer image", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf("python:3.13") }, machinePolicy: machine(), git: gitOf({ ".devcontainer.json": '{"image":"go:1"}' }) });
    expect(await source.for("/repo")).toMatchObject({ base: "python:3.13", origin: "luna.yaml" });
  });

  it("reads nothing when the machine's policy turns the devcontainer off", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine({ devcontainer: "deny" }), git: gitOf({ ".devcontainer.json": '{"image":"go:1","containerEnv":{"A":"1"}}' }) });
    expect(await source.for("/repo")).toEqual({ base: null, origin: null, containerEnv: {}, notes: [], bounds: [], dockerfile: null });
  });

  it("refuses the devcontainer image when the policy refuses a repo's base, and says so", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine({ repo_base: "deny" }), git: gitOf({ ".devcontainer.json": '{"image":"go:1"}' }) });
    const got = await source.for("/repo");
    expect(got.base).toBeNull();
    expect(got.bounds[0]).toContain("images.repo_base: deny");
  });

  it("lists what it does not apply", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({ ".devcontainer.json": '{"features":{}}' }) });
    const got = await source.for("/repo");
    expect(got.base).toBeNull();
    expect(got.notes.some((n) => n.includes("features: not applied"))).toBe(true);
  });

  describe("build.dockerfile", () => {
    const dc = (extra = "") => `{"build":{"dockerfile":"Dockerfile"${extra}}}`;
    const make = (map: Record<string, string>, over: { luna?: string | null; m?: Partial<MachinePolicy["images"]> } = {}) =>
      repoImageSource({ fs: fsPort, policies: { for: policyOf(over.luna ?? null) }, machinePolicy: machine(over.m), git: gitOf(map) });

    it("reads the Dockerfile beside devcontainer.json, the context defaulting to that folder", async () => {
      const got = await make({ ".devcontainer/devcontainer.json": dc(',"args":{"B":"2","A":"1"}'), ".devcontainer/Dockerfile": "FROM debian:12\n" }).for("/repo");
      expect(got.base).toBeNull();
      expect(got.dockerfile).toMatchObject({ path: ".devcontainer/Dockerfile", contextRel: ".devcontainer", commit: COMMIT, args: { A: "1", B: "2" }, text: "FROM debian:12\n" });
      expect(got.dockerfile!.key).toMatch(/^dockerfile=sha256:[0-9a-f]{64}$/);
    });

    it("takes build.context relative to devcontainer.json", async () => {
      const got = await make({ ".devcontainer/devcontainer.json": dc(',"context":".."'), ".devcontainer/Dockerfile": "FROM x\n" }).for("/repo");
      expect(got.dockerfile).toMatchObject({ contextRel: ".", path: ".devcontainer/Dockerfile" });
    });

    it("reads the Dockerfile's own .dockerignore beside it, and its text is part of the key", async () => {
      const map = { ".devcontainer/devcontainer.json": dc(',"context":".."'), ".devcontainer/Dockerfile": "FROM x\n" };
      const without = await make(map).for("/repo");
      const got = await make({ ...map, ".devcontainer/Dockerfile.dockerignore": "*\n!requirements-dev.txt\n" }).for("/repo");
      expect(without.dockerfile!.ignore).toBeUndefined();
      expect(got.dockerfile).toMatchObject({ ignore: "*\n!requirements-dev.txt\n" });
      expect(got.dockerfile!.key).not.toBe(without.dockerfile!.key);
    });

    it("gives a new key when the Dockerfile changes", async () => {
      const a = await make({ ".devcontainer.json": dc(), "Dockerfile": "FROM a\n" }).for("/repo");
      const b = await make({ ".devcontainer.json": dc(), "Dockerfile": "FROM b\n" }).for("/repo");
      expect(a.dockerfile!.key).not.toBe(b.dockerfile!.key);
    });

    it("lets luna.yaml's base and the devcontainer image win, with a note", async () => {
      const luna = await make({ ".devcontainer.json": dc(), "Dockerfile": "FROM a\n" }, { luna: "python:3.13" }).for("/repo");
      expect(luna).toMatchObject({ base: "python:3.13", dockerfile: null });
      expect(luna.notes.some((n) => n.includes("build.dockerfile: not applied") && n.includes("sandbox.image.base"))).toBe(true);
      const both = await make({ ".devcontainer.json": '{"image":"go:1","build":{"dockerfile":"Dockerfile"}}', "Dockerfile": "FROM a\n" }).for("/repo");
      expect(both).toMatchObject({ base: "go:1", dockerfile: null });
      expect(both.notes.some((n) => n.includes("build.dockerfile: not applied") && n.includes("devcontainer image"))).toBe(true);
    });

    it("is refused by images.repo_base: deny, and off with images.devcontainer: deny", async () => {
      const f = { ".devcontainer.json": dc(), "Dockerfile": "FROM a\n" };
      const denied = await make(f, { m: { repo_base: "deny" } }).for("/repo");
      expect(denied.dockerfile).toBeNull();
      expect(denied.bounds[0]).toContain("images.repo_base: deny");
      expect((await make(f, { m: { devcontainer: "deny" } }).for("/repo")).dockerfile).toBeNull();
    });

    it("refuses a context that leaves the repository, and an absolute path", async () => {
      const f = { ".devcontainer/Dockerfile": "FROM x\n" };
      const out = await make({ ".devcontainer/devcontainer.json": dc(',"context":"../.."'), ...f }).for("/repo");
      expect(out.notes.some((n) => n.includes("leaves the repository"))).toBe(true);
      const abs = await make({ ".devcontainer/devcontainer.json": '{"build":{"dockerfile":"/etc/Dockerfile"}}' }).for("/repo");
      expect(abs.dockerfile).toBeNull();
      expect(abs.notes.some((n) => n.includes("leaves the repository"))).toBe(true);
    });

    it("refuses a context that is not a folder, and a Dockerfile that is not a file", async () => {
      const notFolder = await make({ ".devcontainer/devcontainer.json": dc(',"context":"Dockerfile"'), ".devcontainer/Dockerfile": "FROM x\n" }).for("/repo");
      expect(notFolder.notes.some((n) => n.includes("is not a folder"))).toBe(true);
      const tree = await make({ ".devcontainer.json": '{"build":{"dockerfile":"docker"}}', "docker/x": "y" }).for("/repo");
      expect(tree.dockerfile).toBeNull();
      expect(tree.notes.some((n) => n.includes("the Dockerfile docker could not be read"))).toBe(true);
    });

    it("refuses a context that leaves the checkout", async () => {
      const got = await make({ ".devcontainer/devcontainer.json": dc(',"context":"../.."'), ".devcontainer/Dockerfile": "FROM x\n" }).for("/repo");
      expect(got.dockerfile).toBeNull();
      expect(got.notes.some((n) => n.includes("build.dockerfile: not applied") && n.includes("leaves the repository"))).toBe(true);
    });

    it("says so when the Dockerfile cannot be read", async () => {
      const got = await make({ ".devcontainer.json": dc() }).for("/repo");
      expect(got.dockerfile).toBeNull();
      expect(got.notes.some((n) => n.includes("build.dockerfile: not applied") && n.includes("could not be read"))).toBe(true);
    });
  });

  it("reads the default branch, never the working tree, and says when only the working tree has a devcontainer", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({}), read: async (path) => (path === "/repo/.devcontainer.json" ? '{"image":"go:1"}' : null) });
    const got = await source.for("/repo");
    expect(got).toMatchObject({ base: null, origin: null });
    expect(got.notes).toEqual(["devcontainer.json is in your checkout but not on refs/remotes/origin/main: not applied until merged"]);
  });

  it("says when the default branch cannot be read, and applies no devcontainer", async () => {
    const inCheckout = async (path: string) => (path === "/repo/.devcontainer.json" ? '{"image":"go:1"}' : null);
    const none = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({ ".devcontainer.json": '{"image":"go:1"}' }, null), read: inCheckout });
    expect(await none.for("/repo")).toMatchObject({ base: null, notes: ["the repository has no default branch (origin/HEAD, main or master): the devcontainer in your checkout is not applied"] });
    const quiet = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({}, null), read: async () => null });
    expect(await quiet.for("/repo")).toMatchObject({ base: null, notes: [] });
    const git = { ...gitOf({}), blobAt: async () => { throw new Error("boom"); } };
    const failing = repoImageSource({ fs: fsPort, policies: { for: policyOf("py:3") }, machinePolicy: machine(), git });
    expect(await failing.for("/repo")).toMatchObject({ base: "py:3", origin: "luna.yaml", notes: ["the default branch could not be read: the devcontainer is not applied"] });
  });

  it("reads each commit once, though it is asked for every check command", async () => {
    const calls: string[] = [];
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({ ".devcontainer.json": '{"image":"go:1"}' }, "refs/heads/main", calls) });
    await source.for("/repo");
    const first = calls.length;
    await source.for("/repo");
    expect(first).toBeGreaterThan(0);
    expect(calls.length).toBe(first);
  });

  it("says a file that does not parse gives nothing", async () => {
    const source = repoImageSource({ fs: fsPort, policies: { for: policyOf(null) }, machinePolicy: machine(), git: gitOf({ ".devcontainer.json": "{ nope" }) });
    const got = await source.for("/repo");
    expect(got.base).toBeNull();
    expect(got.notes[0]).toContain("not applied");
  });
});
