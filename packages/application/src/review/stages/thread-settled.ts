// Whether a review thread Luna answered is really fixed, before the machine resolves it: the fix pack's own word is not enough. `thread_settle` (the
// decision a re-review asks of our own threads) judges the first comment against the code where it pointed, the code now, and what changed since, and only
// a confident yes resolves. Anything else (unsure, no model, a thread whose code cannot be read) leaves the thread open, answered, for its reviewer.
import { type DecisionOverrides, PACKS, THREAD_ROLES, type ThreadsContext, applyPolicy } from "@hardness/contracts";

import type { Decide } from "@application/verify/stages/check-decide.ts";
import { judgeCheck } from "@application/verify/stages/check-decide.ts";
import { diffExcerptOf } from "./diff-section.ts";

export interface SettledDeps {
  decide: Decide | null;
  git: {
    fileAt: (worktree: string, rev: string, path: string) => Promise<string | null>;
    diffSince: (worktree: string, since: string) => Promise<string | null>;
    /** What one commit of the branch changed; null when it is not the branch's. */
    commitDiff: (worktree: string, sha: string) => Promise<string | null>;
  };
  /** The code around a line as it is now. */
  readNow: (worktree: string, path: string, line: number) => Promise<string>;
  decisions: (repoPath: string | null) => Promise<Record<string, DecisionOverrides>>;
  log?: (line: string) => void;
}

export type ThreadSettled = (input: { worktree: string; repoPath: string | null; thread: ThreadsContext["threads"][number]; reply: string; me: string }) => Promise<boolean>;

const COMMENT_CAP = 2000;
const KEEP_COMMENTS = 10;
const RADIUS = 8;
const CODE_CAP = 2000;
const CITED_MAX = 3;
const CITED_CAP = 4000;

const around = (text: string, line: number): string => text.split("\n").slice(Math.max(0, line - 1 - RADIUS), line + RADIUS).join("\n").slice(0, CODE_CAP);

export function threadSettled(deps: SettledDeps): ThreadSettled {
  return async ({ worktree, repoPath, thread, reply, me }) => {
    if (!deps.decide) return false;
    try {
      const first = thread.comments[0];
      if (!first) return false;
      const { path } = thread;
      const original = thread.originalCommit && path && thread.originalLine ? around((await deps.git.fileAt(worktree, thread.originalCommit, path)) ?? "", thread.originalLine) : "";
      const current = path && thread.line ? await deps.readNow(worktree, path, thread.line) : "";
      const since = thread.originalCommit ? await deps.git.diffSince(worktree, thread.originalCommit) : null;
      // The fix of one thread may sit in another file: the commits the reply names are read too, those of this branch only.
      const named = [...new Set(reply.match(/\b[0-9a-f]{7,40}\b/g) ?? [])].slice(0, CITED_MAX);
      const cited = (await Promise.all(named.map((sha) => deps.git.commitDiff(worktree, sha).catch(() => null)))).filter((d): d is string => Boolean(d)).map((d) => d.slice(0, CITED_CAP));
      const delta = [since && path ? diffExcerptOf(since, { path }) : "", ...cited].filter(Boolean).join("\n");
      // With no change to judge there is nothing that fixed it.
      if (!delta) return false;
      const ours = (author: string) => author.toLowerCase() === me.toLowerCase();
      // Luna answered on its own PR: our comments are the PR author's, the rest the reviewer's (PQ-005).
      const role = (author: string) => (ours(author) ? THREAD_ROLES.shipped.ours : THREAD_ROLES.shipped.theirs);
      const comments = thread.comments.slice(-KEEP_COMMENTS).map((c) => ({ author: c.author, ours: ours(c.author), body: c.body.slice(0, COMMENT_CAP), role: role(c.author) }));
      const opener = thread.comments.length > KEEP_COMMENTS ? { first: { author: first.author, role: role(first.author), body: first.body.slice(0, COMMENT_CAP) } } : {};
      const check = { kind: "thread" as const, thread: { path, line: thread.line, originalLine: thread.originalLine ?? null, comments, ...opener, original, current, delta } };
      const overrides = await deps.decisions(repoPath).catch(() => ({}) as Record<string, DecisionOverrides>);
      const { answer } = await judgeCheck(deps.decide, "thread_settle", check, repoPath, overrides, deps.log);
      if (!answer) return false;
      const verdicts = applyPolicy(PACKS.thread_settle, answer, overrides.thread_settle ?? {}).verdicts;
      return verdicts.addressed === "proceed" && (answer.addressed as { value?: unknown } | undefined)?.value === true;
    } catch (error) {
      deps.log?.(`thread ${thread.id} is left open: ${error instanceof Error ? error.message : String(error)}`);
      return false;
    }
  };
}
