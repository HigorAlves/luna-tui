// The port to git on the host: the machine's own repository for each card, worktrees and clones, rebases and bundles. The adapter is `adapters/git`.
// What is pure about git (the fixed arguments `HOST_GIT`, `BASE_REF`, `isBranchName`, `MAX_WRITER_COMMITS`) is in `@hardness/domain/shared`.
import type { JiraLink, TaskSource } from "@hardness/contracts";

export type BlobAt = { kind: "file"; text: string } | { kind: "absent" } | { kind: "tree" } | { kind: "other" };

export interface Workspace {
  branch: string;
  path: string;
}

export type RebaseResult = { ok: true; onto: string; /** Files in conflict the rebase settled by taking the parent's side (`RebaseOptions.parentWins`). */ resolved?: string[]; /** The replay stopped on a conflict the branch's final result does not have, so the base was merged in instead (`RebaseOptions.mergeFallback`). */ merged?: true } | { ok: false; error: string; conflicts: string[] };

/** How a rebase may settle a conflict by itself: `parentWins(path)` says the card has no claim on a file, so the parent's version stands. A conflict
 *  in any other file stops the rebase, which is aborted as before. */
export interface RebaseOptions {
  parentWins?: (path: string) => boolean;
  /** A rebase replays the card's commits one by one, so a file an early commit changed and a later one put back conflicts with a base that
   *  changed it, though the card's final result never touched it. When a replay stops, the base is merged into the branch instead: the merge compares
   *  final results, so only a conflict the card really has stops it, and a merge that conflicts is aborted. On by default, for a stacked card's move
   *  onto its parent or the default branch too (which also merges at once when the branch holds a merge since its base); `false` is the rebase alone. */
  mergeFallback?: boolean;
}

/** A command runner the rebase takes, so tests can record the git calls; the real one is `exec`. */
export type GitExec = (command: string, args: string[], options?: { cwd?: string; signal?: AbortSignal; timeoutMs?: number }) => Promise<{ code: number; stdout: string; stderr: string }>;

export type ImportResult = { ok: true; head: string; changed: boolean } | { ok: false; kind: "head_moved" | "bad_bundle"; reason: string };

export type PickResult = { ok: true; picked: string[]; tip: string } | { ok: false; conflict: true; files: string[] } | { ok: false; conflict: false; reason: string };

export type TakeResult =
  | { ok: true; tip: string; commits: string[] }
  | { ok: false; reason: "no_branch" | "fetch_failed" | "not_descendant" | "merge_commit" | "gitlink" | "too_many" | "locked_file" | "out_of_slice"; detail: string; files?: string[] };

export type PushRemote = { args: string[]; slug: string | null } | { refused: string };

/** A command runner that gets no options: what `pushRemote` takes to read the repository's remote. */
export type GitRun = (command: string, args: string[]) => Promise<{ code: number; stdout: string; stderr: string }>;

/** The part of a task a workspace's name is made from. */
export interface WorkspaceTask {
  id: string;
  title: string;
  route?: string;
  jira?: JiraLink | null;
  source?: TaskSource | null;
  card?: { splitFrom?: string; splitPart?: { n: number } } | null;
}

/** The result of one `sync()` of a bundle importer. */
export interface BundleImporter {
  /** Imports the newest bundle the run left that was not read before. */
  sync(): Promise<ImportResult>;
}

/** The ui-designer helper's workspace: a clone beside the card's, on its own branch. */
export interface HelperWorkspace {
  /** A new workspace for the helper at `base`, beside the card's as `<card>.helper-<slice>-<attempt>`, on `luna-helper-<slice>`; the helper ref in the card's repository starts at `base`. */
  make(cardPath: string, base: string, task: string, slice: number, attempt: number): Promise<{ path: string; branch: string; ref: string }>;
  remove(path: string): Promise<void>;
}

/** The fresh workspace Verify runs on: made at the card's head, brought back as a fast-forward, removed with its repository. */
export interface FreshWorkspace {
  make(cardPath: string, branch: string, runId: string, options?: { reuse?: boolean }): Promise<{ path: string; commit: string }>;
  bringBack(cardPath: string, freshPath: string, branch: string, from: string): Promise<{ ok: true; head: string } | { ok: false; reason: string }>;
  keepResolution(cardPath: string, freshPath: string, sha: string, ref: string): Promise<boolean>;
  takeResolution(cardPath: string, freshPath: string, ref: string): Promise<string | null>;
  remove(path: string): Promise<void>;
}

export interface GitPort {
  /** The arguments that pin a git command to a workspace (its folder as work tree, the machine's repository as git dir). Follows `...HOST_GIT`. */
  at(path: string): string[];
  /** The machine's repository for the workspace at `path`. */
  machineGitDir(path: string): string;
  /** Where the machine keeps the repositories it owns (`<state dir>/repos`); set once at boot. */
  configureMachineRepos(dir: string): void;
  isClone(path: string): boolean;
  isFreshWorkspace(path: string): Promise<boolean>;
  removeNestedRepositories(path: string): string[];

  workspaceFor(task: WorkspaceTask, repoPath: string, worktreesDir: string, jiraPattern?: string): Workspace;
  ownedWorkspace(task: WorkspaceTask, repoPath: string, worktreesDir: string, jiraPattern?: string): Promise<Workspace>;
  prWorktreePath(repoPath: string, worktreesDir: string, number: number, headRef: string): string;
  intakeCheckoutPath(repoPath: string, worktreesDir: string): string;

  ensureClone(repoPath: string, workspace: Workspace, base?: { branch: string }): Promise<void>;
  moveToClone(repoPath: string, workspace: Workspace): Promise<void>;
  ensurePrClone(repoPath: string, headRef: string, path: string): Promise<void>;
  syncPrHead(repoPath: string, headRef: string, path: string): Promise<void>;
  ensureWorktree(repoPath: string, workspace: Workspace): Promise<void>;
  ensureCleanCheckout(repoPath: string, path: string): Promise<string>;
  removeWorktree(repoPath: string, worktreePath: string): Promise<void>;
  removeCardSiblings(cardPath: string): Promise<void>;
  refreshScratch(path: string, branch: string): Promise<void>;
  publishBranch(repoPath: string, workspacePath: string, branch: string): Promise<{ ok: true } | { ok: false; note: string }>;
  unpushedCommits(path: string): Promise<string[]>;

  headCommit(path: string): Promise<string>;
  repoHead(repoPath: string): Promise<string>;
  defaultHead(repoPath: string): Promise<string>;
  defaultBranch(repoPath: string): Promise<string | null>;
  defaultBranchFile(repoPath: string, paths: string[], maxBytes?: number): Promise<string | null>;
  /** The default branch's commit (`origin/HEAD`, else main, else master), never HEAD; null when none exists. No fetch. */
  defaultBranchCommit(repoPath: string): Promise<{ ref: string; commit: string } | null>;
  /** What `path` is at `commit`, read from the object database; a link, a submodule and a file over `maxBytes` are `other`. Throws when git fails. */
  blobAt(repoPath: string, commit: string, path: string, maxBytes: number): Promise<BlobAt>;
  onDefaultBranch(repoPath: string, paths: readonly string[]): Promise<Set<string>>;
  commonGitDir(repoPath: string): Promise<string>;
  gitIdentity(repoPath: string): Promise<{ name: string; email: string } | null>;
  originSlugOf(cwd: string): Promise<string | null>;
  pushRemote(run: GitRun, path: string, env?: NodeJS.ProcessEnv): Promise<PushRemote>;

  branchBase(worktreePath: string, repoPath: string): Promise<string | null>;
  /** Added and removed lines since `since` (the card's start), else since the branch's fork point. */
  branchDiffStat(worktreePath: string, repoPath: string | null, since?: string): Promise<{ added: number; removed: number } | null>;
  changedPaths(worktreePath: string, repoPath: string): Promise<string[] | null>;
  dirtyFiles(path: string): Promise<string[]>;
  diffText(path: string, from: string, to: string): Promise<string>;
  diffNameStatus(path: string, from: string, to: string): Promise<string>;
  commitFiles(path: string, from: string, to: string): Promise<{ sha: string; files: string[] }[]>;
  readCommitDiff(path: string, sha: string): Promise<{ nameStatus: string; diff: string; modes: Record<string, string>; testRegions: Record<string, Array<[number, number]>>; testRegionsBefore: Record<string, Array<[number, number]>>; parent: string } | null>;
  lockfilesAt(path: string, commit: string, names: readonly string[]): Promise<Record<string, string>>;
  scopeStartOf(worktreePath: string, repoPath: string, start: string): Promise<string>;

  commitAll(path: string, message: string, options?: { untrackedLimit?: number }): Promise<string | null>;
  resetWorktree(path: string, ref?: string): Promise<void>;
  restoreFiles(path: string, ref: string, files: string[]): Promise<void>;
  revertCommit(path: string, sha: string): Promise<void>;

  stackOf(path: string): Promise<{ sha: string | null; branch: string | null }>;
  rebaseOntoBase(run: GitExec, worktreePath: string, repoPath: string, defaultBranchOf?: (repoPath: string) => Promise<string | null>, options?: RebaseOptions): Promise<RebaseResult>;
  rebaseOntoDefault(run: GitExec, worktreePath: string, repoPath: string, defaultBranchOf?: (repoPath: string) => Promise<string | null>, options?: RebaseOptions): Promise<RebaseResult>;
  /** The default branch's tip, fetched, and whether merging it into the card conflicts; null when it cannot be read. */
  probeBaseConflict?(run: GitExec, worktreePath: string, repoPath: string, defaultBranchOf?: (repoPath: string) => Promise<string | null>): Promise<{ tip: string; name: string; conflicts: boolean } | null>;
  replayAfter(run: GitExec, worktreePath: string, since: string, base: string, options?: RebaseOptions): Promise<RebaseResult>;
  forgetBase(run: GitExec, worktreePath: string, repoPath: string, defaultBranchOf?: (repoPath: string) => Promise<string | null>): Promise<RebaseResult>;
  /** Records that the card now follows `parent`'s branch (and, for a card cut from the default branch, where its own commits start). Moves no commit. */
  adoptParent(run: GitExec, worktreePath: string, repoPath: string, parent: string, defaultBranchOf?: (repoPath: string) => Promise<string | null>): Promise<RebaseResult>;
  unstack(run: GitExec, worktreePath: string, repoPath: string, defaultBranchOf?: (repoPath: string) => Promise<string | null>): Promise<RebaseResult>;
  leaveStack(run: GitExec, worktreePath: string): Promise<void>;

  /** The card's branch moves only by fast-forward, and only the machine moves it. */
  advanceBranch(cardPath: string, branch: string, from: string, to: string): Promise<{ ok: true } | { ok: false; reason: "moved" | "invalid" }>;
  /** Imports the bundles a run leaves in `dir` into the card's repository; `onAccepted` is called with the new tip each time the card's branch moved. */
  bundleImporter(options: { path: string; branch: string; runId: string; dir: string; maxBytes?: number; onAccepted?: (head: string) => Promise<void> }): BundleImporter;
  isAncestor(cardPath: string, ancestor: string, descendant: string): Promise<boolean>;
  /** The card's tests commit and start (its parent) read from the branch, the record only a hint; null when the branch holds none. */
  cardAnchor?(cardPath: string, id8: string, hint: string | null): Promise<{ testsCommit: string; start: string } | null>;
  helperWorkspace: HelperWorkspace;
  hostFreshWorkspace: FreshWorkspace;
  pickedRef(task: string, slice: number): string;
  takeHelperCommits(
    cardPath: string,
    helperPath: string,
    task: string,
    slice: number,
    base: string,
    options?: { locked?: readonly string[]; allowed?: readonly string[]; protectedPaths?: readonly string[]; /** The most commits taken; a helper's cap when absent. */ maxCommits?: number },
  ): Promise<TakeResult>;
  pickOnto(cardPath: string, onto: string, commits: readonly string[], identity: { name: string; email: string }, trailer: string, target: { task: string; slice: number }): Promise<PickResult>;
  pickBundle(cardPath: string, from: string, tipRef: string, dest: string): Promise<{ ok: true } | { ok: false; reason: string }>;
  landInWorktree(cardPath: string, from: string, to: string): Promise<{ ok: true } | { ok: false; files: string[] }>;
  landPicked(cardPath: string, branch: string, from: string, to: string): Promise<{ ok: true } | { ok: false; reason: "moved" | "invalid" }>;
  settleLanding(cardPath: string): Promise<void>;
  dropHelperRefs(cardPath: string, task: string, slice: number): Promise<void>;
}
