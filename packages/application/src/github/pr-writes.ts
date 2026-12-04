// What a person does to a PR from a client, beside merging and closing it: a comment, an answer on a review thread and its resolution, a re-run of red checks; and
// one file's patch. Each names its repository, so each goes as that repository's account or is refused (`NoAccountError`); none runs by itself.
import type { PrFilePatch } from "@hardness/contracts";

import { isShipCommand } from "@hardness/domain/shared";
import { type GitHub, type Posted, repoRef } from "@application/shared/github.ts";
import { refusedBeforeSending } from "@application/ops/send-once.ts";
import { NoPullError } from "./pulls.ts";
import { failedChecks } from "@application/verify/stages/ci.ts";

/** Refused before anything was sent. */
class Refused extends Error {
  readonly refused = true;
}
/** 400: a body the machine never posts. */
export class RefusedBodyError extends Refused {}
/** 404 `no_thread`. */
export class NoThreadError extends Refused {
  constructor(repo: string, number: number) {
    super(`${repo}#${number} has no such review thread`);
  }
}
/** 404 `no_run`. */
export class NoRunError extends Refused {
  constructor(repo: string, number: number, runId: string) {
    super(`run ${runId} is not one of the checks on the head of ${repo}#${number}`);
  }
}
/** 404 `no_file`. */
export class NoFileInPrError extends Refused {
  constructor(repo: string, number: number) {
    super(`${repo}#${number} does not change that file`);
  }
}

export interface PrWritesOptions {
  github: GitHub;
  /** Poll the inbox again after a change it shows. */
  repoll?: () => Promise<unknown>;
}

export class PrWrites {
  constructor(private readonly options: PrWritesOptions) {}

  async comment(repo: string, number: number, body: string): Promise<Posted> {
    if (isShipCommand(body)) throw new RefusedBodyError("a comment that is only /ship is the release approval: write it on GitHub yourself");
    return this.options.github.commentOnIssue(repo, number, body);
  }

  async reply(repo: string, number: number, threadId: string, body: string): Promise<Posted> {
    await this.onPr(repo, number, threadId);
    return this.options.github.replyToThread(repo, threadId, body);
  }

  async resolve(repo: string, number: number, threadId: string): Promise<void> {
    await this.onPr(repo, number, threadId);
    await this.options.github.resolveThread(repo, threadId);
    await this.options.repoll?.().catch((error: unknown) => console.warn("github prs: poll after a resolve failed", error));
  }

  /** A thread's id names no repository: one of another PR would be written to as this repository's account. */
  private async onPr(repo: string, number: number, threadId: string): Promise<void> {
    const at = await this.options.github.threadPr(repo, threadId);
    if (!at || at.repo.toLowerCase() !== repo.toLowerCase() || at.number !== number) throw new NoThreadError(repo, number);
  }

  /** Re-runs the failed jobs of the workflow runs on the PR's head: those named, or every one that failed. Answers the runs re-run. */
  async rerun(repo: string, number: number, runIds?: readonly string[]): Promise<string[]> {
    const { github } = this.options;
    const head = await github.prHeadSha(repo, number);
    // Nothing was sent: the same key may be used again.
    if (!head) throw Object.assign(new NoPullError(repo, number), { refused: true });
    const checks = await github.prChecks(repo, head);
    const runOf = this.runOf(repo);
    const runs = (of: typeof checks) => [...new Set(of.map((c) => runOf(c.link)).filter((id): id is string => id !== null))];
    const known = new Set(runs(checks));
    const wanted = runIds ? [...new Set(runIds)] : runs(failedChecks(checks));
    const stranger = wanted.find((id) => !known.has(id));
    if (stranger !== undefined) throw new NoRunError(repo, number, stranger);
    const done: string[] = [];
    let refusal: unknown;
    let unknown: unknown;
    for (const id of wanted) {
      try {
        await github.rerunFailedJobs(repo, id);
        done.push(id);
      } catch (error) {
        // A refusal says the run did not start; any other failure may have come after it did.
        if (refusedBeforeSending(error)) refusal ??= error;
        else unknown ??= error;
      }
    }
    // Not known is said as not known: answered as done or refused, a retry under the key would start it twice, or nobody would look.
    if (unknown !== undefined) throw unknown;
    if (done.length === 0 && refusal !== undefined) throw refusal;
    return done;
  }

  /** The workflow run a check's address names, when it is this repository's. */
  private runOf(repo: string): (link: string | null) => string | null {
    const { owner, repo: name } = repoRef(repo);
    const start = `https://github.com/${owner}/${name}/actions/runs/`.toLowerCase();
    return (link) => (link?.toLowerCase().startsWith(start) ? (/^\d+/.exec(link.slice(start.length))?.[0] ?? null) : null);
  }

  async patch(repo: string, number: number, path: string): Promise<PrFilePatch> {
    const patch = await this.options.github.prFilePatch(repo, number, path);
    if (!patch) throw new NoFileInPrError(repo, number);
    return patch;
  }
}
