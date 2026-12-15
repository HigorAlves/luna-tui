// The port to the sandbox: the docker containers a stage or a check runs in, their card networks and services, and the argument lists that start them.
// The adapter is `adapters/docker`. `APP_ALIAS` and `CACHE_DIR` are pure and live in `@hardness/domain`.
import type { GuardAnswer, GuardMode, GuardRequest, ServiceSpec, Severity } from "@hardness/contracts";

import type { LiveRuns } from "@application/ops/run-logs.ts";

import type { ExecResult, ProcessPort } from "./process.ts";
import type { EngineRelay, RunCredential, CredentialMount } from "./credentials.ts";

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

/** What a run asks of its stage guard. Mode `log` records and passes. Mode `block` replaces a call at or above the severity. The machine makes the journal folder. */
export interface GuardSpec {
  mode: Exclude<GuardMode, "off">;
  blockSeverity: Severity;
  journalDir: string;
  /** The judge this run's guard asks (RFC 0012): the machine's endpoint as the guard reaches it, and whether an error from it blocks. Absent, the guard has no judge. The run's key is a file in the guard's secrets folder. The caller writes it before the guard starts. */
  judge?: { url: string; failClosed: boolean };
}

/** The guard would not start or never listened. The stage must not run unguarded, so the card escalates as env_broken. */
export class GuardStartError extends Error {
  readonly reason: string;
  constructor(reason: string) {
    super(`the stage guard did not start: ${reason}`);
    this.name = "GuardStartError";
    this.reason = reason;
  }
}

/** One run's entry to the judge for the factory's guard requests (RFC 0012, Track C). Its calls count with the run's SafeAgents token. */
export interface RunGuardJudge {
  /** `taskText` is the machine's own copy of the task, never the container's. The answer is always a verdict. */
  review(request: GuardRequest, taskText: string): Promise<Omit<GuardAnswer, "requestHash">>;
  /** Ends the run's hold on the count. Call it once, when the run ends. */
  close(): void;
}

/** Where the container mounts the judge's answers, read-only (RFC 0012). The machine writes each answer into a host folder of the run's own. `context.guard.answers` holds this path. */
export const GUARD_ANSWERS_MOUNT = "/guard-answers";

/** One call the guard judged, as a card event needs it. Nothing of the call's arguments or the ticket is kept.
 *  `source` says which layer judged it: SafeAgents' guard, the factory's own tool-call guard, or the machine's scan of a bridged tool call. `judge` is the machine's judge verdict, for the factory's entries. */
export type GuardEntry = {
  id: number;
  verdict: "blocked" | "flagged" | "suspicious";
  tool: string;
  signals: { id: string; severity: "low" | "medium" | "high" | "critical"; title: string }[];
  reason: string | null;
  source: "safeagents" | "factory" | "machine";
  judge?: "allow" | "block" | "timeout" | "declined" | "none";
};
/** What a guard journal held: its entries, the lines skipped as malformed, and whether the file was cut at the read cap. */
export type GuardJournal = { entries: GuardEntry[]; skipped: number; truncated: boolean };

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
  /** The stage guard between this run and the engine relay (RFC 0012): its mode, severity, journal folder and the machine's own guard image. It runs only when the credential has a relay and the mode is not off. The run's card network then starts one guard and removes it with the network. */
  guard?: Omit<GuardSpec, "mode" | "judge"> & { mode: GuardMode; image: string; /** The judge this run's guard asks: its URL, whether an error blocks, the run's key and how to take the key back. The key is a secret file, never an argument. */ judge?: NonNullable<GuardSpec["judge"]> & { token: string; revoke(): void } };
  /** The host folder where the machine writes the judge's answers (RFC 0012). The container mounts it read-only at `GUARD_ANSWERS_MOUNT`; the factory reads answers only from there. The caller makes the folder and removes it when the run ends. */
  guardAnswers?: string;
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

export interface SandboxResult {
  exitCode: number | null;
  timedOut: boolean;
  aborted: boolean;
  /** Why `onLine` stopped the run, when it did. */
  stuck?: string | null;
  transcriptPath: string;
  /** What the run's proxy refused (untrusted text, flattened); absent for a run with no card network. */
  blocked?: BlockedRow[];
  /** Where the run's stage guard wrote its journal (a host path), when it had one. */
  guard?: { journalPath: string };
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
  /** Join no network at all (`--network none`): for a command that must reach nothing (an eval's grader over code a model wrote). Ignored when a service or card network is given, as for a stage. */
  networkNone?: boolean;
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

/** An exec that shares one network and one set of services with the others of its pass; `close` removes them. */
export interface ChecksSession {
  exec: (command: string, args: string[], options?: CheckExecOptions) => Promise<ExecResult & { blocked?: BlockedRow[] }>;
  close(): Promise<void>;
}

export interface SessionOptions {
  cwd: string;
  repoPath?: string;
  /** The card's trust: its runtime, process limit and cache volume. */
  trust?: "trusted" | "untrusted";
  services: Record<string, ServiceSpec>;
  egressAllow?: readonly string[];
}

export type CheckExecOptions = { env?: NodeJS.ProcessEnv; cwd?: string; signal?: AbortSignal; timeoutMs?: number; idleTimeoutMs?: number; services?: Record<string, ServiceSpec>; repoPath?: string; secrets?: string[]; image?: string; egressAllow?: readonly string[]; trust?: "trusted" | "untrusted"; /** Fractions (0 to 1) of the repository's CPUs and memory this check may take, for one that runs beside another container. */ share?: { cpu: number; memory: number }; /** Verify's own check cache: the names of the variables the repository's tools read for a cache folder, the card's folder (the volume's owner) and which role of Verify's checks this is. */ verifyCache?: { names: readonly string[]; card: string; role: VerifyCacheRole } };

export type VerifyCacheRole = "change" | "base";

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

/** What `runSandbox` and `execInSandbox` call out to; the host's by default, a fake in a test. */
export interface RunDeps {
  exec: ProcessPort["exec"];
  execOrThrow: ProcessPort["execOrThrow"];
  startServices: SandboxPort["startServices"];
  openCardNetwork: SandboxPort["openCardNetwork"];
  findCardNetwork: (runName: string, exec?: DockerExec) => Promise<CardNetwork | null>;
  /** Throws `SeccompUnavailableError` when the daemon has no seccomp filter: no container starts on it. */
  checkSeccomp: () => Promise<void>;
  /** Throws `RuntimeUnavailableError` when the daemon lacks the runtime the size names (`--runtime`); asked only for a runtime other than runc. */
  checkRuntime?: (runtime: string) => Promise<void>;
  /** Why an image is not the stage guard, or null. The adapter asks before the first guarded run. A missing image is a `GuardStartError`. */
  guardImageProblem: (image: string) => Promise<string | null>;
  /** Where a run is listed while its container is waited on. */
  live?: LiveRuns;
}

/** What the proxy refused, one row per (host, port, via). The host is untrusted text, flattened. */
export interface BlockedRow {
  host: string;
  port: number;
  via: "connect" | "http" | "dns";
  reason: string;
  count: number;
}

export interface CardNetwork {
  name: string;
  /** The run's stage guard, when it has one: where it listens and where its journal will be. */
  guard?: { address: string; port: number; journalPath: string };
  /** The address of the proxy on this network (its refusing resolver too), or 127.0.0.1 when there is none. */
  dns: string;
  /** The `docker run` arguments that put a container on this network: `--network`, `--dns`, and the proxy variables when there is a proxy. */
  containerArgs(aliases?: string[]): string[];
  /** What the proxy refused so far. */
  blocked(): Promise<BlockedRow[]>;
  /** Removes the proxy and the network; safe to call twice. */
  teardown(): Promise<void>;
}

export interface OpenOptions {
  exec?: DockerExec;
  /** The machine's own runner image, where the proxy file is. */
  proxyImage: string;
  /** The machine's own guard image (`RUNNER_GUARD_IMAGE`). The spec needs it when it asks for a guard. */
  guardImage?: string;
  /** The `uid:gid` the guard runs as: the machine's user, so the machine can read the 0600 journal. */
  guardUser?: string | undefined;
  bridge?: string;
  pollMs?: number;
  readyTimeoutMs?: number;
}

export type DockerExec = (command: string, args: string[]) => Promise<ExecResult>;

/** The daemon cannot make the isolated network: no fallback to a weaker one, the card is escalated as env_broken. */
export class EgressUnsupportedError extends Error {
  constructor(detail: string) {
    super(`this Docker daemon cannot make an isolated network (${detail}); the sandbox's network needs Docker Engine 28.0 or newer (gateway mode "isolated", added in 28.0.0), or set MACHINE_EGRESS=off on the machine to run without the allow-list`);
    this.name = "EgressUnsupportedError";
  }
}

export interface ServiceSet {
  /** The docker network the run's container joins; null when there are no services. */
  network: string | null;
  /** What the services export, for the run's container. */
  env: Record<string, string>;
  /** Every name a container may reach a service by, with its address on the network: written to the container's /etc/hosts (`hostArgs`), because gVisor's netstack does not apply the redirects Docker's embedded DNS needs. */
  hosts: ServiceHost[];
  /** Removes the services and the network; safe to call twice. */
  teardown(): Promise<void>;
}

export interface ServiceHost {
  name: string;
  address: string;
}

/** What the machine policy adds to a service container: its process limit (at most 512), the seccomp profile it names, and the runtime for the card's trust (never runc). */
export interface ServiceHardening {
  pids?: number;
  seccomp?: string;
  runtime?: string;
  /** The bounded size of the container the services run beside: each service is capped at it (`--cpus`, `--memory`). */
  cpu?: number;
  memoryGb?: number;
}

export interface StartOptions {
  /** A card network that already exists (packages/adapters/src/docker/egress.ts): the services join it, with its resolver, and no network is made or removed here. */
  network?: { name: string; dns: string };
  exec?: (command: string, args: string[]) => Promise<ExecResult>;
  /** The machine policy's process limit, seccomp profile and runtime for these services. */
  harden?: ServiceHardening;
  readyTimeoutMs?: number;
  pollMs?: number;
  now?: () => number;
}

export interface AppSpec extends Pick<SandboxExec, "image" | "worktree" | "limits" | "cacheVolume" | "cardNetwork" | "services" | "serviceEnv" | "serviceHosts" | "user" | "secretsDir"> {
  name: string;
  /** The repository's container env; the app's own PORT and HOST win. */
  env?: Record<string, string>;
  command: string;
  port: number;
  /** Secret values by name: only the names are used here; the values are files in `secretsDir` (`makeSecretFolder`), started through luna-env. */
  secrets?: Record<string, string>;
}

/** The daemon does not list the runtime the machine policy names. */
export class RuntimeUnavailableError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "RuntimeUnavailableError";
  }
}

/** The daemon has no seccomp filter, or its default profile is `unconfined`. */
export class SeccompUnavailableError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SeccompUnavailableError";
  }
}

export interface SandboxPort {
  /** Runs one stage in a fresh container and deletes it afterwards; the worktree is mounted at /work, the input at /in, the results come back in /out. */
  runSandbox(run: SandboxRun, given?: Partial<RunDeps>): Promise<SandboxResult>;
  /** Runs one command in a check container beside the stage's services. */
  execInSandbox(run: SandboxExec, options?: { signal?: AbortSignal; timeoutMs?: number; idleTimeoutMs?: number }, given?: Partial<RunDeps>): Promise<ExecResult & { blocked?: BlockedRow[] }>;
  /** Starts every service on a fresh network and waits until each one's `ready` line exits 0. */
  startServices(runName: string, services: Record<string, ServiceSpec>, options?: StartOptions): Promise<ServiceSet>;
  /** Makes a run's card network and, when its list has an entry, the proxy on it. Throws `EgressUnsupportedError` when the daemon cannot make the isolated network. */
  openCardNetwork(runName: string, spec: { allow: readonly string[]; allowPrivate: readonly string[]; relay?: EngineRelay; /** A guard between the stage and the relay. It needs the relay. */ guard?: GuardSpec }, options: OpenOptions): Promise<CardNetwork>;
  /** The stage guard's journal at a path, read as untrusted input. A bad or missing file is an empty journal. */
  readGuardJournal(path: string): Promise<GuardJournal>;
  /** The factory's own tool-call guard calls, from the run's `events.jsonl` in its out folder, read as untrusted input. A bad or missing file is an empty journal. */
  readGuardCalls(outDir: string): Promise<GuardJournal>;
  /** A network with no proxy and no list, for a run that needs neither. */
  openPlainNetwork(runName: string, options?: { exec?: DockerExec }): Promise<CardNetwork>;
  containerRunning(name: string): Promise<boolean>;
  removeContainer(name: string): Promise<void>;
  /** The docker volume holding one repo's caches. */
  cacheVolumeFor(repoPath: string, trust?: "trusted" | "untrusted"): string;
  /** The uid:gid a stage or check container runs as. */
  hostUser(): string | undefined;
  /** What the services beside a container take from its size. */
  serviceHardeningOf(asked: SandboxSize | undefined): ServiceHardening;
  /** The folder of secret files a command is started through (`<dir>/<NAME>`, mounted read-only); `remove` deletes it. */
  makeSecretFolder(values: Readonly<Record<string, string>>, owner?: string | null): Promise<{ dir: string; remove(): Promise<void> }>;
  /** The `docker run` argument list for one check container. Pure. */
  sandboxExecArgs(run: SandboxExec): string[];
  /** The `docker run` argument list for the app the browser run reads. Pure. */
  appArgs(spec: AppSpec): string[];
  /** The `docker exec` arguments that probe the app's port from inside its container. */
  probeArgs(container: string, port: number, path: string): string[];
}
