// The delivering stage: push the task's branch and open a draft PR on the host, so CI starts
// early. The push is git with your own credentials; the PR is the GitHub port.
import { githubFailure } from "./github-stop.ts";
import { type GitPort, type RebaseResult } from "@application/shared/ports/git.ts";
import { HOST_GIT, isBranchName } from "@hardness/domain/shared";
import { type ExecResult, type ProcessPort } from "@application/shared/ports/process.ts";
import { PR_TEMPLATE_PATHS, type PrExtra, buildPr, mergePrSection } from "@hardness/domain/ship";
import { approvedPlan, approvedScenarios } from "@hardness/domain/pipeline";
import { type GitHub, messageOf } from "@application/shared/github.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import { cardOf } from "@hardness/domain/shared";
import { isDocsOnly } from "@hardness/domain/shared";
import { looksLikeTestPath } from "@hardness/domain/shared";
import type { StackFacts } from "../stack.ts";
import { type MergedPr, alreadyMerged } from "./already-merged.ts";
import type { MergeInput, MergeOutcome } from "./ship-merge.ts";

export type ExecFn = (command: string, args: string[], options?: { cwd?: string; signal?: AbortSignal; timeoutMs?: number }) => Promise<ExecResult>;

export interface DeliverDeps {
  /** Host git: the machine's repository pins (`at`), the push remote, the stack helpers, the origin slug. */
  git: GitPort;
  /** The repository's PR template (default: read from its default branch); tests pass one. */
  prTemplate?: (repoPath: string | null) => Promise<string | null>;
  /** Whether the design pairs will be in the Evidence section (the repo's `design.parity.publish` and its visibility), for the PR block's last line. Absent, the pairs are on the board only. */
  designPublished?: (task: StageContext["task"]) => Promise<boolean>;
  exec: ExecFn;
  github: GitHub;
  /** The `owner/name` a worktree pushes to; tests inject one, the default reads the origin remote. */
  slugOf?: (cwd: string) => Promise<string | null>;
  /** The repo's default branch, for the rebase: GitHub's answer for the slug (default: `github.defaultBranch`), never the host's guess; null is unknown. */
  defaultBranch?: (repoPath: string, slug?: string) => Promise<string | null>;
  /** The commit the branch forked from and the one it is at, for the body; absent or null leaves them out. */
  commitsOf?: (worktreePath: string, repoPath: string) => Promise<{ base: string | null; head: string | null } | null>;
  /** A stacked card's parent (`stackFactsOf`), and what to do about it: drop the card's base, rebase, unstack (default: the host git helpers), the base commit the workspace records. Absent, a card's base is not looked at. */
  /** Resolves a conflict the rebase and the plain merge could not (`mergeRound`: the addressing pack resolves the files, the project's checks prove the result, the merge is pushed). Absent, a conflict asks a person. */
  resolveConflicts?: (context: StageContext, input: MergeInput) => Promise<MergeOutcome>;
  /** Waits between asks while GitHub computes whether the PR merges; tests pass one that returns at once. */
  sleep?: (ms: number) => Promise<void>;
  stacked?: {
    facts: (slug: string, task: TaskRow) => Promise<StackFacts | null>;
    clearBase: (taskId: string) => Promise<void>;
    rebase?: GitPort["rebaseOntoBase"];
    unstack?: GitPort["unstack"];
    baseSha?: (worktreePath: string) => Promise<string | null>;
  };
}

/** How many more times, and how far apart, a PR that reads `mergeable: UNKNOWN` is asked again: GitHub computes it in the background, usually within seconds. */
const MERGEABLE_TRIES = 6;
const MERGEABLE_WAIT_MS = 5_000;

/** A command's output, or a hint when it produced none. */
export function describe(result: ExecResult): string {
  const text = (result.stderr || result.stdout).trim();
  return text || `exit code ${result.code}`;
}

/** What the machine itself pushed, kept in the card's own repository as `refs/luna/pushed/<name>`: a commit reachable from one is not lost if the workspace goes. */
async function recordPushed(host: Pick<GitPort, "at">, exec: ExecFn, cwd: string, name: string, commit: string): Promise<void> {
  await exec("git", [...HOST_GIT, ...host.at(cwd), "update-ref", `refs/luna/pushed/${name}`, commit]).catch(() => {});
}

/** What git says when it had no credential to push with (no token in the machine, no tty to ask on). */
const NO_CREDENTIAL = /could not read (?:Username|Password)|terminal prompts disabled|Authentication failed/i;
const NO_CREDENTIAL_SAID = "there is no GitHub credential git could push with: none was given for the repository, or GitHub refused it; add or renew the account under settings/credentials";

/** What the machine's own credential helper says when it stops git: no account is chosen for the repository, or it could not be read. */
const REFUSED = /^luna: (.+)$/m;
const REFUSED_SAID = "git was refused a GitHub credential";

/** What git says of an answer it was not to follow: the repository was renamed or transferred. */
const REDIRECTED = /returned error: 30[1278]\b|from redirection/i;
const MOVED_SAID = "repository moved";
/** The checkout's origin is nowhere a push may go as an account (push-remote.ts). */
const PUSH_REFUSED = "the push was refused";

/** What git failed with at `what` (a push, a fetch), as the card says it. */
function gitError(result: ExecResult, what: string): string {
  const said = describe(result);
  if (REDIRECTED.test(said)) return `${MOVED_SAID}: GitHub redirects the address of the checkout's origin; set origin to the repository's new one (git: ${said})`;
  const refused = /told us to quit/.test(said) ? REFUSED.exec(said)?.[1] : undefined;
  if (refused) return `${REFUSED_SAID}: ${refused}`;
  return NO_CREDENTIAL.test(said) ? `${NO_CREDENTIAL_SAID} (git: ${said})` : `git ${what} failed: ${said}`;
}

/** Whether a push (or a fetch) failed for a reason that is not the card's: no credential, no account chosen, a repository that moved. */
export const notTheCards = (error: string): boolean => [NO_CREDENTIAL_SAID, REFUSED_SAID, MOVED_SAID, PUSH_REFUSED].some((said) => error.startsWith(said));

/** A push failure as the stage's result: a missing credential is the machine's problem (`env_broken`), not something wrong with the card. */
export function pushFailure(error: string): StageResult {
  return { outcome: "fail", detail: notTheCards(error) ? { error, escalation: "env_broken", envBroken: true } : { error } };
}

/** Pushes the task's branch from its worktree. Returns an error message on failure. */
export async function pushBranch(host: Pick<GitPort, "at" | "pushRemote">, exec: ExecFn, branch: string, cwd: string, options: { force?: boolean; lease?: string } = {}): Promise<string | null> {
  // `--force-with-lease`: after a rebase, only over the head this worktree last saw on the task's own branch.
  // With `lease` (a sha the machine read) the lease is pinned to it, so a concurrent fetch cannot move what it is compared with.
  if (options.lease !== undefined && !/^[0-9a-f]{40,64}$/.test(options.lease)) return "git push refused: the lease is not a commit sha";
  const force = options.force ? [options.lease ? `--force-with-lease=refs/heads/${branch}:${options.lease}` : "--force-with-lease"] : [];
  const to = await host.pushRemote(exec, cwd);
  if ("refused" in to) return `${PUSH_REFUSED}: ${to.refused}`;
  const pushed = await exec("git", [...HOST_GIT, ...to.args, ...host.at(cwd), "push", ...force, "-u", "origin", branch]);
  if (pushed.code !== 0) return gitError(pushed, "push");
  await recordPushed(host, exec, cwd, branch, `refs/heads/${branch}`);
  return null;
}

const SHA = /^[0-9a-f]{40,64}$/;

/** The worktree's head, read before the machine rewrites the branch (a rebase); null when it cannot be read. */
export async function headSha(host: Pick<GitPort, "at">, exec: ExecFn, cwd: string): Promise<string | null> {
  const out = await exec("git", [...HOST_GIT, ...host.at(cwd), "rev-parse", "HEAD"]).catch(() => null);
  const sha = out && out.code === 0 ? out.stdout.trim() : "";
  return SHA.test(sha) ? sha : null;
}

/** Puts the worktree back at a head the machine read: after a forced push that failed, the branch is not left rewritten (a later plain push would be refused as non-fast-forward). */
export async function restoreHead(host: Pick<GitPort, "at">, exec: ExecFn, cwd: string, sha: string): Promise<void> {
  if (!SHA.test(sha)) return;
  await exec("git", [...HOST_GIT, ...host.at(cwd), "reset", "--hard", "--quiet", sha]).catch(() => {});
  await exec("git", [...HOST_GIT, ...host.at(cwd), "clean", "-fd", "--quiet"]).catch(() => {});
}

/** The ref a Build checkpoint goes to: outside refs/heads and refs/tags, so no CI runs on it and no PR head moves. */
export const checkpointRef = (branch: string): string => `refs/luna/wip/${branch}`;

/** Pushes the worktree's HEAD to the branch's checkpoint ref (forced: the ref is the machine's own). Returns an error message on failure. */
export async function pushCheckpoint(host: Pick<GitPort, "at" | "pushRemote">, exec: ExecFn, branch: string, cwd: string, options: { signal?: AbortSignal; timeoutMs?: number } = {}): Promise<string | null> {
  const to = await host.pushRemote((command, args) => exec(command, args, options), cwd);
  if ("refused" in to) return `${PUSH_REFUSED}: ${to.refused}`;
  const pushed = await exec("git", [...HOST_GIT, ...to.args, ...host.at(cwd), "push", "--force", "origin", `HEAD:${checkpointRef(branch)}`], options);
  if (pushed.code !== 0) return gitError(pushed, "push");
  await recordPushed(host, exec, cwd, `wip/${branch}`, "HEAD");
  return null;
}

/** What the record, the plan and the scenarios say, for the machine's section of the body. */
/** The repository's PR template, read from its default branch in the user's checkout (never a card's folder); null when it has none. */
export async function prTemplateOf(host: Pick<GitPort, "defaultBranchFile">, repoPath: string | null): Promise<string | null> {
  if (!repoPath) return null;
  return host.defaultBranchFile(repoPath, PR_TEMPLATE_PATHS, 32_768).catch(() => null);
}

export function prExtraOf(context: StageContext, commits: { base: string | null; head: string | null } | null, template: string | null = null, designPublished = false): PrExtra {
  const { task } = context;
  const design = context.prFacts?.design;
  return {
    ...(template ? { template } : {}),
    ...(design ? { design: { report: design.report, kept: design.kept, published: designPublished } } : {}),
    record: task.record,
    // The plan's version: how many times a plan was approved (a plan sent back and approved again counts).
    planVersion: context.approvals.filter((a) => a.kind === "awaiting_approval" && a.decision === "approved").length || null,
    scenarios: approvedScenarios(context.approvals).map((sc) => ({ id: sc.id ?? "", title: sc.title, criterion: sc.criterion_ref ?? null, test: context.prFacts?.tests.get(sc.id ?? "") ?? null })),
    findings: context.prFacts?.findings ?? [],
    outOfMap: context.prFacts?.outOfMap ?? [],
    ...(context.prFacts?.parts ? { parts: context.prFacts.parts } : {}),
    ...(commits ?? {}),
  };
}

/** A part of a ticket across repositories that just opened its PR says so on the other parts' open PRs, so each PR's reviewers see the whole change. */
async function noteOtherParts(github: Pick<GitHub, "commentOnIssue">, context: StageContext, slug: string, url: string): Promise<void> {
  const parts = context.prFacts?.parts;
  if (!parts) return;
  for (const other of parts.others) {
    const pr = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)$/.exec(other.pr);
    if (!pr) continue;
    await github.commentOnIssue(pr[1]!, Number(pr[2]), `Part ${parts.n} of ${parts.of}${parts.ticket ? ` of ${parts.ticket}` : ""} opened its PR in ${slug}: ${url}`).catch(() => {});
  }
}

/** Opens the PR for a task's branch with the caveman body. */
export async function openTaskPr(github: GitHub, slug: string, context: StageContext, draft: boolean, extra?: PrExtra, base?: string) {
  const { task } = context;
  const { title, body } = buildPr({ task, plan: approvedPlan(context.approvals), repoSlug: slug, ...(extra ? { extra } : {}) });
  return github.openPr(slug, { title, body, head: task.branch!, draft, ...(base ? { base } : {}) });
}

/** What a card changed since it forked, split by whether the default branch already holds that exact version of the file. Null when it cannot be read. */
export async function landedOnBase(host: Pick<GitPort, "at">, run: ExecFn, worktreePath: string, baseRef: string): Promise<{ landed: string[]; remaining: string[] } | null> {
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...host.at(worktreePath), ...args]);
  const fork = await git("merge-base", "HEAD", baseRef);
  const sha = fork.stdout.trim();
  if (fork.code !== 0 || !/^[0-9a-f]{40,64}$/.test(sha)) return null;
  const changed = await git("diff", "--no-renames", "-z", "--name-only", sha, "HEAD");
  if (changed.code !== 0) return null;
  const files = changed.stdout.split("\0").filter(Boolean);
  if (files.length === 0) return null;
  const landed: string[] = [];
  const remaining: string[] = [];
  for (const file of files) ((await git("diff", "--quiet", baseRef, "HEAD", "--", file)).code === 0 ? landed : remaining).push(file);
  return { landed, remaining };
}

export interface FollowUpDeps {
  git: GitPort;
  exec: ExecFn;
  github: GitHub;
  /** The repository's PR template; default: read from its default branch. */
  prTemplate?: (repoPath: string | null) => Promise<string | null>;
  /** Resolves a conflict the replay and the plain merge could not (the merge round); absent, such a conflict asks a person. */
  resolveConflicts?: (context: StageContext, input: MergeInput) => Promise<MergeOutcome>;
}

const SHORT_COMMITS = 10;

/** A commit as a person reads it: the short sha and the subject. */
async function commitLines(host: Pick<GitPort, "at">, exec: ExecFn, cwd: string, range: string): Promise<string[] | null> {
  const out = await exec("git", [...HOST_GIT, ...host.at(cwd), "log", "--reverse", "--no-color", "--format=%h %s", range]).catch(() => null);
  return out && out.code === 0 ? out.stdout.split("\n").map((l) => l.trim()).filter(Boolean) : null;
}

/**
 * The card's own PR merged, and the card went on: commits made after the merge are not in that PR, and ending the card as shipped would drop
 * them without a word. Null when there are none (or they cannot be told from what the merge carried): the card shipped. Otherwise they are
 * replayed onto `origin/<default branch>`, pushed (the branch is the card's own, so with a lease) and opened as a NEW PR that says it follows
 * up the merged one, and the stage goes on as a delivery: the card waits on that PR. A replay that stops goes to the merge round, as a
 * conflicting delivery does; when nothing applies them, a person is asked, with the commits named.
 */
export async function followUpAfterMerge(deps: FollowUpDeps, context: StageContext, slug: string, merged: MergedPr): Promise<StageResult | null> {
  const { task } = context;
  const wt = task.worktreePath;
  const branch = task.branch;
  const base = merged.base;
  if (!wt || !branch || !task.repoPath || !base || !isBranchName(base)) return null;
  const git = (...args: string[]) => deps.exec("git", [...HOST_GIT, ...deps.git.at(wt), ...args]);
  const before = await headSha(deps.git, deps.exec, wt);
  if (!before) return null;
  const mergedHead = merged.sha === null ? null : await deps.github.prHeadSha(slug, merged.number).catch(() => null);
  const since = mergedHead && SHA.test(mergedHead) ? mergedHead : null;
  // What the merged PR carried is the PR's head as GitHub has it. A head this repository does not hold (the range fails) is as good as unknown.
  let commits = since ? await commitLines(deps.git, deps.exec, wt, `${since}..HEAD`) : null;
  const known = commits !== null;
  if (commits?.length === 0) return null;
  const baseRef = `refs/remotes/origin/${base}`;
  const fetched = await git("fetch", "--quiet", "--end-of-options", "origin", `+refs/heads/${base}:${baseRef}`);
  if (fetched.code !== 0) {
    // Without the base nothing can be told from content: what was done before stands. With commits known to be left, a person decides.
    return known ? stuckAfterMerge(merged, commits ?? [], `the default branch could not be fetched: ${gitError(fetched, "fetch")}`, []) : null;
  }
  // What the merge squashed is on the base exactly as the card has it: every file the card changed is `landed`, and nothing is left to deliver.
  const landed = await landedOnBase(deps.git, deps.exec, wt, baseRef);
  if (!landed || landed.remaining.length === 0) return null;
  if (!known) commits = (await commitLines(deps.git, deps.exec, wt, `${baseRef}..HEAD`)) ?? [];

  const replayed = since ? await deps.git.replayAfter(deps.exec, wt, since, base) : await deps.git.rebaseOntoBase(deps.exec, wt, task.repoPath, async () => base);
  const note = (result: StageResult, events: NonNullable<StageResult["events"]>): StageResult => ({ ...result, events: [...(result.events ?? []), ...events] });
  const moved = async (): Promise<StageResult | null> => {
    // The branch may have been deleted by the merge (nothing to lease), or still hold what the merged PR did: anything else is somebody's push.
    const listed = await git("ls-remote", "--heads", "origin", `refs/heads/${branch}`);
    if (listed.code !== 0) return pushFailure(gitError(listed, "ls-remote"));
    const tip = /^([0-9a-f]{40,64})\s/.exec(listed.stdout)?.[1] ?? null;
    if (tip && ![before, since].includes(tip)) return stuckAfterMerge(merged, commits ?? [], `the branch on GitHub is at ${tip.slice(0, 7)}, which neither the merged PR nor this card made; nothing was pushed`, []);
    const error = await pushBranch(deps.git, deps.exec, branch, wt, tip ? { force: true, lease: tip } : {});
    return error ? pushFailure(error) : null;
  };

  let merging: { resolved: string[] } | null = null;
  if (replayed.ok) {
    const stop = await moved();
    if (stop) {
      await restoreHead(deps.git, deps.exec, wt, before);
      return stop;
    }
  } else {
    const said = replayed.conflicts.length > 0 ? `replaying them onto ${base} stopped on: ${replayed.conflicts.join(", ")}` : `replaying them onto ${base} could not be done: ${replayed.error}`;
    if (replayed.conflicts.length === 0 || !deps.resolveConflicts) return stuckAfterMerge(merged, commits ?? [], said, replayed.conflicts);
    // The merge round works on a PR: the branch goes up as it is (the worktree was left as it was), and the PR is closed again if the round cannot land it.
    const stop = await moved();
    if (stop) return stop;
  }
  try {
    const existing = await deps.github.findPr(slug, branch).catch(() => null);
    const template = await (deps.prTemplate ?? ((repo) => prTemplateOf(deps.git, repo)))(task.repoPath).catch(() => null);
    const extra = { ...prExtraOf(context, null, template), followsUp: merged.number };
    const ref = existing ?? (await openTaskPr(deps.github, slug, context, true, extra));
    if (!replayed.ok) {
      const said = replayed.conflicts.length > 0 ? `replaying them onto ${base} stopped on: ${replayed.conflicts.join(", ")}` : replayed.error;
      const tip = (await git("rev-parse", "--verify", `${baseRef}^{commit}`)).stdout.trim();
      const round = SHA.test(tip) ? await deps.resolveConflicts!(context, { slug, number: ref.number, base: { sha: tip, name: base }, label: "deliver-followup", pack: null }) : null;
      if (!round?.ok) {
        if (!existing) await deps.github.closePr(slug, ref.number).catch(() => {});
        return stuckAfterMerge(merged, commits ?? [], `${said}; merging instead did not resolve it: ${round ? String(round.result.detail?.reason ?? round.result.detail?.error ?? "the merge did not land") : "the base's tip could not be read"}`, replayed.conflicts);
      }
      merging = { resolved: round.resolved };
    }
    return note(
      {
        outcome: "pass",
        detail: { prUrl: ref.url, prNumber: ref.number, draft: ref.isDraft, reused: existing !== null, followUpOf: merged.number, replayed: (commits ?? []).slice(0, SHORT_COMMITS), onto: `origin/${base}`, ...(merging ? { merged: true, resolved: merging.resolved } : {}), ...(replayed.ok && replayed.merged ? { merged: true } : {}) },
        events: [{ at: new Date().toISOString(), kind: "pr.opened", payload: { url: ref.url, number: ref.number } }],
      },
      [{ at: new Date().toISOString(), kind: "ship.merged_with_followup", payload: { merged: merged.number, followUp: ref.number, commits: (commits ?? []).slice(0, SHORT_COMMITS) } }],
    );
  } catch (error) {
    return githubFailure(error);
  }
}

/** The card's commits after the merge could not be applied: a person decides, with the commits named. */
function stuckAfterMerge(merged: MergedPr, commits: string[], why: string, conflicts: string[]): StageResult {
  const shown = commits.slice(0, SHORT_COMMITS);
  const more = commits.length > shown.length ? ` and ${commits.length - shown.length} more` : "";
  return {
    outcome: "fail",
    detail: {
      error: `PR #${merged.number} merged, and this card has commits made after it that it does not carry (${shown.join("; ")}${more}); ${why}. Nothing was delivered.`,
      escalation: "other",
      verdict: "commits_after_merge",
      commits: shown,
      conflicts,
      options: ["deliver them by hand", "drop them and close the card as shipped"],
    },
    events: [{ at: new Date().toISOString(), kind: "ship.merged_followup_stuck", payload: { merged: merged.number, commits: shown } }],
  };
}

export function deliverRunner(deps: DeliverDeps): StageRunner {
  /** The default branch for a repository slug, read from GitHub; a failed read is unknown. */
  const defaultFor = (slug: string) => async (repoPath: string): Promise<string | null> =>
    deps.defaultBranch ? await deps.defaultBranch(repoPath, slug).catch(() => null) : await deps.github.defaultBranch(slug).catch(() => null);
  const slugOf = deps.slugOf ?? deps.git.originSlugOf;
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms)));
  return async (context) => {
    const { task } = context;
    if (!task.repoPath || !task.branch || !task.worktreePath) {
      return { outcome: "fail", detail: { error: "no branch to deliver; the implementer never ran for real" } };
    }
    // The card's own PR may have merged while the card was outside the ship watch: it shipped, so nothing is rebased, merged or pushed again.
    if (context.recordedPrs?.length) {
      const own = await slugOf(task.worktreePath);
      const shipped = own
        ? await alreadyMerged(deps.github, own, context.recordedPrs, () => defaultFor(own)(task.repoPath!), { branch: task.branch, followUp: (merged) => followUpAfterMerge(deps, context, own, merged) })
        : null;
      if (shipped) return shipped;
    }
    // A stacked card: what its parent is now decides what is pushed, and what the PR targets.
    let parent: StackFacts | null = null;
    let restacked = false;
    // A parent the card was just given (`pending`) is the ship watch's to rebase onto: here the card is still on the default branch.
    if (deps.stacked && cardOf(task).base && !cardOf(task).base?.pending) {
      const stackSlug = await slugOf(task.worktreePath);
      if (!stackSlug) return { outcome: "fail", detail: { error: "the worktree's origin is not a GitHub repository" } };
      try {
        parent = await deps.stacked.facts(stackSlug, task);
      } catch (error) {
        return githubFailure(error);
      }
      const defaultOf = defaultFor(stackSlug);
      if (parent?.parent.state === "gone") {
        const short = parent.parent.id.slice(0, 8);
        return { outcome: "fail", detail: { error: `the card this one is stacked on (${short}) was archived or its PR closed without merging; its commits are in this branch, so a person decides what happens to it`, escalation: "other" } };
      }
      const stopped = (rebased: RebaseResult, what: string): StageResult | null =>
        rebased.ok ? null : { outcome: "fail", detail: { error: rebased.conflicts.length > 0 ? `${what} stopped on: ${rebased.conflicts.join(", ")}` : `${what} could not be done: ${rebased.error}`, conflicts: rebased.conflicts, escalation: "other" } };
      /**
       * A move that stopped on conflicts goes to the merge round, as the CONFLICTING path below does, with the base the move was to land on (the parent's
       * branch, or the default branch once the parent merged): its tip was fetched by the move. "merged" when the round landed it (it pushed the
       * merge itself); a stop to return when the round did not land it; null when it cannot run (no resolver, no PR yet, no usable tip) and the first stop stands.
       */
      const mergeInstead = async (done: RebaseResult, what: string, baseName: string | null): Promise<"merged" | StageResult | null> => {
        if (done.ok || done.conflicts.length === 0 || !deps.resolveConflicts || !baseName || !isBranchName(baseName)) return null;
        const existing = await deps.github.findPr(stackSlug, task.branch!).catch(() => null);
        if (!existing) return null;
        const tip = (await deps.exec("git", [...HOST_GIT, ...deps.git.at(task.worktreePath!), "rev-parse", "--verify", `refs/remotes/origin/${baseName}^{commit}`])).stdout.trim();
        if (!/^[0-9a-f]{40,64}$/.test(tip)) return null;
        const merged = await deps.resolveConflicts(context, { slug: stackSlug, number: existing.number, base: { sha: tip, name: baseName }, label: "deliver-stack", pack: null, keepUnfinished: true });
        if (merged.ok) return "merged";
        // The merge is resolved and kept on the branch, but the merged code needs code of the card's: Build writes it from there (DISCOVER-307: the parent
        // added port methods this card's stores lack). Nothing was pushed; the state machine sends the card back to Build as a CI round.
        if (merged.needsBuild) {
          const needs = merged.needsBuild;
          return {
            outcome: "fail",
            detail: { rebuild: true, error: `${what}: the merge with ${baseName} is kept on the branch, and Build finishes it: ${needs.reason}`, base: needs.base, head: needs.head, conflicts: done.conflicts },
            findings: needs.findings.map((f) => ({ path: "", line: 0, start_line: null, severity: "bug", category: "correctness" as const, title: f.title.slice(0, 200), body: f.body.slice(-5000), suggestion_code: null, confidence: 1 })),
          };
        }
        const first = stopped(done, what)!;
        return { ...first, detail: { ...first.detail, error: `${String(first.detail?.error)}; merging instead did not resolve it: ${String(merged.result.detail?.reason ?? merged.result.detail?.error ?? "the merge did not land")}` } };
      };
      if (parent?.parent.state === "merged") {
        const what = "moving this card onto the default branch after its parent merged";
        const done = await (deps.stacked.unstack ?? deps.git.unstack)(deps.exec, task.worktreePath, task.repoPath, defaultOf);
        const instead = await mergeInstead(done, what, await defaultOf(task.repoPath));
        if (instead === "merged") await deps.git.leaveStack(deps.exec, task.worktreePath);
        else if (instead?.detail?.rebuild === true) {
          // The kept merge is onto the default branch: the card has left the stack, as a merge that landed would.
          await deps.git.leaveStack(deps.exec, task.worktreePath);
          await deps.stacked.clearBase(task.id);
          return instead;
        } else if (instead) return instead;
        else {
          const failed = stopped(done, what);
          if (failed) return failed;
        }
        await deps.stacked.clearBase(task.id);
        restacked = true;
      } else if (parent?.parent.head) {
        const recorded = await (deps.stacked.baseSha ?? (async (path: string) => (await deps.git.stackOf(path)).sha))(task.worktreePath);
        if (recorded !== parent.parent.head) {
          const what = "the rebase onto the parent's new tip";
          const done = await (deps.stacked.rebase ?? deps.git.rebaseOntoBase)(deps.exec, task.worktreePath, task.repoPath, defaultOf, parentWinsFor(context));
          const instead = await mergeInstead(done, what, parent.parent.branch);
          if (done.ok && done.resolved?.length) await context.note?.(`rebased onto the parent's new tip; the parent's version kept for ${done.resolved.join(", ")} (not this card's to change)`).catch(() => {});
          if (instead && instead !== "merged") return instead;
          // A rebase is pushed forced; a merge the round landed is already on the PR and descends from it.
          if (!instead) {
            const failed = stopped(done, what);
            if (failed) return failed;
            restacked = true;
          }
        }
      }
    }
    const pushError = await pushBranch(deps.git, deps.exec, task.branch, task.worktreePath, restacked ? { force: true } : {});
    if (pushError) return pushFailure(pushError);
    const slug = await slugOf(task.worktreePath);
    if (!slug) return { outcome: "fail", detail: { error: "the worktree's origin is not a GitHub repository" } };
    const stackedOn = parent?.parent.state === "open" ? parent.parent : null;
    try {
      const existing = await deps.github.findPr(slug, task.branch);
      const commits = deps.commitsOf ? await deps.commitsOf(task.worktreePath, task.repoPath).catch(() => null) : null;
      const template = await (deps.prTemplate ?? ((repo) => prTemplateOf(deps.git, repo)))(task.repoPath);
      const published = await (deps.designPublished?.(task) ?? Promise.resolve(false)).catch(() => false);
      const extra = { ...prExtraOf(context, commits, template, published), ...(stackedOn?.number ? { stack: { number: stackedOn.number } } : {}) };
      const ref = existing ?? (await openTaskPr(deps.github, slug, context, true, extra, stackedOn?.branch));
      if (!existing) await noteOtherParts(deps.github, context, slug, ref.url);
      // A PR that exists keeps whatever a person wrote: only the machine's own section is replaced.
      if (existing) {
        const current = await deps.github.prFacts(slug, ref.number).catch(() => null);
        const fresh = buildPr({ task, plan: approvedPlan(context.approvals), repoSlug: slug, extra }).body;
        if (current) await deps.github.updatePrBody(slug, ref.number, mergePrSection(current.body ?? "", fresh)).catch(() => {});
      }
      // A stacked card's PR targets its parent's branch while the parent is open, and the default branch once it left the stack.
      if (existing && deps.stacked && parent && (stackedOn || restacked)) {
        const wanted = stackedOn ? stackedOn.branch : parent.defaultBranch;
        const now = (await deps.github.prFacts(slug, ref.number).catch(() => null))?.baseRefName ?? null;
        // GitHub locks the base of a PR that is part of one of its own stacks (422), and moves it itself as the stack merges: the branch already holds
        // what it must, so the lock is noted and Deliver goes on, as the ship watch does (DISCOVER-307). Any other failure stays a failure.
        if (wanted && now !== null && now !== wanted) {
          await deps.github.retargetPr(slug, ref.number, wanted).catch(async (error: unknown) => {
            if (!/part of a stack/i.test(messageOf(error))) throw error;
            await context.note?.(`the PR stays aimed at ${now}: GitHub locks the base of a PR that is part of a stack, so it was not moved to ${wanted}`).catch(() => {});
          });
        }
      }
      // GitHub knows whether the branch still merges: once a conflict is reported, rebase it once and push it back. A PR just opened or pushed
      // reads UNKNOWN while GitHub computes it (DISC-53's did, and Deliver moved on with a conflicting PR): it is asked again, a few times.
      let facts = await deps.github.prFacts(slug, ref.number).catch(() => null);
      for (let n = 0; facts?.mergeable === "UNKNOWN" && n < MERGEABLE_TRIES; n++) {
        await sleep(MERGEABLE_WAIT_MS);
        facts = await deps.github.prFacts(slug, ref.number).catch(() => facts);
      }
      let rebase: Record<string, unknown> = facts?.mergeable === "UNKNOWN" ? { mergeable: "UNKNOWN" } : {};
      if (facts?.mergeable === "CONFLICTING") {
        const base = defaultFor(slug);
        if ((await base(task.repoPath)) === null) return { outcome: "fail", detail: { error: "the default branch is not known from GitHub: nothing was rebased or pushed again", escalation: "other" } };
        // The head the branch was pushed at: the lease for the forced push, and where the branch goes back to if that push fails.
        const before = await headSha(deps.git, deps.exec, task.worktreePath);
        const rebased: RebaseResult = await deps.git.rebaseOntoBase(deps.exec, task.worktreePath, task.repoPath, base);
        if (!rebased.ok) {
          const files = rebased.conflicts.join(", ");
          const baseName = (await base(task.repoPath)) ?? "the default branch";
          const said = rebased.conflicts.length > 0 ? `the branch conflicts with ${baseName} and the rebase stopped on: ${files}` : `the branch conflicts with the default branch and could not be rebased: ${rebased.error}`;
          const stop = (error: string, extra: Record<string, unknown> = {}): StageResult => ({ outcome: "fail", detail: { error, conflicts: rebased.conflicts, escalation: "other", ...extra } });
          if (rebased.conflicts.length === 0 || !isBranchName(baseName)) return stop(said);
          const baseRef = `refs/remotes/origin/${baseName}`;
          // A card whose every changed file is already the default branch's version has nothing left to deliver: say so, run nothing.
          const already = await landedOnBase(deps.git, deps.exec, task.worktreePath, baseRef);
          if (already && already.remaining.length === 0) {
            return stop(`${said}. Every file this card changed is already on ${baseName} exactly as the card has it (${already.landed.slice(0, 10).join(", ")}): there is nothing left to deliver. Archive the card.`, { verdict: "already_on_base", landed: already.landed, options: ["archive the card"] });
          }
          if (!deps.resolveConflicts) return stop(said);
          const tip = (await deps.exec("git", [...HOST_GIT, ...deps.git.at(task.worktreePath), "rev-parse", "--verify", `${baseRef}^{commit}`])).stdout.trim();
          if (!/^[0-9a-f]{40,64}$/.test(tip)) return stop(said);
          const merged = await deps.resolveConflicts(context, { slug, number: ref.number, base: { sha: tip, name: baseName }, label: "deliver", pack: null });
          if (!merged.ok) return stop(`${said}; merging instead did not resolve it: ${String(merged.result.detail?.reason ?? merged.result.detail?.error ?? "the merge did not land")}`);
          return {
            outcome: "pass",
            detail: { prUrl: ref.url, prNumber: ref.number, draft: ref.isDraft, reused: existing !== null, merged: true, resolved: merged.resolved, onto: `origin/${baseName}` },
            events: [{ at: new Date().toISOString(), kind: "pr.opened", payload: { url: ref.url, number: ref.number } }],
          };
        }
        const forced = await pushBranch(deps.git, deps.exec, task.branch, task.worktreePath, { force: true, ...(before ? { lease: before } : {}) });
        if (forced) {
          if (before) await restoreHead(deps.git, deps.exec, task.worktreePath, before);
          return pushFailure(forced);
        }
        rebase = { rebased: true, onto: rebased.onto, ...(rebased.merged ? { merged: true } : {}) };
      }
      return {
        outcome: "pass",
        detail: { prUrl: ref.url, prNumber: ref.number, draft: ref.isDraft, reused: existing !== null, ...rebase },
        events: [{ at: new Date().toISOString(), kind: "pr.opened", payload: { url: ref.url, number: ref.number } }],
      };
    } catch (error) {
      return githubFailure(error);
    }
  };
}

/** The real runner needs the GitHub port, which main.ts builds from the token. */
export const realDeliverRunner = (git: GitPort, process: Pick<ProcessPort, "exec">, github: GitHub, stacked?: DeliverDeps["stacked"], resolveConflicts?: DeliverDeps["resolveConflicts"], designPublished?: DeliverDeps["designPublished"]): StageRunner => deliverRunner({
    git,
    exec: process.exec,
    github,
    ...(designPublished ? { designPublished } : {}),
    ...(stacked ? { stacked } : {}),
    ...(resolveConflicts ? { resolveConflicts } : {}),
    commitsOf: async (worktreePath, repoPath) => {
      const head = await process.exec("git", [...HOST_GIT, ...git.at(worktreePath), "rev-parse", "HEAD"]).catch(() => null);
      return { base: await git.branchBase(worktreePath, repoPath).catch(() => null), head: head && head.code === 0 ? head.stdout.trim() : null };
    },
  });

/** Which files in a rebase conflict the parent's version wins, from the card's approved plan: a file the plan does not touch is not the card's,
 *  and on a docs-only plan neither is a test (a docs card stacked on another kept both editing the first card's prose test, and every rebase
 *  stopped on it). A file the plan touches still stops the rebase: settling it needs judgement. With no plan, nothing is settled by itself. */
export function parentWinsFor(context: Pick<StageContext, "approvals">): { parentWins?: (path: string) => boolean } {
  const plan = approvedPlan(context.approvals);
  const touched = (plan?.slices ?? []).flatMap((s) => (s as { touchpoints?: string[] }).touchpoints ?? []);
  if (touched.length === 0) return {};
  const planned = new Set(touched);
  const docs = isDocsOnly(touched);
  return { parentWins: (path) => !planned.has(path) || (docs && looksLikeTestPath(path)) };
}

