// What a client asks of one PR on demand, beside the inbox the poller keeps: its detail for a PR
// tab, Ready for review, the open PR of a branch, a search for mentions, and a local branch pushed
// with its PR opened. Every call is a person's click in the client; nothing here runs by itself.
import { type IssueHit, type IssueKind, type OpenPrInput, type PrDetail, type PrLink, isSafeBranch } from "@hardness/contracts";
import { lstat, realpath } from "node:fs/promises";
import { dirname, isAbsolute, relative, resolve, sep } from "node:path";

import { fromGraphQl } from "../domain/pull-request.ts";
import { type GitHub, GitHubError } from "./github.ts";
import { NoPullError } from "./pulls.ts";

/** A folder the machine cannot see: only checkouts under its repositories folder are mounted into it. */
export class OutsideReposError extends Error {
  constructor(path: string, reposDir: string, why = `"${path}" is not under ${reposDir}, the folder the machine can see`) {
    super(why);
    this.name = "OutsideReposError";
  }
}

/** git refused the push; its words ride along. */
export class PushFailedError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "PushFailedError";
  }
}

export interface PrDeskOptions {
  github: GitHub;
  /** The repositories folder mounted into the machine (`MACHINE_REPOS_DIR`): a path must resolve inside it. */
  reposDir: string;
  /** Poll the inbox again after a change the client wants to see (Ready for review). */
  repoll?: () => Promise<unknown>;
  /** `owner/name` of a checkout's origin, or null when it has none on GitHub. */
  originOf?: (cwd: string) => Promise<string | null>;
  /** Pushes `branch` from `cwd`; answers git's error, or null when it pushed. */
  push?: (branch: string, cwd: string) => Promise<string | null>;
}

/** The port the HTTP routes call; the class and a test fake both fit. */
export interface PrDeskPort {
  detail(repo: string, number: number): Promise<PrDetail>;
  ready(repo: string, number: number): Promise<void>;
  lookup(repo: string, branch: string): Promise<PrLink | null>;
  search(repo: string, kind: IssueKind, query: string): Promise<IssueHit[]>;
  openPr(input: OpenPrInput): Promise<PrLink>;
  /** Throws OutsideReposError unless `path` resolves to the repositories folder or inside it; answers the resolved path. */
  inside(path: string): Promise<string>;
  /** Throws OutsideReposError unless a clone into `dest` stays inside the repositories folder; answers the path to clone into. A missing parent passes: the clone refuses it. */
  cloneDest(dest: string): Promise<string>;
}

/** Whether `path` is `root` or inside it; both already resolved. */
const within = (root: string, path: string): boolean => {
  const rel = relative(root, path);
  return rel !== ".." && !rel.startsWith(`..${sep}`) && !isAbsolute(rel);
};

export class PrDesk implements PrDeskPort {
  /** The opens in flight, by repository and branch: a second ask for one shares its answer instead of racing it to GitHub. */
  private readonly opening = new Map<string, Promise<PrLink>>();

  constructor(private readonly options: PrDeskOptions) {}

  async detail(repo: string, number: number): Promise<PrDetail> {
    const { github } = this.options;
    // GraphQL says a PR that is not there (or a repository the token cannot see) as an error, not as an empty answer.
    const gone = (error: unknown): null => {
      if (error instanceof GitHubError && error.graphqlType === "NOT_FOUND") return null;
      throw error;
    };
    const [node, me] = await Promise.all([github.prFacts(repo, number).catch(gone), github.viewer(repo)]);
    if (!node) throw new NoPullError(repo, number);
    const [merged, threads, reviews, files] = await Promise.all([
      github.prMerged(repo, number),
      github.prThreads(repo, number, { includeResolved: true }),
      github.prReviews(repo, number),
      github.prFiles(repo, number),
    ]);
    return {
      repo,
      number,
      state: merged.merged ? "merged" : merged.state,
      facts: fromGraphQl(node, repo, me.login, me.teams),
      threads: threads.map((t) => ({
        id: t.id,
        path: t.path,
        line: t.line,
        resolved: t.resolved ?? false,
        outdated: t.outdated ?? false,
        comments: t.comments.map((c) => ({ author: c.author, body: c.body, at: c.at })),
      })),
      reviews: reviews.map((r) => ({ author: r.author, state: r.state, at: r.at })),
      files: files.map((f) => ({ path: f.path, additions: f.additions, deletions: f.deletions, ...(f.previousPath ? { previousPath: f.previousPath } : {}) })),
    };
  }

  async ready(repo: string, number: number): Promise<void> {
    await this.options.github.markPrReady(repo, number);
    await this.options.repoll?.();
  }

  lookup(repo: string, branch: string): Promise<PrLink | null> {
    return this.options.github.findPr(repo, branch);
  }

  search(repo: string, kind: IssueKind, query: string): Promise<IssueHit[]> {
    return this.options.github.searchIssues(repo, kind, query);
  }

  async openPr(input: OpenPrInput): Promise<PrLink> {
    // Held here too, whoever calls: git reads a branch starting with `-` as an option.
    if (!isSafeBranch(input.branch)) throw new PushFailedError(`"${input.branch.slice(0, 80)}" is not a branch name git would push`);
    const cwd = await this.inside(input.path);
    const { originOf, push } = this.options;
    if (!originOf || !push) throw new PushFailedError("this machine cannot push: no git is wired to the PR desk");
    const slug = await originOf(cwd);
    if (!slug) throw new PushFailedError(`"${input.path}" has no GitHub origin to push to`);
    await this.refuseProtected(slug, input.branch, input.base);
    const key = `${slug.toLowerCase()}#${input.branch}`;
    let running = this.opening.get(key);
    if (!running) {
      running = this.pushAndOpen(slug, cwd, input, push).finally(() => this.opening.delete(key));
      this.opening.set(key, running);
    }
    return running;
  }

  private async pushAndOpen(slug: string, cwd: string, input: OpenPrInput, push: NonNullable<PrDeskOptions["push"]>): Promise<PrLink> {
    const failed = await push(input.branch, cwd);
    if (failed) throw new PushFailedError(failed);
    const open = await this.options.github.findPr(slug, input.branch);
    if (open) return open;
    return this.options.github.openPr(slug, { title: input.title, body: input.body, head: input.branch, draft: input.draft, ...(input.base ? { base: input.base } : {}) });
  }

  /** The pushes that would land on a branch nobody opens a PR from, refused before git runs: HEAD, the PR's own base and the
   *  repository's default branch. A default branch that cannot be read refuses too, since this could be it. */
  private async refuseProtected(slug: string, branch: string, base: string | undefined): Promise<void> {
    const refuse = (why: string): never => {
      throw new PushFailedError(`nothing was pushed: ${why}`);
    };
    // Compared without case: on a case-insensitive disk git finds `main` under `Main`.
    const name = branch.toLowerCase();
    if (name === "head") refuse(`"${branch}" is not a branch of yours; name the branch to push`);
    // `refs/heads/main` and `heads/main` are main under another name.
    if (/^(refs|heads)\//.test(name)) refuse(`name the branch without "${branch.split("/")[0]}/"`);
    if (branch === base) refuse(`"${branch}" is the PR's own base`);
    const fallback = await this.options.github.defaultBranch(slug);
    if (fallback === null) refuse(`the default branch of ${slug} could not be read, so "${branch}" might be it`);
    if (name === fallback!.toLowerCase()) refuse(`"${branch}" is the default branch of ${slug}; push a branch of its own`);
  }

  async inside(path: string): Promise<string> {
    const { reposDir } = this.options;
    if (!isAbsolute(path)) throw new OutsideReposError(path, reposDir);
    // Both sides resolved, so a symlink under the folder that points out of it is out.
    const [real, root] = await Promise.all([realpath(path).catch(() => null), realpath(reposDir).catch(() => reposDir)]);
    if (real === null) throw new OutsideReposError(path, reposDir);
    if (!within(root, real)) throw new OutsideReposError(path, reposDir);
    return real;
  }

  async cloneDest(dest: string): Promise<string> {
    const { reposDir } = this.options;
    // git walks `link/..` through the link's target, not as the text reads: only a path with nothing to normalise is taken.
    if (!isAbsolute(dest) || resolve(dest) !== dest) {
      throw new OutsideReposError(dest, reposDir, `"${dest}" is not a plain absolute path: send it without "..", "." or a trailing "/"`);
    }
    const root = await realpath(reposDir).catch(() => reposDir);
    // What is there already says where the clone would land: `dest` itself, else the nearest folder above it.
    let at = dest;
    while (at !== dirname(at) && !(await lstat(at).catch(() => null))) at = dirname(at);
    // Null for a symlink that points nowhere: where it would lead cannot be told.
    const real = await realpath(at).catch(() => null);
    if (real === null || !within(root, real) || (at === dest && real === root)) throw new OutsideReposError(dest, reposDir);
    return dest;
  }
}
