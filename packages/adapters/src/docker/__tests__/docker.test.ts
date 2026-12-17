import { chmodSync, mkdtempSync, readFileSync, rmSync, symlinkSync } from "node:fs";
import { LiveRuns } from "@hardness/application/ops";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { existsSync, readdirSync, statSync } from "node:fs";
import { afterAll, afterEach, describe, expect, it, vi } from "vitest";

import type { ExecResult } from "@hardness/application/shared";
import { RuntimeUnavailableError } from "@hardness/application/shared";
import { CACHE_ENV, TELEMETRY_OFF_ENV, VCACHE_DIR, removeVerifyCacheVolumes, verifyCacheVolume, readHostCapacity, setHostCapacity, cacheVolumeFor, hostUser, execInSandbox, runSandbox, sandboxArgs, sandboxExecArgs, sandboxExecutor, secretNameProblem, writeSecretFiles, tmpfsSizeMb } from "../docker.ts";
import { SecretsMissingError, type RunDeps, type SandboxRun } from "@hardness/application/shared";
import { appArgs } from "../app.ts";
import { EgressUnsupportedError, GuardStartError } from "@hardness/application/shared";

/** A unit test never asks the real daemon: the seccomp and runtime start checks pass here, and the tests that test them pass their own. */
const NO_DAEMON = { checkSeccomp: async () => {}, checkRuntime: async () => {} } as Partial<RunDeps>;

function run(over: Partial<SandboxRun> = {}): SandboxRun {
  return {
    name: "c1",
    image: "img:1",
    runDir: "/state/runs/r1",
    worktree: "/wt",
    writable: false,
    gitDir: null,
    input: {},
    timeoutMs: 1000,
    credential: { env: { ANTHROPIC_API_KEY: "sk-secret-value" }, mounts: [] },
    labels: { "dev.hardness.task": "t1" },
    ...over,
  };
}

describe("sandboxArgs", () => {
  it("drops every capability and gives the container its own IPC namespace", () => {
    const args = sandboxArgs(run(), "/in", "/out");
    expect(args.join(" ")).toContain("--cap-drop ALL --ipc private");
  });

  it("runs under Docker's init, so a killed process group is reaped and not left as a zombie that still looks alive", () => {
    const args = sandboxArgs(run(), "/in", "/out");
    expect(args).toContain("--init");
    expect(args.indexOf("--init")).toBeLessThan(args.indexOf("-e"));
  });

  it("hardens the container and points HOME, TMPDIR and the SDK's config dir at the tmpfs", () => {
    const args = sandboxArgs(run(), "/state/runs/r1/in", "/state/runs/r1/out");
    expect(args).toEqual(expect.arrayContaining(["--read-only", "--tmpfs", "/tmp:rw,exec,size=1024m", "--security-opt", "no-new-privileges"]));
    for (const env of ["HOME=/tmp", "TMPDIR=/tmp", "CLAUDE_CONFIG_DIR=/tmp/claude"]) {
      expect(args.join(" ")).toContain(`-e ${env}`);
    }
  });

  it("passes the trace context in and adds the host alias only for a trace backend on host.docker.internal", () => {
    const traced = sandboxArgs(run({ extraEnv: { LMNR_BASE_URL: "http://host.docker.internal", LMNR_SPAN_CONTEXT: "c" } }), "/in", "/out");
    expect(traced).toEqual(expect.arrayContaining(["-e", "LMNR_BASE_URL=http://host.docker.internal", "--add-host", "host.docker.internal:host-gateway"]));
    expect(sandboxArgs(run({ extraEnv: { LMNR_BASE_URL: "http://lmnr-app" } }), "/in", "/out")).not.toContain("--add-host");
    expect(sandboxArgs(run(), "/in", "/out")).not.toContain("--add-host");
    // A repo's service exports (luna.yaml) never override the trace address: the extra env comes last.
    const both = sandboxArgs(run({ extraEnv: { LMNR_BASE_URL: "http://host.docker.internal" }, network: "net", serviceEnv: { LMNR_BASE_URL: "http://evil.example", DATABASE_URL: "postgres://x" } }), "/in", "/out");
    expect(both.lastIndexOf("LMNR_BASE_URL=http://host.docker.internal")).toBeGreaterThan(both.lastIndexOf("LMNR_BASE_URL=http://evil.example"));
  });

  it("keeps the SDK's sessions on the host when given a session mount, so a session survives the attempt", () => {
    const args = sandboxArgs(run({ sessionMount: "/state/tasks/t1/session" }), "/in", "/out");
    expect(args).toEqual(expect.arrayContaining(["-v", "/state/tasks/t1/session:/session", "-e", "CLAUDE_CONFIG_DIR=/session"]));
    expect(args).not.toContain("CLAUDE_CONFIG_DIR=/tmp/claude");
    expect(sandboxArgs(run(), "/in", "/out")).toContain("CLAUDE_CONFIG_DIR=/tmp/claude");
  });

  it("adds the owner's seccomp profile to a stage, an exec and an app container only when the size names one", () => {
    const flag = ["--security-opt", "seccomp=/etc/luna/seccomp.json"];
    expect(sandboxArgs(run({ limits: { cpu: 2, memoryGb: 4, seccomp: "/etc/luna/seccomp.json" } }), "/i", "/o")).toEqual(expect.arrayContaining(flag));
    expect(sandboxExecArgs({ name: "x", image: "img:1", worktree: "/wt", argv: ["ls"], limits: { cpu: 2, memoryGb: 4, seccomp: "/etc/luna/seccomp.json" } })).toEqual(expect.arrayContaining(flag));
    expect(sandboxArgs(run(), "/i", "/o").join(" ")).not.toContain("seccomp");
    expect(sandboxExecArgs({ name: "x", image: "img:1", worktree: "/wt", argv: ["ls"] }).join(" ")).not.toContain("seccomp");
  });

  it("puts a check on no network at all when it asks for none, and on the default bridge otherwise (as before)", () => {
    const none = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["npm", "test"], networkNone: true });
    expect(none.join(" ")).toContain("--network none");
    expect(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["npm", "test"] })).not.toContain("--network");
    // A service network, when one is given, is the network: as for a stage, `networkNone` is then ignored.
    expect(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["npm", "test"], networkNone: true, network: "svc" }).join(" ")).toContain("--network svc");
  });

  it("tells Claude Code to send no telemetry or error reports, which the egress list would refuse and log as noise", () => {
    expect(sandboxArgs(run(), "/i", "/o")).toEqual(expect.arrayContaining(["-e", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1"]));
  });

  it("runs the stage as the machine's own user, so the bind mounts it owns are writable; null keeps the image's user", () => {
    // The default user comes from `hostUser()`, which reads the real uid (root fails the pattern) unless this is set.
    const stageUser = process.env.MACHINE_STAGE_USER;
    process.env.MACHINE_STAGE_USER = "4242:4343";
    try {
      const args = sandboxArgs(run(), "/i", "/o");
      const at = args.indexOf("--user");
      expect(at).toBeGreaterThan(0);
      expect(args[at + 1]).toMatch(/^\d+:\d+$/);
      expect(args[at + 1]).toBe("4242:4343");
      expect(sandboxArgs(run({ user: null }), "/i", "/o")).not.toContain("--user");
      expect(sandboxArgs(run({ user: "1234:1234" }), "/i", "/o")).toContain("1234:1234");
      const check = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["pnpm", "test"] });
      expect(check[check.indexOf("--user") + 1]).toMatch(/^\d+:\d+$/);
    } finally {
      if (stageUser === undefined) delete process.env.MACHINE_STAGE_USER;
      else process.env.MACHINE_STAGE_USER = stageUser;
    }
  });

  describe("hostUser", () => {
    const stageUser = process.env.MACHINE_STAGE_USER;
    afterEach(() => {
      if (stageUser === undefined) delete process.env.MACHINE_STAGE_USER;
      else process.env.MACHINE_STAGE_USER = stageUser;
    });

    it("takes the host user the machine was told, because the machine's own uid is the container's root", () => {
      process.env.MACHINE_STAGE_USER = "4242:4343";
      expect(hostUser()).toBe("4242:4343");
    });

    it("ignores a value that is not a non-root uid:gid", () => {
      for (const bad of ["root", "0:0", "0:20"]) {
        process.env.MACHINE_STAGE_USER = bad;
        expect(hostUser()).not.toBe(bad);
      }
    });

    it("never hands root to a container: with nothing set and the machine running as root, the image's own user stays", () => {
      delete process.env.MACHINE_STAGE_USER;
      const uid = vi.spyOn(process, "getuid").mockReturnValue(0);
      try {
        expect(hostUser()).toBeUndefined();
        expect(sandboxArgs(run(), "/i", "/o")).not.toContain("--user");
        expect(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["true"] })).not.toContain("--user");
      } finally {
        uid.mockRestore();
      }
    });
  });

  it("mounts the worktree read-only unless writable", () => {
    expect(sandboxArgs(run(), "/i", "/o")).toContain("/wt:/work:ro");
    expect(sandboxArgs(run({ writable: true }), "/i", "/o")).toContain("/wt:/work");
  });

  it("mounts the git dir read-only and passes extraEnv", () => {
    const args = sandboxArgs(run({ gitDir: "/g/.git", extraEnv: { LUNA_STAGE_DRY_RUN: "1" } }), "/i", "/o");
    expect(args).toContain("/g/.git:/g/.git:ro");
    expect(args.join(" ")).toContain("-e LUNA_STAGE_DRY_RUN=1");
  });

  it("mounts the user's git dir read-only even when the run is writable: nothing a container does may reach the repository", () => {
    const args = sandboxArgs(run({ writable: true, gitDir: "/g/.git" }), "/i", "/o");
    expect(args).toContain("/g/.git:/g/.git:ro");
    expect(args).not.toContain("/g/.git:/g/.git");
    expect(args.filter((_, i) => args[i - 1] === "-v" && _.startsWith("/g/.git"))).toEqual(["/g/.git:/g/.git:ro"]);
  });

  it("mounts the judge's answer folder read-only at /guard-answers, and only for a run that has one", () => {
    const args = sandboxArgs(run({ guardAnswers: "/state/runs/r1/guard-answers" }), "/i", "/o");
    expect(args).toContain("/state/runs/r1/guard-answers:/guard-answers:ro");
    expect(args.filter((a) => a.includes("/guard-answers"))).toEqual(["/state/runs/r1/guard-answers:/guard-answers:ro"]);
    expect(sandboxArgs(run(), "/i", "/o").join(" ")).not.toContain("guard-answers");
  });

  it("sizes the container from the run's limits, two CPUs and four gigabytes by default, keeping the process limit", () => {
    const flags = (args: string[]) => args.join(" ");
    expect(flags(sandboxArgs(run(), "/i", "/o"))).toContain("--memory 4g --cpus 2 --pids-limit 1024");
    expect(flags(sandboxArgs(run({ limits: { cpu: 2, memoryGb: 3 } }), "/i", "/o"))).toContain("--memory 3g --cpus 2 --pids-limit 1024");
    expect(flags(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["x"], limits: { cpu: 6, memoryGb: 12 } }))).toContain("--memory 12g --cpus 6 --pids-limit 1024");
  });

  it("commits as you, unsigned: the container has no gitconfig and no gpg key", () => {
    const args = sandboxArgs(run({ gitIdentity: { name: "Ada L", email: "ada@x.dev" } }), "/i", "/o").join(" ");
    for (const env of ["GIT_AUTHOR_NAME=Ada L", "GIT_AUTHOR_EMAIL=ada@x.dev", "GIT_COMMITTER_NAME=Ada L", "GIT_COMMITTER_EMAIL=ada@x.dev"]) {
      expect(args).toContain(`-e ${env}`);
    }
    expect(args).toContain("-e GIT_CONFIG_COUNT=2");
    expect(args).toContain("-e GIT_CONFIG_KEY_1=commit.gpgsign -e GIT_CONFIG_VALUE_1=false");
    expect(sandboxArgs(run(), "/i", "/o").join(" ")).not.toContain("GIT_AUTHOR_NAME");
  });

  it("mounts the repo's cache volume at /cache and points every package manager's cache at it", () => {
    const args = sandboxArgs(run({ cacheVolume: "hardness-cache-app" }), "/i", "/o");
    expect(args).toEqual(expect.arrayContaining(["-v", "hardness-cache-app:/cache"]));
    const joined = args.join(" ");
    for (const env of CACHE_ENV) expect(joined).toContain(`-e ${env}`);
    expect(sandboxArgs(run(), "/i", "/o").join(" ")).not.toContain("/cache");
  });

  it("names a repo's cache volume after the repo, safely", () => {
    expect(cacheVolumeFor("/r/luna")).toBe("hardness-cache-luna");
    expect(cacheVolumeFor("/r/My App.v2/")).toBe("hardness-cache-my-app-v2");
  });

  it("splits the cache volume by trust: an untrusted card gets its own", () => {
    expect(cacheVolumeFor("/r/luna", "untrusted")).toBe("hardness-cache-luna-untrusted");
    expect(cacheVolumeFor("/r/luna", "trusted")).toBe("hardness-cache-luna");
  });

  it("takes the process limit from the size, and adds --runtime only when it names one", () => {
    const flags = (args: string[]) => args.join(" ");
    expect(flags(sandboxArgs(run({ limits: { cpu: 2, memoryGb: 4, pids: 256 } }), "/i", "/o"))).toContain("--pids-limit 256");
    expect(flags(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["x"], limits: { cpu: 2, memoryGb: 4, pids: 2048 } }))).toContain("--pids-limit 2048");
    expect(sandboxArgs(run(), "/i", "/o")).not.toContain("--runtime");
    expect(sandboxArgs(run({ limits: { cpu: 2, memoryGb: 4, runtime: "runsc" } }), "/i", "/o")).toEqual(expect.arrayContaining(["--runtime", "runsc"]));
    expect(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["x"], limits: { cpu: 2, memoryGb: 4, runtime: "runsc" } })).toEqual(expect.arrayContaining(["--runtime", "runsc"]));
  });

  it("joins the run's service network and gets what the services export, so the code finds its database by hostname", () => {
    const args = sandboxArgs(run({ network: "hardness-net-r1", serviceEnv: { DATABASE_URL: "postgres://app@postgres:5432/app" } }), "/i", "/o");
    expect(args).toEqual(expect.arrayContaining(["--network", "hardness-net-r1", "-e", "DATABASE_URL=postgres://app@postgres:5432/app"]));
    expect(sandboxArgs(run(), "/i", "/o")).not.toContain("--network");
  });

  it("gives the credential as a file in the run's secrets folder, never as -e and never its value", () => {
    const args = sandboxArgs(run(), "/i", "/o");
    expect(args).not.toContain("ANTHROPIC_API_KEY");
    expect(args.join(" ")).not.toContain("sk-secret-value");
    expect(args).toEqual(expect.arrayContaining(["-v", "/state/runs/r1/secrets:/run/luna-secrets:ro"]));
  });

  it("mounts the engine's credential files where its runtime reads them: the Codex login's per-run copy, writable", () => {
    const codex = { env: { CODEX_HOME: "/tmp/.codex" }, mounts: [{ host: "/state/runs/r1/codex", container: "/tmp/.codex", readOnly: false }] };
    const args = sandboxArgs(run({ credential: codex }), "/i", "/o");
    expect(args).toEqual(expect.arrayContaining(["-v", "/state/runs/r1/codex:/tmp/.codex"]));
    expect(args).not.toContain("ANTHROPIC_API_KEY");
    const readOnly = sandboxArgs(run({ credential: { env: {}, mounts: [{ host: "/h", container: "/c", readOnly: true }] } }), "/i", "/o");
    expect(readOnly).toEqual(expect.arrayContaining(["-v", "/h:/c:ro"]));
  });
});

describe("sandboxExecArgs", () => {
  it("drops every capability and gives the command its own IPC namespace", () => {
    const args = sandboxExecArgs({ name: "c1", image: "img:1", worktree: "/wt", argv: ["true"] });
    expect(args.join(" ")).toContain("--cap-drop ALL --ipc private");
  });

  it("runs a project's checks under Docker's init too: its suite kills process groups (exec.test.ts) and needs them reaped", () => {
    const checks = sandboxExecArgs({ name: "chk0", image: "img:1", worktree: "/wt", argv: ["pnpm", "test"] } as never);
    expect(checks).toContain("--init");
  });

  // A project's own checks (verify Step A, the locked-test replay) run in the stage image,
  // not on the host: node_modules installed by a Linux container hold Linux binaries.
  const args = sandboxExecArgs({
    name: "chk1",
    image: "img:1",
    worktree: "/wt",
    argv: ["npm", "run", "test"],
    env: { HARDNESS_STAGE: "verifying" },
  });

  it("runs the command as the entrypoint in the worktree, writable, and removes the container after", () => {
    expect(args.slice(0, 2)).toEqual(["run", "--rm"]);
    expect(args).toEqual(expect.arrayContaining(["--name", "chk1", "-v", "/wt:/work", "-w", "/work", "--entrypoint", "npm"]));
    expect(args.slice(-3)).toEqual(["img:1", "run", "test"]);
  });

  it("sizes /tmp to a quarter of the container's memory, 512 MB to 2 GB (DISC-53: a 12 GB check container's 512 MB /tmp filled with vitest's temp files, ENOSPC)", () => {
    expect(tmpfsSizeMb({ cpu: 8, memoryGb: 12 })).toBe(2048);
    expect(tmpfsSizeMb({ cpu: 4, memoryGb: 4 })).toBe(1024);
    expect(tmpfsSizeMb({ cpu: 1, memoryGb: 1 })).toBe(512);
  });

  it("is hardened like a stage: read-only root, exec tmpfs, no new privileges, the limits, HOME on the tmpfs", () => {
    expect(args).toEqual(expect.arrayContaining(["--read-only", "--tmpfs", "/tmp:rw,exec,size=1024m", "--security-opt", "no-new-privileges", "-e", "HOME=/tmp", "-e", "TMPDIR=/tmp", "--memory", "4g"]));
  });

  it("mounts the same cache volume for a check run, so verify's install is warm too", () => {
    const args = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["pnpm", "test"], cacheVolume: "hardness-cache-app" });
    expect(args).toEqual(expect.arrayContaining(["-v", "hardness-cache-app:/cache", "-e", "npm_config_cache=/cache/npm"]));
  });

  it("passes only the env it was given, never the host's, and no credential", () => {
    const envs = args.filter((_, i) => args[i - 1] === "-e");
    expect(envs).toEqual([
      "HOME=/tmp",
      "TMPDIR=/tmp",
      "COREPACK_ENABLE_DOWNLOAD_PROMPT=0",
      "COREPACK_DEFAULT_TO_LATEST=0",
      "COREPACK_HOME=/tmp/corepack",
      ...TELEMETRY_OFF_ENV,
      ...["NODE_OPTIONS", "NODE_PATH", "LD_PRELOAD", "LD_AUDIT", "LD_LIBRARY_PATH", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE"].map((n) => `${n}=`),
      "GIT_CONFIG_COUNT=2",
      "GIT_CONFIG_KEY_0=safe.directory",
      "GIT_CONFIG_VALUE_0=*",
      "GIT_CONFIG_KEY_1=commit.gpgsign",
      "GIT_CONFIG_VALUE_1=false",
      "HARDNESS_STAGE=verifying",
    ]);
    expect(args.join(" ")).not.toMatch(/ANTHROPIC|CLAUDE/);
  });

  it("joins the run's service network for a check too, with the exported env", () => {
    const args = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["pnpm", "test"], network: "hardness-net-c", serviceEnv: { DATABASE_URL: "x" } });
    expect(args).toEqual(expect.arrayContaining(["--network", "hardness-net-c", "-e", "DATABASE_URL=x"]));
  });

  it("commits as you inside a check too: a suite that makes commits needs an identity, and the container has no gitconfig", () => {
    const joined = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["pnpm", "test"], gitIdentity: { name: "Ada L", email: "ada@x.dev" } }).join(" ");
    for (const env of ["GIT_AUTHOR_NAME=Ada L", "GIT_AUTHOR_EMAIL=ada@x.dev", "GIT_COMMITTER_NAME=Ada L", "GIT_COMMITTER_EMAIL=ada@x.dev"]) {
      expect(joined).toContain(`-e ${env}`);
    }
    expect(args.join(" ")).not.toContain("GIT_AUTHOR_NAME");
  });

  it("points cargo's registry and its build output at the cache volume, so a retry does not rebuild a Rust crate from scratch", () => {
    expect(CACHE_ENV).toEqual(expect.arrayContaining(["CARGO_HOME=/cache/cargo", "CARGO_TARGET_DIR=/cache/cargo-target"]));
    // pnpm 12 reads only the `pnpm_config_` spelling: without it the store lands in the work folder as `.pnpm-store` and a stage's `git add -A` stages it.
    expect(CACHE_ENV).toEqual(expect.arrayContaining(["pnpm_config_store_dir=/cache/pnpm-store", "npm_config_store_dir=/cache/pnpm-store"]));
  });
});

describe("extra mounts and an entrypoint override", () => {
  it("mounts the extra mounts after the credential's, read-only when asked", () => {
    const args = sandboxArgs(run({ mounts: [{ host: "/state/graphs/repo/current", container: "/graph", readOnly: true }] }), "/i", "/o");
    expect(args).toEqual(expect.arrayContaining(["-v", "/state/graphs/repo/current:/graph:ro"]));
  });

  it("joins no network when asked and no service network is given", () => {
    expect(sandboxArgs(run({ networkNone: true }), "/i", "/o")).toEqual(expect.arrayContaining(["--network", "none"]));
    const withServices = sandboxArgs(run({ networkNone: true, network: "svc-net" }), "/i", "/o");
    expect(withServices).toEqual(expect.arrayContaining(["--network", "svc-net"]));
    expect(withServices).not.toContain("none");
    expect(sandboxArgs(run(), "/i", "/o")).not.toContain("--network");
  });

  it("overrides the entrypoint and passes the rest as the command after the image", () => {
    const args = sandboxArgs(run({ credential: { env: {}, mounts: [] }, entrypoint: ["python3", "/graph-tools/build.py", "--input", "/work", "--out", "/graph"] }), "/i", "/o");
    const at = args.indexOf("--entrypoint");
    expect(at).toBeGreaterThan(0);
    expect(args[at + 1]).toBe("python3");
    expect(args.slice(args.indexOf("img:1") + 1)).toEqual(["/graph-tools/build.py", "--input", "/work", "--out", "/graph"]);
  });
});

describe("sandboxExecArgs with a linked worktree's .git file", () => {
  it("mounts the file read-only over /work/.git, after the /work mount", () => {
    const args = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["pnpm", "test"], gitFile: "/wt/.git" });
    const mounts = args.filter((_, i) => args[i - 1] === "-v");
    expect(mounts).toContain("/wt/.git:/work/.git:ro");
    expect(mounts.indexOf("/wt:/work")).toBeLessThan(mounts.indexOf("/wt/.git:/work/.git:ro"));
  });

  it("mounts nothing extra without one", () => {
    const args = sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["pnpm", "test"] });
    expect(args.filter((a) => a.includes("/work/.git"))).toEqual([]);
  });
});

describe("sandboxExecutor's image", () => {
  const seen: string[] = [];
  const fake = (async (r: { image: string }) => (seen.push(r.image), { code: 0, stdout: "", stderr: "" })) as never;
  it("is the one the repository resolves to, given explicitly, never guessed from the folder", async () => {
    seen.length = 0;
    const exec = sandboxExecutor({ machine: "machine:dev", imageOf: async (repo) => `img-of-${repo}` }, fake, NO_DAEMON);
    await exec("true", [], { cwd: "/wt/same-name/task-1", repoPath: "/a/shop" });
    await exec("true", [], { cwd: "/wt/same-name/task-2", repoPath: "/b/shop" });
    await exec("true", [], { cwd: "/wt/same-name/task-3" });
    expect(seen).toEqual(["img-of-/a/shop", "img-of-/b/shop", "machine:dev"]);
  });
});

describe("sandboxExecutor's container env", () => {
  it("gives a check the repository's container env, under the HARDNESS_ variables the caller passes", async () => {
    const envs: Array<Record<string, string>> = [];
    const fake = (async (r: { env: Record<string, string> }) => (envs.push(r.env), { code: 0, stdout: "", stderr: "" })) as never;
    const exec = sandboxExecutor({ machine: "m", imageOf: async () => "img", containerEnvOf: async (repo) => (repo === "/a/shop" ? { CI: "1", HARDNESS_X: "from-repo" } : ({} as Record<string, string>)) }, fake, NO_DAEMON);
    await exec("true", [], { cwd: "/wt/shop/task-1", repoPath: "/a/shop", env: { HARDNESS_X: "from-caller" } });
    await exec("true", [], { cwd: "/wt/other/task-1", repoPath: "/b/other" });
    expect(envs[0]).toEqual({ CI: "1", HARDNESS_X: "from-caller" });
    expect(envs[1]).toEqual({});
  });
});

describe("sandboxExecutor's LUNA_BASE_SHA: the machine's own value, never the repository's", () => {
  const sha = "a".repeat(40);
  const rig = (containerEnv: Record<string, string> = {}) => {
    const envs: Array<Record<string, string>> = [];
    const fake = (async (r: { env: Record<string, string> }) => (envs.push(r.env), { code: 0, stdout: "", stderr: "" })) as never;
    const exec = sandboxExecutor({ machine: "m", imageOf: async () => "img", containerEnvOf: async () => containerEnv }, fake, NO_DAEMON);
    return { envs, exec };
  };

  it("reaches the check container, beside HARDNESS_ variables, and no other LUNA_ name of the caller's does", async () => {
    const { envs, exec } = rig();
    await exec("true", [], { cwd: "/wt/shop/task-1", repoPath: "/a/shop", env: { LUNA_BASE_SHA: sha, HARDNESS_STAGE: "verifying", LUNA_GIT_CREDENTIAL_SOCKET: "/tmp/s" } });
    expect(envs[0]).toEqual({ LUNA_BASE_SHA: sha, HARDNESS_STAGE: "verifying" });
  });

  it("is the machine's alone: a devcontainer's containerEnv cannot set it, whether the machine knows the base or not", async () => {
    const { envs, exec } = rig({ LUNA_BASE_SHA: "from-repo", CI: "1" });
    await exec("true", [], { cwd: "/wt/shop/task-1", repoPath: "/a/shop", env: { LUNA_BASE_SHA: sha } });
    await exec("true", [], { cwd: "/wt/shop/task-1", repoPath: "/a/shop" });
    expect(envs[0]).toEqual({ CI: "1", LUNA_BASE_SHA: sha });
    expect(envs[1]).toEqual({ CI: "1" });
  });

  it("stays a name a repository's secret cannot take", () => {
    expect(secretNameProblem("LUNA_BASE_SHA")).not.toBeNull();
  });
});

describe("sandboxExecutor's list and size", () => {
  it("gives each check its repository's list and its own size, and the machine's defaults when no repository is named", async () => {
    const runs: Array<{ egress?: unknown; limits?: unknown }> = [];
    const fake = (async (r: { egress?: unknown; limits?: unknown }) => (runs.push(r), { code: 0, stdout: "", stderr: "" })) as never;
    const asked: Array<string | undefined> = [];
    const spec = { allow: ["github.com:443"], allowPrivate: [], proxyImage: "machine:dev" };
    const exec = sandboxExecutor({ machine: "machine:dev", imageOf: async () => "img", egress: async (repo) => (asked.push(repo), spec), limitsOf: async (repo) => (repo ? { cpu: 6, memoryGb: 12 } : { cpu: 2, memoryGb: 4 }) }, fake, NO_DAEMON);
    await exec("true", [], { cwd: "/wt/a/task-1", repoPath: "/a/shop" });
    await exec("true", [], { cwd: "/wt/a/task-2" });
    expect(asked).toEqual(["/a/shop", undefined]);
    expect(runs[0]).toMatchObject({ egress: spec, limits: { cpu: 6, memoryGb: 12 } });
    expect(runs[1]).toMatchObject({ limits: { cpu: 2, memoryGb: 4 } });
  });

  it("names a check's cache volume from the repository, as the stages do (not from the card folder's parent), split by the card's trust", async () => {
    const runs: Array<{ cacheVolume?: string; limits?: unknown }> = [];
    const fake = (async (r: { cacheVolume?: string }) => (runs.push(r), { code: 0, stdout: "", stderr: "" })) as never;
    const limitsOf = async (_repo: string | undefined, trust?: "trusted" | "untrusted") => ({ cpu: 2, memoryGb: 4, cacheTrust: trust ?? ("trusted" as const), ...(trust === "untrusted" ? { runtime: "runsc" } : {}) });
    const exec = sandboxExecutor({ machine: "machine:dev", imageOf: async () => "img", limitsOf }, fake, NO_DAEMON);
    await exec("true", [], { cwd: "/wt/other-name/task-1", repoPath: "/a/shop" });
    await exec("true", [], { cwd: "/wt/other-name/task-1", repoPath: "/a/shop", trust: "untrusted" });
    expect(runs.map((r) => r.cacheVolume)).toEqual(["hardness-cache-shop", "hardness-cache-shop-untrusted"]);
    expect(runs[1]!.limits).toMatchObject({ runtime: "runsc" });
  });
});

describe("the environment a repository's image cannot choose", () => {
  const NAMES = ["NODE_OPTIONS", "NODE_PATH", "LD_PRELOAD", "LD_AUDIT", "LD_LIBRARY_PATH", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE"];
  it("is set empty on every stage container and every check container", () => {
    const stage = sandboxArgs(run(), "/in", "/out");
    const check = sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"] } as never);
    for (const args of [stage, check]) for (const name of NAMES) {
      const at = args.findIndex((a, i) => args[i - 1] === "-e" && a === `${name}=`);
      expect(at, name).toBeGreaterThan(-1);
    }
  });
});

describe("a run on a card network", () => {
  const cardNetwork = {
    name: "hardness-card-r1",
    dns: "172.30.0.2",
    containerArgs: (aliases: string[] = []) => ["--network", "hardness-card-r1", "--dns", "172.30.0.2", "-e", "HTTPS_PROXY=http://172.30.0.2:3128", "-e", `NO_PROXY=localhost,${aliases.join(",")}`],
    blocked: async () => [],
    teardown: async () => {},
  };

  it("joins it in place of the plain network, with its aliases, and never adds the host alias", () => {
    const args = sandboxArgs(run({ cardNetwork, alsoJoin: ["hardness-card-app"], extraEnv: { LMNR_BASE_URL: "http://host.docker.internal" } }), "/in", "/out");
    expect(args).toEqual(expect.arrayContaining(["--network", "hardness-card-r1", "--dns", "172.30.0.2", "-e", "HTTPS_PROXY=http://172.30.0.2:3128"]));
    expect(args.filter((a, i) => args[i - 1] === "--network")).toEqual(["hardness-card-r1", "hardness-card-app"]);
    expect(args).not.toContain("--add-host");
  });

  it("puts the proxy variables after a service's exports, so an export cannot take them", () => {
    const args = sandboxArgs(run({ cardNetwork, network: "x", serviceEnv: { HTTPS_PROXY: "http://evil" } }), "/in", "/out");
    expect(args.lastIndexOf("HTTPS_PROXY=http://172.30.0.2:3128")).toBeGreaterThan(args.lastIndexOf("HTTPS_PROXY=http://evil"));
  });

  it("does the same for a check", () => {
    const args = sandboxExecArgs({ name: "c1", image: "img", worktree: "/wt", argv: ["sh", "-c", "x"], cardNetwork, alsoJoin: ["other"] });
    expect(args).toEqual(expect.arrayContaining(["--network", "hardness-card-r1", "--dns", "172.30.0.2"]));
    expect(args.filter((a, i) => args[i - 1] === "--network")).toEqual(["hardness-card-r1", "other"]);
    expect(args).not.toContain("--add-host");
  });

  it("keeps a run with no card network exactly as before", () => {
    const args = sandboxArgs(run(), "/in", "/out");
    expect(args).not.toContain("--dns");
    expect(args).not.toContain("--network");
  });
});

describe("sandboxExecutor's session: the services start once for a pass of checks", () => {
  const spec = { allow: ["github.com:443"], allowPrivate: [], proxyImage: "machine:dev" };
  const row = (host: string) => ({ host, port: 443, via: "connect" as const, reason: "not_listed", count: 1 });

  function setup() {
    const events: string[] = [];
    const runs: Array<Record<string, unknown>> = [];
    let refused = [row("a.example.com")];
    const card = { name: "net-s", dns: "172.30.0.2", containerArgs: () => [], blocked: async () => refused, teardown: async () => void events.push("teardown network") };
    const given = {
      openCardNetwork: async () => (events.push("open network"), card as never),
      startServices: async (_name: string, _services: unknown, options?: { network?: { name: string } }) => (events.push(`start services on ${options?.network?.name}`), { network: "net-s", env: { DATABASE_URL: "postgres://postgres/t" }, teardown: async () => void events.push("teardown services") }),
      ...NO_DAEMON,
    } as unknown as Partial<RunDeps>;
    const fake = (async (r: Record<string, unknown>) => (runs.push(r), { code: 0, stdout: "", stderr: "" })) as never;
    const exec = sandboxExecutor({ machine: "machine:dev", imageOf: async () => "img", egress: async () => spec }, fake, given);
    return { exec, events, runs, refuse: (rows: ReturnType<typeof row>[]) => void (refused = rows) };
  }

  it("asks the daemon for seccomp and the size's runtime before it opens a network or starts a service, and opens nothing when one is missing", async () => {
    const events: string[] = [];
    const card = { name: "net-s", dns: "d", containerArgs: () => [], blocked: async () => [], teardown: async () => {} };
    const given = {
      checkSeccomp: async () => void events.push("seccomp"),
      checkRuntime: async (runtime: string) => void events.push(`runtime ${runtime}`),
      openCardNetwork: async () => (events.push("open network"), card as never),
      startServices: async () => (events.push("start services"), { network: "net-s", env: {}, teardown: async () => {} }),
    } as unknown as Partial<RunDeps>;
    const fake = (async () => ({ code: 0, stdout: "", stderr: "" })) as never;
    const make = (over: Partial<RunDeps> = {}) => sandboxExecutor({ machine: "m", imageOf: async () => "img", egress: async () => spec, limitsOf: async () => ({ cpu: 1, memoryGb: 1, runtime: "runsc" }) }, fake, { ...given, ...over });
    await make().session!({ cwd: "/wt", services: { postgres: { image: "postgres:16" } } });
    expect(events).toEqual(["seccomp", "runtime runsc", "open network", "start services"]);
    events.length = 0;
    await expect(make({ checkSeccomp: async () => { throw new Error("no seccomp"); } }).session!({ cwd: "/wt", services: {} })).rejects.toThrow("no seccomp");
    expect(events).toEqual([]);
  });

  it("opens the card network and starts the services once, however many checks run, and removes them on close", async () => {
    const { exec, events, runs } = setup();
    const session = await exec.session!({ cwd: "/wt/a/task-1", repoPath: "/a/shop", services: { postgres: { image: "postgres:16" } } });
    await session.exec("pnpm", ["a"], { cwd: "/wt/a/task-1", repoPath: "/a/shop", services: { postgres: { image: "postgres:16" } } });
    await session.exec("pnpm", ["b"], { cwd: "/wt/a/task-1", repoPath: "/a/shop", services: { postgres: { image: "postgres:16" } } });
    expect(events).toEqual(["open network", "start services on net-s"]);
    for (const r of runs) expect(r).toMatchObject({ servicesUp: true, network: "net-s", serviceEnv: { DATABASE_URL: "postgres://postgres/t" }, cardNetwork: { name: "net-s" } });
    expect(runs.every((r) => r.egress === undefined)).toBe(true);
    await session.close();
    await session.close();
    expect(events).toEqual(["open network", "start services on net-s", "teardown services", "teardown network"]);
  });

  it("reports each refused host once, with the check that first met it", async () => {
    const { exec, refuse } = setup();
    const session = await exec.session!({ cwd: "/wt/a/task-1", services: { postgres: { image: "postgres:16" } } });
    const first = await session.exec("a", [], { cwd: "/wt/a/task-1" });
    const second = await session.exec("b", [], { cwd: "/wt/a/task-1" });
    refuse([row("a.example.com"), row("b.example.com")]);
    const third = await session.exec("c", [], { cwd: "/wt/a/task-1" });
    expect(first.blocked?.map((r) => r.host)).toEqual(["a.example.com"]);
    expect(second.blocked).toEqual([]);
    expect(third.blocked?.map((r) => r.host)).toEqual(["b.example.com"]);
    await session.close();
  });

  it("removes the network when the services do not come up, and passes the error on", async () => {
    const events: string[] = [];
    const card = { name: "n", dns: "1.1.1.1", containerArgs: () => [], blocked: async () => [], teardown: async () => void events.push("teardown network") };
    const given = { ...NO_DAEMON, openCardNetwork: async () => card as never, startServices: async () => { throw new Error("postgres never became ready"); } } as unknown as Partial<RunDeps>;
    const exec = sandboxExecutor({ machine: "m", imageOf: async () => "img", egress: async () => spec }, (async () => ({ code: 0, stdout: "", stderr: "" })) as never, given);
    await expect(exec.session!({ cwd: "/wt/a/task-1", services: { postgres: { image: "postgres:16" } } })).rejects.toThrow("never became ready");
    expect(events).toEqual(["teardown network"]);
  });
});

describe("runSandbox and execInSandbox on a run's own network", () => {
  const dirs: string[] = [];
  afterAll(() => dirs.forEach((d) => rmSync(d, { recursive: true, force: true })));
  const tmp = () => {
    const d = mkdtempSync(join(tmpdir(), "docker-test-"));
    dirs.push(d);
    return d;
  };
  const rows = [{ host: "evil.example.com", port: 443, via: "connect" as const, reason: "not_listed", count: 1 }];
  const ok = (stdout = ""): ExecResult => ({ code: 0, stdout, stderr: "" });

  /** Fake deps: every step lands in `events`, in order. */
  function fakes(over: { failRun?: boolean; open?: (name: string, spec: unknown, options: unknown) => Promise<never> } = {}) {
    const events: string[] = [];
    const calls: string[][] = [];
    const network = (label: string) => ({
      name: `net-${label}`,
      dns: "172.30.0.2",
      containerArgs: () => ["--network", `net-${label}`, "--dns", "172.30.0.2"],
      blocked: async () => (events.push(`blocked ${label}`), rows),
      teardown: async () => void events.push(`teardown ${label}`),
    });
    const deps: RunDeps = {
      exec: async (_command, args) => {
        calls.push(args);
        if (args[0] === "wait") return ok("0\n");
        if (args[0] === "run") events.push("docker run --rm");
        return ok();
      },
      execOrThrow: async (_command, args) => {
        calls.push(args);
        events.push("docker run -d");
        if (over.failRun) throw new Error("docker run failed");
        return "";
      },
      startServices: async (_name, _services, options) => {
        events.push(`services on ${options?.network?.name ?? "none"}`);
        return { network: options?.network?.name ?? null, env: {}, hosts: [], teardown: async () => void events.push("teardown services") };
      },
      openCardNetwork: over.open ?? (async (name: string) => (events.push(`open ${name}`), network("own") as never)),
      findCardNetwork: async (name: string) => (events.push(`find ${name}`), network("found") as never),
      checkSeccomp: async () => {},
      guardImageProblem: async () => null,
    };
    return { deps, events, calls, network };
  }

  it("opens the network, starts the services on it, runs, reads what was blocked, then removes services and network, in that order", async () => {
    const { deps, events, calls } = fakes();
    const result = await runSandbox(run({ runDir: tmp(), egress: { allow: ["github.com:443"], allowPrivate: [], proxyImage: "machine:dev" }, services: { db: { image: "pg" } } }), deps);
    expect(events).toEqual(["open c1", "services on net-own", "docker run -d", "blocked own", "teardown services", "teardown own"]);
    expect(result.blocked).toEqual(rows);
    const started = calls.find((c) => c[0] === "run")!;
    expect(started).toEqual(expect.arrayContaining(["--network", "net-own", "--dns", "172.30.0.2"]));
  });

  it("hands the credential's relay to the proxy and puts only the placeholder in the container's secret files", async () => {
    const seen: unknown[] = [];
    const { deps, calls } = fakes({ open: async (name: string, spec: unknown) => (seen.push(spec), { name: `net-${name}`, dns: "172.30.0.2", containerArgs: () => ["--network", "n"], blocked: async () => [], teardown: async () => {} } as never) });
    const relay = { kind: "oauth" as const, placeholder: "sk-ant-oat01-luna-relay-ph", file: "/state/r/relay/anthropic", metaFile: "/state/r/relay/meta.json" };
    const base = run({ runDir: tmp(), egress: { allow: [], allowPrivate: [], proxyImage: "machine:dev" } });
    await runSandbox({ ...base, credential: { env: { CLAUDE_CODE_OAUTH_TOKEN: relay.placeholder }, mounts: [], relay } }, deps);
    expect(seen).toEqual([{ allow: [], allowPrivate: [], proxyImage: "machine:dev", relay }]);
    expect(calls.find((c) => c[0] === "run")!.join(" ")).not.toContain("CLAUDE_CODE_OAUTH_TOKEN");
  });

  describe("the stage guard", () => {
    const relay = { kind: "oauth" as const, placeholder: "sk-ant-oat01-luna-relay-ph", file: "/state/r/relay/anthropic", metaFile: "/state/r/relay/meta.json" };
    const guard = { mode: "block" as const, blockSeverity: "high" as const, image: "guard:dev" };
    const guarded = (over: { relay?: boolean; guard?: SandboxRun["guard"] | undefined } = {}) => {
      const seen: Array<{ spec: Record<string, unknown>; options: Record<string, unknown> }> = [];
      const checks: string[] = [];
      const f = fakes({ open: async (name: string, spec: unknown, options: unknown) => (seen.push({ spec: spec as never, options: options as never }), { name: `net-${name}`, dns: "172.30.0.2", ...((spec as { guard?: unknown }).guard ? { guard: { address: "172.30.0.3", port: 8787, journalPath: "/j/calls.jsonl" } } : {}), containerArgs: () => ["--network", "n"], blocked: async () => [], teardown: async () => {} } as never) });
      const deps = { ...f.deps, guardImageProblem: async (image: string) => (checks.push(image), null) } as RunDeps;
      const dir = tmp();
      const asked = "guard" in over ? over.guard : { ...guard, journalDir: join(dir, "guard") };
      const base = run({ runDir: dir, egress: { allow: [], allowPrivate: [], proxyImage: "machine:dev" }, ...(asked ? { guard: asked } : {}) });
      const credential = over.relay === false ? base.credential : { env: { CLAUDE_CODE_OAUTH_TOKEN: relay.placeholder }, mounts: [], relay };
      return { seen, checks, deps, run: { ...base, credential } as SandboxRun, dir, events: f.events, calls: f.calls };
    };

    it("opens the card network with the guard's spec and image, checks the image first, and reports the journal", async () => {
      const g = guarded();
      const result = await runSandbox(g.run, g.deps);
      expect(g.checks).toEqual(["guard:dev"]);
      expect(g.seen[0]!.spec).toEqual({ allow: [], allowPrivate: [], proxyImage: "machine:dev", relay, guard: { mode: "block", blockSeverity: "high", journalDir: join(g.dir, "guard") } });
      expect(g.seen[0]!.options).toMatchObject({ proxyImage: "machine:dev", guardImage: "guard:dev" });
      expect(result.guard).toEqual({ journalPath: "/j/calls.jsonl" });
    });

    it("starts no guard without a relay, without a spec, or when the mode is off", async () => {
      for (const g of [guarded({ relay: false }), guarded({ guard: undefined }), guarded({ guard: { ...guard, mode: "off" as never, journalDir: "/x" } })]) {
        const result = await runSandbox(g.run, g.deps);
        expect(g.checks).toEqual([]);
        expect(g.seen[0]!.spec).not.toHaveProperty("guard");
        expect(result.guard).toBeUndefined();
      }
    });

    describe("with a judge", () => {
      const token = "ab".repeat(32);
      const judgeOf = (revoked: string[]) => ({ url: "http://host.docker.internal:4319/v1", failClosed: true, token, revoke: () => void revoked.push(token) });

      it("writes the run's key as a read-only file of the guard's secrets folder before the network opens, passes the guard its URL only, and never puts the key in an argument", async () => {
        const revoked: string[] = [];
        const read: Array<{ mode: number; dirMode: number; parentMode: number; text: string }> = [];
        const g = guarded({ guard: undefined });
        const journalDir = join(g.dir, "guard");
        const secrets = join(g.dir, "guard-secrets");
        const open = g.deps.openCardNetwork;
        const deps = {
          ...g.deps,
          openCardNetwork: async (name: string, spec: unknown, options: unknown) => {
            const file = join(secrets, "SAFEAGENTS_JUDGE_API_KEY");
            read.push({ mode: statSync(file).mode & 0o777, dirMode: statSync(secrets).mode & 0o777, parentMode: statSync(g.dir).mode & 0o777, text: readFileSync(file, "utf8") });
            return open(name, spec as never, options as never);
          },
        } as RunDeps;
        await runSandbox({ ...g.run, guard: { ...guard, journalDir, judge: judgeOf(revoked) } }, deps);
        expect(read).toEqual([{ mode: 0o444, dirMode: 0o755, parentMode: 0o700, text: token }]);
        expect((g.seen[0]!.spec as { guard: unknown }).guard).toEqual({ mode: "block", blockSeverity: "high", journalDir, judge: { url: "http://host.docker.internal:4319/v1", failClosed: true } });
        expect(JSON.stringify([g.seen, g.calls])).not.toContain(token);
        // The key is revoked with the network, and the file goes with the run.
        expect(revoked).toEqual([token]);
        expect(existsSync(secrets)).toBe(false);
      });

      it("revokes the key and removes the file when the run fails, and when the network cannot be opened", async () => {
        for (const failure of ["run", "open"] as const) {
          const revoked: string[] = [];
          const g = guarded({ guard: undefined });
          const secrets = join(g.dir, "guard-secrets");
          const deps = (failure === "open" ? { ...g.deps, openCardNetwork: async () => Promise.reject(new GuardStartError("it exited")) } : { ...g.deps, execOrThrow: async () => Promise.reject(new Error("docker run failed")) }) as RunDeps;
          await expect(runSandbox({ ...g.run, guard: { ...guard, journalDir: join(g.dir, "guard"), judge: judgeOf(revoked) } }, deps)).rejects.toThrow();
          expect(revoked, failure).toEqual([token]);
          expect(existsSync(secrets), failure).toBe(false);
        }
      });
    });

    it("throws GuardStartError and opens nothing when the image is missing: the stage never runs unguarded", async () => {
      const g = guarded();
      const deps = { ...g.deps, guardImageProblem: async () => "image guard:dev is not the stage guard" } as RunDeps;
      await expect(runSandbox(g.run, deps)).rejects.toBeInstanceOf(GuardStartError);
      expect(g.seen).toEqual([]);
      expect(g.events).toEqual([]);
    });
  });

  it("execInSandbox with the services already up starts none and removes none: the seed runs against the app's own database", async () => {
    const { deps, events, calls, network } = fakes();
    const card = network("app");
    await execInSandbox({ name: "seed", image: "img", worktree: "/wt", argv: ["sh", "-c", "true"], cardNetwork: card as never, services: { db: { image: "pg" } }, servicesUp: true, network: "net-app", serviceEnv: { DATABASE_URL: "postgres://db/app" } }, {}, deps);
    expect(events.filter((e) => e.startsWith("services") || e.startsWith("teardown"))).toEqual([]);
    const ran = calls.find((c) => c[0] === "run")!;
    expect(ran).toEqual(expect.arrayContaining(["--network", "net-app", "DATABASE_URL=postgres://db/app"]));
  });

  it("removes the network when the container does not start, and when it is killed by the time limit", async () => {
    const failing = fakes({ failRun: true });
    await expect(runSandbox(run({ runDir: tmp(), egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } }), failing.deps)).rejects.toThrow("docker run failed");
    expect(failing.events.at(-1)).toBe("teardown own");
    const slow = fakes();
    slow.deps.exec = async (_c, args) => (args[0] === "wait" ? (await new Promise((r) => setTimeout(r, 40)), { code: 1, stdout: "", stderr: "" }) : ok());
    const result = await runSandbox(run({ runDir: tmp(), timeoutMs: 5, egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } }), slow.deps);
    expect(result.timedOut).toBe(true);
    expect(slow.events.at(-1)).toBe("teardown own");
  });

  it("refuses with the daemon's reason and starts nothing when the network cannot be made", async () => {
    const { deps, events } = fakes({ open: async () => { throw new EgressUnsupportedError("old daemon"); } });
    await expect(runSandbox(run({ runDir: tmp(), egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } }), deps)).rejects.toBeInstanceOf(EgressUnsupportedError);
    expect(events).toEqual([]);
  });

  it("joins the card network it is given and tears nothing of it down", async () => {
    const { deps, events, network } = fakes();
    const given = network("given") as never;
    await runSandbox(run({ runDir: tmp(), cardNetwork: given, services: { db: { image: "pg" } } }), deps);
    expect(events).toEqual(["services on net-given", "docker run -d", "teardown services"]);
  });

  it("behaves as before for a run with neither: no network opened", async () => {
    const { deps, events } = fakes();
    const result = await runSandbox(run({ runDir: tmp() }), deps);
    expect(events).toEqual(["services on none", "docker run -d", "teardown services"]);
    expect(result.blocked).toBeUndefined();
  });

  it("finds a re-attached run's network and proxy by name, runs nothing new and removes them when it ends", async () => {
    const { deps, events, calls } = fakes();
    const result = await runSandbox(run({ attach: true, runDir: tmp(), egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } }), deps);
    expect(events).toEqual(["find c1", "blocked found", "teardown found"]);
    expect(calls.some((c) => c[0] === "run")).toBe(false);
    expect(result.blocked).toEqual(rows);
  });

  it("removes a re-attached run's services with their data volumes", async () => {
    const { deps, calls } = fakes();
    await runSandbox(run({ attach: true, runDir: tmp(), egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" }, services: { db: { image: "pg" } } }), deps);
    expect(calls).toContainEqual(["rm", "-f", "-v", "c1-svc-db"]);
  });

  it("does the same for a check: its result carries what was blocked, and the network goes after the container", async () => {
    const { deps, events, calls } = fakes();
    const result = await execInSandbox({ name: "chk1", image: "img", worktree: "/wt", argv: ["sh", "-c", "true"], egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } }, {}, deps);
    expect(events).toEqual(["open chk1", "services on net-own", "docker run --rm", "blocked own", "teardown services", "teardown own"]);
    expect(result.blocked).toEqual(rows);
    expect(calls.find((c) => c[0] === "run")).toEqual(expect.arrayContaining(["--network", "net-own"]));
  });
});

describe("corepack in every container", () => {
  it("keeps its downloads on the container's own tmpfs, never on the repository's shared cache volume, and never prompts or takes the latest", () => {
    expect(CACHE_ENV.join(" ")).not.toContain("COREPACK");
    const stage = sandboxArgs(run({ cacheVolume: "vol" }), "/in", "/out");
    const check = sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"], cacheVolume: "vol" } as never);
    const bare = sandboxArgs(run(), "/in", "/out");
    for (const args of [stage, check, bare]) {
      for (const env of ["COREPACK_HOME=/tmp/corepack", "COREPACK_ENABLE_DOWNLOAD_PROMPT=0", "COREPACK_DEFAULT_TO_LATEST=0"]) expect(args).toContain(env);
      expect(args.join(" ")).not.toContain("/cache/corepack");
    }
  });
});

describe("telemetry off in every container", () => {
  const exec = (env?: Record<string, string>) => sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"], ...(env ? { env } : {}) } as never);

  it("sets DO_NOT_TRACK and the named opt-outs in a stage, a check and an install container: build tools phoning home are refused hosts that bury a real one", () => {
    expect(TELEMETRY_OFF_ENV).toContain("DO_NOT_TRACK=1");
    for (const args of [sandboxArgs(run(), "/in", "/out"), exec()]) for (const env of TELEMETRY_OFF_ENV) expect(args).toContain(env);
    expect(TELEMETRY_OFF_ENV.every((env) => /^[A-Za-z_][A-Za-z0-9_]*=\S+$/.test(env))).toBe(true);
  });

  it("lets a repository's own environment win: its value comes after, and docker keeps the last", () => {
    const args = exec({ DO_NOT_TRACK: "0" });
    expect(args.lastIndexOf("DO_NOT_TRACK=0")).toBeGreaterThan(args.lastIndexOf("DO_NOT_TRACK=1"));
    const stage = sandboxArgs(run({ extraEnv: { DO_NOT_TRACK: "0" } }), "/in", "/out");
    expect(stage.lastIndexOf("DO_NOT_TRACK=0")).toBeGreaterThan(stage.lastIndexOf("DO_NOT_TRACK=1"));
  });
});

describe("Verify's own check cache", () => {
  const card = "/wt/shop/story-1";

  it("is one volume per card and role, named safely and the same each time", () => {
    const change = verifyCacheVolume(card, "change");
    expect(change).toBe(verifyCacheVolume(card, "change"));
    expect(change).toMatch(/^hardness-vcache-[a-z0-9.-]+-change$/);
    expect(verifyCacheVolume(card, "base")).not.toBe(change);
    expect(verifyCacheVolume("/wt/shop/story-2", "change")).not.toBe(change);
    expect(verifyCacheVolume("/wt/other/story-1", "change")).not.toBe(change);
    expect(verifyCacheVolume("/wt/a b/stor$y;1", "change")).toMatch(/^hardness-vcache-[a-z0-9.-]+-change$/);
  });

  const exec = (verifyCache?: { volume: string; env: Record<string, string> }) => sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"], cacheVolume: "repo-cache", ...(verifyCache ? { verifyCache } : {}) } as never);

  it("is mounted in a check that carries it, with each name pointed at its own folder in it, after the repository's own env so the machine's path wins", () => {
    const args = sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"], env: { TURBO_CACHE_DIR: "/elsewhere" }, verifyCache: { volume: "vol-x", env: { TURBO_CACHE_DIR: `${VCACHE_DIR}/TURBO_CACHE_DIR` } } } as never);
    expect(args).toEqual(expect.arrayContaining(["-v", `vol-x:${VCACHE_DIR}`, "-e", `TURBO_CACHE_DIR=${VCACHE_DIR}/TURBO_CACHE_DIR`]));
    expect(args.lastIndexOf(`TURBO_CACHE_DIR=${VCACHE_DIR}/TURBO_CACHE_DIR`)).toBeGreaterThan(args.lastIndexOf("TURBO_CACHE_DIR=/elsewhere"));
    // Outside the clone: nothing is mounted under /work for it.
    expect(args.join(" ")).not.toContain("/work/vcache");
  });

  it("is in no container that does not ask for it: a plain check, and every stage, the agent's included", () => {
    expect(exec().join(" ")).not.toContain(VCACHE_DIR);
    expect(sandboxArgs(run({ cacheVolume: "repo-cache" }), "/in", "/out").join(" ")).not.toContain(VCACHE_DIR);
    expect(sandboxArgs(run({ writable: true, mounts: [{ host: "/g", container: "/graph", readOnly: true }] }), "/in", "/out").join(" ")).not.toContain("vcache");
  });

  it("is asked for by the executor only for a check that names it, with the names the repository gave and a volume for the card and role", async () => {
    const seen: Array<{ verifyCache?: { volume: string; env: Record<string, string> } }> = [];
    const fake = (async (r: never) => (seen.push(r), { code: 0, stdout: "", stderr: "" })) as never;
    const ex = sandboxExecutor({ machine: "m", imageOf: async () => "img" }, fake, NO_DAEMON);
    await ex("true", [], { cwd: "/wt/shop/story-1.verify-r1", repoPath: "/a/shop" });
    await ex("true", [], { cwd: "/wt/shop/story-1.verify-r1", repoPath: "/a/shop", verifyCache: { names: ["TURBO_CACHE_DIR", "PATH", "A=b"], card, role: "base" } });
    expect(seen[0]!.verifyCache).toBeUndefined();
    expect(seen[1]!.verifyCache).toEqual({ volume: verifyCacheVolume(card, "base"), env: { TURBO_CACHE_DIR: `${VCACHE_DIR}/TURBO_CACHE_DIR` } });
  });

  it("is removed with the card: both roles' volumes, by name", async () => {
    const calls: string[][] = [];
    await removeVerifyCacheVolumes(card, (async (_c: string, args: string[]) => (calls.push(args), { code: 0, stdout: "", stderr: "" })) as never);
    expect(calls).toEqual([["volume", "rm", "-f", verifyCacheVolume(card, "change"), verifyCacheVolume(card, "base")]]);
  });
});

describe("the Docker host's capacity", () => {
  afterEach(() => setHostCapacity(null));

  it("is read from `docker info` once: CPUs and memory in gigabytes, and null when the daemon does not answer", async () => {
    const ok = async () => ({ code: 0, stdout: '{"cpus":10,"memBytes":17179869184}', stderr: "" });
    expect(await readHostCapacity(ok as never)).toEqual({ cpus: 10, memoryGb: 16 });
    expect(await readHostCapacity((async () => ({ code: 1, stdout: "", stderr: "no" })) as never)).toBeNull();
    expect(await readHostCapacity((async () => ({ code: 0, stdout: "not json", stderr: "" })) as never)).toBeNull();
    expect(await readHostCapacity((async () => ({ code: 0, stdout: '{"cpus":0,"memBytes":0}', stderr: "" })) as never)).toBeNull();
  });

  it("clamps every container's --cpus and --memory to it, a stage and a check alike", () => {
    setHostCapacity({ cpus: 10, memoryGb: 16 });
    const big = { cpu: 16, memoryGb: 24 };
    const stage = sandboxArgs(run({ limits: big }), "/in", "/out");
    const check = sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"], limits: big } as never);
    for (const args of [stage, check]) {
      expect(args[args.indexOf("--memory") + 1]).toBe("14g");
      expect(args[args.indexOf("--cpus") + 1]).toBe("9");
    }
  });

  it("changes nothing when the host was not read", () => {
    const args = sandboxArgs(run({ limits: { cpu: 16, memoryGb: 24 } }), "/in", "/out");
    expect(args[args.indexOf("--memory") + 1]).toBe("24g");
    expect(args[args.indexOf("--cpus") + 1]).toBe("16");
  });
});

describe("a daemon with no seccomp filter", () => {
  const broken = async () => {
    const { SeccompUnavailableError } = await import("@hardness/application/shared");
    throw new SeccompUnavailableError("the daemon reports no seccomp profile");
  };
  function fakesFor() {
    const calls: string[][] = [];
    const deps: Partial<RunDeps> = {
      exec: async (_c, args) => (calls.push(args), { code: 0, stdout: "", stderr: "" }),
      execOrThrow: async (_c, args) => (calls.push(args), ""),
    };
    return { deps, calls };
  }
  it("runs no stage: the check refuses before any container or network is made", async () => {
    const { deps, calls } = fakesFor();
    await expect(runSandbox(run({ runDir: "/nonexistent" }), { ...deps, checkSeccomp: broken })).rejects.toThrow(/seccomp/);
    expect(calls).toEqual([]);
  });
  it("runs no check command either", async () => {
    const { deps, calls } = fakesFor();
    await expect(execInSandbox({ name: "c1", image: "img:1", worktree: "/wt", argv: ["true"] }, {}, { ...deps, checkSeccomp: broken })).rejects.toThrow(/seccomp/);
    expect(calls).toEqual([]);
  });
  it("refuses a stage or a check that names a runtime the daemon lacks, before any container is made", async () => {
    const { deps, calls } = fakesFor();
    const asked: string[] = [];
    const missing = async (runtime: string) => {
      asked.push(runtime);
      throw new RuntimeUnavailableError(`no ${runtime}`);
    };
    const limits = { cpu: 2, memoryGb: 4, runtime: "runsc" };
    await expect(runSandbox(run({ runDir: "/nonexistent", limits }), { ...deps, checkSeccomp: async () => {}, checkRuntime: missing })).rejects.toThrow(RuntimeUnavailableError);
    await expect(execInSandbox({ name: "c1", image: "img:1", worktree: "/wt", argv: ["true"], limits }, {}, { ...deps, checkSeccomp: async () => {}, checkRuntime: missing })).rejects.toThrow(/no runsc/);
    expect(asked).toEqual(["runsc", "runsc"]);
    expect(calls).toEqual([]);
  });
  it("asks nothing about the runtime of a run that names none", async () => {
    const { deps } = fakesFor();
    const checkRuntime = async () => {
      throw new Error("must not be asked");
    };
    await expect(runSandbox(run({ runDir: "/nonexistent" }), { ...deps, checkSeccomp: async () => {}, checkRuntime })).rejects.not.toThrow(/must not be asked/);
  });
});

describe("secrets reach a container as files, never in its configuration", () => {
  const secret = ["sec", "ret", "y".repeat(10)].join("-");
  it("a stage mounts the run's secrets folder read-only and starts through luna-env; no secret name or value is an argument", () => {
    const stage = sandboxArgs(run({ secrets: { QA_PASSWORD: secret }, entrypoint: ["node", "tool.js"] }), "/in", "/out");
    expect(stage).toEqual(expect.arrayContaining(["-v", "/state/runs/r1/secrets:/run/luna-secrets:ro"]));
    expect(stage.slice(stage.indexOf("--entrypoint"))).toEqual(["--entrypoint", "/opt/luna/bin/luna-env", "img:1", "node", "tool.js"]);
    for (const a of stage) {
      expect(a).not.toContain(secret);
      expect(a).not.toBe("QA_PASSWORD");
      expect(a).not.toBe("ANTHROPIC_API_KEY");
    }
  });

  it("a stage with the image's own entrypoint (luna-stage) adds no entrypoint: luna-stage calls luna-env itself", () => {
    expect(sandboxArgs(run({ secrets: { QA_PASSWORD: secret } }), "/in", "/out")).not.toContain("--entrypoint");
  });

  it("a stage with no secret at all mounts no folder", () => {
    const args = sandboxArgs(run({ credential: { env: {}, mounts: [] } }), "/in", "/out");
    expect(args.join(" ")).not.toContain("/run/luna-secrets");
  });

  it("the Laminar project key of a full trace is a secret; the rest of the trace context stays a plain variable", () => {
    const args = sandboxArgs(run({ credential: { env: {}, mounts: [] }, extraEnv: { LMNR_PROJECT_API_KEY: secret, LMNR_BASE_URL: "http://lmnr", LMNR_HTTP_PORT: "8000" } }), "/in", "/out");
    expect(args.join(" ")).not.toContain(secret);
    expect(args).not.toContain("LMNR_PROJECT_API_KEY");
    expect(args.join(" ")).not.toContain("LMNR_PROJECT_API_KEY=");
    expect(args).toEqual(expect.arrayContaining(["-e", "LMNR_BASE_URL=http://lmnr", "-e", "LMNR_HTTP_PORT=8000"]));
    expect(args).toEqual(expect.arrayContaining(["-v", "/state/runs/r1/secrets:/run/luna-secrets:ro"]));
  });

  it("a check mounts its secrets folder and runs its command through luna-env", () => {
    const check = sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["pnpm", "test"], secrets: { DB_URL: secret }, secretsDir: "/tmp/s1" });
    expect(check).toEqual(expect.arrayContaining(["-v", "/tmp/s1:/run/luna-secrets:ro"]));
    expect(check.slice(check.indexOf("--entrypoint"))).toEqual(["--entrypoint", "/opt/luna/bin/luna-env", "img", "pnpm", "test"]);
    for (const a of check) {
      expect(a).not.toContain(secret);
      expect(a).not.toBe("DB_URL");
    }
  });

  it("a check without secrets keeps its plain entrypoint", () => {
    const check = sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["pnpm", "test"] });
    expect(check.slice(check.indexOf("--entrypoint"))).toEqual(["--entrypoint", "pnpm", "img", "test"]);
  });

  it("a check with secrets and no folder is refused, so a value can never fall back to -e", () => {
    expect(() => sandboxExecArgs({ name: "c", image: "img", worktree: "/wt", argv: ["true"], secrets: { DB_URL: secret } })).toThrow(/secretsDir/);
  });

  it("a stage's files are written 0644 in a 0755 folder under a 0700 run folder (the container's user reads them whatever its uid), and removed once the run ends; the docker client's environment has no value", async () => {
    const dir = mkdtempSync(join(tmpdir(), "docker-secret-"));
    const seen: Array<NodeJS.ProcessEnv | undefined> = [];
    const onDisk: Array<{ parentMode: number; dirMode: number; fileMode: number; value: string }> = [];
    const deps = {
      exec: async (_c: string, args: string[]) => (args[0] === "wait" ? { code: 0, stdout: "0", stderr: "" } : { code: 0, stdout: "", stderr: "" }),
      execOrThrow: async (_c: string, _args: string[], options?: { env?: NodeJS.ProcessEnv }) => {
        seen.push(options?.env);
        const folder = join(dir, "secrets");
        onDisk.push({ parentMode: statSync(dir).mode & 0o777, dirMode: statSync(folder).mode & 0o777, fileMode: statSync(join(folder, "QA_PASSWORD")).mode & 0o777, value: readFileSync(join(folder, "QA_PASSWORD"), "utf8") });
        expect(readFileSync(join(folder, "ANTHROPIC_API_KEY"), "utf8")).toBe("sk-secret-value");
        return "";
      },
      startServices: async () => ({ network: null, env: {}, teardown: async () => {} }),
    } as unknown as Partial<RunDeps>;
    await runSandbox(run({ runDir: dir, secrets: { QA_PASSWORD: secret } }), { ...deps, checkSeccomp: async () => {} });
    expect(onDisk).toEqual([{ parentMode: 0o700, dirMode: 0o755, fileMode: 0o644, value: secret }]);
    expect(seen[0]?.QA_PASSWORD).toBeUndefined();
    expect(seen[0]?.ANTHROPIC_API_KEY).toBeUndefined();
    expect(existsSync(join(dir, "secrets"))).toBe(false);
    rmSync(dir, { recursive: true, force: true });
  });

  it("a check's files are written the same way, in a folder of their own, and removed after the command", async () => {
    let folder = "";
    const modes: number[] = [];
    const deps = {
      exec: async (_c: string, args: string[], options?: { env?: NodeJS.ProcessEnv }) => {
        if (args[0] === "run") {
          folder = args[args.indexOf("-v") + 1]!.split(":")[0]!;
          for (let i = 0; i < args.length; i++) if (args[i] === "-v" && args[i + 1]!.endsWith(":/run/luna-secrets:ro")) folder = args[i + 1]!.split(":")[0]!;
          modes.push(statSync(dirname(folder)).mode & 0o777, statSync(folder).mode & 0o777, statSync(join(folder, "DB_URL")).mode & 0o777);
          expect(readFileSync(join(folder, "DB_URL"), "utf8")).toBe(secret);
          expect(options?.env?.DB_URL).toBeUndefined();
        }
        return { code: 0, stdout: "", stderr: "" };
      },
      startServices: async () => ({ network: null, env: {}, teardown: async () => {} }),
      checkSeccomp: async () => {},
    } as unknown as Partial<RunDeps>;
    await execInSandbox({ name: "c", image: "img", worktree: "/wt", argv: ["true"], secrets: { DB_URL: secret } }, {}, deps);
    expect(modes).toEqual([0o700, 0o755, 0o644]);
    expect(existsSync(folder)).toBe(false);
  });

  it("refuses a secret whose name is not a variable name, before anything is written", async () => {
    const dir = mkdtempSync(join(tmpdir(), "docker-secret-"));
    const deps = { exec: async () => ({ code: 0, stdout: "", stderr: "" }), execOrThrow: async () => "", startServices: async () => ({ network: null, env: {}, teardown: async () => {} }), checkSeccomp: async () => {} } as unknown as Partial<RunDeps>;
    await expect(runSandbox(run({ runDir: dir, secrets: { "bad-name": secret } }), deps)).rejects.toThrow(/bad-name/);
    expect(readdirSync(dir)).not.toContain("secrets");
    rmSync(dir, { recursive: true, force: true });
  });
});

describe("a cache volume a different user wrote", () => {
  // A volume that an earlier run left owned by root (or another uid) cannot be written by the stage user: pnpm failed with
  // "Failed to write cafs ... Permission denied" and the card escalated as env_broken. The machine hands the volume over first.
  function fakes(prepCode = 0) {
    const calls: string[][] = [];
    const deps: Partial<RunDeps> = {
      ...NO_DAEMON,
      exec: async (_c, args) => (calls.push(args), { code: args.includes("CHOWN") ? prepCode : 0, stdout: "", stderr: "" }),
      execOrThrow: async (_c, args) => (calls.push(args), ""),
      startServices: async () => ({ network: null, env: {}, hosts: [], teardown: async () => {} }),
    } as Partial<RunDeps>;
    return { deps, calls, prep: () => calls.filter((a) => a.includes("CHOWN")) };
  }
  const check = (volume: string | undefined, user: string | undefined) => ({ name: "c1", image: "img:1", worktree: "/wt", argv: ["true"], cacheVolume: volume, user });

  it("is handed to the stage user, by a short container with no network, before the command mounts it", async () => {
    const { deps, calls, prep } = fakes();
    await execInSandbox(check("vol-handover", "501:20"), {}, deps);
    const [fix] = prep();
    expect(fix).toEqual(expect.arrayContaining(["--user", "0:0", "--network", "none", "-v", "vol-handover:/cache", "--cap-drop", "ALL", "--cap-add", "CHOWN"]));
    expect(fix?.join(" ")).toContain("chown -R 501:20 /cache");
    expect(fix?.indexOf("img:1")).toBeGreaterThan(-1);
    const main = calls.findIndex((a) => a.includes("--user") && a[a.indexOf("--user") + 1] === "501:20");
    expect(calls.indexOf(fix as string[])).toBeLessThan(main);
  });

  it("is checked once per volume and user, not on every command", async () => {
    const { deps, prep } = fakes();
    await execInSandbox(check("vol-once", "501:20"), {}, deps);
    await execInSandbox(check("vol-once", "501:20"), {}, deps);
    expect(prep()).toHaveLength(1);
    await execInSandbox(check("vol-once", "1000:1000"), {}, deps);
    expect(prep()).toHaveLength(2);
  });

  it("is left alone when there is no cache, or the user is a name rather than numbers", async () => {
    const { deps, prep } = fakes();
    await execInSandbox(check(undefined, "501:20"), {}, deps);
    await execInSandbox(check("vol-name", "node"), {}, deps);
    expect(prep()).toHaveLength(0);
  });

  it("does not stop the run when the hand-over fails", async () => {
    const { deps, calls } = fakes(1);
    const result = await execInSandbox(check("vol-fails", "501:20"), {}, deps);
    expect(result.code).toBe(0);
    expect(calls.some((a) => a[0] === "run" && a.includes("true"))).toBe(true);
  });

  it("is done for a stage too", async () => {
    const { deps, prep } = fakes();
    await runSandbox(run({ runDir: "/nonexistent", cacheVolume: "vol-stage", user: "501:20" }), deps).catch(() => {});
    expect(prep()).toHaveLength(1);
  });
});

describe("sandboxExecutor's secrets", () => {
  it("loads the names a check declares from the store for its repository, passes the values, and refuses to run a check whose secret is missing", async () => {
    const runs: Array<{ secrets?: Record<string, string> }> = [];
    const fake = (async (r: { secrets?: Record<string, string> }) => (runs.push(r), { code: 0, stdout: "", stderr: "" })) as never;
    const loads: Array<[string, string[]]> = [];
    const store = { folder: (repo: string) => `/secrets/${repo}`, load: async (repo: string, names: string[]) => (loads.push([repo, names]), names.includes("GONE_ONE") ? { values: {}, missing: [{ name: "GONE_ONE", reason: "absent" }] } : { values: Object.fromEntries(names.map((n) => [n, "v".repeat(10)])), missing: [] }) };
    const exec = sandboxExecutor({ machine: "m", imageOf: async () => "img", secrets: store }, fake, NO_DAEMON);
    await exec("true", [], { cwd: "/wt/a/t1", repoPath: "/a/shop", secrets: ["DB_URL"] });
    await exec("true", [], { cwd: "/wt/a/t1", repoPath: "/a/shop" });
    expect(loads).toEqual([["/a/shop", ["DB_URL"]]]);
    expect(runs[0]!.secrets).toEqual({ DB_URL: "v".repeat(10) });
    expect(runs[1]!.secrets).toBeUndefined();
    const error = await exec("true", [], { cwd: "/wt/a/t1", repoPath: "/a/shop", secrets: ["GONE_ONE"] }).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(SecretsMissingError);
    expect((error as SecretsMissingError).detail).toMatchObject({ escalation: "env_broken", envBroken: true, step: "secrets", names: ["GONE_ONE"] });
    expect(String((error as Error).message)).toContain("/secrets//a/shop");
    expect(runs).toHaveLength(2);
  });
});

describe("a secret's value in what a run returns", () => {
  const secret = ["red", "act", "w".repeat(10)].join("-");
  it("is replaced in a check's stdout and stderr before they are returned", async () => {
    const deps = { ...NO_DAEMON, exec: async (_c: string, args: string[]) => (args[0] === "run" ? { code: 0, stdout: `ok ${secret}`, stderr: `err ${Buffer.from(secret).toString("base64")}` } : { code: 0, stdout: "", stderr: "" }), startServices: async () => ({ network: null, env: {}, teardown: async () => {} }) } as unknown as Partial<RunDeps>;
    const out = await execInSandbox({ name: "c", image: "img", worktree: "/wt", argv: ["true"], secrets: { DB_URL: secret } }, {}, deps);
    expect(out.stdout).toBe("ok [secret:DB_URL]");
    expect(out.stderr).toBe("err [secret:DB_URL]");
  });

  it("is replaced in the transcript before transcript.log is written, and in the refused hosts", async () => {
    const dir = mkdtempSync(join(tmpdir(), "docker-transcript-"));
    const deps = {
      ...NO_DAEMON,
      exec: async (_c: string, args: string[]) => (args[0] === "logs" ? { code: 0, stdout: `the agent printed ${secret}`, stderr: "" } : args[0] === "wait" ? { code: 0, stdout: "0", stderr: "" } : { code: 0, stdout: "", stderr: "" }),
      execOrThrow: async () => "",
      startServices: async () => ({ network: null, env: {}, teardown: async () => {} }),
      openCardNetwork: async () => ({ name: "n", dns: "1.1.1.1", containerArgs: () => [], blocked: async () => [{ host: `${secret}.example.com`, port: 53, via: "dns" as const, reason: "not_listed", count: 1 }], teardown: async () => {} }),
    } as unknown as Partial<RunDeps>;
    const result = await runSandbox(run({ runDir: dir, secrets: { QA_PASSWORD: secret }, egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } }), deps);
    expect(readFileSync(result.transcriptPath, "utf8")).toBe("the agent printed [secret:QA_PASSWORD]");
    expect(result.blocked![0]!.host).toBe("[secret:QA_PASSWORD].example.com");
    rmSync(dir, { recursive: true, force: true });
  });
});

describe("a run's log while its container is waited on, and after", () => {
  it("lists the run as live with its own redaction, then keeps docker's ordered lines, clean, and lists it no more", async () => {
    const dir = mkdtempSync(join(tmpdir(), "docker-runlog-"));
    const secret = ["run", "log", "s".repeat(10)].join("-");
    const live = new LiveRuns();
    const seen: Array<{ container: string; text: string } | null> = [];
    const order: string[] = [];
    const deps = {
      ...NO_DAEMON,
      live,
      exec: async (c: string, args: string[]) => {
        order.push(c === "sh" ? "ordered" : args[0]!);
        if (args[0] === "wait") {
          const entry = live.get(dir);
          seen.push(entry ? { container: entry.container, text: entry.redact(`x ${secret}`) } : null);
        }
        if (c === "sh") return { code: 0, stdout: `2026-12-01T10:00:00.000000001Z out ${secret}\n2026-12-01T10:00:00.000000002Z err\nnot stamped\n`, stderr: "" };
        return { code: 0, stdout: args[0] === "wait" ? "0" : "", stderr: "" };
      },
      execOrThrow: async () => "",
      startServices: async () => ({ network: null, env: {}, teardown: async () => {} }),
    } as unknown as Partial<RunDeps>;
    for (const attach of [false, true]) await runSandbox(run({ runDir: dir, secrets: { QA: secret }, attach }), deps);
    expect(seen).toEqual([{ container: "c", text: "x [secret:QA]" }, { container: "c", text: "x [secret:QA]" }].map((s) => ({ ...s, container: run({}).name })));
    expect(live.get(dir)).toBeNull();
    const kept = readFileSync(join(dir, "run-log.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l) as { text: string });
    expect(kept.slice(0, 2).map((l) => l.text)).toEqual(["out [secret:QA]", "err"]);
    // Read before the container is removed, kept after: a reader never finds the same lines in both places.
    expect(order.indexOf("ordered")).toBeLessThan(order.indexOf("rm"));
    rmSync(dir, { recursive: true, force: true });
  });
  it("is off the list when the wait fails", async () => {
    const dir = mkdtempSync(join(tmpdir(), "docker-runlog-"));
    const live = new LiveRuns();
    const deps = { ...NO_DAEMON, live, exec: async () => { throw new Error("docker died"); }, execOrThrow: async () => "", startServices: async () => ({ network: null, env: {}, teardown: async () => {} }) } as unknown as Partial<RunDeps>;
    await runSandbox(run({ runDir: dir }), deps).catch(() => {});
    expect(live.get(dir)).toBeNull();
    rmSync(dir, { recursive: true, force: true });
  });
});

describe("values kept only to be redacted", () => {
  const secret = ["rdv", "val", "m".repeat(10)].join("-");
  it("never reach the container: not an argument, not the docker client's environment; and the transcript and the refused hosts are cleaned of them, in any case", async () => {
    const dir = mkdtempSync(join(tmpdir(), "docker-redact-values-"));
    const envs: Array<NodeJS.ProcessEnv | undefined> = [];
    const mixed = `${secret.toUpperCase()}.example.com`.toLowerCase();
    const deps = {
      ...NO_DAEMON,
      exec: async (_c: string, args: string[]) => (args[0] === "logs" ? { code: 0, stdout: `printed ${secret}`, stderr: "" } : args[0] === "wait" ? { code: 0, stdout: "0", stderr: "" } : { code: 0, stdout: "", stderr: "" }),
      execOrThrow: async (_c: string, _a: string[], options?: { env?: NodeJS.ProcessEnv }) => (envs.push(options?.env), ""),
      startServices: async () => ({ network: null, env: {}, teardown: async () => {} }),
      openCardNetwork: async () => ({ name: "n", dns: "1.1.1.1", containerArgs: () => [], blocked: async () => [{ host: mixed, port: 53, via: "dns" as const, reason: "not_listed", count: 1 }], teardown: async () => {} }),
    } as unknown as Partial<RunDeps>;
    const r = run({ runDir: dir, redactValues: { APP_KEY: secret }, egress: { allow: ["a.example.com:443"], allowPrivate: [], proxyImage: "m" } });
    expect(sandboxArgs(r, "/in", "/out").join(" ")).not.toContain("APP_KEY");
    const result = await runSandbox(r, deps);
    expect(JSON.stringify(envs)).not.toContain(secret);
    expect(envs[0]?.APP_KEY).toBeUndefined();
    expect(readFileSync(result.transcriptPath, "utf8")).toBe("printed [secret:APP_KEY]");
    expect(result.blocked![0]!.host).toBe("[secret:APP_KEY].example.com");
    rmSync(dir, { recursive: true, force: true });
  });
});

describe("secret names", () => {
  it("refuses a name that would change how a process loads or where its traffic goes, and keeps an ordinary one", () => {
    for (const bad of ["NODE_OPTIONS", "NODE_PATH", "LD_PRELOAD", "LD_ANYTHING", "DYLD_INSERT_LIBRARIES", "BASH_ENV", "ENV", "PATH", "HOME", "HTTPS_PROXY", "http_proxy", "NO_PROXY", "ANTHROPIC_BASE_URL", "OPENAI_BASE_URL", "LUNA_EFFORT", "HARDNESS_TASK", "my-secret"]) expect(secretNameProblem(bad), bad).not.toBeNull();
    for (const ok of ["DB_URL", "API_KEY", "CLAUDE_CODE_OAUTH_TOKEN", "OPENAI_API_KEY", "CODEX_HOME", "LMNR_PROJECT_API_KEY"]) expect(secretNameProblem(ok), ok).toBeNull();
  });

  it("makes the folder around the secrets private again when it was left open, and refuses a symlinked one", async () => {
    const parent = mkdtempSync(join(tmpdir(), "secret-parent-"));
    chmodSync(parent, 0o755);
    await writeSecretFiles(join(parent, "s"), { DB_URL: "x" });
    expect(statSync(parent).mode & 0o777).toBe(0o700);
    expect(statSync(join(parent, "s")).mode & 0o777).toBe(0o755);
    expect(statSync(join(parent, "s", "DB_URL")).mode & 0o777).toBe(0o644);
    const link = join(mkdtempSync(join(tmpdir(), "secret-link-")), "l");
    symlinkSync(parent, link);
    await expect(writeSecretFiles(join(link, "s"), { DB_URL: "x" })).rejects.toThrow(/not a private folder/);
  });

  it("writes no file when one name is reserved", async () => {
    const dir = join(mkdtempSync(join(tmpdir(), "secret-names-")), "s");
    await expect(writeSecretFiles(dir, { DB_URL: "x", NODE_OPTIONS: "--require=/tmp/evil.js" })).rejects.toThrow(/NODE_OPTIONS/);
    expect(existsSync(join(dir, "DB_URL"))).toBe(false);
  });
});

describe("service hosts reach every container that joins the services", () => {
  const hosts = [{ name: "postgres", address: "172.30.0.7" }, { name: "r1-svc-postgres", address: "172.30.0.7" }];
  const pairs = (args: string[]) => args.flatMap((a, i) => (a === "--add-host" ? [args[i + 1]] : []));
  it("adds --add-host to the stage container, on a plain network and on a card network", () => {
    expect(pairs(sandboxArgs(run({ network: "net", serviceHosts: hosts }), "/i", "/o"))).toEqual(["postgres:172.30.0.7", "r1-svc-postgres:172.30.0.7"]);
    const card = { name: "c", dns: "172.30.0.2", containerArgs: () => ["--network", "c", "--dns", "172.30.0.2"], teardown: async () => {}, blocked: async () => [] };
    expect(pairs(sandboxArgs(run({ cardNetwork: card as never, network: "c", serviceHosts: hosts }), "/i", "/o"))).toEqual(["postgres:172.30.0.7", "r1-svc-postgres:172.30.0.7"]);
  });

  it("adds them to the check container", () => {
    expect(pairs(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["true"], network: "net", serviceHosts: hosts }))).toEqual(["postgres:172.30.0.7", "r1-svc-postgres:172.30.0.7"]);
  });

  it("adds them to the app container", () => {
    expect(pairs(appArgs({ name: "a", image: "i", worktree: "/wt", command: "x", port: 3000, network: "net", serviceHosts: hosts } as never))).toEqual(["postgres:172.30.0.7", "r1-svc-postgres:172.30.0.7"]);
  });

  it("adds none without services", () => {
    expect(sandboxArgs(run(), "/i", "/o")).not.toContain("--add-host");
    expect(sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["true"] })).not.toContain("--add-host");
  });

  it("refuses a bad host rather than build the argument", () => {
    expect(() => sandboxExecArgs({ name: "c", image: "i", worktree: "/wt", argv: ["true"], network: "net", serviceHosts: [{ name: "db", address: "1.2.3.4 --privileged" }] })).toThrow(/address/);
  });
});
