import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import type { ExecResult } from "@hardness/application/shared";
import { dockerfileFor, dockerImages } from "../image-build.ts";

const ok = (stdout = ""): ExecResult => ({ code: 0, stdout, stderr: "" });
const digest = `sha256:${"a".repeat(64)}`;

describe("the Dockerfile generated for a repository", () => {
  it("is the base, the machine's layer copied from the machine's image, and the entrypoint: nothing from the repository but the base", () => {
    const text = dockerfileFor("python:3.13-slim", "hardness-runner:dev");
    expect(text).toContain("FROM python:3.13-slim\n");
    expect(text).toContain("COPY --from=hardness-runner:dev /opt/luna /opt/luna");
    expect(text).toContain('ENTRYPOINT ["/opt/luna/bin/luna-stage"]');
    expect(text).not.toMatch(/ARG|ADD |--mount|secret/);
  });
});

describe("the host user in a repository's image", () => {
  it("gets a passwd and group entry, so a tool that looks up the current user works on any base", () => {
    const text = dockerfileFor("debian:12", "hardness-runner:dev", "501:20");
    expect(text).toMatch(/^RUN /m);
    expect(text).toContain("luna-host:x:501:20:");
    expect(text).toContain("/etc/passwd");
    expect(text).toContain("/etc/group");
    expect(text).not.toMatch(/ARG|ADD |--mount|secret/);
  });

  it("adds nothing when no host user is given, and refuses an id that is not a number", () => {
    expect(dockerfileFor("debian:12", "hardness-runner:dev")).not.toContain("/etc/passwd");
    expect(() => dockerfileFor("debian:12", "hardness-runner:dev", "501;rm:20")).toThrow(/uid:gid/);
  });

  it("builds with that user, and keys the tag's layer on it so another user's image is built anew", async () => {
    const dockerfiles: string[] = [];
    const run = async (_c: string, a: string[]): Promise<ExecResult> => {
      if (a[0] === "image") return ok("k1\n");
      dockerfiles.push(readFileSync(a[a.indexOf("-f") + 1]!, "utf8"));
      return ok();
    };
    const stageUser = process.env.MACHINE_STAGE_USER;
    process.env.MACHINE_STAGE_USER = "501:20";
    try {
      const images = dockerImages({ exec: run });
      await images.build({ tag: "t:1", base: "debian:12", machineImage: "m", layerKey: "k1", baseDigest: digest });
      expect(dockerfiles[0]).toContain("/etc/passwd");
      expect(await images.layerKey("m")).toBe("k1+501:20");
    } finally {
      if (stageUser === undefined) delete process.env.MACHINE_STAGE_USER;
      else process.env.MACHINE_STAGE_USER = stageUser;
    }
  });
});

describe("docker for a repository's image", () => {
  it("checks a base: pull, platform, a glibc loader; refuses musl and another architecture", async () => {
    const run = async (_c: string, a: string[]): Promise<ExecResult> => {
      if (a[0] === "pull") return ok();
      if (a[0] === "image") return ok(`${digest}|linux|${process.arch === "arm64" ? "arm64" : "amd64"}\n`);
      return ok("/lib/ld-linux-aarch64.so.1\n/usr/bin/git\n");
    };
    expect(await dockerImages({ exec: run }).checkBase("debian:12")).toEqual({ ok: true, digest });
    const musl = async (_c: string, a: string[]): Promise<ExecResult> => (a[0] === "run" ? ok("\n/usr/bin/git\n") : run(_c, a));
    expect(await dockerImages({ exec: musl }).checkBase("alpine:3")).toMatchObject({ ok: false, reason: expect.stringMatching(/glibc/) });
    const wrongArch = async (_c: string, a: string[]): Promise<ExecResult> => (a[0] === "image" ? ok(`${digest}|linux|riscv64\n`) : run(_c, a));
    expect(await dockerImages({ exec: wrongArch }).checkBase("x:1")).toMatchObject({ ok: false, reason: expect.stringMatching(/architecture/) });
  });

  it("asks the probe for the declared toolchains' versions and returns the mismatches as warnings, never a refusal", async () => {
    const scripts: string[] = [];
    const run = async (_c: string, a: string[]): Promise<ExecResult> => {
      if (a[0] === "image") return ok(`${digest}|linux|${process.arch === "arm64" ? "arm64" : "amd64"}\n`);
      if (a[0] === "run") return (scripts.push(a.at(-1)!), ok("/lib/ld-linux-aarch64.so.1\n/usr/bin/git\nluna-tool:node=v22.3.0\nluna-tool-missing:go\n"));
      return ok();
    };
    const got = await dockerImages({ exec: run }).checkBase("debian:12", undefined, { node: "24", go: "1.22", mystery: "1" });
    expect(got).toEqual({ ok: true, digest, toolchainWarnings: ["toolchains node: the image has 22.3.0, the settings want 24", "toolchains go: the image has none, the settings want 1.22"] });
    expect(scripts[0]).toContain("luna-tool:node=");
    expect(scripts[0]).not.toContain("mystery");
    // no toolchains: the probe and its answer are what they were
    expect(await dockerImages({ exec: run }).checkBase("debian:12")).toEqual({ ok: true, digest });
  });

  it("probes the toolchains of an image with the same flags as the base check: no pull, no network, read-only", async () => {
    const seen: string[][] = [];
    const run = async (_c: string, a: string[]): Promise<ExecResult> => (seen.push(a), ok("luna-tool:python=Python 3.11.2\n"));
    const got = await dockerImages({ exec: run }).probeToolchains("hardness-runner:dev", { python: "3.11.15", mystery: "1" });
    expect(got).toEqual({ ok: true, output: "luna-tool:python=Python 3.11.2\n" });
    const args = seen[0]!;
    expect(args.slice(0, 12)).toEqual(["run", "--rm", "--network", "none", "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--pids-limit", "64", "--memory"]);
    expect(args).toContain("hardness-runner:dev");
    expect(args).not.toContain("pull");
    expect(args.at(-1)).toContain("command -v python3");
    expect(args.at(-1)).not.toContain("mystery");
  });

  it("says why a probe did not run: a docker failure or a time out is a reason, never a throw", async () => {
    const failed = async (): Promise<ExecResult> => ({ code: 125, stdout: "", stderr: "no such image" });
    expect(await dockerImages({ exec: failed }).probeToolchains("x:1", { node: "22" })).toEqual({ ok: false, reason: "no such image" });
    const thrown = async (): Promise<ExecResult> => { throw new Error("timed out"); };
    expect(await dockerImages({ exec: thrown }).probeToolchains("x:1", { node: "22" })).toEqual({ ok: false, reason: "timed out" });
  });

  it("reads the id of an image, or says it has none", async () => {
    const run = async (_c: string, a: string[]): Promise<ExecResult> => (a.at(-1) === "x:1" ? ok(`${digest}\n`) : { code: 1, stdout: "", stderr: "no" });
    expect(await dockerImages({ exec: run }).imageId("x:1")).toBe(digest);
    expect(await dockerImages({ exec: run }).imageId("y:1")).toBeNull();
  });

  it("builds with argv only: an empty context, no network, no build argument, no secret, a time limit", async () => {
    const seen: { command: string; args: string[]; timeoutMs?: number; dockerfile: string }[] = [];
    const run = async (command: string, args: string[], o: { timeoutMs?: number } = {}): Promise<ExecResult> => {
      const f = args[args.indexOf("-f") + 1]!;
      seen.push({ command, args, timeoutMs: o.timeoutMs, dockerfile: readFileSync(f, "utf8") });
      return ok();
    };
    const res = await dockerImages({ exec: run }).build({ tag: "hardness-runner-x:1", base: "debian:12", machineImage: "hardness-runner:dev", layerKey: "k1", baseDigest: digest });
    expect(res).toEqual({ ok: true });
    const call = seen[0]!;
    expect(call.command).toBe("docker");
    expect(call.args.slice(0, 2)).toEqual(["build", "--network"]);
    expect(call.args).toContain("none");
    expect(call.args.some((a) => /build-arg|secret|ssh|--add-host|--allow/.test(a))).toBe(false);
    expect(call.args).toContain("hardness-runner-x:1");
    expect(call.timeoutMs).toBeGreaterThan(0);
    expect(call.dockerfile).toContain("FROM debian:12");
  });

  it("returns the build log on failure", async () => {
    const run = async (): Promise<ExecResult> => ({ code: 1, stdout: "out", stderr: "boom" });
    expect(await dockerImages({ exec: run }).build({ tag: "t:1", base: "debian:12", machineImage: "m", layerKey: "k", baseDigest: digest })).toEqual({ ok: false, log: "out\nboom" });
  });
});

describe("a base without git", () => {
  it("is refused with that reason", async () => {
    const run = async (_c: string, a: string[]): Promise<ExecResult> => {
      if (a[0] === "pull") return ok();
      if (a[0] === "image") return ok(`${digest}|linux|${process.arch === "arm64" ? "arm64" : "amd64"}\n`);
      // The probe prints the loader and then `git` when it is found.
      return ok(a.join(" ").includes("command -v git") ? "/lib/ld-linux-x\n" : "");
    };
    expect(await dockerImages({ exec: run }).checkBase("debian:12")).toMatchObject({ ok: false, reason: expect.stringMatching(/git/) });
    const withGit = async (c: string, a: string[]): Promise<ExecResult> => (a[0] === "run" ? ok("/lib/ld-linux-x\n/usr/bin/git\n") : run(c, a));
    expect(await dockerImages({ exec: withGit }).checkBase("debian:12")).toEqual({ ok: true, digest });
  });
});

describe("a repository's approved Dockerfile", () => {
  const spec = { tag: "hardness-devcontainer-x:abc", key: `dockerfile=sha256:${"a".repeat(64)}`, text: "FROM debian:12\nRUN true\n", repoPath: "/repo", commit: "abc123", contextRel: ".devcontainer", args: { B: "2", A: "1" } };

  it("builds from the approved bytes in a temp file, on the default network, with only the key's label and its build args", async () => {
    const seen: Array<{ command: string; args: string[]; file: string }> = [];
    const run = async (command: string, args: string[]): Promise<ExecResult> => {
      seen.push({ command, args, file: args.includes("-f") ? readFileSync(args[args.indexOf("-f") + 1]!, "utf8") : "" });
      return { code: 0, stdout: "built", stderr: "warn" };
    };
    expect(await dockerImages({ exec: run }).buildDockerfile(spec)).toEqual({ ok: true, log: "built\nwarn" });
    const { command, args, file } = seen.find((c) => c.command === "docker")!;
    expect(command).toBe("docker");
    expect(args.slice(0, 4)).toEqual(["build", "--progress", "plain", "--label"]);
    expect(args).toContain(`dev.hardness.dockerfile=${spec.key}`);
    expect(args.filter((_a, i) => args[i - 1] === "--build-arg")).toEqual(["A=1", "B=2"]);
    expect(args.slice(args.indexOf("-t"), args.indexOf("-t") + 2)).toEqual(["-t", spec.tag]);
    expect(args.at(-1)).toMatch(/luna-devcontainer-[^/]+\/context$/);
    expect(file).toBe(spec.text);
    expect(args.some((a) => /--network|--secret|--ssh|--allow|--add-host/.test(a))).toBe(false);
  });

  it("exports the context from the commit with git archive, never from the working tree, and removes the temp folder", async () => {
    const seen: string[][] = [];
    let ctx = "";
    const run = async (command: string, args: string[]): Promise<ExecResult> => {
      seen.push([command, ...args]);
      if (command === "docker") ctx = args.at(-1)!;
      return { code: 0, stdout: "", stderr: "" };
    };
    await dockerImages({ exec: run }).buildDockerfile(spec);
    await dockerImages({ exec: run }).buildDockerfile({ ...spec, contextRel: "." });
    const archives = seen.filter((c) => c.includes("archive"));
    expect(archives.map((c) => c.at(-1))).toEqual(["abc123:.devcontainer", "abc123:"]);
    expect(archives[0]).toEqual(expect.arrayContaining(["git", "-C", "/repo", "archive", "--format=tar", "-o"]));
    const tar = seen.find((c) => c[0] === "tar")!;
    expect(tar).toEqual(["tar", "-xf", expect.stringMatching(/ctx\.tar$/), "-C", expect.stringMatching(/\/context$/)]);
    expect(existsSync(ctx)).toBe(false);
  });

  it("fails with the log, and builds nothing, when the context cannot be exported", async () => {
    const seen: string[] = [];
    const run = async (command: string): Promise<ExecResult> => {
      seen.push(command);
      return command === "git" ? { code: 128, stdout: "", stderr: "fatal: not a tree" } : { code: 0, stdout: "", stderr: "" };
    };
    expect(await dockerImages({ exec: run }).buildDockerfile(spec)).toEqual({ ok: false, log: "fatal: not a tree" });
    expect(seen).not.toContain("docker");
  });

  it("puts the Dockerfile's own .dockerignore beside the temp file, where BuildKit reads it, and none when there is none", async () => {
    const seen: Array<string | null> = [];
    const run = async (_c: string, args: string[]): Promise<ExecResult> => {
      if (!args.includes("-f")) return { code: 0, stdout: "", stderr: "" };
      const beside = `${args[args.indexOf("-f") + 1]!}.dockerignore`;
      seen.push(existsSync(beside) ? readFileSync(beside, "utf8") : null);
      return { code: 0, stdout: "", stderr: "" };
    };
    await dockerImages({ exec: run }).buildDockerfile({ ...spec, ignore: "*\n!requirements-dev.txt\n" });
    await dockerImages({ exec: run }).buildDockerfile(spec);
    expect(seen).toEqual(["*\n!requirements-dev.txt\n", null]);
  });

  it("returns the log on failure", async () => {
    const run = async (): Promise<ExecResult> => ({ code: 1, stdout: "out", stderr: "RUN failed" });
    expect(await dockerImages({ exec: run }).buildDockerfile(spec)).toEqual({ ok: false, log: "out\nRUN failed" });
  });

  it("probes a built image locally: no pull, and a missing image is refused", async () => {
    const cmds: string[][] = [];
    const run = async (_c: string, a: string[]): Promise<ExecResult> => {
      cmds.push(a);
      if (a[0] === "image") return ok(`${digest}|linux|${process.arch === "arm64" ? "arm64" : "amd64"}\n`);
      return ok("/lib/ld-linux-x\n/usr/bin/git\n");
    };
    expect(await dockerImages({ exec: run }).checkBase("hardness-devcontainer-x:abc", undefined, {}, { local: true })).toEqual({ ok: true, digest });
    expect(cmds.some((a) => a[0] === "pull")).toBe(false);
    const gone = async (): Promise<ExecResult> => ({ code: 1, stdout: "", stderr: "no such image" });
    expect(await dockerImages({ exec: gone }).checkBase("hardness-devcontainer-x:abc", undefined, {}, { local: true })).toMatchObject({ ok: false });
  });
});
