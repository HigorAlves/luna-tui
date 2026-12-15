// The commit a card's own change is measured from. Pure over the git port.
import type { GitPort } from "./ports/git.ts";

const SHA = /^[0-9a-f]{7,64}$/;

/** The card's start (its first run's input commit, as its scope reads it), else the branch's fork point. `branchBase` alone follows the
 *  branch the person has checked out: one cut from an older default branch put the base below the card, and the default branch's own
 *  commits then read as the card's change. */
export async function cardBaseOf(git: Pick<GitPort, "branchBase" | "scopeStartOf">, worktreePath: string, repoPath: string, start: string | null | undefined): Promise<string | null> {
  if (start && SHA.test(start)) return git.scopeStartOf(worktreePath, repoPath, start);
  return git.branchBase(worktreePath, repoPath);
}
