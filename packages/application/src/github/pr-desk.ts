// What a client asks of one PR on demand, beside the inbox the poller keeps: its detail for a PR
// tab, Ready for review, the open PR of a branch, a search for mentions, and a local branch pushed
// with its PR opened. Every call is a person's click in the client; nothing here runs by itself.
import { type IssueHit, type IssueKind, type OpenBranchInput, type OpenPrInput, type PrDetail, type PrFacts, type PrLink, isSafeBranch } from "@hardness/contracts";
import { lstat, realpath } from "node:fs/promises";
import { dirname, isAbsolute, join, relative, resolve, sep } from "node:path";

import { fromGraphQl } from "@hardness/domain/github";
import { GITHUB_HOST, parseRepo } from "@hardness/domain/github";
import { type GitHub, GitHubError } from "@application/shared/github.ts";
import { CloneError, NoPullError } from "./pulls.ts";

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

/** 400 `unsupported_host`: the machine works with github.com only. */
export class UnsupportedHostError extends Error {
  constructor(host: string) {
    super(`"${host.slice(0, 80)}" is not supported: only ${GITHUB_HOST} is`);
    this.name = "UnsupportedHostError";
  }
}

/** 409 `no_branch`: the branch is not on the host, and this form pushes nothing. */
export class NoBranchError extends Error {
  constructor(slug: string, branch: string) {
    super(`${slug} has no branch "${branch}" on GitHub: push it first`);
    this.name = "NoBranchError";
  }
}

export interface PrDeskOptions {
  github: GitHub;
  /** The repositories folder mounted into the machine (`MACHINE_REPOS_DIR`): a path must resolve inside it. */
  reposDir: string;
  /** Poll the inbox again after a change the client wants to see (Ready for review). */
  repoll?: () => Promise<unknown>;
  /** The account a repository uses, for the PR's detail; absent, it names none. */
  accountOf?: (slug: string) => Promise<string | null>;
  /** `owner/name` of a checkout's origin, or null when it has none on GitHub. */
  originOf?: (cwd: string) => Promise<string | null>;
  /** Pushes `branch` from `cwd`; answers git's error, or null when it pushed. */
  push?: (branch: string, cwd: string) => Promise<string | null>;
}

/** The port the HTTP routes call; the class and a test fake both fit. */
export interface PrDeskPort {
  detail(repo: string, number: number): Promise<PrDetail>;
  /** The PR's facts and whether it merged, and nothing else (no thread, review or file): what a task page's live read costs. */
  light(repo: string, number: number): Promise<{ state: "open" | "merged" | "closed"; facts: PrFacts }>;
  ready(repo: string, number: number): Promise<void>;
  lookup(repo: string, branch: string): Promise<PrLink | null>;
  search(repo: string, kind: IssueKind, query: string): Promise<IssueHit[]>;
  openPr(input: OpenPrInput): Promise<PrLink>;
  /** Opens the PR of a branch already on the host, or answers the one open; pushes nothing. */
  openBranch(input: OpenBranchInput): Promise<PrLink>;
  /** Where `host/owner/name` is cloned when a client names no folder: by its name, under the folder the machine sees. */
  cloneByName(repo: string): Promise<{ slug: string; dest: string }>;
  /** Throws OutsideReposError unless `path` resolves to the repositories folder or inside it; answers the resolved path. */
  inside(path: string): Promise<string>;
  /** Throws OutsideReposError unless a clone into `dest` stays inside the repositories folder; answers the path to clone into. A missing parent passes: the clone refuses it. */
  cloneDest(dest: string): Promise<string>;
}

/** The github.com repository `repo` (`host/owner/name`) names. */
function githubRepo(repo: string, wrong: (why: string) => Error = (why) => new PushFailedError(why)): { slug: string; name: string } {
  const named = parseRepo(repo);
  if (!named) throw wrong(`"${repo.slice(0, 120)}" is not host/owner/name`);
  if (named.host !== GITHUB_HOST) throw new UnsupportedHostError(named.host);
  return named;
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
    const account = await this.options.accountOf?.(repo).catch(() => null);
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
      facts: { ...fromGraphQl(node, repo, me.login, me.teams), host: GITHUB_HOST, ...(account !== undefined ? { account } : {}) },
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

  async light(repo: string, number: number): Promise<{ state: "open" | "merged" | "closed"; facts: PrFacts }> {
    const { github } = this.options;
    const gone = (error: unknown): null => {
      if (error instanceof GitHubError && error.graphqlType === "NOT_FOUND") return null;
      throw error;
    };
    const [node, merged] = await Promise.all([github.prFacts(repo, number).catch(gone), github.prMerged(repo, number)]);
    if (!node) throw new NoPullError(repo, number);
    // Whose review is asked is not read here: no viewer call.
    return { state: merged.merged ? "merged" : merged.state, facts: { ...fromGraphQl(node, repo, "", []), host: GITHUB_HOST } };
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
    return this.once(slug, input.branch, async () => {
      const failed = await push(input.branch, cwd);
      if (failed) throw new PushFailedError(failed);
      return this.open(slug, input);
    });
  }

  async openBranch(input: OpenBranchInput): Promise<PrLink> {
    if (!isSafeBranch(input.branch)) throw new PushFailedError(`"${input.branch.slice(0, 80)}" is not a branch name git takes`);
    const { slug } = githubRepo(input.repo);
    await this.refuseProtected(slug, input.branch, input.base);
    return this.once(slug, input.branch, async () => {
      if ((await this.options.github.branchHead(slug, input.branch)) === null) throw new NoBranchError(slug, input.branch);
      return this.open(slug, input);
    });
  }

  /** One open at a time for a branch: a second ask shares its answer. */
  private once(slug: string, branch: string, open: () => Promise<PrLink>): Promise<PrLink> {
    const key = `${slug.toLowerCase()}#${branch}`;
    let running = this.opening.get(key);
    if (!running) {
      running = open().finally(() => this.opening.delete(key));
      this.opening.set(key, running);
    }
    return running;
  }

  private async open(slug: string, input: Pick<OpenPrInput, "branch" | "title" | "body" | "base" | "draft">): Promise<PrLink> {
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

  async cloneByName(repo: string): Promise<{ slug: string; dest: string }> {
    const { slug, name } = githubRepo(repo, (why) => new CloneError(why));
    // A folder of this name would make the repositories folder itself a checkout.
    if (name.toLowerCase() === ".git") throw new CloneError(`"${name}" is not a folder a clone can have`);
    const root = await realpath(this.options.reposDir).catch(() => this.options.reposDir);
    const dest = await this.cloneDest(join(root, name)).catch((error: unknown) => {
      // Said by its name: a client that names no path is told none.
      throw error instanceof OutsideReposError ? new OutsideReposError(name, root, `the folder "${name}" is a link out of the folder the machine can see`) : error;
    });
    // A checkout that is there already is linked, never another repository's of the same name.
    if (await lstat(dest).catch(() => null)) {
      const origin = await this.options.originOf?.(dest).catch(() => null);
      if (!origin || origin.toLowerCase() !== slug.toLowerCase()) throw new CloneError(`a folder named "${name}" is there already and is not a checkout of ${slug}`);
    }
    return { slug, dest };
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
