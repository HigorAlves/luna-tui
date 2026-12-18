// Where a repository's base image comes from: its luna.yaml (`sandbox.image.base`), else its `.devcontainer/devcontainer.json` (or
// `.devcontainer.json`) read from the default branch of the USER's checkout (`origin/HEAD`, else main, else master), never the working tree
// and never a card's folder: a `git checkout` of another branch must not change the image. luna.yaml wins.
// The machine's policy bounds the source: `images.devcontainer: deny` turns the reader off, `images.repo_base: deny` refuses its image.
// The same answer feeds the image build, the approval gate, repo health and the container env of a repo's own commands.
import { dirname, isAbsolute, join, posix } from "node:path";
import type { MachinePolicy } from "@hardness/contracts";

import { type FsPort } from "@application/shared/ports/fs.ts";
import type { GitPort } from "@application/shared/ports/git.ts";
import { safe } from "@hardness/domain/shared";
import { devcontainerOf } from "@hardness/domain/sandbox";
import { dockerfileKey } from "@hardness/domain/sandbox";

/** A Dockerfile the repository's devcontainer.json builds from: read from the default branch's commit, with the key a person approves. */
export interface RepoDockerfile {
  /** Repo-relative path of the Dockerfile, for display. */
  path: string;
  /** The commit the Dockerfile and its context are read at; a build exports the context from it. */
  commit: string;
  /** The folder docker builds in, relative to the repository root (`.` for the root). */
  contextRel: string;
  args: Record<string, string>;
  /** The Dockerfile's text as read now (UTF-8): the bytes the key covers, and the bytes a build runs. */
  text: string;
  /** Its own `<Dockerfile>.dockerignore`, read beside it: BuildKit takes it over the context's .dockerignore. The key covers it too. */
  ignore?: string;
  key: string;
}

export interface RepoImageSourceOf {
  /** The base the repository's stages are built from; null when it names none. */
  base: string | null;
  origin: "luna.yaml" | "devcontainer" | null;
  /** From `containerEnv`: for the repo's own commands (install, checks, app), never an agent stage. */
  containerEnv: Record<string, string>;
  /** "not applied: <why>" lines for repo health. */
  notes: string[];
  /** Why the machine's policy refused the devcontainer image. */
  bounds: string[];
  /** The Dockerfile the devcontainer builds, when no base names an image and the policy allows it; null otherwise. */
  dockerfile: RepoDockerfile | null;
}

export interface RepoImageSource {
  for(repoPath: string): Promise<RepoImageSourceOf>;
}

export interface RepoImageSourceDeps {
  /** Reads the working tree for the note only: whether a devcontainer file is there. Its content is never used. */
  fs: Pick<FsPort, "readRegularFile">;
  git: Pick<GitPort, "defaultBranchCommit" | "blobAt">;
  policies: { for(repoPath: string): Promise<{ factory: { sandbox: { image: { base: string | null } } } }> };
  machinePolicy: Pick<MachinePolicy, "images">;
  /** The text of a working tree file, or null when it is absent; the default reads a regular file of at most 256 KB and never follows a link. */
  read?: (path: string) => Promise<string | null>;
}

const FILES = [".devcontainer/devcontainer.json", ".devcontainer.json"];
const MAX_BYTES = 256 * 1024;
const DOCKERFILE_NOT_APPLIED = "devcontainer.json build.dockerfile: not applied:";
const ARG_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;

const readFileOrNull = (fs: Pick<FsPort, "readRegularFile">) => async (path: string): Promise<string | null> => {
  try {
    return await fs.readRegularFile(path, MAX_BYTES);
  } catch {
    return null;
  }
};

type Dockerfile = { ok: true; dockerfile: RepoDockerfile } | { ok: false; reason: string };
/** What one commit's devcontainer says, before luna.yaml and the machine's policy are applied. Safe to keep: a commit never changes. */
type Loaded = { parsed: ReturnType<typeof devcontainerOf>; found: string; dockerfile: Dockerfile | null };

export function repoImageSource(deps: RepoImageSourceDeps): RepoImageSource {
  const present = deps.read ?? readFileOrNull(deps.fs);
  // The latest answer for each repository: `containerEnvOf` asks on every check command.
  const memo = new Map<string, { commit: string; loaded: Loaded | null }>();
  /** The Dockerfile and its context at `commit`; the path and context are relative to devcontainer.json's folder. */
  const dockerfileOf = async (repoPath: string, commit: string, dir: string, build: { dockerfile: string; context: string | null; args: Record<string, string> }): Promise<Dockerfile> => {
    const leaves = (raw: string) => isAbsolute(raw) || raw.startsWith("/");
    const relOf = (raw: string) => posix.normalize(posix.join(dir, raw)).replace(/(.)\/+$/, "$1");
    const outside = (rel: string) => rel === ".." || rel.startsWith("../");
    const path = relOf(build.dockerfile);
    if (leaves(build.dockerfile) || outside(path)) return { ok: false, reason: "the Dockerfile leaves the repository (through .. or an absolute path)" };
    const contextRel = relOf(build.context ?? ".");
    if (leaves(build.context ?? ".") || outside(contextRel)) return { ok: false, reason: "the build context leaves the repository (through .. or an absolute path)" };
    if (contextRel !== "." && (await deps.git.blobAt(repoPath, commit, contextRel, MAX_BYTES)).kind !== "tree") return { ok: false, reason: `the build context ${contextRel} is not a folder in the repository` };
    const file = await deps.git.blobAt(repoPath, commit, path, MAX_BYTES);
    if (file.kind !== "file") return { ok: false, reason: `the Dockerfile ${path} could not be read` };
    const args = Object.fromEntries(Object.entries(build.args).filter(([name]) => ARG_NAME.test(name)));
    const ignoreFile = await deps.git.blobAt(repoPath, commit, `${path}.dockerignore`, MAX_BYTES);
    const ignore = ignoreFile.kind === "file" ? ignoreFile.text : undefined;
    const text = file.text;
    return { ok: true, dockerfile: { path, commit, contextRel, args, text, ...(ignore !== undefined ? { ignore } : {}), key: dockerfileKey({ text, args, context: contextRel, ignore }) } };
  };
  const load = async (repoPath: string, commit: string): Promise<Loaded | null> => {
    const known = memo.get(repoPath);
    if (known?.commit === commit) return known.loaded;
    let loaded: Loaded | null = null;
    for (const file of FILES) {
      const blob = await deps.git.blobAt(repoPath, commit, file, MAX_BYTES);
      if (blob.kind !== "file") continue;
      const parsed = devcontainerOf(blob.text);
      loaded = { parsed, found: file, dockerfile: parsed.ok && parsed.dockerfile ? await dockerfileOf(repoPath, commit, dirname(file), parsed.dockerfile) : null };
      break;
    }
    memo.set(repoPath, { commit, loaded });
    return loaded;
  };
  return {
    async for(repoPath) {
      const own = (await deps.policies.for(repoPath)).factory.sandbox.image.base;
      const none: RepoImageSourceOf = { base: own, origin: own ? "luna.yaml" : null, containerEnv: {}, notes: [], bounds: [], dockerfile: null };
      if (deps.machinePolicy.images.devcontainer === "deny") return none;
      const inCheckout = async (): Promise<boolean> => {
        for (const file of FILES) if ((await present(join(repoPath, file))) !== null) return true;
        return false;
      };
      let loaded: Loaded | null = null;
      let def: { ref: string; commit: string } | null;
      try {
        def = await deps.git.defaultBranchCommit(repoPath);
        loaded = def ? await load(repoPath, def.commit) : null;
      } catch {
        return { ...none, notes: ["the default branch could not be read: the devcontainer is not applied"] };
      }
      // A repository with no default branch and no devcontainer has nothing to say.
      if (!def) return (await inCheckout()) ? { ...none, notes: ["the repository has no default branch (origin/HEAD, main or master): the devcontainer in your checkout is not applied"] } : none;
      if (!loaded) return (await inCheckout()) ? { ...none, notes: [`devcontainer.json is in your checkout but not on ${safe(def.ref).slice(0, 100)}: not applied until merged`] } : none;
      const { parsed } = loaded;
      if (!parsed.ok) return { ...none, notes: [`${safe(parsed.reason).slice(0, 300)}: not applied`] };
      const extra: string[] = [];
      const bounds: string[] = [];
      let base = own;
      let origin = none.origin;
      if (!own && parsed.image) {
        if (deps.machinePolicy.images.repo_base === "deny") {
          bounds.push(`devcontainer.json image "${safe(parsed.image).slice(0, 200)}" is refused by the machine's sandbox policy (images.repo_base: deny); the machine's image runs`);
        } else {
          base = parsed.image;
          origin = "devcontainer";
        }
      }
      let dockerfile: RepoDockerfile | null = null;
      if (parsed.dockerfile) {
        if (base) extra.push(`${DOCKERFILE_NOT_APPLIED} ${origin === "luna.yaml" ? "luna.yaml sandbox.image.base" : "the devcontainer image"} wins`);
        else if (deps.machinePolicy.images.repo_base === "deny") {
          bounds.push("devcontainer.json build.dockerfile is refused by the machine's sandbox policy (images.repo_base: deny); the machine's image runs");
        } else if (loaded.dockerfile?.ok) dockerfile = loaded.dockerfile.dockerfile;
        else if (loaded.dockerfile) extra.push(`${DOCKERFILE_NOT_APPLIED} ${loaded.dockerfile.reason}`);
      }
      const notes = [...parsed.notApplied, ...extra].map((line) => safe(line).slice(0, 400));
      return { base, origin, containerEnv: parsed.containerEnv, notes, bounds, dockerfile };
    },
  };
}
