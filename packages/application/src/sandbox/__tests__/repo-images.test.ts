import { describe, expect, it } from "vitest";

import { RepoImageError, type ImageDocker, type RepoImagesDeps, repoImages } from "../repo-images.ts";

const MACHINE = "hardness-runner:dev";
const digest = `sha256:${"b".repeat(64)}`;

function fakeDocker(over: Partial<ImageDocker> = {}) {
  const calls: string[] = [];
  const have = new Set<string>();
  const docker: ImageDocker = {
    layerKey: async () => "layer-1",
    checkBase: async (base, _signal?: AbortSignal) => (calls.push(`check ${base}`), { ok: true, digest }),
    exists: async (tag) => have.has(tag),
    build: async (spec) => {
      calls.push(`build ${spec.tag} from ${spec.base}`);
      await new Promise((r) => setTimeout(r, 5));
      have.add(spec.tag);
      return { ok: true };
    },
    buildDockerfile: async () => ({ ok: true, log: "" }),
    imageId: async (image) => `id-${image}`,
    probeToolchains: async (image) => (calls.push(`probe ${image}`), { ok: true, output: "luna-tool:python=Python 3.11.2\n" }),
    ...over,
  };
  return { docker, calls };
}
const events: unknown[] = [];
const approveAll = { isApproved: async () => true };
const make = (image: Awaited<ReturnType<RepoImagesDeps["imageOf"]>>, docker: ImageDocker, approvals: RepoImagesDeps["approvals"] = approveAll, extra: { now?: () => number } = {}) =>
  repoImages({ machineImage: MACHINE, imageOf: async () => image, slugOf: (p) => `slug-${p}`, docker, approvals, onEvent: (e) => events.push(e), ...extra });

describe("the toolchain warnings of a repository's base", () => {
  it("passes the declared toolchains to the probe and keeps its warnings for the repository, without blocking the image", async () => {
    const asked: unknown[] = [];
    const { docker } = fakeDocker({ checkBase: async (_b, _s, toolchains) => (asked.push(toolchains), { ok: true, digest, toolchainWarnings: ["toolchains node: the image has 22.3, luna.yaml wants 24"] }) });
    const images = repoImages({ machineImage: MACHINE, imageOf: async () => ({ base: "node:22" }), toolchainsOf: async () => ({ node: "24" }), slugOf: (p) => `slug-${p}`, docker, approvals: approveAll });
    expect(images.warnings("/r")).toEqual([]);
    expect((await images.ensure("/r")).image).toMatch(/^hardness-runner-slug-/);
    expect(asked).toEqual([{ node: "24" }]);
    expect(images.warnings("/r")).toEqual(["toolchains node: the image has 22.3, luna.yaml wants 24"]);
  });
});

describe("the toolchain check before a card runs", () => {
  const withToolchains = (image: Parameters<typeof make>[0], docker: ImageDocker, toolchains: () => Record<string, string>, approvals: RepoImagesDeps["approvals"] = approveAll) =>
    repoImages({ machineImage: MACHINE, imageOf: async () => image, toolchainsOf: async () => toolchains(), slugOf: (p) => `slug-${p}`, docker, approvals });

  it("probes the machine's image when the repository has no base, and says why", async () => {
    const { docker, calls } = fakeDocker();
    const images = withToolchains(undefined, docker, () => ({ python: "3.11.15" }));
    await images.ensure("/r");
    expect(await images.toolchainCheck("/r")).toEqual({ stop: ["toolchains python: the image has 3.11.2, the settings want 3.11.15"], note: [], why: "no_base" });
    expect(calls).toEqual([`probe ${MACHINE}`]);
    expect(images.warnings("/r")).toEqual(["toolchains python: the image has 3.11.2, the settings want 3.11.15"]);
  });

  it("probes a base that waits for approval on the machine's image, and names the base", async () => {
    const { docker, calls } = fakeDocker();
    const images = withToolchains({ base: "python:3.11.15" }, docker, () => ({ python: "3.11.15" }), { isApproved: async () => false });
    await images.ensure("/r");
    const got = await images.toolchainCheck("/r");
    expect(got).toMatchObject({ why: "pending", base: "python:3.11.15" });
    expect(got.stop).toHaveLength(1);
    expect(calls).toEqual([`probe ${MACHINE}`]);
  });

  it("probes the base itself, never the built image, when the repository has an approved base", async () => {
    const { docker, calls } = fakeDocker();
    const images = withToolchains({ base: "python:3.11.15" }, docker, () => ({ python: "3.11.15" }));
    await images.ensure("/r");
    expect(await images.toolchainCheck("/r")).toMatchObject({ why: "own_base", base: "python:3.11.15" });
    expect(calls.filter((c) => c.startsWith("probe"))).toEqual(["probe python:3.11.15"]);
  });

  it("says a refused base and a failed build ran on the machine's image", async () => {
    const refused = withToolchains({ base: "alpine:3" }, fakeDocker({ checkBase: async () => ({ ok: false, reason: "alpine is musl" }) }).docker, () => ({ python: "3.11" }));
    await refused.ensure("/r");
    expect(await refused.toolchainCheck("/r")).toMatchObject({ why: "refused", base: "alpine:3", reason: "alpine is musl" });
    const failed = withToolchains({ base: "debian:12" }, fakeDocker({ build: async () => ({ ok: false, log: "no space left" }) }).docker, () => ({ python: "3.11" }));
    await failed.ensure("/r").catch(() => undefined);
    expect(await failed.toolchainCheck("/r")).toMatchObject({ why: "build_failed", base: "debian:12", reason: "no space left" });
  });

  it("probes once for one image and one set of toolchains, and again for other toolchains or another image", async () => {
    const { docker, calls } = fakeDocker();
    let toolchains: Record<string, string> = { python: "3.11" };
    const images = withToolchains(undefined, docker, () => toolchains);
    await images.ensure("/r");
    await images.toolchainCheck("/r");
    await images.toolchainCheck("/r");
    expect(calls).toEqual([`probe ${MACHINE}`]);
    toolchains = { python: "3.12" };
    expect((await images.toolchainCheck("/r")).stop).toHaveLength(1);
    expect(calls).toHaveLength(2);
    docker.imageId = async () => "id-new";
    await images.toolchainCheck("/r");
    expect(calls).toHaveLength(3);
  });

  it("stops nothing when the probe fails, notes it, and asks again next time", async () => {
    let fail = true;
    const { docker } = fakeDocker({ probeToolchains: async () => (fail ? { ok: false, reason: "docker timed out" } : { ok: true, output: "luna-tool:python=Python 3.12.1\n" }) });
    const images = withToolchains(undefined, docker, () => ({ python: "3.12" }));
    await images.ensure("/r");
    const got = await images.toolchainCheck("/r");
    expect(got.stop).toEqual([]);
    expect(got.note[0]).toContain("docker timed out");
    fail = false;
    expect(await images.toolchainCheck("/r")).toMatchObject({ stop: [], note: [] });
  });

  it("does nothing for a repository with no toolchains, or none it knows", async () => {
    const { docker, calls } = fakeDocker();
    for (const toolchains of [{} as Record<string, string>, { mystery: "1" }]) {
      const images = withToolchains(undefined, docker, () => toolchains);
      await images.ensure("/r");
      expect(await images.toolchainCheck("/r")).toEqual({ stop: [], note: [], why: "no_base" });
    }
    expect(calls).toEqual([]);
  });
});

describe("the image a repository's stages run in", () => {
  it("is the machine's image when the repository names no base, and docker is never asked", async () => {
    const { docker, calls } = fakeDocker();
    expect((await make(undefined, docker).ensure("/r")).image).toBe(MACHINE);
    expect(calls).toEqual([]);
  });

  it("is the repository's own image, built once from its base and reused after", async () => {
    const { docker, calls } = fakeDocker();
    const images = make({ base: "python:3.13-slim" }, docker);
    const first = await images.ensure("/r");
    expect(first.image).toMatch(/^hardness-runner-slug-\/r:[0-9a-f]{16}$|^hardness-runner-slug-.*:[0-9a-f]{16}$/);
    expect((await images.ensure("/r")).image).toBe(first.image);
    expect(calls.filter((c) => c.startsWith("build"))).toHaveLength(1);
    expect(calls[0]).toBe("check python:3.13-slim");
  });

  it("builds one image at a time", async () => {
    let running = 0;
    let most = 0;
    const { docker } = fakeDocker({
      build: async () => {
        most = Math.max(most, ++running);
        await new Promise((r) => setTimeout(r, 10));
        running--;
        return { ok: true };
      },
    });
    const a = make({ base: "debian:12" }, docker);
    await Promise.all([a.ensure("/a"), a.ensure("/b"), a.ensure("/c")]);
    expect(most).toBe(1);
  });

  it("refuses a base that fails the check, says why, and the repository runs on the machine's image", async () => {
    events.length = 0;
    const { docker } = fakeDocker({ checkBase: async () => ({ ok: false, reason: "alpine is musl, not glibc" }) });
    expect((await make({ base: "alpine:3" }, docker).ensure("/r")).image).toBe(MACHINE);
    expect(JSON.stringify(events)).toContain("alpine is musl");
  });

  it("refuses a malformed base before docker hears of it", async () => {
    events.length = 0;
    const { docker, calls } = fakeDocker();
    expect((await make({ base: "--privileged" }, docker).ensure("/r")).image).toBe(MACHINE);
    expect(calls).toEqual([]);
    expect(events).toHaveLength(1);
  });

  it("fails with the tail of the build log, flattened and capped, and the next card tries again", async () => {
    events.length = 0;
    let n = 0;
    const log = `${"noise\n".repeat(500)}step 3 failed <b>@alice</b>\nreal reason`;
    const { docker, calls } = fakeDocker({ build: async (s) => (++n === 1 ? { ok: false, log } : (calls.push(`build ${s.tag}`), { ok: true })) });
    let clock = 0;
    const images = make({ base: "debian:12" }, docker, approveAll, { now: () => clock });
    const err = await images.ensure("/r").catch((e: unknown) => e);
    expect(err).toBeInstanceOf(RepoImageError);
    const reason = (err as RepoImageError).reason;
    expect(reason).toContain("real reason");
    expect(reason).not.toMatch(/[<>\n]/);
    expect(reason.length).toBeLessThan(1200);
    expect(JSON.stringify(events)).toContain("real reason");
    clock += 11 * 60_000;
    expect((await images.ensure("/r")).image).toMatch(/^hardness-runner-/);
  });

  it("reports each step as an event for the card that needed it: started, built, refused, failed", async () => {
    events.length = 0;
    const { docker } = fakeDocker();
    await make({ base: "debian:12" }, docker).ensure("/r", undefined, "card-1");
    expect(events).toMatchObject([
      { taskId: "card-1", repoPath: "/r", kind: "image.build_started", base: "debian:12" },
      { taskId: "card-1", kind: "image.built", base: "debian:12", image: expect.stringMatching(/^hardness-runner-/) },
    ]);
    events.length = 0;
    await make({ base: "alpine:3" }, fakeDocker({ checkBase: async () => ({ ok: false, reason: "no git" }) }).docker).ensure("/r", undefined, "card-2");
    expect(events).toMatchObject([{ taskId: "card-2", kind: "image.refused", reason: "no git" }]);
    events.length = 0;
    await make({ base: "debian:12" }, fakeDocker({ build: async () => ({ ok: false, log: "bad" }) }).docker).ensure("/r", undefined, "card-3").catch(() => undefined);
    expect(events.map((e) => (e as { kind: string }).kind)).toEqual(["image.build_started", "image.build_failed"]);
  });

  it("keeps what it knows of a repository's image for the board: its tag, when it was built, the last failure", async () => {
    const { docker } = fakeDocker();
    const images = make({ base: "debian:12" }, docker);
    expect(images.status("/r")).toBeNull();
    const { image } = await images.ensure("/r");
    expect(images.status("/r")).toMatchObject({ image, builtAt: expect.stringMatching(/^\d{4}-/), lastFailure: null });
    const failing = make({ base: "debian:13" }, fakeDocker({ build: async () => ({ ok: false, log: "no space left" }) }).docker);
    await failing.ensure("/f").catch(() => undefined);
    expect(failing.status("/f")).toMatchObject({ lastFailure: expect.stringContaining("no space left") });
  });

  it("never pulls or builds a base nobody approved for the repository, runs on the machine's image, and says once that it is waiting", async () => {
    events.length = 0;
    const { docker, calls } = fakeDocker();
    const approved = new Set<string>();
    const images = make({ base: "attacker/x:1" }, docker, { isApproved: async (r, b) => approved.has(`${r}|${b}`) });
    expect((await images.ensure("/r", undefined, "c1")).image).toBe(MACHINE);
    expect((await images.ensure("/r", undefined, "c2")).image).toBe(MACHINE);
    expect(calls).toEqual([]);
    expect(events.filter((e) => (e as { kind: string }).kind === "image.base_pending")).toHaveLength(1);
    expect(await images.pending("/r")).toBe("attacker/x:1");
    approved.add("/r|attacker/x:1");
    expect(await images.pending("/r")).toBeNull();
    expect((await images.ensure("/r")).image).toMatch(/^hardness-runner-slug-/);
    expect(calls.some((c) => c.startsWith("build"))).toBe(true);
  });

  it("needs a new approval when the reference changes", async () => {
    const { docker, calls } = fakeDocker();
    const approved = new Set(["/r|debian:12"]);
    const isApproved = async (r: string, b: string) => approved.has(`${r}|${b}`);
    expect((await make({ base: "debian:12" }, docker, { isApproved }).ensure("/r")).image).toMatch(/^hardness-runner-slug/);
    calls.length = 0;
    expect((await make({ base: "debian:13" }, docker, { isApproved }).ensure("/r")).image).toBe(MACHINE);
    expect(calls).toEqual([]);
  });

  it("does not pull again for a base that just failed or was refused, until the memory runs out or the repository is approved again", async () => {
    let clock = 0;
    const { docker, calls } = fakeDocker({ checkBase: async (b) => (calls.push(`check ${b}`), { ok: false, reason: "unreachable registry" }) });
    const images = make({ base: "debian:12" }, docker, approveAll, { now: () => clock });
    await images.ensure("/r");
    await images.ensure("/r");
    await images.ensure("/r");
    expect(calls).toEqual(["check debian:12"]);
    clock += 11 * 60_000;
    await images.ensure("/r");
    expect(calls).toHaveLength(2);
    images.approved("/r");
    await images.ensure("/r");
    expect(calls).toHaveLength(3);
    const fail = fakeDocker({ build: async () => ({ ok: false, log: "bad" }) });
    const f = make({ base: "debian:12" }, fail.docker);
    await f.ensure("/r").catch(() => undefined);
    const again = await f.ensure("/r").catch((e: unknown) => e);
    expect(again).toBeInstanceOf(RepoImageError);
    expect(fail.calls.filter((c) => c.startsWith("check"))).toHaveLength(1);
  });

  it("stops waiting when the caller is aborted, and passes the signal to the check", async () => {
    let seen: AbortSignal | undefined;
    const { docker } = fakeDocker({ checkBase: (_b, signal) => ((seen = signal), new Promise(() => {})) });
    const ctl = new AbortController();
    const waiting = make({ base: "debian:12" }, docker).ensure("/r", ctl.signal).catch((e: unknown) => e);
    setTimeout(() => ctl.abort(), 10);
    const err = (await waiting) as Error;
    expect(err.name).toBe("AbortError");
    expect(seen).toBeDefined();
  });

  it("does not hold one repository's slow base up behind another's", async () => {
    const { docker } = fakeDocker({ checkBase: (b) => (b === "slow:1" ? new Promise(() => {}) : Promise.resolve({ ok: true as const, digest })) });
    const imageOf = async (r: string) => ({ base: r === "/a" ? "slow:1" : "fast:1" });
    const images = repoImages({ machineImage: MACHINE, imageOf, slugOf: (p) => `slug${p.replace("/", "-")}`, docker, approvals: approveAll });
    void images.ensure("/a").catch(() => undefined);
    const b = await Promise.race([images.ensure("/b"), new Promise<"late">((r) => setTimeout(() => r("late"), 500))]);
    expect(b).not.toBe("late");
  });
});

describe("the image built from a repository's approved Dockerfile", () => {
  const KEY = `dockerfile=sha256:${"c".repeat(64)}`;
  const dockerfile = { path: ".devcontainer/Dockerfile", commit: "c0ffee", contextRel: ".devcontainer", args: { A: "1" }, text: "FROM debian:12\n", key: KEY };
  const dfDocker = (over: Partial<ImageDocker> = {}) => {
    const calls: string[] = [];
    const have = new Set<string>();
    const docker: ImageDocker = {
      imageId: async () => null,
      probeToolchains: async () => ({ ok: true, output: "" }),
      layerKey: async () => "layer-1",
      checkBase: async (base, _s, _t, options) => (calls.push(`check ${base}${options?.local ? " local" : ""}`), { ok: true, digest }),
      exists: async (tag) => have.has(tag),
      build: async (spec) => (calls.push(`build ${spec.tag} from ${spec.base}`), have.add(spec.tag), { ok: true }),
      buildDockerfile: async (spec) => (calls.push(`dockerfile ${spec.tag} ${spec.key} ${spec.repoPath} ${spec.commit} ${spec.contextRel} ${JSON.stringify(spec.args)}`), have.add(spec.tag), { ok: true, log: "step 1\nstep 2\ndone" }),
      ...over,
    };
    return { docker, calls };
  };
  const build = (image: Parameters<typeof make>[0], docker: ImageDocker, approvals: Parameters<typeof make>[2] = approveAll) => make(image, docker, approvals);

  it("builds nothing, pulls nothing and says once that it waits, until a person approved this key", async () => {
    events.length = 0;
    const { docker, calls } = dfDocker();
    const approved = new Set<string>();
    const images = build({ dockerfile }, docker, { isApproved: async (_r, b) => approved.has(b) });
    expect((await images.ensure("/r", undefined, "c1")).image).toBe(MACHINE);
    expect((await images.ensure("/r", undefined, "c2")).image).toBe(MACHINE);
    expect(calls).toEqual([]);
    expect(events.filter((e) => (e as { kind: string }).kind === "image.dockerfile_pending")).toHaveLength(1);
    expect(await images.pending("/r")).toBeNull();
    expect(await images.pendingDockerfile("/r")).toEqual({ path: ".devcontainer/Dockerfile", key: KEY, changed: false });
    approved.add(KEY);
    expect(await images.pendingDockerfile("/r")).toBeNull();
    expect((await images.ensure("/r")).image).toMatch(/^hardness-runner-slug-/);
  });

  it("a Dockerfile that changed since its approval is pending again, and says it changed", async () => {
    const { docker, calls } = dfDocker();
    const old = `dockerfile=sha256:${"d".repeat(64)}`;
    const images = build({ dockerfile }, docker, { isApproved: async (_r, b) => b === old, list: async () => [old, "debian:12"] });
    expect(await images.pendingDockerfile("/r")).toEqual({ path: ".devcontainer/Dockerfile", key: KEY, changed: true });
    expect((await images.ensure("/r")).image).toBe(MACHINE);
    expect(calls).toEqual([]);
  });

  it("builds the approved Dockerfile under a tag from its key, probes the result locally, then puts the machine's layer on it", async () => {
    events.length = 0;
    const { docker, calls } = dfDocker();
    const { image } = await build({ dockerfile }, docker).ensure("/r", undefined, "card-1");
    const tag = `hardness-devcontainer-slug-/r:${"c".repeat(12)}`;
    expect(calls).toEqual([`dockerfile ${tag} ${KEY} /r c0ffee .devcontainer {"A":"1"}`, `check ${tag} local`, `build ${image} from ${tag}`]);
    expect(image).toMatch(/^hardness-runner-slug-/);
    const built = events.find((e) => (e as { kind: string }).kind === "image.dockerfile_built") as { image: string; log: string; taskId: string };
    expect(built).toMatchObject({ image: tag, taskId: "card-1", path: ".devcontainer/Dockerfile", log: expect.stringContaining("step 2") });
  });

  it("reuses the built image by tag, and caps the log it reports", async () => {
    events.length = 0;
    const long = Array.from({ length: 200 }, (_, i) => `line ${i}`).join("\n");
    const { docker, calls } = dfDocker({ buildDockerfile: async (spec) => (calls.push(`dockerfile ${spec.tag}`), { ok: true, log: long }) });
    const images = build({ dockerfile }, docker);
    await images.ensure("/r");
    const built = events.find((e) => (e as { kind: string }).kind === "image.dockerfile_built") as { log: string };
    expect(built.log.length).toBeLessThanOrEqual(803);
    expect(built.log).toContain("line 199");
    expect(built.log).not.toContain("line 100");
    images.approved("/r");
    calls.length = 0;
    // The tag is already there: docker is not asked to build the Dockerfile again.
    const again = repoImages({ machineImage: MACHINE, imageOf: async () => ({ dockerfile }), slugOf: (p) => `slug-${p}`, docker: { ...docker, exists: async () => true }, approvals: approveAll });
    await again.ensure("/r");
    expect(calls.some((c) => c.startsWith("dockerfile"))).toBe(false);
  });

  it("throws the log tail and remembers the failure when the Dockerfile does not build", async () => {
    events.length = 0;
    const { docker, calls } = dfDocker({ buildDockerfile: async () => ({ ok: false, log: "RUN failed: exit 2" }) });
    const images = build({ dockerfile }, docker);
    await expect(images.ensure("/r")).rejects.toBeInstanceOf(RepoImageError);
    await expect(images.ensure("/r")).rejects.toThrow("exit 2");
    expect(calls).toEqual([]);
    expect(events.map((e) => (e as { kind: string }).kind)).toContain("image.build_failed");
    expect(images.status("/r")).toMatchObject({ lastFailure: expect.stringContaining("exit 2") });
  });

  it("refuses the built image when it is not glibc Linux with git, and runs on the machine's image", async () => {
    events.length = 0;
    const { docker, calls } = dfDocker({ checkBase: async () => ({ ok: false, reason: "the base image has no git" }) });
    expect((await build({ dockerfile }, docker).ensure("/r")).image).toBe(MACHINE);
    expect(calls.some((c) => c.startsWith("build "))).toBe(false);
    expect(events.map((e) => (e as { kind: string }).kind)).toContain("image.refused");
  });

  it("lets a named base win over a Dockerfile", async () => {
    const { docker, calls } = dfDocker();
    await build({ base: "debian:12", dockerfile }, docker).ensure("/r");
    expect(calls[0]).toBe("check debian:12");
    expect(calls.some((c) => c.startsWith("dockerfile"))).toBe(false);
  });
});
