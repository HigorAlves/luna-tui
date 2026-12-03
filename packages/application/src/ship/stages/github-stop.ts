// A GitHub failure that is not the card's: no account is chosen for its repository, or the repository moved. The card stops with the reason, as the environment's,
// and goes on once a person chose an account (or gave the new name) and approved. Nothing of its work is lost and nothing is blamed on it.
import { NoAccountError, RepositoryMovedError, messageOf } from "@application/shared/github.ts";
import type { StageResult } from "@application/shared/ports.ts";

export const accountProblem = (error: unknown): boolean => (error instanceof NoAccountError && !error.none) || error instanceof RepositoryMovedError;

/** A stage's result for a GitHub call that failed. */
export const githubFailure = (error: unknown): StageResult => ({ outcome: "fail", detail: { error: messageOf(error), ...(accountProblem(error) ? { escalation: "env_broken", envBroken: true } : {}) } });
