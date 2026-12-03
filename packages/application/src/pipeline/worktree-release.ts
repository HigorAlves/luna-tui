// The one rule for taking a card's workspace off disk once the card has ended: the close hook
// and the nightly sweep both go through it, so neither can drop work the other would keep.
import { resolve } from "node:path";

import type { GitPort } from "@application/shared/ports/git.ts";

/** What the release rule asks of git. */
export type ReleaseGit = Pick<GitPort, "isClone" | "unpushedCommits" | "removeWorktree" | "removeCardSiblings">;

export type WorktreeRelease = { kind: "removed" } | { kind: "kept"; reason: string };

/** Why a workspace must stay, or null when it may go: it is the repository's own checkout, a card that is still open uses it, or it holds commits no remote has. */
export async function worktreeKeepReason(git: Pick<GitPort, "isClone" | "unpushedCommits">, repoPath: string, worktreePath: string, openHolder?: string | null): Promise<string | null> {
  if (resolve(worktreePath) === resolve(repoPath)) return "it is the repository's own checkout, not a workspace of the machine";
  if (openHolder) return `the open card ${openHolder} uses the same folder`;
  if (git.isClone(worktreePath)) {
    const unpushed = await git.unpushedCommits(worktreePath);
    if (unpushed.length > 0) return `the clone holds ${unpushed.length} unpushed commit(s); push them, or remove it from the board`;
  }
  return null;
}

let removeCaches: (cardPath: string) => Promise<void> = async () => {};
/** What removes a card's Verify check cache volumes when the card's workspace goes (the docker adapter's, set at boot; nothing in a test). */
export function setCardCacheRemover(remove: (cardPath: string) => Promise<void>): void {
  removeCaches = remove;
}

/** Removes the workspace unless a keep reason holds. Throws when the removal itself fails. */
export async function releaseWorktree(git: ReleaseGit, repoPath: string, worktreePath: string, openHolder?: string | null): Promise<WorktreeRelease> {
  const reason = await worktreeKeepReason(git, repoPath, worktreePath, openHolder);
  if (reason) return { kind: "kept", reason };
  await git.removeWorktree(repoPath, worktreePath);
  // What the machine kept beside it goes too: its base clones (one per base commit, kept across rounds) and Verify clones kept on an escalation.
  await git.removeCardSiblings(worktreePath);
  // And the card's Verify check cache volumes: they belong to this card alone and end with it. A daemon that cannot remove them does not keep the workspace.
  await removeCaches(worktreePath).catch((error) => console.warn(`could not remove the check cache volumes of ${worktreePath}`, error instanceof Error ? error.message : error));
  return { kind: "removed" };
}
