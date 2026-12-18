// The image a repository's stages run in: the machine's own, or one built for the repository from the base its own
// luna.yaml names (`sandbox.image.base`) with the machine's layer on top. The base is checked first (a plain reference,
// Linux, glibc, the host's architecture); a base that fails is refused with the reason and the repository runs on the
// machine's image. A build that fails throws `RepoImageError`, whose reason is untrusted text, flattened and capped.
import { imageSpecOf, repoImageTag, toolchainFindings, toolchainProbe } from "@hardness/domain/sandbox";
import { safe } from "@hardness/domain/shared";
import { isDockerfileKey } from "@hardness/domain/sandbox";
import type { RepoDockerfile } from "./repo-image-source.ts";

export interface ImageBuildSpec {
  tag: string;
  base: string;
  baseDigest: string;
  machineImage: string;
  layerKey: string;
  signal?: AbortSignal;
}

/** The docker side, behind a port: `packages/adapters/src/docker/image-build.ts` is the real one. */
export interface ImageDocker {
  /** The key of the machine's layer: the label of the machine's image. */
  layerKey(machineImage: string): Promise<string>;
  /** Pulls the base and checks it: Linux, glibc, the host's architecture. */
  checkBase(base: string, signal?: AbortSignal, toolchains?: Record<string, string>, options?: { local?: boolean }): Promise<{ ok: true; digest: string; toolchainWarnings?: string[] } | { ok: false; reason: string }>;
  exists(tag: string): Promise<boolean>;
  /** The id of a local image; null when docker has none. A moved tag has a new id. */
  imageId(image: string): Promise<string | null>;
  /** Runs the toolchain probe of the declared tools in the image: no pull, no network, read-only. A docker error or a time out is `ok: false`, never a throw. */
  probeToolchains(image: string, toolchains: Record<string, string>, signal?: AbortSignal): Promise<{ ok: true; output: string } | { ok: false; reason: string }>;
  build(spec: ImageBuildSpec): Promise<{ ok: true } | { ok: false; log: string }>;
  /** Builds an approved Dockerfile of the repository on the default network (no secrets, no credentials); the log comes back either way. */
  buildDockerfile(spec: DockerfileBuildSpec): Promise<{ ok: true; log: string } | { ok: false; log: string }>;
}

export interface DockerfileBuildSpec {
  tag: string;
  /** The approved key: kept as a label on the image. */
  key: string;
  /** The approved bytes; a build runs these, not what the repository holds by then. */
  text: string;
  /** The approved Dockerfile's own .dockerignore, written beside the built copy so BuildKit reads it. */
  ignore?: string;
  /** The context is exported from `commit` of the repository (`git archive`): the default branch's, never the working tree. `contextRel` is `.` for the root. */
  repoPath: string;
  commit: string;
  contextRel: string;
  args: Record<string, string>;
  signal?: AbortSignal;
}

/** What happened to a repository's image, for the card that needed it (`taskId`): a row on its stream. Text is flattened and capped. */
export type RepoImageEvent = { taskId?: string; repoPath: string } & (
  | { kind: "image.build_started"; base: string }
  | { kind: "image.built"; image: string; base: string }
  | { kind: "image.refused"; base?: string; reason: string }
  /** A base the repository names that no person approved for it: not pulled, not built (a machine-only kind: a stage's own events are stored under `stage.`). */
  | { kind: "image.base_pending"; base: string }
  | { kind: "image.build_failed"; base: string; reason: string }
  /** A Dockerfile the repository builds from that no person approved (this exact content): not built. */
  | { kind: "image.dockerfile_pending"; path: string; key: string }
  /** An approved Dockerfile was built, on the default network; `log` is the capped tail of the build. */
  | { kind: "image.dockerfile_built"; image: string; path: string; log: string }
);

/** Why a repository runs on the image it does: `own_base` is its own base (or built Dockerfile); the others ran on the machine's image. */
export type ImageWhy = "no_base" | "pending" | "refused" | "build_failed" | "own_base";

export interface ToolchainCheck {
  /** Lines that end a card: a tool the image lacks, or a version that differs at the pin's precision. */
  stop: string[];
  note: string[];
  why: ImageWhy;
  /** The base the repository names, when it names one. */
  base?: string;
  /** Why a refused or failed base could not be used. */
  reason?: string;
}

export interface RepoImagesDeps {
  machineImage: string;
  /** The repository's `sandbox.image`, from its own luna.yaml as the machine already reads policy. */
  imageOf: (repoPath: string) => Promise<{ base?: string | null; dockerfile?: Pick<RepoDockerfile, "path" | "commit" | "contextRel" | "args" | "text" | "ignore" | "key"> | null } | undefined>;
  /** The repository's `toolchains` from luna.yaml; the probe checks the image against them. */
  toolchainsOf?: (repoPath: string) => Promise<Record<string, string>>;
  slugOf: (repoPath: string) => string;
  docker: ImageDocker;
  /** The bases a person approved, per repository and exact reference; a base without it is neither pulled nor built. */
  approvals: { isApproved(repoPath: string, base: string): Promise<boolean>; /** Every reference and `dockerfile=` key approved for the repository. */ list?(repoPath: string): Promise<string[]> };
  /** How long a repository's resolved image is trusted before its base is looked at again (a floating tag moves). Default ten minutes. */
  ttlMs?: number;
  now?: () => number;
  onEvent?: (event: RepoImageEvent) => void;
}

export interface RepoImages {
  /** The image the repository's stages run in, built first when it names a base and has none yet. */
  ensure(repoPath: string, signal?: AbortSignal, taskId?: string): Promise<{ image: string }>;
  /** The reference the repository names that is waiting for a person; null when it names none, or its base is approved. */
  pending(repoPath: string): Promise<string | null>;
  /** The Dockerfile the repository builds from that waits for a person (`changed`: an earlier one was approved); null when it names none, or it is approved. */
  pendingDockerfile(repoPath: string): Promise<{ path: string; key: string; changed: boolean } | null>;
  /** A person approved the base the repository names now: what was remembered of its refusals and failures is forgotten. */
  approved(repoPath: string): void;
  /** What the last probes found wrong with its `toolchains` (stop and note lines); empty when nothing, or not probed yet. */
  warnings(repoPath: string): string[];
  /** Checks the `toolchains` of the settings against the image the repository runs in: its own base, else the machine's image. Probes once per image and toolchains. A probe that fails is a note, never a stop. Call it after `ensure`. */
  toolchainCheck(repoPath: string, signal?: AbortSignal): Promise<ToolchainCheck>;
  /** What this machine knows of the repository's own image: its tag, when it was built here, the last failure; null when it has none. */
  status(repoPath: string): { image: string; builtAt: string | null; lastFailure: string | null } | null;
}

export class RepoImageError extends Error {
  constructor(readonly reason: string) {
    super(reason);
    this.name = "RepoImageError";
  }
}

const REASON_CAP = 800;
const TAIL_LINES = 12;

/** The tail of a build log as one safe line: the reason is at the end, the rest is noise. */
export function logTail(log: string): string {
  const tail = log.trimEnd().split("\n").slice(-TAIL_LINES).join("\n");
  const flat = safe(tail);
  return flat.length > REASON_CAP ? `...${flat.slice(-REASON_CAP)}` : flat;
}

export function repoImages(deps: RepoImagesDeps): RepoImages {
  const resolved = new Map<string, { base: string; image: string; at: number; baseRef: string }>();
  /** Why the last `ensure` chose its image, and the reference a probe of that choice runs in. */
  const chose = new Map<string, { why: ImageWhy; base?: string; reason?: string; probeIn: string }>();
  const found = new Map<string, string[]>();
  const probed = new Map<string, Promise<{ ok: true; output: string } | { ok: false; reason: string }>>();
  /** A refusal or a failure of one base for one repository, remembered for a while so every stage, check and graph build does not pull again. */
  const memory = new Map<string, { at: number; refusal: string } | { at: number; failure: string }>();
  const waiting = new Set<string>();
  const warned = new Map<string, string[]>();
  const machineWhy = (repoPath: string, why: ImageWhy, extra: { base?: string; reason?: string } = {}) => {
    chose.set(repoPath, { why, ...extra, probeIn: deps.machineImage });
    return { image: deps.machineImage };
  };
  const queues = new Map<string, Promise<unknown>>();
  const now = deps.now ?? Date.now;
  const ttl = deps.ttlMs ?? 10 * 60_000;
  const statuses = new Map<string, { image: string; builtAt: string | null; lastFailure: string | null }>();
  const emit = (event: RepoImageEvent) => deps.onEvent?.(event);
  const keyOf = (repoPath: string, base: string) => `${repoPath}\0${base}`;
  /** One queue per base: a slow registry holds up the repositories that name it, not the others. */
  const queued = <T>(base: string, job: () => Promise<T>): Promise<T> => {
    const run = (queues.get(base) ?? Promise.resolve()).then(job, job);
    const tail = run.catch(() => undefined);
    queues.set(base, tail);
    void tail.then(() => queues.get(base) === tail && queues.delete(base));
    return run;
  };
  /** The caller stops waiting when it is aborted; the job itself carries on for whoever else asked. */
  const abortable = <T>(promise: Promise<T>, signal?: AbortSignal): Promise<T> => {
    if (!signal) return promise;
    return new Promise<T>((resolve, reject) => {
      const onAbort = () => reject(Object.assign(new Error("stopped while waiting for the repository's image"), { name: "AbortError" }));
      if (signal.aborted) return onAbort();
      signal.addEventListener("abort", onAbort, { once: true });
      promise.then(resolve, reject).finally(() => signal.removeEventListener("abort", onAbort));
    });
  };

  return {
    status: (repoPath) => statuses.get(repoPath) ?? null,
    warnings: (repoPath) => [...new Set([...(warned.get(repoPath) ?? []), ...(found.get(repoPath) ?? [])])],
    async toolchainCheck(repoPath, signal) {
      if (!chose.has(repoPath)) await this.ensure(repoPath, signal).catch((error) => (error instanceof RepoImageError ? undefined : Promise.reject(error)));
      const { probeIn, ...why } = chose.get(repoPath) ?? { why: "no_base" as const, probeIn: deps.machineImage };
      const toolchains = (await deps.toolchainsOf?.(repoPath).catch(() => undefined)) ?? {};
      const result = (stop: string[], note: string[]): ToolchainCheck => {
        found.set(repoPath, [...stop, ...note].map((line) => safe(line).slice(0, 400)));
        return { stop, note, ...why };
      };
      if (!toolchainProbe(toolchains)) return result([], []);
      // The id changes when a tag moves, so a new image is probed again.
      const key = `${(await deps.docker.imageId(probeIn).catch(() => null)) ?? probeIn}\0${JSON.stringify(Object.entries(toolchains).sort(([a], [b]) => (a < b ? -1 : 1)))}`;
      let probe = probed.get(key);
      if (!probe) {
        probe = deps.docker.probeToolchains(probeIn, toolchains, signal).catch((error: unknown) => ({ ok: false as const, reason: error instanceof Error ? error.message : String(error) }));
        probed.set(key, probe);
      }
      const out = await probe;
      if (!out.ok) {
        probed.delete(key);
        return result([], [`toolchains: the probe did not run (${safe(out.reason).slice(0, 200)}), so the image is not checked`]);
      }
      const { stop, note } = toolchainFindings(toolchains, out.output);
      return result(stop, note);
    },
    approved(repoPath) {
      chose.delete(repoPath);
      for (const key of [...memory.keys()]) if (key.startsWith(`${repoPath}\0`)) memory.delete(key);
      resolved.delete(repoPath);
    },
    async pending(repoPath) {
      const spec = imageSpecOf(await deps.imageOf(repoPath));
      return spec.kind === "repo" && !(await deps.approvals.isApproved(repoPath, spec.base)) ? spec.base : null;
    },
    async pendingDockerfile(repoPath) {
      const source = await deps.imageOf(repoPath);
      const df = imageSpecOf(source).kind === "machine" ? source?.dockerfile : null;
      if (!df || (await deps.approvals.isApproved(repoPath, df.key))) return null;
      const changed = ((await deps.approvals.list?.(repoPath)) ?? []).some(isDockerfileKey);
      return { path: df.path, key: df.key, changed };
    },
    async ensure(repoPath, signal, taskId) {
      const at = { repoPath, ...(taskId ? { taskId } : {}) };
      const source = await deps.imageOf(repoPath);
      const spec = imageSpecOf(source);
      // A named base wins over a Dockerfile.
      const df = spec.kind === "machine" ? (source?.dockerfile ?? null) : null;
      if (spec.kind === "machine" && !df) return machineWhy(repoPath, "no_base");
      if (spec.kind === "refused") {
        emit({ ...at, kind: "image.refused", reason: safe(spec.reason) });
        return machineWhy(repoPath, "refused", { reason: safe(spec.reason) });
      }
      // What names the image: a base's reference, or the key of an approved Dockerfile.
      const name = df ? df.key : spec.kind === "repo" ? spec.base : "";
      const label = df ? `Dockerfile ${df.path}` : name;
      // Nothing of the base is touched, not even a pull, until a person approved this exact reference (or Dockerfile) for this repository.
      if (!(await deps.approvals.isApproved(repoPath, name))) {
        const key = keyOf(repoPath, name);
        if (!waiting.has(key)) {
          waiting.add(key);
          emit(df ? { ...at, kind: "image.dockerfile_pending", path: safe(df.path), key: name } : { ...at, kind: "image.base_pending", base: safe(name) });
        }
        return machineWhy(repoPath, "pending", { base: safe(label) });
      }
      const fresh = resolved.get(repoPath);
      if (fresh && fresh.base === name && now() - fresh.at < ttl) {
        chose.set(repoPath, { why: "own_base", base: safe(label), probeIn: fresh.baseRef });
        return { image: fresh.image };
      }
      const key = keyOf(repoPath, name);
      const remembered = memory.get(key);
      if (remembered && now() - remembered.at < ttl) {
        if ("failure" in remembered) {
          machineWhy(repoPath, "build_failed", { base: safe(label), reason: remembered.failure });
          throw new RepoImageError(remembered.failure);
        }
        return machineWhy(repoPath, "refused", { base: safe(label), reason: remembered.refusal });
      }
      return abortable(
        queued(name, async () => {
          const toolchains = (await deps.toolchainsOf?.(repoPath).catch(() => undefined)) ?? {};
          // A Dockerfile is built first (reused by its tag), then the built image is probed where it is, without a pull.
          let baseRef = name;
          if (df) {
            baseRef = `hardness-devcontainer-${deps.slugOf(repoPath)}:${df.key.slice("dockerfile=sha256:".length, "dockerfile=sha256:".length + 12)}`;
            if (!(await deps.docker.exists(baseRef))) {
              emit({ ...at, kind: "image.build_started", base: safe(label) });
              const out = await deps.docker.buildDockerfile({ tag: baseRef, key: df.key, text: df.text, ...(df.ignore !== undefined ? { ignore: df.ignore } : {}), repoPath, commit: df.commit, contextRel: df.contextRel, args: df.args, signal });
              if (!out.ok) {
                const reason = logTail(out.log);
                memory.set(key, { at: now(), failure: reason });
                emit({ ...at, kind: "image.build_failed", base: safe(label), reason });
                machineWhy(repoPath, "build_failed", { base: safe(label), reason });
                statuses.set(repoPath, { image: statuses.get(repoPath)?.image ?? baseRef, builtAt: statuses.get(repoPath)?.builtAt ?? null, lastFailure: reason });
                throw new RepoImageError(reason);
              }
              emit({ ...at, kind: "image.dockerfile_built", image: baseRef, path: safe(df.path), log: logTail(out.log) });
            }
          }
          const checked = await deps.docker.checkBase(baseRef, signal, toolchains, df ? { local: true } : undefined);
          if (checked.ok) warned.set(repoPath, (checked.toolchainWarnings ?? []).map((line) => safe(line).slice(0, 400)));
          if (!checked.ok) {
            const reason = logTail(checked.reason);
            memory.set(key, { at: now(), refusal: reason });
            emit({ ...at, kind: "image.refused", base: safe(label), reason });
            return machineWhy(repoPath, "refused", { base: safe(label), reason });
          }
          const layerKey = await deps.docker.layerKey(deps.machineImage);
          const tag = repoImageTag(deps.slugOf(repoPath), checked.digest, layerKey);
          if (!(await deps.docker.exists(tag))) {
            emit({ ...at, kind: "image.build_started", base: safe(label) });
            const built = await deps.docker.build({ tag, base: baseRef, baseDigest: checked.digest, machineImage: deps.machineImage, layerKey, signal });
            if (!built.ok) {
              const reason = logTail(built.log);
              memory.set(key, { at: now(), failure: reason });
              emit({ ...at, kind: "image.build_failed", base: safe(label), reason });
              machineWhy(repoPath, "build_failed", { base: safe(label), reason });
              statuses.set(repoPath, { image: statuses.get(repoPath)?.image ?? tag, builtAt: statuses.get(repoPath)?.builtAt ?? null, lastFailure: reason });
              throw new RepoImageError(reason);
            }
            emit({ ...at, kind: "image.built", image: tag, base: safe(label) });
            statuses.set(repoPath, { image: tag, builtAt: new Date(now()).toISOString(), lastFailure: null });
          }
          memory.delete(key);
          resolved.set(repoPath, { base: name, image: tag, at: now(), baseRef });
          chose.set(repoPath, { why: "own_base", base: safe(label), probeIn: baseRef });
          if (!statuses.get(repoPath) || statuses.get(repoPath)!.image !== tag) statuses.set(repoPath, { image: tag, builtAt: null, lastFailure: null });
          return { image: tag };
        }),
        signal,
      );
    },
  };
}
