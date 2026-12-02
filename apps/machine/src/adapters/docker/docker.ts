// Runs one stage in a fresh container and deletes it afterwards. The worktree is mounted at
// /work (read-only for read-only stages), the stage input at /in, and results come back in /out.
import { LiveRuns, keepRunLog } from "../../application/run-logs.ts";
import { orderedLogsArgs } from "./container-logs.ts";
import { statSync } from "node:fs";
import { chmod, lstat, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

import { spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";

import type { ServiceSpec } from "@hardness/contracts";

import type { CredentialMount, RunCredential } from "../credentials/index.ts";
import { hostRedactor, secretRedactor } from "../../domain/redact-secrets.ts";
import type { SecretStore } from "../../application/secrets.ts";
import { type HostCapacity, fitToHost } from "../../domain/sandbox-bounds.ts";
import { type BlockedRow, type CardNetwork, findCardNetwork, openCardNetwork } from "./egress.ts";
import { runtimeChecker } from "./runtimes.ts";
import { type ServiceHardening, type ServiceHost, hostArgs, serviceName, startServices } from "./services.ts";
import { type ExecResult, exec, execOrThrow, OUTPUT_CAP } from "../process/exec.ts";
import { forgetContainer, recordContainer } from "./resize.ts";
import { seccompChecker } from "./seccomp.ts";

/** Label on every stage container, so leftovers can be found and removed. */
export const CONTAINER_LABEL = "dev.hardness.stage";
/** What one stage may take of the machine: one runaway build or fork bomb stays one slot's problem. */
/** What a container may use: `sandbox.cpu` and `sandbox.memory_gb` of luna.yaml (the defaults are 2 and 4, below the diagram's 4 and 8 by the user's decision); the process limit is fixed. */
export interface SandboxSize {
  cpu: number;
  memoryGb: number;
  /** The owner's seccomp profile (an absolute path), from the machine sandbox policy; absent, docker's default. */
  seccomp?: string;
  /** The process limit (`--pids-limit`), from the policy's `limits.max_pids`; absent, 1024. */
  pids?: number;
  /** The container runtime (`--runtime`) for the card's trust, when the policy names one other than runc. */
  runtime?: string;
  /** The trust the card's cache volume is split by (`cacheVolumeFor`); `trusted` when the policy does not split. */
  cacheTrust?: "trusted" | "untrusted";
}
export const DEFAULT_SANDBOX_SIZE: SandboxSize = { cpu: 2, memoryGb: 4 };
/** Docker's own init (tini) as PID 1. Without it the stage's entrypoint is PID 1 and never reaps: a process group the stage kills (a test runner's timeout, an abort)
 *  leaves zombies that `kill(pid, 0)` still reports alive, and the repo's own suite (`exec.test.ts` "kills the group") fails inside the container and escalates the card. */
export const INIT_ARGS = ["--init"];

/** The container's /tmp: a quarter of its memory, 512 MB at least and 2 GB at most. It counts against the memory limit only as it fills, and
 *  a big monorepo's test runs need more than 512 MB of temp files (DISC-53: vitest filled a 12 GB container's 512 MB /tmp, ENOSPC). */
export const tmpfsSizeMb = (size: SandboxSize = DEFAULT_SANDBOX_SIZE): number => Math.max(512, Math.min(2048, Math.round((size.memoryGb * 1024) / 4)));
let host: HostCapacity | null = null;
/** What the Docker host has, read once at boot; null (the default) leaves every size as the repository asked. */
export function setHostCapacity(capacity: HostCapacity | null): void {
  host = capacity;
}
export const hostCapacity = (): HostCapacity | null => host;
/** The host's CPUs and memory from the daemon; null when it cannot be read, and then no size is clamped. */
export async function readHostCapacity(run: typeof exec = exec): Promise<HostCapacity | null> {
  try {
    const info = await run("docker", ["info", "--format", '{"cpus":{{json .NCPU}},"memBytes":{{json .MemTotal}}}']);
    if (info.code !== 0) return null;
    const parsed = JSON.parse(info.stdout.trim()) as { cpus?: unknown; memBytes?: unknown };
    if (typeof parsed.cpus !== "number" || typeof parsed.memBytes !== "number" || parsed.cpus < 1 || parsed.memBytes < 1) return null;
    return { cpus: parsed.cpus, memoryGb: Math.floor(parsed.memBytes / 2 ** 30) };
  } catch {
    return null;
  }
}
export const sandboxLimits = (asked: SandboxSize = DEFAULT_SANDBOX_SIZE): string[] => {
  const size = fitToHost(asked, host).size;
  return ["--memory", `${size.memoryGb}g`, "--cpus", `${size.cpu}`, "--pids-limit", `${size.pids ?? 1024}`, ...(size.seccomp ? ["--security-opt", `seccomp=${size.seccomp}`] : []), ...(size.runtime ? ["--runtime", size.runtime] : [])];
};
/** What the services beside a container take from its size: the same limits, capped where `serviceArgs` caps them. */
export const serviceHardeningOf = (asked: SandboxSize | undefined): ServiceHardening => {
  const size = asked ? fitToHost(asked, host).size : asked;
  return { ...(size ? { cpu: size.cpu, memoryGb: size.memoryGb } : {}), ...(size?.pids ? { pids: size.pids } : {}), ...(size?.seccomp ? { seccomp: size.seccomp } : {}), ...(size?.runtime ? { runtime: size.runtime } : {}) };
};
export const SANDBOX_LIMITS = sandboxLimits();
/** `docker wait` gets this long past the stage's own timeout before the container is forced down. */
const WAIT_GRACE_MS = 60_000;
/** Where the repo's cache volume is mounted, and what each package manager is told to keep
 *  there: a retry, or the next task of the same repo, installs from a warm cache instead of
 *  the network. The worktree keeps its own node_modules; this is the store behind it. */
export const CACHE_DIR = "/cache";
/** Where Verify's own check cache is mounted: outside the clone (a mount inside it leaves root-owned folders in the clone on the host). Only a check container Verify starts carries it. */
export const VCACHE_DIR = "/vcache";
export type VerifyCacheRole = "change" | "base";
/** The volume holding one card's Verify cache for one role: the change's checks have one, the base clone's another. The name is made from the card's folder (its repository's folder and its own),
 *  so the card's end can name it again without a record, and a hash of the whole path keeps two cards apart whatever their names sanitize to. */
export function verifyCacheVolume(cardPath: string, role: VerifyCacheRole): string {
  const parts = cardPath.replace(/\/+$/, "").split("/").filter(Boolean).slice(-2);
  const slug = parts.join("-").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 60) || "card";
  return `hardness-vcache-${slug}-${createHash("sha1").update(cardPath).digest("hex").slice(0, 8)}-${role}`;
}
/** Removes both roles' cache volumes of a card that ended; one that does not exist is not an error. */
export async function removeVerifyCacheVolumes(cardPath: string, run: typeof exec = exec): Promise<void> {
  await run("docker", ["volume", "rm", "-f", verifyCacheVolume(cardPath, "change"), verifyCacheVolume(cardPath, "base")]);
}
export const CACHE_ENV = [
  `XDG_CACHE_HOME=${CACHE_DIR}`,
  `npm_config_cache=${CACHE_DIR}/npm`,
  `npm_config_store_dir=${CACHE_DIR}/pnpm-store`,
  // pnpm 12 reads only this spelling; without it the store lands in the work folder as `.pnpm-store` and a stage commits it.
  `pnpm_config_store_dir=${CACHE_DIR}/pnpm-store`,
  `YARN_CACHE_FOLDER=${CACHE_DIR}/yarn`,
  `GOCACHE=${CACHE_DIR}/go-build`,
  `GOMODCACHE=${CACHE_DIR}/go-mod`,
  `CARGO_HOME=${CACHE_DIR}/cargo`,
  `CARGO_TARGET_DIR=${CACHE_DIR}/cargo-target`,
  `PIP_CACHE_DIR=${CACHE_DIR}/pip`,
  `UV_CACHE_DIR=${CACHE_DIR}/uv`,
];
/** Corepack never prompts and never takes the latest version of a package manager, in any container, and keeps what it downloads on the container's own tmpfs: corepack checks a package manager's hash only when it downloads, so a copy on the shared cache volume could be replaced by one container and run by a later agent stage that holds a credential. */
const COREPACK_ENV = ["COREPACK_ENABLE_DOWNLOAD_PROMPT=0", "COREPACK_DEFAULT_TO_LATEST=0", "COREPACK_HOME=/tmp/corepack"];

/** The widely honoured opt-out of telemetry and the opt-outs of common build tools, as plain environment variables with no logic behind them: in the first ticket
 *  341 of 516 blocked egress requests were tools phoning home. Every stage and check container gets them before the repository's own environment, so a `luna.yaml` value wins. Add a tool here. */
export const TELEMETRY_OFF_ENV = ["DO_NOT_TRACK=1", "TURBO_TELEMETRY_DISABLED=1", "NEXT_TELEMETRY_DISABLED=1", "NUXT_TELEMETRY_DISABLED=1", "ASTRO_TELEMETRY_DISABLED=1", "GATSBY_TELEMETRY_DISABLED=1", "STORYBOOK_DISABLE_TELEMETRY=1", "npm_config_update_notifier=false", "npm_config_fund=false", "YARN_ENABLE_TELEMETRY=0", "HOMEBREW_NO_ANALYTICS=1", "DOTNET_CLI_TELEMETRY_OPTOUT=1", "SAM_CLI_TELEMETRY=0", "CHECKPOINT_DISABLE=1", "SCARF_ANALYTICS=false"];

/** Variables a repository's image must not set for the process the machine starts in it (`ENV NODE_OPTIONS=--require=...` would run its code in the factory before the guards load): every container the machine starts passes them empty. */
export const BLANKED_ENV = ["NODE_OPTIONS", "NODE_PATH", "LD_PRELOAD", "LD_AUDIT", "LD_LIBRARY_PATH", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE"];
const blankedEnv = (): string[] => BLANKED_ENV.flatMap((name) => ["-e", `${name}=`]);

/** Where a container finds its secrets: one file per secret, named as the variable, mounted read-only. `luna-env` (the runner image's launcher) exports them before the command starts. */
export const SECRETS_MOUNT = "/run/luna-secrets";
export const LUNA_ENV = "/opt/luna/bin/luna-env";
const SECRET_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;
/** Names a secret may never take, since `luna-env` exports it before the command starts: what changes how a process
 *  loads (the blanked variables, the shell's startup files, the loaders' prefixes), where its traffic goes (the proxy
 *  variables, the engines' base URLs), or what the machine itself sets (`LUNA_`, `HARDNESS_`). `luna-env` holds the same list. */
const RESERVED_SECRET = new Set([...BLANKED_ENV, "PATH", "HOME", "SHELL", "IFS", "ENV", "BASH_ENV", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY", "ANTHROPIC_BASE_URL", "OPENAI_BASE_URL"]);
const RESERVED_PREFIX = /^(LD_|DYLD_|LUNA_|HARDNESS_)/;

/** Why `name` cannot be a secret, or null. */
export function secretNameProblem(name: string): string | null {
  if (!SECRET_NAME.test(name)) return "its name is not an environment variable name";
  if (RESERVED_SECRET.has(name.toUpperCase()) || RESERVED_PREFIX.test(name.toUpperCase())) return "its name is one the machine reserves";
  return null;
}
/** Variables of a run's trace context (`extraEnv`) that are secrets: the project key reads every trace of the project. The rest of the context is not secret and stays a plain variable. */
export const SECRET_EXTRA_ENV: ReadonlySet<string> = new Set(["LMNR_PROJECT_API_KEY"]);

let secretsRoot = join(tmpdir(), "luna-secrets");
/** Where a check's or the app's secret files are written, one folder each: the machine's state dir, so the host daemon can mount them when the machine itself is a container. */
export function setSecretsRoot(dir: string): void {
  secretsRoot = dir;
}

/** Makes `dir` a private folder of the machine's user: 0700, owned by it, not a link. It is what keeps other host users out of the secrets inside it, whatever their own modes. */
async function ensurePrivateFolder(dir: string): Promise<void> {
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const found = await lstat(dir);
  const uid = process.getuid?.();
  if (!found.isDirectory() || (uid !== undefined && found.uid !== uid)) throw new Error(`${dir} is not a private folder of the machine's user (a plain folder it owns): no secret is written in it`);
  await chmod(dir, 0o700);
}

/** Writes each secret as a 0644 file named for it, in a 0755 folder made new, inside a parent that is 0700 and the machine's own (made so here). The parent keeps other host users out; the container's user reads the files whatever its uid, with no capability, so nothing is chowned. A name that is not a variable name is refused before anything is written. */
export async function writeSecretFiles(dir: string, values: Readonly<Record<string, string>>): Promise<void> {
  for (const name of Object.keys(values)) {
    const problem = secretNameProblem(name);
    if (problem) throw new Error(`secret "${name}" cannot be a file in ${SECRETS_MOUNT}: ${problem}`);
  }
  await ensurePrivateFolder(dirname(dir));
  await rm(dir, { recursive: true, force: true });
  await mkdir(dir, { recursive: true, mode: 0o755 });
  await chmod(dir, 0o755);
  for (const [name, value] of Object.entries(values)) {
    const file = join(dir, name);
    await writeFile(file, value, { mode: 0o644 });
    await chmod(file, 0o644);
  }
}

/** A folder of secret files of its own, for one command or the app; `remove` deletes it. */
export async function makeSecretFolder(values: Readonly<Record<string, string>>, _owner?: string | null): Promise<{ dir: string; remove(): Promise<void> }> {
  await ensurePrivateFolder(secretsRoot);
  const dir = await mkdtemp(join(secretsRoot, "s-"));
  const remove = () => rm(dir, { recursive: true, force: true });
  try {
    await writeSecretFiles(dir, values);
  } catch (error) {
    await remove();
    throw error;
  }
  return { dir, remove };
}

/** Every secret value bound for a stage container: the engine's credential, the run's scoped secrets, and the trace project key. */
function stageSecrets(run: SandboxRun): Record<string, string> {
  return { ...run.credential.env, ...(run.secrets ?? {}), ...Object.fromEntries(Object.entries(run.extraEnv ?? {}).filter(([name]) => SECRET_EXTRA_ENV.has(name))) };
}
const secretsMount = (host: string): string[] => ["-v", `${host}:${SECRETS_MOUNT}:ro`];

/** The docker volume holding one repo's caches: `hardness-cache-<repo>`, from the checkout's name; an untrusted card's is `hardness-cache-<repo>-untrusted`. The one name install, checks, stages and the app use. */
export function cacheVolumeFor(repoPath: string, trust: "trusted" | "untrusted" = "trusted"): string {
  const name = repoPath.replace(/\/+$/, "").split("/").pop() ?? "repo";
  const slug = name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "") || "repo";
  return `hardness-cache-${slug}${trust === "untrusted" ? "-untrusted" : ""}`;
}

const cacheHandedOver = new Set<string>();

/** A cache volume that an earlier run left owned by another uid (root, the image's `node`, a different host user: the stage user changes between `pnpm dev`, a bare compose and `pnpm start`) cannot be written by the stage user: pnpm fails with "Failed to write cafs ... Permission denied" and the card escalates as env_broken. Before the first run that mounts the volume, a short container with no network and only the capabilities `chown` needs hands it to the stage user. It runs once per volume and user for the life of the machine, never stops a run (an install that still cannot write says so itself), and touches nothing but the volume. A name instead of `uid:gid` is left alone. */
export async function ensureCacheWritable(deps: Pick<RunDeps, "exec">, volume: string | undefined, user: string | undefined, image: string, dir: string = CACHE_DIR): Promise<void> {
  if (!volume || !user || !/^\d+:\d+$/.test(user)) return;
  const key = `${volume}\n${user}`;
  if (cacheHandedOver.has(key)) return;
  cacheHandedOver.add(key);
  const uid = user.split(":")[0];
  const script = `if find ${dir} ! -uid ${uid} -print -quit | grep -q .; then chown -R ${user} ${dir}; fi`;
  const args = ["run", "--rm", "--label", `${CONTAINER_LABEL}=1`, "--network", "none", "--user", "0:0", "--read-only", "--security-opt", "no-new-privileges", "--cap-drop", "ALL", "--cap-add", "CHOWN", "--cap-add", "DAC_OVERRIDE", "--cap-add", "FOWNER", "--ipc", "private", "--pids-limit", "64", "-v", `${volume}:${dir}`, "--entrypoint", "sh", image, "-c", script];
  try {
    const result = await deps.exec("docker", args, { timeoutMs: 120_000 });
    if (result.code !== 0) console.warn(`cache ${volume}: could not hand it to ${user}: ${(result.stderr || result.stdout).trim().slice(0, 200)}`);
  } catch (error) {
    console.warn(`cache ${volume}: could not hand it to ${user}: ${error instanceof Error ? error.message.slice(0, 200) : String(error)}`);
  }
}

/** The cache mount and env, when a volume is named. */
function cacheArgs(volume: string | undefined): string[] {
  if (!volume) return [];
  return ["-v", `${volume}:${CACHE_DIR}`, ...CACHE_ENV.flatMap((env) => ["-e", env])];
}

export interface SandboxRun {
  name: string;
  image: string;
  /** Folder for this run's input, output and transcript. */
  runDir: string;
  worktree: string;
  writable: boolean;
  /** The user's repository's git dir, for a checkout run that reads the repository itself, mounted at the same path so git
   * works inside: always read-only, whatever the run. A card's workspace has no git dir mounted (its repository is the machine's). */
  gitDir: string | null;
  /** The container's CPUs and memory; absent, the defaults (2 CPUs, 4 GB). */
  limits?: SandboxSize;
  /** The size the container is raised to while it holds a run slot (RFC 0014), when `limits` is the smaller writing size: /tmp is sized from it, for a tmpfs cannot grow after the start. */
  fullSize?: SandboxSize;
  /** Who a writable stage commits as. The container has no gitconfig of its own. */
  gitIdentity?: { name: string; email: string } | null;
  input: Record<string, unknown>;
  timeoutMs: number;
  /** Only the stage's own engine's credential: its variables (written as files in the run's secrets folder, never `-e`), and mounts (the Codex login's per-run copy). */
  credential: Pick<RunCredential, "env" | "mounts" | "relay">;
  labels: Record<string, string>;
  /** Extra container env: the run's trace context (StageContext.traceEnv), or tooling such as the sandbox smoke. */
  extraEnv?: Record<string, string>;
  signal?: AbortSignal;
  /** Called once the container is running, e.g. to open a watch pane. */
  onStarted?: (container: string) => void;
  /** Sees each transcript line as it streams; a returned reason stops the container as stuck. */
  onLine?: (line: string) => string | null;
  /** Host dir mounted at /session for the SDK's session transcripts (`CLAUDE_CONFIG_DIR`),
   *  so a session outlives the attempt and a later run can resume it; without it, sessions
   *  live on the tmpfs and die with the container. */
  sessionMount?: string;
  /** The repo's cache volume (`cacheVolumeFor`), mounted at /cache with the package managers pointed at it. */
  cacheVolume?: string;
  /** The container is already running (a restart found it): wait on it instead of starting one. */
  attach?: boolean;
  /** The repo's services (luna.yaml), started beside the container on its own network. */
  services?: Record<string, ServiceSpec>;
  /** Set by `runSandbox` once the services are up: the network to join and what they export. */
  network?: string | null;
  /** Join no network at all: for a job that needs none (the graph build parses untrusted code). Ignored when a service network is given. */
  networkNone?: boolean;
  serviceEnv?: Record<string, string>;
  /** The services' names and addresses (`startServices`): written to the container's /etc/hosts, so gVisor, which has no Docker DNS, still resolves them. */
  serviceHosts?: ServiceHost[];
  /** The list this run may reach (`egressFor`), and the machine's own image the proxy runs from (never a repository's). `runSandbox` opens a card network with a proxy for it, and removes both when the run ends. */
  egress?: { allow: readonly string[]; allowPrivate: readonly string[]; proxyImage: string };
  /** Secret values by name, for this run only: files in `<runDir>/secrets`, mounted read-only at /run/luna-secrets. */
  secrets?: Record<string, string>;
  /** Values the container never holds but its output may carry (the app's, the seed's and the deploy's secrets seen by the browser run): replaced in the transcript and the refused hosts only. */
  redactValues?: Record<string, string>;
  /** The run's card network (egress.ts): joined in place of the plain network, with the proxy as the only way out. */
  cardNetwork?: CardNetwork;
  /** More networks to join, by name (the browser run joins the app's). */
  alsoJoin?: string[];
  /** Names the run reaches directly, not through its proxy (the app's alias), besides its services. */
  noProxy?: string[];
  /** `uid:gid` the container runs as. The run folder, the session dir and the worktree are bind
   *  mounts owned by the host user, so the stage must be that user to write them (the image's
   *  `node` user is uid 1000, which is not the host user on a Linux host). Defaults to `hostUser()`;
   *  null keeps the image's user. */
  user?: string | null;
  /** Extra bind mounts, after the credential's (a repo's code graph at `/graph`, read-only). */
  mounts?: CredentialMount[];
  /** Replaces the image's entrypoint: the first element is the program, the rest its arguments. */
  entrypoint?: string[];
}

/** The uid:gid a stage or check container runs as. `MACHINE_STAGE_USER` first: in the compose machine, whose own uid is root's, `pnpm start` passes the host user's. Else the machine's own uid:gid (`pnpm dev` runs on the host). A root machine with nothing set gets undefined, so the container keeps the image's `node` user: a stage must never run as root, which hides the permission failures CI would show and lets Claude Code refuse some modes. */
export function hostUser(): string | undefined {
  const given = process.env.MACHINE_STAGE_USER?.trim();
  if (given && /^\d+:\d+$/.test(given) && !given.startsWith("0:")) return given;
  if (typeof process.getuid !== "function" || typeof process.getgid !== "function") return undefined;
  return process.getuid() === 0 ? undefined : `${process.getuid()}:${process.getgid()}`;
}

export interface SandboxResult {
  exitCode: number | null;
  timedOut: boolean;
  aborted: boolean;
  /** Why `onLine` stopped the run, when it did. */
  stuck?: string | null;
  transcriptPath: string;
  /** What the run's proxy refused (untrusted text, flattened); absent for a run with no card network. */
  blocked?: BlockedRow[];
}

/** What `runSandbox` and `execInSandbox` call out to; the host's by default, a fake in a test. */
export interface RunDeps {
  exec: typeof exec;
  execOrThrow: typeof execOrThrow;
  startServices: typeof startServices;
  openCardNetwork: typeof openCardNetwork;
  findCardNetwork: typeof findCardNetwork;
  /** Throws `SeccompUnavailableError` when the daemon has no seccomp filter: no container starts on it. */
  checkSeccomp: () => Promise<void>;
  /** Throws `RuntimeUnavailableError` when the daemon lacks the runtime the size names (`--runtime`); asked only for a runtime other than runc. */
  checkRuntime?: (runtime: string) => Promise<void>;
  /** Where a run is listed while its container is waited on. */
  live?: LiveRuns;
}
/** The runs this machine waits on now: what a log reader may follow, and what each one's output is cleaned of. */
export const liveRuns = new LiveRuns();
const HOST_DEPS: RunDeps = { exec, execOrThrow, startServices, openCardNetwork, findCardNetwork, checkSeccomp: seccompChecker(exec), checkRuntime: runtimeChecker(exec), live: liveRuns };

/** Every container drops all capabilities and has its own IPC namespace: a stage needs none of root's powers, and shares no shared memory with the host. */
export const HARDEN_ARGS = ["--cap-drop", "ALL", "--ipc", "private"];

/** The `docker run` argument list for one stage. Pure: no secret is an argument, by name or by value; they are files in `<runDir>/secrets` (`runSandbox` writes them). */
export function sandboxArgs(run: SandboxRun, inDir: string, outDir: string): string[] {
  const args = ["run", "-d", "--name", run.name, "--label", `${CONTAINER_LABEL}=1`];
  for (const [key, value] of Object.entries(run.labels)) args.push("--label", `${key}=${value}`);
  // The agent needs outbound network for the Anthropic API, so this isn't `--network none` —
  // but nothing it does needs write access outside its mounted worktree, /in, /out or /tmp.
  // The tmpfs is `exec`: Docker's default is noexec, and `go test` runs the test binary it
  // builds under TMPDIR. The worktree bind mount is executable anyway, so this hides nothing.
  args.push(...INIT_ARGS, "--read-only", "--tmpfs", `/tmp:rw,exec,size=${tmpfsSizeMb(run.fullSize ?? run.limits)}m`, "--security-opt", "no-new-privileges", ...HARDEN_ARGS, ...sandboxLimits(run.limits));
  const user = run.user === undefined ? hostUser() : run.user;
  if (user) args.push("--user", user);
  args.push(
    // npm/yarn/pip caches, shell history and anything else that defaults to $HOME would
    // otherwise hit the now-read-only root filesystem — point HOME at the one writable,
    // throwaway place left: the tmpfs above.
    "-e", "HOME=/tmp",
    ...COREPACK_ENV.flatMap((env) => ["-e", env]),
    ...TELEMETRY_OFF_ENV.flatMap((env) => ["-e", env]),
    ...blankedEnv(),
    // Temp files live on the tmpfs; the SDK's sessions too, unless a host dir is mounted below.
    "-e", "TMPDIR=/tmp",
    "-e", `CLAUDE_CONFIG_DIR=${run.sessionMount ? "/session" : "/tmp/claude"}`,
    // Claude Code's telemetry and error reports go to a host the egress list does not allow: every Claude stage would log a refusal that buries a real one.
    "-e", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1",
    // The worktree is owned by the host user, not the container's; and there is no gpg key
    // in here, so a commit must not try to sign.
    ...GIT_CONFIG_ENV.flatMap((env) => ["-e", env]),
    "-v", `${run.worktree}:/work${run.writable ? "" : ":ro"}`,
    "-v", `${inDir}:/in:ro`,
    "-v", `${outDir}:/out`,
  );
  if (run.sessionMount) args.push("-v", `${run.sessionMount}:/session`);
  for (const mount of run.credential.mounts) args.push("-v", `${mount.host}:${mount.container}${mount.readOnly ? ":ro" : ""}`);
  for (const mount of run.mounts ?? []) args.push("-v", `${mount.host}:${mount.container}${mount.readOnly ? ":ro" : ""}`);
  const secretNames = Object.keys(stageSecrets(run));
  if (secretNames.length > 0) args.push(...secretsMount(join(run.runDir, "secrets")));
  args.push(...cacheArgs(run.cacheVolume));
  if (run.gitDir) {
    args.push("-v", `${run.gitDir}:${run.gitDir}:ro`);
  }
  args.push(...identityEnv(run.gitIdentity));
  // A trace backend on the host (docs/configuration.md "Observability"): Docker Desktop resolves
  // host.docker.internal by itself, Linux needs the gateway alias.
  // On a card network the host is not reachable at all: a trace endpoint there is the proxy's private entry, never an alias in the stage.
  const plainEnv = Object.entries(run.extraEnv ?? {}).filter(([name]) => !SECRET_EXTRA_ENV.has(name));
  if (!run.cardNetwork && plainEnv.some(([, value]) => value.includes("host.docker.internal"))) args.push("--add-host", "host.docker.internal:host-gateway");
  args.push(...networkArgs(run.network, run.serviceEnv, run.networkNone, run.cardNetwork, run.alsoJoin, [...Object.keys(run.services ?? {}), ...(run.noProxy ?? [])], run.serviceHosts));
  // The run's own extra env last: docker keeps the last value, so a repo's service exports
  // (luna.yaml) never redirect the trace context the machine set.
  for (const [key, value] of plainEnv) args.push("-e", `${key}=${value}`);
  const [program, ...rest] = run.entrypoint ?? [];
  // The image's own entrypoint (luna-stage) calls luna-env itself; a replaced one is started through it when there are secrets.
  if (program && secretNames.length > 0) args.push("--entrypoint", LUNA_ENV, run.image, program, ...rest);
  else if (program) args.push("--entrypoint", program, run.image, ...rest);
  else args.push(run.image);

  return args;
}

/** The network to join and what the services export, when a run has any. A card network comes after the service env, so an export cannot take the proxy variables; `alsoJoin` adds networks by name. */
function networkArgs(network: string | null | undefined, serviceEnv: Record<string, string> | undefined, none?: boolean, card?: CardNetwork, alsoJoin?: string[], aliases: string[] = [], hosts?: ServiceHost[]): string[] {
  const env = Object.entries(serviceEnv ?? {}).flatMap(([key, value]) => ["-e", `${key}=${value}`]);
  const add = hostArgs(hosts);
  if (card) return [...env, ...add, ...card.containerArgs(aliases), ...(alsoJoin ?? []).flatMap((name) => ["--network", name])];
  if (!network) return none ? ["--network", "none"] : [];
  return ["--network", network, ...add, ...env];
}

export async function runSandbox(run: SandboxRun, given: Partial<RunDeps> = {}): Promise<SandboxResult> {
  const deps: RunDeps = { ...HOST_DEPS, ...given };
  if (!run.attach) {
    await deps.checkSeccomp();
    if (run.limits?.runtime) await deps.checkRuntime?.(run.limits.runtime);
    await ensureCacheWritable(deps, run.cacheVolume, (run.user === undefined ? hostUser() : run.user) ?? undefined, run.image);
  }
  // The run's own card network, when it has a list: opened here and removed in `finally`, whatever the outcome. A card network
  // it is handed (the browser run's, the app's) is joined and left alone; a re-attached run's is found by name and removed at its end.
  let own: CardNetwork | null = null;
  if (run.attach) own = run.cardNetwork ? null : run.egress ? await deps.findCardNetwork(run.name) : null;
  else if (!run.cardNetwork && run.egress) own = await deps.openCardNetwork(run.name, run.credential.relay ? { ...run.egress, relay: run.credential.relay } : run.egress, { proxyImage: run.egress.proxyImage });
  const card = run.cardNetwork ?? own;
  const secretsPath = join(run.runDir, "secrets");
  try {
    // A re-attached run's services are still up from before; they are torn down with it below.
    const services = run.attach
      ? { network: null, env: {}, hosts: [], teardown: async () => void (await Promise.all(Object.keys(run.services ?? {}).map((key) => deps.exec("docker", ["rm", "-f", serviceName(run.name, key)])))) }
      : await deps.startServices(run.name, run.services ?? {}, { harden: serviceHardeningOf(run.fullSize ?? run.limits), ...(card ? { network: { name: card.name, dns: card.dns } } : {}) });
    try {
      if (!run.attach) {
        const inDir = join(run.runDir, "in");
        const outDir = join(run.runDir, "out");
        await mkdir(inDir, { recursive: true });
        await mkdir(outDir, { recursive: true });
        await writeFile(join(inDir, "stage.json"), JSON.stringify(run.input, null, 2));
        const secrets = stageSecrets(run);
        if (Object.keys(secrets).length > 0) await writeSecretFiles(secretsPath, secrets);
        // `docker run -d` prints the id: the one a later resize goes by (resize.ts).
        recordContainer(run.name, await deps.execOrThrow("docker", sandboxArgs({ ...run, ...(card ? { cardNetwork: card } : {}), network: services.network, serviceEnv: services.env, serviceHosts: services.hosts }, inDir, outDir)));
      }
      const known = { ...(run.redactValues ?? {}), ...(run.secrets ?? {}) };
      const redact = secretRedactor(known);
      const redactHost = hostRedactor(known);
      const result = await waitSandbox(run, deps.exec, redact, deps.live);
      return own ? { ...result, blocked: ((await own.blocked()) as BlockedRow[]).map((row) => ({ ...row, host: redactHost(row.host) })) } : result;
    } finally {
      await services.teardown();
      // The files are in the container's mount only while it lives: nothing of a run's secrets stays on the host.
      await rm(secretsPath, { recursive: true, force: true });
    }
  } finally {
    forgetContainer(run.name);
    await own?.teardown();
  }
}

async function waitSandbox(run: SandboxRun, exec: RunDeps["exec"], redact: (text: string) => string = (text) => text, live: LiveRuns = new LiveRuns()): Promise<SandboxResult> {
  // Listed before anyone is told it started, a re-attached container as a new one: its log is whole from its own start.
  const listed = live.start(run.runDir, { container: run.name, redact });
  try {
    return await waitListed(run, exec, redact, listed);
  } finally {
    listed.end();
  }
}

async function waitListed(run: SandboxRun, exec: RunDeps["exec"], redact: (text: string) => string, listed: { keeping(): void }): Promise<SandboxResult> {
  run.onStarted?.(run.name);

  let timedOut = false;
  let aborted = false;
  const kill = () => void exec("docker", ["kill", run.name]);
  const timer = setTimeout(() => {
    timedOut = true;
    kill();
  }, run.timeoutMs);
  const onAbort = () => {
    aborted = true;
    kill();
  };
  run.signal?.addEventListener("abort", onAbort, { once: true });
  if (run.signal?.aborted) onAbort();
  let stuck: string | null = null;
  const follower = run.onLine ? followLogs(run.name, run.onLine, (reason) => { stuck = reason; kill(); }) : null;

  // An outer deadline: the kill above asks the container to stop; if the daemon never
  // reports it gone, this call must still return so the slot is freed.
  const waited = await exec("docker", ["wait", run.name], { timeoutMs: run.timeoutMs + WAIT_GRACE_MS });
  clearTimeout(timer);
  run.signal?.removeEventListener("abort", onAbort);
  follower?.kill("SIGKILL");

  const transcriptPath = join(run.runDir, "transcript.log");
  const logs = await exec("docker", ["logs", run.name]);
  await writeFile(transcriptPath, redact(logs.stdout + logs.stderr));
  const ordered = await exec("sh", orderedLogsArgs(run.name));
  await exec("docker", ["rm", "-f", run.name]);
  // From here a reader takes these lines from the file, under the numbers it gave them live.
  listed.keeping();
  await keepRunLog(run.runDir, ordered.code === 0 ? ordered.stdout : "", redact).catch((error: unknown) => console.error(`could not keep the log of ${run.name}`, error));

  const exitCode = waited.code === 0 ? Number(waited.stdout.trim()) : null;
  return { exitCode, timedOut, aborted, stuck, transcriptPath };
}

/** Streams the container's stdout line by line into `onLine`; the first reason it returns
 *  goes to `onStuck` once. Returns the follower process, to kill when the run is over. */
function followLogs(name: string, onLine: (line: string) => string | null, onStuck: (reason: string) => void) {
  const child = spawn("docker", ["logs", "-f", name], { stdio: ["ignore", "pipe", "ignore"] });
  let buffer = "";
  let done = false;
  child.stdout.on("data", (chunk: Buffer) => {
    if (done) return;
    buffer += chunk.toString();
    const lines = buffer.split("\n");
    buffer = lines.pop() ?? "";
    for (const line of lines) {
      const reason = onLine(line);
      if (reason) {
        done = true;
        onStuck(reason);
        return;
      }
    }
  });
  child.on("error", () => {});
  return child;
}

/** One command run in the stage image over a worktree: a project's own checks (verify Step
 *  A, the locked-test replay). On the host they would run against node_modules a Linux
 *  container installed, with Linux binaries in them. */
export interface SandboxExec {
  name: string;
  image: string;
  worktree: string;
  /** CPUs and memory; absent, the defaults. */
  limits?: SandboxSize;
  argv: string[];
  /** As for a stage: the host user, so what the check writes into the worktree stays the host's. */
  user?: string | null;
  /** The only env the command sees besides HOME and TMPDIR; never the host's. */
  env?: Record<string, string>;
  /** The repo's cache volume, as for a stage. */
  cacheVolume?: string;
  /** Who a commit the check makes is by: a suite that commits in a scratch repo needs one,
   *  and the container has no gitconfig. */
  gitIdentity?: { name: string; email: string } | null;
  /** The repo's services, started beside the check; `network` and `serviceEnv` once they are up. */
  services?: Record<string, ServiceSpec>;
  network?: string | null;
  serviceEnv?: Record<string, string>;
  serviceHosts?: ServiceHost[];
  /** The services are already up (the caller started them and owns their teardown): `services` then only names the aliases, and none is started or removed here. */
  servicesUp?: boolean;
  /** Secret values by name for this command only: files in `secretsDir`, mounted read-only at /run/luna-secrets, the command started through luna-env. */
  secrets?: Record<string, string>;
  /** The folder holding those files (`execInSandbox` makes it and removes it); required when there are secrets, so a value never falls back to `-e`. */
  secretsDir?: string;
  /** The list the check may reach, as for a stage; `execInSandbox` opens and removes the network. */
  egress?: { allow: readonly string[]; allowPrivate: readonly string[]; proxyImage: string };
  /** The check's card network and any more networks to join, as for a stage. */
  cardNetwork?: CardNetwork;
  alsoJoin?: string[];
  /** A linked worktree's `.git` file, mounted read-only over `/work/.git` so the check cannot repoint it. */
  gitFile?: string;
  /** Verify's own cache (`verifyCacheVolume`): the volume mounted at /vcache and the variables pointing the repository's tools into it. Set only by `sandboxExecutor` for a check Verify asked a cache for; a stage (`SandboxRun`) has no such field. */
  verifyCache?: { volume: string; env: Record<string, string> };
}

/** Git config every container gets by env: the mounted worktree is another user's to git,
 *  and there is no key to sign with. */
const GIT_CONFIG_ENV = [
  "GIT_CONFIG_COUNT=2",
  "GIT_CONFIG_KEY_0=safe.directory",
  "GIT_CONFIG_VALUE_0=*",
  "GIT_CONFIG_KEY_1=commit.gpgsign",
  "GIT_CONFIG_VALUE_1=false",
];

const identityEnv = (identity: { name: string; email: string } | null | undefined): string[] =>
  identity
    ? ["AUTHOR", "COMMITTER"].flatMap((who) => ["-e", `GIT_${who}_NAME=${identity.name}`, "-e", `GIT_${who}_EMAIL=${identity.email}`])
    : [];

/** The `docker run` argument list for one command. Pure. */
export function sandboxExecArgs(run: SandboxExec): string[] {
  const [command, ...rest] = run.argv;
  const args = ["run", "--rm", "--name", run.name, "--label", `${CONTAINER_LABEL}=1`];
  args.push(...INIT_ARGS, "--read-only", "--tmpfs", `/tmp:rw,exec,size=${tmpfsSizeMb(run.limits)}m`, "--security-opt", "no-new-privileges", ...HARDEN_ARGS, ...sandboxLimits(run.limits));
  const user = run.user === undefined ? hostUser() : run.user;
  if (user) args.push("--user", user);
  args.push("-e", "HOME=/tmp", "-e", "TMPDIR=/tmp", ...COREPACK_ENV.flatMap((env) => ["-e", env]), ...TELEMETRY_OFF_ENV.flatMap((env) => ["-e", env]), ...blankedEnv(), ...GIT_CONFIG_ENV.flatMap((env) => ["-e", env]), ...identityEnv(run.gitIdentity));
  for (const [key, value] of Object.entries(run.env ?? {})) args.push("-e", `${key}=${value}`);
  const hasSecrets = Object.keys(run.secrets ?? {}).length > 0;
  // After the repository's own env: the names it asked a cache for take the machine's folder in the volume.
  if (run.verifyCache) args.push("-v", `${run.verifyCache.volume}:${VCACHE_DIR}`, ...Object.entries(run.verifyCache.env).flatMap(([key, value]) => ["-e", `${key}=${value}`]));
  if (hasSecrets && !run.secretsDir) throw new Error("sandboxExecArgs: secrets need a secretsDir, they are never passed as -e");
  if (hasSecrets) args.push(...secretsMount(run.secretsDir!));
  args.push(...cacheArgs(run.cacheVolume));
  args.push(...networkArgs(run.network, run.serviceEnv, false, run.cardNetwork, run.alsoJoin, Object.keys(run.services ?? {}), run.serviceHosts));
  // Writable: a test runner writes its cache next to the code (node_modules/.vite, go's are on the tmpfs).
  args.push("-v", `${run.worktree}:/work`);
  // Later mounts shadow earlier ones: the pointer file stays the machine's.
  if (run.gitFile) args.push("-v", `${run.gitFile}:/work/.git:ro`);
  if (hasSecrets) args.push("-w", "/work", "--entrypoint", LUNA_ENV, run.image, command!, ...rest);
  else args.push("-w", "/work", "--entrypoint", command!, run.image, ...rest);
  return args;
}

/** Runs the command and resolves with its exit code and output. A timeout or abort kills the
 *  docker client; the container is then removed by name, so it never outlives the call. */
export async function execInSandbox(
  run: SandboxExec,
  options: { signal?: AbortSignal; timeoutMs?: number } = {},
  given: Partial<RunDeps> = {},
): Promise<ExecResult & { blocked?: BlockedRow[] }> {
  const deps: RunDeps = { ...HOST_DEPS, ...given };
  await deps.checkSeccomp();
  if (run.limits?.runtime) await deps.checkRuntime?.(run.limits.runtime);
  await ensureCacheWritable(deps, run.cacheVolume, (run.user === undefined ? hostUser() : run.user) ?? undefined, run.image);
  if (run.verifyCache) await ensureCacheWritable(deps, run.verifyCache.volume, (run.user === undefined ? hostUser() : run.user) ?? undefined, run.image, VCACHE_DIR);
  const own = !run.cardNetwork && run.egress ? await deps.openCardNetwork(run.name, run.egress, { proxyImage: run.egress.proxyImage }) : null;
  const card = run.cardNetwork ?? own;
  const folder = run.secrets && Object.keys(run.secrets).length > 0 ? await makeSecretFolder(run.secrets).catch(async (error) => { await own?.teardown(); throw error; }) : null;
  try {
    const services = run.servicesUp
      ? { network: run.network ?? null, env: run.serviceEnv ?? {}, hosts: run.serviceHosts ?? [], teardown: async () => {} }
      : await deps.startServices(run.name, run.services ?? {}, { harden: serviceHardeningOf(run.limits), ...(card ? { network: { name: card.name, dns: card.dns } } : {}) });
    try {
      // What the project's own commands print is theirs to choose: only its tail is kept.
      const result = await deps.exec("docker", sandboxExecArgs({ ...run, ...(card ? { cardNetwork: card } : {}), ...(folder ? { secretsDir: folder.dir } : {}), network: services.network, serviceEnv: services.env, serviceHosts: services.hosts }), { ...options, outputCap: OUTPUT_CAP });
      await deps.exec("docker", ["rm", "-f", run.name]);
      const redact = secretRedactor(run.secrets ?? {});
      const redactHost = hostRedactor(run.secrets ?? {});
      const clean = run.secrets ? { ...result, stdout: redact(result.stdout), stderr: redact(result.stderr) } : result;
      return own ? { ...clean, blocked: ((await own.blocked()) as BlockedRow[]).map((row) => ({ ...row, host: redactHost(row.host) })) } : clean;
    } finally {
      await services.teardown();
    }
  } finally {
    await folder?.remove();
    await own?.teardown();
  }
}

/** An `exec` for the stages that run a project's checks: same signature as the host one,
 *  `cwd` is the worktree, and only HARDNESS_* env and the git identity (GIT_AUTHOR_*,
 *  GIT_COMMITTER_*) reach the container. The cache volume is the repo's: task worktrees live
 *  at `<worktreesDir>/<repo>/task-…`, so the parent names it. */
/** An egress list with `extra` names added; none, the list as it was. */
function withAllow<T extends { allow: readonly string[] }>(egress: T, extra: readonly string[] | undefined): T {
  return extra && extra.length > 0 ? { ...egress, allow: [...new Set([...egress.allow, ...extra])] } : egress;
}

export function sandboxExecutor(
  images: {
    machine: string;
    imageOf: (repoPath: string) => Promise<string>;
    /** The list a check of this repository may reach (`egressPolicy`, kind `check`); absent, the check joins an ordinary bridge. */
    egress?: (repoPath: string | undefined) => Promise<{ allow: readonly string[]; allowPrivate: readonly string[]; proxyImage: string }>;
    /** The repository's own `sandbox.cpu` and `sandbox.memory_gb`; absent, the defaults. */
    limitsOf?: (repoPath: string | undefined, trust?: "trusted" | "untrusted") => Promise<SandboxSize>;
    /** The non-secret env the repository's devcontainer names (`containerEnv`), for its own commands; HARDNESS_ variables the caller passes win. */
    containerEnvOf?: (repoPath: string) => Promise<Record<string, string>>;
    /** The owner's store of this repository's scoped secrets; a check gets only the names it declares. */
    secrets?: SecretStore;
  },
  run: typeof execInSandbox = execInSandbox,
  given: Partial<RunDeps> = {}) {
  const deps: RunDeps = { ...HOST_DEPS, ...given };
  const one = async (
    command: string,
    args: string[],
    options: ExecOptions = {},
    shared?: SharedRun,
  ): Promise<ExecResult & { blocked?: BlockedRow[] }> => {
    if (!options.cwd) throw new Error("sandboxExecutor needs cwd: the worktree to mount");
    // The image is the repository's, named by the caller: never guessed from the folder. No repository, the machine's image.
    // A caller that already chose the image for its whole stage hands it in (`image`): it is not resolved a second time.
    const image = options.image ?? (options.repoPath ? await images.imageOf(options.repoPath) : images.machine);
    const env: Record<string, string> = options.repoPath && images.containerEnvOf ? { ...(await images.containerEnvOf(options.repoPath)) } : {};
    const identity: Record<string, string> = {};
    for (const [key, value] of Object.entries(options.env ?? {})) {
      if (typeof value !== "string") continue;
      if (key.startsWith("HARDNESS_")) env[key] = value;
      if (key.startsWith("GIT_AUTHOR_") || key.startsWith("GIT_COMMITTER_")) identity[key] = value;
    }
    const gitIdentity =
      identity.GIT_AUTHOR_NAME && identity.GIT_AUTHOR_EMAIL ? { name: identity.GIT_AUTHOR_NAME, email: identity.GIT_AUTHOR_EMAIL } : null;
    let secrets: Record<string, string> | undefined;
    if (options.secrets && options.secrets.length > 0) {
      if (!images.secrets || !options.repoPath) throw new SecretsMissingError(options.secrets.map((name) => ({ name, reason: "no secrets store is configured" })), "(no secrets store)");
      const loaded = await images.secrets.load(options.repoPath, options.secrets);
      if (loaded.missing.length > 0) throw new SecretsMissingError(loaded.missing, images.secrets.folder(options.repoPath));
      secrets = loaded.values;
    }
    const size = images.limitsOf ? await images.limitsOf(options.repoPath, options.trust) : undefined;
    // Verify's own cache: only for a check whose caller asked (Verify's, never Build's), only the names that can be variables, each at its own folder in the volume.
    const cacheNames = (options.verifyCache?.names ?? []).filter((name) => secretNameProblem(name) === null);
    const verifyCache = options.verifyCache && cacheNames.length > 0 ? { volume: verifyCacheVolume(options.verifyCache.card, options.verifyCache.role), env: Object.fromEntries(cacheNames.map((name) => [name, `${VCACHE_DIR}/${name}`])) } : undefined;
    const result = await run(
      {
        ...(secrets ? { secrets } : {}),
        name: `hardness-check-${randomUUID().slice(0, 8)}`,
        image,
        worktree: options.cwd,
        ...(isFile(join(options.cwd, ".git")) ? { gitFile: join(options.cwd, ".git") } : {}),
        argv: [command, ...args],
        env,
        // A file not yet on disk (the setup proposal, a file being proved) adds its own `sandbox.egress.allow` on top of the machine's list.
        // In a session the network is the session's: it was opened once, with the list, for every check of the pass.
        ...(images.egress && !shared ? { egress: withAllow(await images.egress(options.repoPath), options.egressAllow) } : {}),
        // A check that runs beside another container (Verify's steady checks beside its reviewer) takes a share of the size, not all of it again.
        ...(size ? { limits: options.share ? { ...size, cpu: Math.max(1, Math.round(size.cpu * options.share.cpu)), memoryGb: Math.max(1, Math.round(size.memoryGb * options.share.memory)) } : size } : {}),
        gitIdentity,
        services: options.services,
        cacheVolume: cacheVolumeFor(options.repoPath ?? dirname(options.cwd), size?.cacheTrust),
        ...(verifyCache ? { verifyCache } : {}),
        ...(shared ? { ...(shared.card ? { cardNetwork: shared.card } : {}), servicesUp: true, network: shared.services.network, serviceEnv: shared.services.env, serviceHosts: shared.services.hosts } : {}),
      },
      { signal: options.signal, timeoutMs: options.timeoutMs },
    );
    return shared ? { ...result, blocked: await shared.fresh(hostRedactor(secrets ?? {})) } : result;
  };

  /** One pass of checks on one card network, with the repository's services started once: each check
   *  joins them instead of starting its own Postgres, network and proxy. `close` removes them. */
  const session = async (options: SessionOptions): Promise<ChecksSession> => {
    const spec = images.egress ? withAllow(await images.egress(options.repoPath), options.egressAllow) : null;
    const name = `hardness-checks-${randomUUID().slice(0, 8)}`;
    const size = images.limitsOf ? await images.limitsOf(options.repoPath, options.trust) : undefined;
    // The services start here, not through the sandbox: the daemon's seccomp filter and the size's runtime are asked for before anything starts.
    await deps.checkSeccomp();
    if (size?.runtime) await deps.checkRuntime?.(size.runtime);
    const card = spec ? await deps.openCardNetwork(name, spec, { proxyImage: spec.proxyImage }) : null;
    let services: Awaited<ReturnType<RunDeps["startServices"]>>;
    try {
      services = await deps.startServices(name, options.services, { harden: serviceHardeningOf(size), ...(card ? { network: { name: card.name, dns: card.dns } } : {}) });
    } catch (error) {
      await card?.teardown();
      throw error;
    }
    // The proxy lists everything it refused so far: a check is told only of what is new since the last.
    const seen = new Set<string>();
    const fresh = async (redactHost: (host: string) => string): Promise<BlockedRow[]> => {
      const rows = card ? ((await card.blocked()) as BlockedRow[]) : [];
      const added = rows.filter((row) => !seen.has(`${row.via}|${row.host}|${row.port}`));
      for (const row of added) seen.add(`${row.via}|${row.host}|${row.port}`);
      return added.map((row) => ({ ...row, host: redactHost(row.host) }));
    };
    let closed = false;
    return {
      exec: (command, args, execOptions) => one(command, args, { ...(options.trust ? { trust: options.trust } : {}), ...execOptions }, { card, services, fresh }),
      close: async () => {
        if (closed) return;
        closed = true;
        await services.teardown();
        await card?.teardown();
      },
    };
  };
  const exec = (command: string, args: string[], options: ExecOptions = {}): Promise<ExecResult & { blocked?: BlockedRow[] }> => one(command, args, options);
  return Object.assign(exec, { session });
}

type ExecOptions = { env?: NodeJS.ProcessEnv; cwd?: string; signal?: AbortSignal; timeoutMs?: number; services?: Record<string, ServiceSpec>; repoPath?: string; secrets?: string[]; image?: string; egressAllow?: readonly string[]; trust?: "trusted" | "untrusted"; /** Fractions (0 to 1) of the repository's CPUs and memory this check may take, for one that runs beside another container. */ share?: { cpu: number; memory: number }; /** Verify's own check cache: the names of the variables the repository's tools read for a cache folder, the card's folder (the volume's owner) and which role of Verify's checks this is. */ verifyCache?: { names: readonly string[]; card: string; role: VerifyCacheRole } };
export interface SessionOptions {
  cwd: string;
  repoPath?: string;
  /** The card's trust: its runtime, process limit and cache volume. */
  trust?: "trusted" | "untrusted";
  services: Record<string, ServiceSpec>;
  egressAllow?: readonly string[];
}
/** What a session hands each check: the network and the services it shares. */
interface SharedRun {
  card: CardNetwork | null;
  services: { network: string | null; env: Record<string, string>; hosts: ServiceHost[] };
  fresh: (redactHost: (host: string) => string) => Promise<BlockedRow[]>;
}
/** An exec that shares one network and one set of services with the others of its pass; `close` removes them. */
export interface ChecksSession {
  exec: (command: string, args: string[], options?: ExecOptions) => Promise<ExecResult & { blocked?: BlockedRow[] }>;
  close(): Promise<void>;
}

/** A step declares a secret the owner's store does not hold: nothing ran. The detail names the secret and the folder, never a value. */
export class SecretsMissingError extends Error {
  readonly detail: Record<string, unknown>;
  constructor(missing: ReadonlyArray<{ name: string; reason: string }>, folder: string) {
    const names = missing.map((m) => m.name);
    // A folder is the owner's old files; anything else names where the project's secrets are set now (Luna).
    const file = folder.startsWith("/");
    const reason = `the step declares secrets the machine cannot read: ${missing.map((m) => `${m.name} (${m.reason})`).join("; ")}; ${file ? `put each in ${folder}/<NAME> (mode 600)` : `set each in ${folder}`}`;
    super(reason);
    this.name = "SecretsMissingError";
    this.detail = { escalation: "env_broken", envBroken: true, step: "secrets", names, reason, options: [file ? `put the secret file(s) in ${folder}, then resume` : `set the secret(s) in ${folder}, then resume`] };
  }
}

const isFile = (path: string): boolean => {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
};

/** Removes stage containers a previous machine left behind: the stopped ones. A container still
 *  running is left for recover() to re-attach to, or to remove once it decides not to. */
export async function removeLeftoverContainers(): Promise<number> {
  const statuses = ["exited", "created", "dead"].flatMap((status) => ["--filter", `status=${status}`]);
  const listed = await exec("docker", ["ps", "-aq", "--filter", `label=${CONTAINER_LABEL}=1`, ...statuses]);
  const ids = listed.stdout.split("\n").filter(Boolean);
  if (ids.length > 0) await exec("docker", ["rm", "-f", ...ids]);
  return ids.length;
}

/** True while a container of that name is running. */
export async function containerRunning(name: string): Promise<boolean> {
  const inspected = await exec("docker", ["inspect", "-f", "{{.State.Running}}", name]);
  return inspected.code === 0 && inspected.stdout.trim() === "true";
}

/** Stops and removes one container by name; nothing happens when it is already gone. */
export async function removeContainer(name: string): Promise<void> {
  await exec("docker", ["rm", "-f", name]);
}

export async function imageExists(image: string): Promise<boolean> {
  return (await exec("docker", ["image", "inspect", image])).code === 0;
}

/** The id of a local image (`sha256:...`), the part of the environment a tag cannot pin; the tag itself when docker cannot say. */
export async function imageId(image: string): Promise<string> {
  const out = await exec("docker", ["image", "inspect", "--format", "{{.Id}}", image]);
  const id = out.stdout.trim();
  return out.code === 0 && id ? id : image;
}

/** One label of a local image; null when the image or the label is not there. */
export async function imageLabel(image: string, label: string): Promise<string | null> {
  const out = await exec("docker", ["image", "inspect", "--format", `{{index .Config.Labels "${label}"}}`, image]);
  const value = out.stdout.trim();
  return out.code === 0 && value ? value : null;
}
