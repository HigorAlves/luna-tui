// The GitHub port over several accounts: each call goes to the account of the repository (or owner) it names, and to no other (packages/domain/src/github/github-routing.ts).
// A call with no account chosen is refused with `NoAccountError`; a call its account refuses is not tried as another. The accounts, their tokens and the
// picks are read on every call, so a swap counts from the next one on. A client lives as long as its token.
import { createHash } from "node:crypto";

import { GITHUB_HOST, type Route, routeOf } from "@hardness/domain/github";
import type { ConnectedAccount, GitHubAccount, GitHubAccountStore, GitHubPicks } from "./github-accounts.ts";
import type { Pass } from "@application/ops/fence.ts";
import { capture } from "@application/ops/hot-port.ts";
import { type GitHub, GitHubError, NoAccountError, type OpenPrs, type PrSearchHit, messageOf, noTokenGitHub, refusingGitHub } from "@application/shared/github.ts";

export interface RoutedGitHubOptions {
  store: GitHubAccountStore;
  picks: GitHubPicks;
  /** A client for a token (the Octokit adapter); tests pass fakes. With `alive`, one that sends nothing once it says no, whatever waits its turn. */
  connect: (token: string, alive?: () => boolean) => GitHub;
  /** GitHub refused an account's token (401): said once, until a call of it works again. */
  refused?: (account: string, message: string) => void;
  welcome?: (account: string) => void;
  /** The clock, in ms; tests pass their own. */
  now?: () => number;
}

/** How long GitHub's answer for who a token is stands: a login renamed on GitHub is learned within it. */
const LOGIN_MS = 60 * 60_000;

/** The methods whose first argument says which repository or organisation they are about: all but the ones over every account. */
type Routed = Exclude<keyof GitHub, "selfLogins" | "searchMyPrs" | "listOpenPrs" | "threadResolved">;
const ROUTED = Object.keys(noTokenGitHub()).filter((m): m is Routed => !["selfLogins", "searchMyPrs", "listOpenPrs", "threadResolved"].includes(m));

interface Client {
  token: string;
  github: GitHub;
}

const ROUTERS = new WeakMap<GitHub, RoutedGitHub>();

/** The port as it stands now, for a pass of a loop: the accounts, the picks and the tokens are read once and kept, so the pass never changes account half-way.
 *  A port that is not routed (one behind a hot port is looked through) is itself. */
export function onePassOf(github: GitHub, pass: Pick<Pass, "ended">): GitHub {
  const port = capture(github);
  return ROUTERS.get(port)?.frozen(pass) ?? port;
}

const once = <T>(read: () => T | Promise<T>): (() => Promise<T>) => {
  let kept: Promise<T> | undefined;
  return () => (kept ??= Promise.resolve().then(read));
};

const suspendedOf = (accounts: readonly GitHubAccount[]): Set<string> => new Set(accounts.filter((a) => a.suspended).map((a) => a.id));

const prKey = (repo: string, number: number): string => `${repo.toLowerCase()}#${number}`;

/** Says whether two clients have the same token, without keeping the token in a second place. */
const tokenKey = (token: string): string => createHash("sha256").update(token).digest("hex");

export class RoutedGitHub {
  readonly github: GitHub;
  private clients = new Map<string, Client>();
  /** The login GitHub gave for a token, once asked; shared with the ports of the passes. */
  private logins = new Map<string, { at: number; asked: Promise<string[]> }>();
  /** What each token was found to be when it was last used: said when it changes, and at its first call (a note of an earlier run may be wrong by now). */
  private found = new Map<string, "refused" | "taken">();

  constructor(private readonly options: RoutedGitHubOptions) {
    const routed = Object.fromEntries(
      ROUTED.map((method) => [method, async (target: string, ...rest: unknown[]) => ((await this.clientOf(target))[method] as (...args: unknown[]) => Promise<unknown>)(target, ...rest)]),
    ) as unknown as Pick<GitHub, Routed>;
    this.github = {
      ...routed,
      selfLogins: () => this.selfLogins(),
      searchMyPrs: () => this.searchMyPrs(),
      listOpenPrs: () => this.listOpenPrs(),
      // With no account to ask as, GitHub cannot say; the write that follows is what is refused.
      threadResolved: async (slug, threadId) => {
        const github = await this.clientOf(slug).catch(() => null);
        return github ? github.threadResolved(slug, threadId) : false;
      },
    };
    ROUTERS.set(this.github, this);
  }

  /** A port over the accounts, picks and tokens of one moment (the first call's), whose clients send nothing once the pass has ended. */
  frozen(pass: Pick<Pass, "ended">): GitHub {
    return this.pinned(pass).github;
  }

  private pinned(pass: Pick<Pass, "ended">): RoutedGitHub {
    const { store, picks, connect } = this.options;
    const all = once(() => picks.all());
    const list = once(async () => (await store.list()).map((account) => ({ ...account, token: once(() => account.token()) })));
    const frozen = new RoutedGitHub({ store: { list }, picks: { all, setOwner: (...args) => picks.setOwner(...args), setRepo: (...args) => picks.setRepo(...args), forget: (account) => picks.forget(account) }, connect: (token) => connect(token, () => !pass.ended), ...(this.options.refused ? { refused: this.options.refused } : {}), ...(this.options.welcome ? { welcome: this.options.welcome } : {}), ...(this.options.now ? { now: this.options.now } : {}) });
    frozen.logins = this.logins;
    frozen.found = this.found;
    return frozen;
  }

  /** Every github.com account with its client. One whose token cannot be read is there too, and each of its calls says why. */
  async accounts(pass?: Pick<Pass, "ended">): Promise<ConnectedAccount[]> {
    if (pass) return this.pinned(pass).accounts();
    const accounts = await this.listed();
    for (const id of this.clients.keys()) if (!accounts.some((a) => a.id === id)) this.clients.delete(id);
    return Promise.all(accounts.map(async (account) => ({ id: account.id, host: account.host, login: account.login, ...(await this.connected(account).then((c) => ({ github: c.github, key: tokenKey(c.token) }), (error: unknown) => ({ github: refusingGitHub(asGitHubError(error)) }))) })));
  }

  /** Which account each repository (or owner) uses as things stand now, or why none: one read for a whole list. */
  async routing(): Promise<(target: string) => Route> {
    const [accounts, picks] = await Promise.all([this.listed(), this.options.picks.all()]);
    const ids = accounts.map((a) => a.id);
    const suspended = suspendedOf(accounts);
    return (target) => routeOf(target, ids, picks, suspended);
  }

  /** The account `target` uses; throws `NoAccountError` when none is chosen, or there is none. */
  async require(target: string): Promise<string> {
    return (await this.chosen(target)).id;
  }

  /** The secret git uses for `target`: its account's, and nobody else's. */
  async tokenOf(target: string): Promise<string> {
    return (await this.chosen(target)).token();
  }

  private async chosen(target: string): Promise<GitHubAccount> {
    const { account } = await this.accountOf(target);
    if (!account) throw new NoAccountError("no GitHub account is connected", { none: true });
    return account;
  }

  private async listed(): Promise<GitHubAccount[]> {
    return (await this.options.store.list()).filter((a) => a.host === GITHUB_HOST);
  }

  /** The account of `target`, null when the machine has none at all; throws when there are some and none is chosen. */
  private async accountOf(target: string): Promise<{ account: GitHubAccount | null }> {
    const [accounts, picks] = await Promise.all([this.listed(), this.options.picks.all()]);
    if (accounts.length === 0) return { account: null };
    const route = routeOf(target, accounts.map((a) => a.id), picks, suspendedOf(accounts));
    if (!route.ok) throw new NoAccountError(route.why);
    return { account: accounts.find((a) => a.id === route.account)! };
  }

  private async clientOf(target: string): Promise<GitHub> {
    const { account } = await this.accountOf(target);
    return account ? (await this.connected(account)).github : noTokenGitHub();
  }

  private async connected(account: GitHubAccount): Promise<Client> {
    const token = await account.token();
    const kept = this.clients.get(account.id);
    if (kept?.token === token) return kept;
    const client: Client = { token, github: this.noting(account.id, token, this.options.connect(token)) };
    this.clients.set(account.id, client);
    return client;
  }

  /** The client, with what its answers say of the token: refused, or well again. */
  private noting(id: string, token: string, github: GitHub): GitHub {
    const { refused, welcome } = this.options;
    if (!refused && !welcome) return github;
    return Object.fromEntries(
      (Object.keys(noTokenGitHub()) as Array<keyof GitHub>).map((method) => [
        method,
        async (...args: unknown[]) => {
          try {
            const answer = await (github[method] as (...given: unknown[]) => Promise<unknown>)(...args);
            // A call that swallows what GitHub said says nothing of the token.
            if (method !== "threadResolved" && this.found.get(token) !== "taken") {
              this.found.set(token, "taken");
              welcome?.(id);
            }
            return answer;
          } catch (error) {
            if (error instanceof GitHubError && error.status === 401 && this.found.get(token) !== "refused") {
              this.found.set(token, "refused");
              refused?.(id, error.message);
            }
            throw error;
          }
        },
      ]),
    ) as unknown as GitHub;
  }

  private async selfLogins(): Promise<string[]> {
    const accounts = await this.listed();
    if (accounts.length === 0) return noTokenGitHub().selfLogins();
    // All of them or none: a set that misses one would take its comments for another person's. GitHub's answer first: the login stored when the account was
    // added is stale once its user is renamed, and would take the machine's own comments for a reviewer's. The stored one stands in only while GitHub cannot say.
    const logins = await Promise.all(accounts.map(async (account) => this.loginOf(account).catch((error: unknown) => (account.login ? [account.login] : Promise.reject(error)))));
    return logins.flat();
  }

  private async loginOf(account: GitHubAccount): Promise<string[]> {
    const { token, github } = await this.connected(account);
    const now = (this.options.now ?? Date.now)();
    const kept = this.logins.get(token);
    if (kept && now - kept.at < LOGIN_MS) return kept.asked;
    const asked = github.selfLogins().catch((error: unknown) => {
      if (this.logins.get(token)?.asked === asked) this.logins.delete(token);
      throw error;
    });
    this.logins.set(token, { at: now, asked });
    return asked;
  }

  private async searchMyPrs(): Promise<PrSearchHit[]> {
    const found = new Map<string, PrSearchHit>();
    for (const hit of (await this.overAll((g) => g.searchMyPrs())).flat()) if (!found.has(prKey(hit.repo, hit.number))) found.set(prKey(hit.repo, hit.number), hit);
    return [...found.values()];
  }

  private async listOpenPrs(): Promise<OpenPrs> {
    const answers = await this.overAll((g) => g.listOpenPrs());
    const prs = new Map<string, OpenPrs["prs"][number]>();
    const capped = new Map<string, OpenPrs["capped"][number]>();
    for (const answer of answers) {
      for (const pr of answer.prs) if (!prs.has(prKey(pr.repo, pr.node.number))) prs.set(prKey(pr.repo, pr.node.number), pr);
      for (const c of answer.capped) if (!capped.has(c.repo.toLowerCase())) capped.set(c.repo.toLowerCase(), c);
    }
    const skipped = answers.flatMap((a) => a.skipped ?? []);
    return { prs: [...prs.values()], capped: [...capped.values()], calls: answers.reduce((n, a) => n + a.calls, 0), ...(skipped.length > 0 ? { skipped } : {}) };
  }

  /** What each account answers; those that fail are left out, unless all do. */
  private async overAll<T>(ask: (github: GitHub) => Promise<T>): Promise<T[]> {
    const accounts = await this.accounts();
    if (accounts.length === 0) return [await ask(noTokenGitHub())];
    const settled = await Promise.allSettled(accounts.map((a) => ask(a.github)));
    const answers = settled.flatMap((s) => (s.status === "fulfilled" ? [s.value] : []));
    if (answers.length === 0) throw (settled[0] as PromiseRejectedResult).reason;
    return answers;
  }
}

const asGitHubError = (error: unknown): GitHubError => (error instanceof GitHubError ? error : new GitHubError(messageOf(error)));
